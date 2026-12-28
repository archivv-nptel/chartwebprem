import asyncio
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import ssl
import subprocess
import tempfile
import threading
import unittest

import pyarrow.flight as flight

from gateway import GraphAPI, FlightAPI, Reader, Unavailable


class PageFixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("api_access_token") != "local-test" or not self.path.endswith("?account_id=17"):
            self.send_error(403)
            return
        if "/page/denied" in self.path:
            self.send_error(403)
            return
        self.send_response(200)
        self.end_headers()
        row = dict(id="call", version=2, mode="voice", phase="authorized",
                   expires_at=1900000000, checksum="a" * 64, internal="omit")
        size = 51 if "/page/excess" in self.path else 1
        self.wfile.write(json.dumps({"sessions": [row] * size, "next_cursor": "next"}).encode())

    def log_message(self, *args):
        return


class GatewayTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        root = Path(folder.name)
        cls.cert, cls.key = root / "local.crt", root / "local.key"
        subprocess.run(["openssl", "req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-days", "1", "-keyout", str(cls.key), "-out", str(cls.cert),
                        "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1,DNS:localhost"],
                       stderr=subprocess.DEVNULL, check=True, timeout=10)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cls.cert, cls.key)
        server = ThreadingHTTPServer(("127.0.0.1", 0), PageFixture)
        server.socket = context.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        cls.addClassCleanup(server.server_close)
        cls.addClassCleanup(server.shutdown)
        cls.reader = Reader(f"https://127.0.0.1:{server.server_port}", "17", "local-test",
                            ssl.create_default_context(cafile=str(cls.cert)))
        cls.api = GraphAPI(cls.reader)

    def test_graphql_single_cursor_projection(self):
        query = "query Fetch($after:String){ voiceSessions(cursor:$after){sessions { mode } next_cursor} }"
        result = self.api.execute({"query": query, "variables": {"after": "next"}})
        self.assertEqual(result["data"]["voiceSessions"], {"sessions": [{"mode": "voice"}], "next_cursor": "next"})

    def test_graphql_denies_batching_and_internal_fields(self):
        for query in ("{a:voiceSessions{next_cursor} b:voiceSessions{next_cursor}}",
                      "{voiceSessions{sessions{internal}}}", "{__schema{queryType{name}}}"):
            with self.assertRaises(ValueError):
                self.api.execute({"query": query})

    def test_fails_closed_on_rails_errors_and_oversized_pages(self):
        for cursor in ("denied", "excess"):
            with self.assertRaises(Unavailable):
                self.reader.page(cursor)
        with self.assertRaises(ValueError):
            self.reader.page("x" * 1025)
        with self.assertRaises(ValueError):
            Reader("http://localhost", "17", "local-test", None)

    def test_asgi_error_is_bounded_and_uncacheable(self):
        outputs = []

        async def receive():
            return {"type": "http.request", "body": b"x" * 8193, "more_body": False}

        async def send(frame):
            outputs.append(frame)

        asyncio.run(self.api({"type": "http", "path": "/graphql", "method": "POST"}, receive, send))
        self.assertEqual(outputs[0]["status"], 400)
        self.assertIn((b"cache-control", b"no-store"), outputs[0]["headers"])

    def test_mutual_tls_flight_reads_only_current_page(self):
        cert, key = self.cert.read_bytes(), self.key.read_bytes()
        location = flight.Location.for_grpc_tls("127.0.0.1", 0)
        with FlightAPI(self.reader, location, cert, key, cert) as server:
            target = flight.Location.for_grpc_tls("127.0.0.1", server.port)
            with flight.FlightClient(target, tls_root_certs=cert, cert_chain=cert, private_key=key) as client:
                opts = flight.FlightCallOptions(timeout=3)
                result = client.do_get(flight.Ticket(b'{}'), options=opts).read_all()
                self.assertEqual(result["id"].to_pylist(), ["call"])
                self.assertEqual(result.schema.metadata[b"next_cursor"], b"next")
                self.assertNotIn("internal", result.column_names)
