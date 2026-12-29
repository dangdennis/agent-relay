# Test-only stand-in for the last network hop. The production image excludes it.
def receive(url, data, headers):
    assert url == 'https://events.example/test'
    stamp = headers['webhook-timestamp']
    event = headers['webhook-id']
    signature = hmac.digest(bytes(32), f'{event}.{stamp}.'.encode()+data, 'sha256')
    assert headers['webhook-signature'] == 'v1,'+base64.b64encode(signature).decode()
    obj = json.loads(data)
    if obj.get('type') == 'verification':
        return 200, json.dumps({'challenge': obj['challenge']}).encode()
    assert set(obj['data']) == {'message_id'}
    assert obj['eventId'] == event
    return 204, b''


post = receive
