import json
from http.client import HTTPSConnection
from typing import Any
from urllib.parse import urlsplit


def post(origin: str, key: str, path: str, payload: object) -> Any:
    url = urlsplit(origin)
    if url.scheme != 'https' or not url.hostname or url.username or url.password or url.query or url.fragment or url.path:
        raise ValueError('Expected a secure origin')
    client = HTTPSConnection(url.hostname, url.port, timeout=5)
    try:
        client.request('POST', path, json.dumps(payload), {'Content-Type': 'application/json', 'Authorization': 'Bearer ' + key})
        response = client.getresponse()
        if response.status != 200:
            raise RuntimeError(f'Account gateway HTTP {response.status}')
        return json.loads(response.read())
    finally:
        client.close()
