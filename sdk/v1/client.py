from typing import TypedDict
from .transport import post

class Account(TypedDict):
    account_id: int

class Page(TypedDict):
    account_id: int
    after_id: int
    limit: int

class Change(TypedDict):
    account_id: int
    id: int
    expected_status: str
    status: str
    request_key: str

class Entry(TypedDict):
    id: int
    label: str
    status: str

class Results(TypedDict):
    items: list[Entry]
    next_after_id: int

class Updated(TypedDict):
    id: int
    status: str

class Grant(TypedDict):
    name: str
    scopes: list[str]
    expires_at: int

def list_campaigns(origin: str, key: str, data: Page) -> Results:
    return post(origin, key, '/api/v2/chartwebprem/sdk/v1/list_campaigns', data)

def list_conversations(origin: str, key: str, data: Page) -> Results:
    return post(origin, key, '/api/v2/chartwebprem/sdk/v1/list_conversations', data)

def change_status(origin: str, key: str, data: Change) -> Updated:
    return post(origin, key, '/api/v2/chartwebprem/sdk/v1/change_status', data)

def inspect_grant(origin: str, key: str, data: Account) -> Grant:
    return post(origin, key, '/api/v2/chartwebprem/sdk/v1/inspect_grant', data)
