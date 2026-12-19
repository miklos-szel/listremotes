"""Apple's asset upload flow: reserve, PUT the parts, then commit with an MD5 checksum."""
import hashlib, os, urllib.request
from asc import api


def upload_asset(create_path, type_name, rel_name, rel_type, rel_id, file_path, extra_attrs=None):
    data = open(file_path, 'rb').read()
    attrs = {'fileName': os.path.basename(file_path), 'fileSize': len(data)}
    attrs.update(extra_attrs or {})
    s, out = api('POST', create_path, {'data': {'type': type_name, 'attributes': attrs,
        'relationships': {rel_name: {'data': {'type': rel_type, 'id': rel_id}}}}})
    if s >= 300:
        raise RuntimeError(f'reserve {file_path}: {s} {out}')
    asset = out['data']
    for op in asset['attributes']['uploadOperations']:
        part = data[op['offset']:op['offset'] + op['length']]
        req = urllib.request.Request(op['url'], data=part, method=op['method'],
                                     headers={h['name']: h['value'] for h in op['requestHeaders']})
        with urllib.request.urlopen(req, timeout=300) as r:
            if r.status >= 300:
                raise RuntimeError(f'part upload {r.status}')
    commit = {'uploaded': True, 'sourceFileChecksum': hashlib.md5(data).hexdigest()}
    s, out = api('PATCH', f"/v1/{type_name}/{asset['id']}", {'data': {'type': type_name, 'id': asset['id'], 'attributes': commit}})
    if s >= 300:
        raise RuntimeError(f'commit {file_path}: {s} {out}')
    return asset['id']
