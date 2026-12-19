#!/usr/bin/env python3
"""Upload appstore/media/<slot>/ to the en-US listing of the editable version.

    python3 appstore/tools/media.py              add media only where a slot is empty
    python3 appstore/tools/media.py --replace    delete what is there first, then upload
    python3 appstore/tools/media.py --replace --only previews   (or: screenshots)

Each folder holds the screenshots (1.jpg, 2.jpg, ... in display order) and preview.mp4.
"""
import glob, json, os, sys
from asc import api, ROOT
from upload import upload_asset

APP = '6849548868'
SLOTS = [  # folder, screenshot display type, preview type
    ('iphone-6.9', 'APP_IPHONE_67', 'IPHONE_67'),
    ('ipad-13', 'APP_IPAD_PRO_3GEN_129', 'IPAD_PRO_3GEN_129'),
]
REPLACE = '--replace' in sys.argv
ONLY = sys.argv[sys.argv.index('--only') + 1] if '--only' in sys.argv else None


def check(label, res):
    s, out = res
    ok = 200 <= s < 300
    print(('ok  ' if ok else 'FAIL'), label, s, '' if ok else json.dumps(out)[:800])
    if not ok:
        sys.exit(1)
    return out


def get_or_create_set(path, typ, attr, value, existing, loc):
    found = next((x for x in existing if x['attributes'][attr] == value), None)
    if found:
        return found
    return check(f'create {value}', api('POST', path, {'data': {'type': typ, 'attributes': {attr: value},
        'relationships': {'appStoreVersionLocalization': {'data': {'type': 'appStoreVersionLocalizations', 'id': loc}}}}}))['data']


v = check('version', api('GET', f'/v1/apps/{APP}/appStoreVersions?filter[appStoreState]=PREPARE_FOR_SUBMISSION,DEVELOPER_REJECTED,REJECTED'))['data'][0]
loc = next(l for l in check('locs', api('GET', f"/v1/appStoreVersions/{v['id']}/appStoreVersionLocalizations"))['data']
           if l['attributes']['locale'] == 'en-US')['id']
shot_sets = check('screenshot sets', api('GET', f'/v1/appStoreVersionLocalizations/{loc}/appScreenshotSets'))['data']
prev_sets = check('preview sets', api('GET', f'/v1/appStoreVersionLocalizations/{loc}/appPreviewSets'))['data']

for folder, disp, ptype in SLOTS:
    base = os.path.join(ROOT, 'appstore', 'media', folder)
    shots = sorted(glob.glob(os.path.join(base, '*.jpg')) + glob.glob(os.path.join(base, '*.png')))
    video = os.path.join(base, 'preview.mp4')

    if shots and ONLY in (None, 'screenshots'):
        sset = get_or_create_set('/v1/appScreenshotSets', 'appScreenshotSets', 'screenshotDisplayType', disp, shot_sets, loc)
        have = check(f'{folder} screenshots', api('GET', f"/v1/appScreenshotSets/{sset['id']}/appScreenshots"))['data']
        if have and REPLACE:
            for x in have:
                check(f"delete {x['attributes']['fileName']}", api('DELETE', f"/v1/appScreenshots/{x['id']}"))
            have = []
        if have:
            print(f'skip {folder}: {len(have)} screenshots already there (use --replace)')
        else:
            for f in shots:
                upload_asset('/v1/appScreenshots', 'appScreenshots', 'appScreenshotSet', 'appScreenshotSets', sset['id'], f)
                print(f'ok   {folder}/{os.path.basename(f)}')

    if os.path.exists(video) and ONLY in (None, 'previews'):
        pset = get_or_create_set('/v1/appPreviewSets', 'appPreviewSets', 'previewType', ptype, prev_sets, loc)
        have = check(f'{folder} previews', api('GET', f"/v1/appPreviewSets/{pset['id']}/appPreviews"))['data']
        if have and REPLACE:
            for x in have:
                check(f"delete {x['attributes']['fileName']}", api('DELETE', f"/v1/appPreviews/{x['id']}"))
            have = []
        if have:
            print(f'skip {folder}: preview already there (use --replace)')
        else:
            upload_asset('/v1/appPreviews', 'appPreviews', 'appPreviewSet', 'appPreviewSets', pset['id'], video,
                         {'mimeType': 'video/mp4', 'previewFrameTimeCode': '00:00:10:00'})
            print(f'ok   {folder}/preview.mp4')
