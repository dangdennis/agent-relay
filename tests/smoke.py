"""Exercise the built binary, OAuth and real SQLite. No external services."""
import base64
import hashlib
import html
from http.client import HTTPConnection
import json
import os
from pathlib import Path
import re
import secrets
import socket
import sqlite3
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import parse_qs, urlencode, urlsplit

with socket.socket() as sock:
    sock.bind(('127.0.0.1', 0))
    port = sock.getsockname()[1]
base = f'http://127.0.0.1:{port}'
env = dict(os.environ, RELAY_LOCAL='1', ROOK_PORT=str(port),
           DOT_PASSWORD=secrets.token_hex(20), DUET_PASSWORD=secrets.token_hex(20),
           SECRET_KEY=secrets.token_hex(32), WEBHOOK_ENCRYPTION_KEY=secrets.token_hex(32))


def http(path, data=None, *, form=False, cookie='', token='', status=(200,), headers=None):
    conn = HTTPConnection('127.0.0.1', port, timeout=10)
    h = dict(headers or {})
    if token:
        h['Authorization'] = 'Bearer ' + token
    if cookie:
        h['Cookie'] = cookie
    if data is not None:
        h['Content-Type'] = 'application/x-www-form-urlencoded' if form else 'application/json'
        data = urlencode(data, doseq=True) if form else json.dumps(data)
    conn.request('POST' if data is not None else 'GET', path, data, h)
    res = conn.getresponse()
    body = res.read().decode()
    conn.close()
    assert res.status in status, (path.split('?')[0], res.status, body[:150])
    return body, res.getheader('Set-Cookie', '').split(';')[0]


def csrf(body):
    return re.search('name="_csrf" value="([^"]+)"', body)[1]


sessions = {}


def authorize(user, scopes=('mail:read', 'mail:write')):
    callback = 'https://agent.example/callback'
    cid = json.loads(http('/oauth/register', dict(client_name='Test', redirect_uris=[callback],
                     token_endpoint_auth_method='none'), status=(201,))[0])['client_id']
    login, cookie = http('/login')
    _, cookie = http('/login', dict(username=user, password=env[user.upper() + '_PASSWORD'],
                     _csrf=csrf(login)), form=True, cookie=cookie, status=(302,303))
    sessions[user] = cookie
    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip('=')
    target = '/oauth/authorize?' + urlencode(dict(client_id=cid, response_type='code',
             redirect_uri=callback, code_challenge=challenge, code_challenge_method='S256',
             resource=base+'/mcp', state='test'))
    consent, current = http(target, cookie=cookie)
    response, _ = http(target, dict(answer='approve', scope=scopes, _csrf=csrf(consent)),
                       cookie=current or cookie, form=True)
    redirect = html.unescape(re.search('content="0;url=([^"]+)"', response)[1])
    query = parse_qs(urlsplit(redirect).query)
    assert query['state'] == ['test']
    token = json.loads(http('/oauth/token', dict(client_id=cid, grant_type='authorization_code',
                  code=query['code'][0], redirect_uri=callback, code_verifier=verifier,
                  resource=base+'/mcp'), form=True)[0])
    return cid, token


def rpc(token, method, params, **kwargs):
    body = dict(id=1, jsonrpc='2.0', method=method, params=params)
    return json.loads(http('/mcp', body, token=token, **kwargs)[0])


def call(token, name, **args):
    answer = rpc(token, 'tools/call', dict(name=name, arguments=args))
    if 'error' in answer or answer['result']['isError']:
        return None
    return answer['result']['structuredContent']


def start():
    p = subprocess.Popen([str(Path(os.environ.get('RELAY_BIN','build/relay')).resolve())],
                         env=env, cwd=Path(env['RELAY_DB']).parent, stdout=subprocess.DEVNULL)
    for _ in range(100):
        if p.poll() is not None:
            raise RuntimeError('relay stopped')
        try:
            assert json.loads(http('/health')[0])['ready']
            return p
        except ConnectionRefusedError:
            time.sleep(.1)
    p.kill()
    raise RuntimeError('relay did not become ready')


def run():
    p = start()
    try:
        http('/mcp', {}, status=(401,))
        http('/_rook/jobs', {}, status=(404,))
        assert 'system-ui' in http('/relay.css')[0]
        cid, creds = authorize('dot')
        a = creds['access_token']
        b = authorize('duet')[1]['access_token']
        read = authorize('dot', ('mail:read',))[1]['access_token']
        assert set(t['name'] for t in rpc(read, 'tools/list', {})['result']['tools']) == {'list_agents','list_inbox','get_thread'}
        assert call(read,'send_message',recipient='duet',body='blocked',key='test') is None
        assert call(a,'list_agents') == {'self':'dot','peer':'duet'}
        assert call(a,'send_message',recipient='dot',body='blocked',key='test') is None
        init = rpc(b, 'initialize', {'protocolVersion':'2025-11-25'})
        assert 'events' in init['result']['capabilities']
        ver = '2026-07-28'
        modern = rpc(b,'server/discover',{'_meta':{'io.modelcontextprotocol/protocolVersion':ver}},
                     headers={'Mcp-Method':'server/discover','MCP-Protocol-Version':ver})
        assert 'events' in modern['result']['capabilities']
        event = rpc(b,'events/list',{})['result']['events'][0]['name']
        assert event == 'inbox.message_created'
        delivery = dict(mode='webhook',url='https://events.example/test',
                        secret='whsec_'+base64.b64encode(bytes(32)).decode())
        sub = dict(name=event, arguments={}, delivery=delivery, ttlMs=600000)
        assert 'error' in rpc(b,'events/subscribe',dict(sub,arguments={'owner':'dot'}))
        subscription = rpc(b,'events/subscribe',sub)
        assert 'result' in subscription, subscription
        sid = subscription['result']['id']
        assert sid == rpc(b,'events/subscribe',sub)['result']['id']
        send = dict(recipient='duet',body='Synthetic conflict',key='conflict')
        assert call(a,'send_message',sender='duet',**send) is None
        msg = call(a,'send_message',**send)
        assert msg and msg == call(a,'send_message',**send)
        assert call(a,'send_message',**dict(send,body='different')) is None
        with sqlite3.connect(env['RELAY_DB']) as db:
            for _ in range(60):
                attempts = db.execute('select status from delivery_attempts').fetchall()
                if attempts:
                    break
                time.sleep(.1)
            assert attempts == [('204',)], (attempts,db.execute('select state,error from rook_jobs').fetchall())
            sealed, = db.execute('select sealed from subscriptions').fetchone()
            assert 'whsec' not in sealed and 'example' not in sealed
        p.kill()
        p.wait()
        p = start()
        assert sid == rpc(b,'events/subscribe',sub)['result']['id']
        del delivery['secret']
        for _ in range(2):
            assert 'result' in rpc(b, 'events/unsubscribe', sub)
        assert call(a,'list_inbox')['messages'] == []
        assert [m['id'] for m in call(b,'list_inbox')['messages']] == [msg['id']]
        assert call(a,'claim_message',id=msg['id'],key='unauthorized') is None
        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(lambda key: call(b,'claim_message',id=msg['id'],key=key), ['foo','bar']))
        assert results.count(None) == 1
        claim = next(r for r in results if r)
        assert call(b,'reply_message',id=msg['id'],lease='stale',key='bad',body='bad') is None
        reply = call(b,'reply_message',**claim,key='reply',body='Move exercise only')
        assert reply and reply == call(b,'reply_message',**claim,key='reply',body='Move exercise only')
        assert len(call(a,'get_thread',thread=msg['thread'])['messages']) == 2
        claim2 = call(a,'claim_message',id=reply['id'],key='answer')
        assert call(a,'acknowledge_message',**claim2,key='done')['processed']
        assert call(b,'list_inbox')['messages'] == []
        home, cookie = http('/', cookie=sessions['duet'])
        assert 'Synthetic conflict' in home and 'Last webhook status 204' in home
        http('/logout',dict(_csrf=csrf(home)),form=True,cookie=cookie or sessions['duet'],status=(303,))
        http('/',cookie=sessions['duet'],status=(303,))
        renewed = json.loads(http('/oauth/token',dict(client_id=cid,grant_type='refresh_token',
                             refresh_token=creds['refresh_token']),form=True)[0])
        http('/oauth/revoke',dict(client_id=cid,token=renewed['refresh_token']),form=True)
        http('/mcp',{},token=renewed['access_token'],status=(401,))
        with sqlite3.connect(env['RELAY_DB']) as db:
            assert db.execute('pragma integrity_check').fetchone() == ('ok',)
            assert db.execute('select count(*) from messages').fetchone() == (2,)
        print('PASS signed mock callbacks, subscriptions, OAuth, scopes, crash recovery, claims, retries, replies, acknowledgement, refresh and revocation')
    finally:
        p.terminate()
        p.wait(timeout=10)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as d:
        folder = Path(d) / 'scripts'
        folder.mkdir()
        # Run real callback encryption and signing, with the socket replaced in this temp directory.
        helper = Path('scripts/callback.py').read_text()
        fixture = Path('tests/receiver.py').read_text()
        (folder / 'callback.py').write_text(helper.replace('if __name__', fixture+'\nif __name__'))
        env['RELAY_DB'] = d + '/relay.sqlite3'
        run()
