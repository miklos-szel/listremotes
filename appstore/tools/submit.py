#!/usr/bin/env python3
"""Submit the editable app version for App Review.

    python3 appstore/tools/submit.py              submit the version with the build it has
    python3 appstore/tools/submit.py --build 4    first switch the version to build 4 (CURRENT_PROJECT_VERSION)

Before the first submission, fill in on the website: App Privacy, the App Review contact and test login,
and the encryption questions of the build.
"""
import json, sys
from asc import api

APP = '6849548868'


def check(label, res):
    s, out = res
    ok = 200 <= s < 300
    print(('ok  ' if ok else 'FAIL'), label, s, '' if ok else json.dumps(out)[:1500])
    if not ok:
        sys.exit(1)
    return out


v = check('version', api('GET', f'/v1/apps/{APP}/appStoreVersions?filter[appStoreState]=PREPARE_FOR_SUBMISSION,DEVELOPER_REJECTED,REJECTED'))['data'][0]
print('version', v['attributes']['versionString'], v['id'])

if '--build' in sys.argv:
    number = sys.argv[sys.argv.index('--build') + 1]
    builds = check('builds', api('GET', f'/v1/builds?filter[app]={APP}&filter[version]={number}'
                                        f"&filter[preReleaseVersion.version]={v['attributes']['versionString']}"))['data']
    if not builds or builds[0]['attributes'].get('processingState') != 'VALID':
        print('FAIL build', number, 'is not processed yet:', builds and builds[0]['attributes'].get('processingState'))
        sys.exit(1)
    check(f'use build {number}', api('PATCH', f"/v1/appStoreVersions/{v['id']}/relationships/build",
                                     {'data': {'type': 'builds', 'id': builds[0]['id']}}))

# Reuse an open (unsubmitted) review submission, or start one, and put the version in it
open_subs = check('open submissions', api('GET', f'/v1/reviewSubmissions?filter[app]={APP}&filter[state]=READY_FOR_REVIEW'))['data']
if open_subs:
    sub = open_subs[0]
else:
    sub = check('review submission', api('POST', '/v1/reviewSubmissions', {'data': {'type': 'reviewSubmissions',
        'attributes': {'platform': 'IOS'}, 'relationships': {'app': {'data': {'type': 'apps', 'id': APP}}}}}))['data']
items = check('items', api('GET', f"/v1/reviewSubmissions/{sub['id']}/items?include=appStoreVersion"))['data']
if not any((i['relationships'].get('appStoreVersion') or {}).get('data') for i in items):
    check('add version', api('POST', '/v1/reviewSubmissionItems', {'data': {'type': 'reviewSubmissionItems',
        'relationships': {'reviewSubmission': {'data': {'type': 'reviewSubmissions', 'id': sub['id']}},
                          'appStoreVersion': {'data': {'type': 'appStoreVersions', 'id': v['id']}}}}}))

out = check('submit', api('PATCH', f"/v1/reviewSubmissions/{sub['id']}", {'data': {'type': 'reviewSubmissions', 'id': sub['id'],
    'attributes': {'submitted': True}}}))
print('submission state', out['data']['attributes'].get('state'))
