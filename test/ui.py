#!/usr/bin/env python3
import base64
import json
import os
import re
import socket
import ssl
import sys
import urllib.parse
import urllib.request

base, password, guests = sys.argv[1], sys.argv[2], len(sys.argv) > 3
host, port = base.split(':')
context = ssl._create_unverified_context()
headers = {}


def request(method, path, data=None):
    body = urllib.parse.urlencode(data or {}).encode() if method == 'POST' else None
    req = urllib.request.Request(f'https://{base}{path}', data=body, headers=headers, method=method)
    with urllib.request.urlopen(req, context=context, timeout=20) as response:
        return response.read()


def api(method, path, data=None):
    return json.loads(request(method, '/api2/json' + path, data))['data']


def console(path, data):
    ticket = api('POST', path, data)
    query = urllib.parse.urlencode({'port': ticket['port'], 'vncticket': ticket['ticket']})
    target = '/api2/json' + path.rsplit('/', 1)[0] + '/vncwebsocket?' + query
    lines = [
        f'GET {target} HTTP/1.1',
        f'Host: {base}',
        'Upgrade: websocket',
        'Connection: Upgrade',
        'Sec-WebSocket-Version: 13',
        'Sec-WebSocket-Protocol: binary',
        'Sec-WebSocket-Key: ' + base64.b64encode(os.urandom(16)).decode(),
        'Cookie: ' + headers['Cookie'],
    ]
    with context.wrap_socket(socket.create_connection((host, int(port)), 15)) as s:
        s.send(('\r\n'.join(lines) + '\r\n\r\n').encode())
        status = s.recv(200).split(b'\r\n')[0]
    if b' 101 ' not in status:
        sys.exit(f'console {path}: {status}')


page = request('GET', '/').decode()
assets = re.findall(r'(?:src|href)="(/[^"]+)"', page)
for asset in assets:
    request('GET', asset)
login = api('POST', '/access/ticket', {'username': 'root@pam', 'password': password})
headers['Cookie'] = 'PVEAuthCookie=' + urllib.parse.quote(login['ticket'])
headers['CSRFPreventionToken'] = login['CSRFPreventionToken']
node = '/nodes/' + api('GET', '/nodes')[0]['node']
for path in ('status', 'version', 'subscription', 'apt/repositories', 'apt/versions', 'services', 'network',
             'disks/list', 'storage', 'tasks', 'certificates/info', 'syslog', 'time', 'dns'):
    api('GET', f'{node}/{path}')
if not api('GET', node + '/apt/repositories')['files']:
    sys.exit('no package sources listed')
console(node + '/termproxy', {})
if guests:
    console(node + '/qemu/100/vncproxy', {'websocket': 1})
    console(node + '/lxc/200/vncproxy', {'websocket': 1})
print(f'{len(assets)} assets, login, node pages and consoles work')
