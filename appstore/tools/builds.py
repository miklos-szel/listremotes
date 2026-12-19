#!/usr/bin/env python3
"""Print the highest build number App Store Connect has for the app (0 if none yet).

    python3 appstore/tools/builds.py            # e.g. 3
Exits 2 when the app record doesn't exist yet (create it on the website first).
"""
import sys
from asc import api

BUNDLE_ID = 'at.sedge.listremotes'

status, out = api('GET', f'/v1/apps?filter[bundleId]={BUNDLE_ID}')
if status != 200:
    sys.exit(f'App Store Connect API error {status}: {out}')
if not out['data']:
    print(f'No App Store Connect app record for {BUNDLE_ID} yet.', file=sys.stderr)
    sys.exit(2)
app = out['data'][0]['id']
status, out = api('GET', f'/v1/builds?filter[app]={app}&sort=-uploadedDate&limit=50&fields[builds]=version')
if status != 200:
    sys.exit(f'App Store Connect API error {status}: {out}')
print(max((int(b['attributes']['version']) for b in out['data'] if b['attributes']['version'].isdigit()), default=0))
