#!/usr/bin/env python3
"""Push the App Store listing (appstore/listing.md) to App Store Connect. Safe to re-run.

Sets the version text, URLs, copyright and manual release, the app information (subtitle, privacy policy URL,
categories, content rights) and the age rating. App Review notes are only written when Apple has none, so a
test login added on the website is never overwritten.

    python3 appstore/tools/metadata.py --check    only validate listing.md, send nothing
"""
import json, os, re, sys
from asc import api, ROOT

APP = '6849548868'
listing = open(os.path.join(ROOT, 'appstore', 'listing.md')).read()
VERSION = re.search(r'MARKETING_VERSION: "([^"]+)"', open(os.path.join(ROOT, 'project.yml')).read()).group(1)


def field(label):
    return re.search(r'^\| ' + re.escape(label) + r' \| (.+?) \|$', listing, re.M).group(1)


def section(title):
    return re.search(r'^## ' + re.escape(title) + r'\n\n(.*?)(?=\n## |\Z)', listing, re.M | re.S).group(1).strip()


name, subtitle, keywords = field('Name'), field('Subtitle'), field('Keywords')
promo, description, review_notes = section('Promotional text'), section('Description'), section('Review notes')
for label, text, limit in [('name', name, 30), ('subtitle', subtitle, 30), ('keywords', keywords, 100),
                           ('promotional text', promo, 170), ('description', description, 4000),
                           ('review notes', review_notes, 4000)]:
    print(f'     {label}: {len(text)}/{limit}')
    assert len(text) <= limit, label
assert ', ' not in keywords
print('     version:', VERSION)
if '--check' in sys.argv:
    sys.exit()

# Age rating questionnaire (2025 version): a file browser for the user's own storage has none of these
AGE_RATING = {k: 'NONE' for k in (
    'violenceCartoonOrFantasy', 'gunsOrOtherWeapons', 'violenceRealistic',
    'violenceRealisticProlongedGraphicOrSadistic', 'horrorOrFearThemes', 'profanityOrCrudeHumor',
    'matureOrSuggestiveThemes', 'sexualContentOrNudity', 'sexualContentGraphicAndNudity',
    'alcoholTobaccoOrDrugUseOrReferences', 'medicalOrTreatmentInformation', 'gamblingSimulated', 'contests')}
AGE_RATING.update({k: False for k in (
    'gambling', 'lootBox', 'advertising', 'userGeneratedContent', 'messagingAndChat', 'socialMedia',
    'sharedLocation', 'datingAndRelationships', 'unrestrictedWebAccess', 'parentalControls', 'ageAssurance',
    'healthOrWellnessTopics')})


def check(label, res):
    s, out = res
    ok = 200 <= s < 300
    print(('ok  ' if ok else 'FAIL'), label, s, '' if ok else json.dumps(out)[:900])
    if not ok:
        sys.exit(1)
    return out


def patch(label, typ, id_, **data):
    return check(label, api('PATCH', f'/v1/{typ}/{id_}', {'data': {'type': typ, 'id': id_, **data}}))


versions = check('versions', api('GET', f'/v1/apps/{APP}/appStoreVersions?filter[platform]=IOS'))['data']
v = next((x for x in versions if x['attributes']['appStoreState'] in
          ('PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'METADATA_REJECTED')), None)
if not v:
    sys.exit('FAIL no editable version: create the next one in App Store Connect first')
patch('version attrs', 'appStoreVersions', v['id'], attributes={
    'versionString': VERSION, 'copyright': field('Copyright'), 'releaseType': 'MANUAL'})
locs = check('version locs', api('GET', f"/v1/appStoreVersions/{v['id']}/appStoreVersionLocalizations"))['data']
loc = next(l for l in locs if l['attributes']['locale'] == 'en-US')
patch('version text', 'appStoreVersionLocalizations', loc['id'], attributes={
    'description': description, 'keywords': keywords, 'promotionalText': promo,
    'supportUrl': field('Support URL'), 'marketingUrl': field('Marketing URL')})

infos = check('app info', api('GET', f'/v1/apps/{APP}/appInfos'))['data']
info = next((i for i in infos if i['attributes']['state'] != 'READY_FOR_DISTRIBUTION'), infos[0])
ilocs = check('info locs', api('GET', f"/v1/appInfos/{info['id']}/appInfoLocalizations"))['data']
iloc = next(l for l in ilocs if l['attributes']['locale'] == 'en-US')
patch('name/subtitle/privacy URL', 'appInfoLocalizations', iloc['id'], attributes={
    'name': name, 'subtitle': subtitle, 'privacyPolicyUrl': field('Privacy policy URL')})
cat = lambda c: {'data': {'type': 'appCategories', 'id': c}}
patch('categories', 'appInfos', info['id'], relationships={
    'primaryCategory': cat('UTILITIES'), 'secondaryCategory': cat('PRODUCTIVITY')})
patch('content rights', 'apps', APP, attributes={'contentRightsDeclaration': 'DOES_NOT_USE_THIRD_PARTY_CONTENT'})
age = check('age rating', api('GET', f"/v1/appInfos/{info['id']}/ageRatingDeclaration"))['data']
patch('age rating answers', 'ageRatingDeclarations', age['id'], attributes=AGE_RATING)

s, out = api('GET', f"/v1/appStoreVersions/{v['id']}/appStoreReviewDetail")
detail = out.get('data') if s == 200 else None
if detail and detail['attributes'].get('notes'):
    print('skip review notes: App Store Connect already has some, edit them there')
elif detail:
    patch('review notes', 'appStoreReviewDetails', detail['id'], attributes={'notes': review_notes})
else:
    check('review notes', api('POST', '/v1/appStoreReviewDetails', {'data': {
        'type': 'appStoreReviewDetails', 'attributes': {'notes': review_notes},
        'relationships': {'appStoreVersion': {'data': {'type': 'appStoreVersions', 'id': v['id']}}}}}))
