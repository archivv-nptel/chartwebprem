"""Generate both wire contracts and HTTP clients from the frozen field list."""
import json
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parent
prefix = '/api/v2/chartwebprem/sdk/v1/'
methods = {
    'list_campaigns': ('Page', 'Results', 'read:analytics'),
    'list_conversations': ('Page', 'Results', 'read:conversations'),
    'change_status': ('Change', 'Updated', 'write:conversations'),
    'inspect_grant': ('Account', 'Grant', 'admin:sdk'),
}
# Field numbers are permanent. Append new fields only in a new version.
messages = {
    'Account': [('account_id', 'int32')],
    'Page': [('account_id', 'int32'), ('after_id', 'int32'), ('limit', 'int32')],
    'Change': [('account_id', 'int32'), ('id', 'int32'), ('expected_status', 'string'),
               ('status', 'string'), ('request_key', 'string')],
    'Entry': [('id', 'int32'), ('label', 'string'), ('status', 'string')],
    'Results': [('items', 'Entry[]'), ('next_after_id', 'int32')],
    'Updated': [('id', 'int32'), ('status', 'string')],
    'Grant': [('name', 'string'), ('scopes', 'string[]'), ('expires_at', 'uint32')],
}
types = {
    'typescript': ['number', 'number', 'string', 'string[]', 'Entry[]'],
    'python': ['int', 'int', 'str', 'list[str]', 'list[Entry]'],
    'go': ['int32', 'uint32', 'string', '[]string', '[]Entry'],
    'ruby': ['Integer', 'Integer', 'String', 'Array[String]', 'Array[entry]'],
}
wire = ['int32', 'uint32', 'string', 'string[]', 'Entry[]']


def save(name, data):
    path = root / name
    text = data.rstrip() + '\n'
    if name.endswith('.go'):
        text = subprocess.run(['gofmt'], input=text, text=True, capture_output=True, check=True).stdout
    if '--check' in sys.argv:
        if not path.exists() or path.read_text() != text:
            raise SystemExit(f'Generated SDK drift in {name}')
    else:
        path.write_text(text)


def pascal(name):
    return ''.join(word.title() for word in name.split('_'))


def ref(name):
    return {'$ref': '#/components/schemas/' + name}


def field(message, name, kind):
    if kind.endswith('[]'):
        return {'type': 'array', 'items': ref('Entry') if kind == 'Entry[]' else {'type': 'string'}}
    if kind == 'string':
        result = {'type': 'string'}
        if message == 'Change':
            if name == 'request_key':
                result['pattern'] = '^[a-zA-Z0-9_-]{1,128}$'
            else:
                result['enum'] = ['open', 'resolved', 'pending']
        return result
    return {'type': 'integer', 'minimum': 0 if 'after_id' in name else 1,
            'maximum': 100 if name == 'limit' else 4294967295 if kind == 'uint32' else 2147483647}


def media(model):
    return {'application/json': {'schema': ref(model)}}


schemas = {}
proto = ['syntax = "proto3";', 'package meridian.chartwebprem.v1;', '']
for name, fields in messages.items():
    props = {}
    proto.append(f'message {name} {{')
    for number, (key, kind) in enumerate(fields, 1):
        props[key] = dict(field(name, key, kind), **{'x-field': number, 'x-wire': kind})
        token = 'repeated ' + kind[:-2] if kind.endswith('[]') else kind
        proto.append(f'  {token} {key} = {number};')
    proto.extend(['}', ''])
    schemas[name] = {'type': 'object', 'properties': props, 'additionalProperties': False, 'required': list(props)}

paths = {}
proto.append('service AccountGateway {')
for name, (request, result, scope) in methods.items():
    proto.append(f'  rpc {pascal(name)} ({request}) returns ({result});')
    paths[prefix + name] = {'post': {
        'operationId': name, 'x-scope': scope,
        'requestBody': {'required': True, 'content': media(request)},
        'responses': {'200': {'description': 'Success', 'content': media(result)},
                      'default': {'description': 'Invalid, unauthorized, stale, rate limited or unavailable'}},
    }}
proto.append('}')
save('account.proto', '\n'.join(proto))
contract = {'openapi': '3.0.3', 'info': {'version': '1.0.0', 'title': 'ChartWebPrem account gateway'},
            'paths': paths, 'security': [{'bearer': []}],
            'components': {'securitySchemes': {'bearer': {'type': 'http', 'scheme': 'bearer'}}, 'schemas': schemas}}
save('openapi.json', json.dumps(contract, indent=2))

ts = ["import { post } from './transport';", '']
py = ['from typing import TypedDict', 'from .transport import post', '']
go = ['package chartwebprem', '', 'import "context"', '']
rb = ['class ChartWebPremClient', '  def initialize: (String, String) -> void']
for name, fields in messages.items():
    ts.append(f'export interface {name} {{')
    py.append(f'class {name}(TypedDict):')
    go.append(f'type {name} struct {{')
    pieces = []
    for key, kind in fields:
        i = wire.index(kind)
        ts.append(f"  {key}: {types['typescript'][i]};")
        py.append(f"    {key}: {types['python'][i]}")
        go.append(f"  {pascal(key)} {types['go'][i]} " + chr(96) + f'json:"{key}"' + chr(96))
        pieces.append(f"{key}: {types['ruby'][i]}")
    rb.append('  type ' + name.lower() + ' = { ' + ', '.join(pieces) + ' }')
    ts.extend(['}', ''])
    py.append('')
    go.extend(['}', ''])
for operation, (request, result, _) in methods.items():
    path = prefix + operation
    ts.extend([f'export function {operation}(origin: string, key: string, data: {request}): Promise<{result}> {{',
               f"  return post(origin, key, '{path}', data);", '}', ''])
    py.extend([f'def {operation}(origin: str, key: str, data: {request}) -> {result}:',
               f"    return post(origin, key, '{path}', data)", ''])
    go.extend([f'func (c Client) {pascal(operation)}(ctx context.Context, data {request}) ({result}, error) {{',
               f'  var out {result}', f'  err := c.post(ctx, "{path}", data, &out)', '  return out, err', '}', ''])
    rb.append(f'  def {operation}: ({request.lower()}) -> {result.lower()}')
rb.append('end')
for name, lines in [('client.ts', ts), ('client.py', py), ('client.go', go), ('client.rbs', rb)]:
    save(name, '\n'.join(lines))
