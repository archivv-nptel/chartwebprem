"""One tenant and one dedicated R27 client CA per read-only gateway."""
import asyncio
from contextlib import closing
from http.client import HTTPSConnection, HTTPException
import json
import os
from pathlib import Path
import re
import ssl
import threading
from urllib.parse import quote, urlsplit

from graphql import GraphQLError, build_schema, execute_sync, parse, validate
from graphql.language import FieldNode, OperationDefinitionNode, OperationType
import pyarrow as pa
import pyarrow.flight as flight
import uvicorn

FIELDS = pa.schema([
    ("id", pa.string()), ("version", pa.int64()), ("mode", pa.string()),
    ("phase", pa.string()), ("expires_at", pa.int64()), ("checksum", pa.string()),
])
MAX_BYTES = 65536
SCHEMA = """
type Session { id: ID!, version: Int!, mode: String!, phase: String!, expires_at: Float!, checksum: String! }
type Page { sessions: [Session!]!, next_cursor: String }
type Query { voiceSessions(cursor: String): Page! }
"""


class Unavailable(Exception):
    """Never include authorization data or a Rails response in transport errors."""


class Reader:
    def __init__(self, origin, account, token, context):
        url = urlsplit(origin)
        if (url.scheme != "https" or not url.hostname or url.username is not None
                or url.query or url.fragment or url.path not in ("", "/")):
            raise ValueError("Use an HTTPS Rails origin")
        if not re.fullmatch("[1-9][0-9]{0,9}", account) or not token.strip():
            raise ValueError("Check the tenant and API credentials")
        self.url, self.account, self.token, self.context = url, account, token, context
        self.capacity = threading.BoundedSemaphore(8)

    def page(self, cursor):
        path = "/api/v2/chartwebprem/voice-escalation/sessions"
        if cursor is not None:
            if not isinstance(cursor, str) or not 1 <= len(cursor) <= 1024:
                raise ValueError("Invalid cursor")
            path += "/page/" + quote(cursor, safe="")
        if not self.capacity.acquire(blocking=False):
            raise Unavailable()
        try:
            return self._get(path + "?account_id=" + self.account)
        except (OSError, HTTPException, ValueError, KeyError, TypeError):
            raise Unavailable() from None
        finally:
            self.capacity.release()

    def _get(self, path):
        with closing(HTTPSConnection(self.url.hostname, self.url.port, timeout=2, context=self.context)) as conn:
            conn.request("GET", path, headers={"api_access_token": self.token, "Accept": "application/json"})
            resp = conn.getresponse()
            if resp.status != 200:
                raise Unavailable()
            raw = resp.read(MAX_BYTES + 1)
        if len(raw) > MAX_BYTES:
            raise Unavailable()
        page = json.loads(raw)
        rows, cursor = page["sessions"], page["next_cursor"]
        if not isinstance(rows, list) or len(rows) > 50:
            raise Unavailable()
        if cursor is not None and (not isinstance(cursor, str) or len(cursor) > 1024):
            raise Unavailable()
        return {"sessions": [{key: row[key] for key in FIELDS.names} for row in rows], "next_cursor": cursor}


class GraphAPI:
    def __init__(self, reader):
        self.schema = build_schema(SCHEMA)
        self.schema.query_type.fields["voiceSessions"].resolve = lambda root, info, cursor=None: reader.page(cursor)

    def execute(self, payload):
        if not isinstance(payload, dict) or not isinstance(payload.get("query"), str):
            raise ValueError()
        doc = parse(payload["query"], max_tokens=128)
        op = doc.definitions[0]
        if (len(doc.definitions) != 1 or not isinstance(op, OperationDefinitionNode)
                or op.operation != OperationType.QUERY or len(op.selection_set.selections) != 1):
            raise ValueError()
        field = op.selection_set.selections[0]
        if not isinstance(field, FieldNode) or field.name.value != "voiceSessions" or validate(self.schema, doc):
            raise ValueError()
        variables = payload.get("variables", {})
        if not isinstance(variables, dict):
            raise ValueError()
        result = execute_sync(self.schema, doc, variable_values=variables)
        if result.errors:
            if any(isinstance(error.original_error, Unavailable) for error in result.errors):
                raise Unavailable()
            raise ValueError()
        return {"data": result.data}

    async def __call__(self, scope, receive, send):
        status, data = 400, {"errors": [{"message": "Invalid query"}]}
        if scope["type"] != "http":
            return
        if scope["path"] == "/graphql" and scope["method"] == "POST":
            try:
                content = bytearray()
                while True:
                    frame = await receive()
                    if frame["type"] == "http.disconnect":
                        return
                    content.extend(frame["body"])
                    if len(content) > 8192:
                        raise ValueError()
                    if not frame["more_body"]:
                        break
                data = await asyncio.to_thread(self.execute, json.loads(content))
                status = 200
            except (ValueError, GraphQLError, RecursionError):
                status = 400
            except Unavailable:
                status, data = 503, {"errors": [{"message": "Refresh unavailable"}]}
        await send({"type": "http.response.start", "status": status, "headers": [
            (b"content-type", b"application/json"), (b"cache-control", b"no-store")]})
        await send({"type": "http.response.body", "body": json.dumps(data).encode()})


class FlightAPI(flight.FlightServerBase):
    def __init__(self, reader, location, cert, key, ca):
        super().__init__(location, tls_certificates=[(cert, key)], verify_client=True, root_certificates=ca)
        self.reader = reader

    def do_get(self, context, ticket):
        try:
            if len(ticket.ticket) > 2048:
                raise ValueError()
            data = json.loads(ticket.ticket)
            if not isinstance(data, dict) or set(data) - {"cursor"}:
                raise ValueError()
            page = self.reader.page(data.get("cursor"))
            schema = FIELDS.with_metadata({"next_cursor": page["next_cursor"] or ""})
            return flight.RecordBatchStream(pa.Table.from_pylist(page["sessions"], schema=schema))
        except (ValueError, RecursionError):
            raise pa.ArrowInvalid("Invalid page request") from None
        except Unavailable:
            raise flight.FlightUnavailableError("Refresh unavailable") from None


def main():
    env = os.environ
    context = ssl.create_default_context(cafile=env.get("R27_RAILS_CA"))
    reader = Reader(env["R27_RAILS_ORIGIN"], env["R27_ACCOUNT_ID"], env["R27_API_TOKEN"], context)
    cert, key, ca = (env["R27_" + name] for name in ("SERVER_CERT", "SERVER_KEY", "CLIENT_CA"))
    host = env.get("R27_BIND", "127.0.0.1")
    if env["R27_TRANSPORT"] == "graphql":
        uvicorn.run(GraphAPI(reader), host=host, port=9443, ssl_keyfile=key, ssl_certfile=cert,
                    ssl_ca_certs=ca, ssl_cert_reqs=ssl.CERT_REQUIRED, lifespan="off", ws="none",
                    proxy_headers=False, access_log=False, limit_concurrency=16)
    elif env["R27_TRANSPORT"] == "flight":
        FlightAPI(reader, flight.Location.for_grpc_tls(host, 9444),
                  *(Path(filename).read_bytes() for filename in (cert, key, ca))).serve()
    else:
        raise ValueError("Use graphql or flight")


if __name__ == "__main__":
    main()
