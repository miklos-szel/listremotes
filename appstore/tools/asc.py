#!/usr/bin/env python3
"""Minimal App Store Connect API client (stdlib + openssl for the ES256 signature).

    python3 appstore/tools/asc.py GET /v1/apps
    python3 appstore/tools/asc.py POST /v1/bundleIds '{"data": {...}}'

Key ID, issuer and key path come from .asc.env in the repo root (gitignored).
Also importable: `from asc import api`.
"""
import base64, json, os, subprocess, sys, time, urllib.error, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def _env():
    cfg = {}
    with open(os.path.join(ROOT, '.asc.env')) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith('#') and '=' in line:
                k, v = line.split('=', 1)
                cfg[k] = os.path.expanduser(v.strip().strip('"\''))
    return cfg


def _b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b'=').decode()


def _der_to_raw(der):
    # ECDSA DER signature (SEQUENCE of two INTEGERs) -> 64-byte r||s
    def read_int(buf, i):
        assert buf[i] == 0x02
        n = buf[i + 1]
        v = buf[i + 2:i + 2 + n].lstrip(b'\x00').rjust(32, b'\x00')
        return v, i + 2 + n
    i = 2 if der[1] < 0x80 else 3
    r, i = read_int(der, i)
    s, _ = read_int(der, i)
    return r + s


def token():
    cfg = _env()
    header = {'alg': 'ES256', 'kid': cfg['ASC_KEY_ID'], 'typ': 'JWT'}
    now = int(time.time())
    payload = {'iss': cfg['ASC_ISSUER_ID'], 'iat': now, 'exp': now + 15 * 60, 'aud': 'appstoreconnect-v1'}
    signing_input = f"{_b64(json.dumps(header).encode())}.{_b64(json.dumps(payload).encode())}"
    der = subprocess.run(['openssl', 'dgst', '-sha256', '-sign', cfg['ASC_KEY_PATH']],
                         input=signing_input.encode(), capture_output=True, check=True).stdout
    return f"{signing_input}.{_b64(_der_to_raw(der))}"


def api(method, path, body=None):
    url = path if path.startswith('http') else 'https://api.appstoreconnect.apple.com' + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        'Authorization': 'Bearer ' + token(), 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, raw.decode(errors='replace')


if __name__ == '__main__':
    method, path = sys.argv[1], sys.argv[2]
    body = json.loads(sys.argv[3]) if len(sys.argv) > 3 else None
    status, out = api(method, path, body)
    print(status)
    print(json.dumps(out, indent=2) if not isinstance(out, str) else out)
