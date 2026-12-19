#!/usr/bin/env python3
"""Make the app Free and available everywhere except France and China mainland. Safe to re-run.

France needs a French encryption declaration, because rclone brings its own TLS, SSH and crypt code.
China mainland needs a security assessment and an AI services declaration (App Compliance).
To add one later, take it out of EXCLUDED and re-run.
"""
import json, sys
from asc import api

APP = '6849548868'
EXCLUDED = {'FRA', 'CHN'}


def check(label, res):
    s, out = res
    ok = 200 <= s < 300
    print(('ok  ' if ok else 'FAIL'), label, s, '' if ok else json.dumps(out)[:900])
    if not ok:
        sys.exit(1)
    return out


s, mp = api('GET', f'/v1/appPriceSchedules/{APP}/manualPrices?limit=1')
if s == 200 and mp.get('data'):
    print('ok   price schedule already set')
else:
    url, free = f'/v1/apps/{APP}/appPricePoints?filter[territory]=USA&limit=200', None
    while url and not free:
        out = check('app price points', api('GET', url))
        free = next((p['id'] for p in out['data'] if float(p['attributes']['customerPrice']) == 0), None)
        url = out.get('links', {}).get('next')
    check('price: Free', api('POST', '/v1/appPriceSchedules', {
        'data': {'type': 'appPriceSchedules', 'relationships': {
            'app': {'data': {'type': 'apps', 'id': APP}},
            'baseTerritory': {'data': {'type': 'territories', 'id': 'USA'}},
            'manualPrices': {'data': [{'type': 'appPrices', 'id': '${price1}'}]}}},
        'included': [{'type': 'appPrices', 'id': '${price1}', 'attributes': {'startDate': None},
                      'relationships': {'appPricePoint': {'data': {'type': 'appPricePoints', 'id': free}}}}]}))

s, _ = api('GET', f'/v1/apps/{APP}/appAvailabilityV2')
if s == 200:
    rows = check('availability', api('GET', f'/v2/appAvailabilities/{APP}/territoryAvailabilities?limit=200&include=territory'))['data']
    for r in rows:
        t, want = r['relationships']['territory']['data']['id'], r['relationships']['territory']['data']['id'] not in EXCLUDED
        if r['attributes']['available'] != want:
            check(f"{t} {'on' if want else 'off'}", api('PATCH', f"/v1/territoryAvailabilities/{r['id']}", {'data': {
                'type': 'territoryAvailabilities', 'id': r['id'], 'attributes': {'available': want}}}))
else:
    terr = check('territories', api('GET', '/v1/territories?limit=200'))['data']
    ids = [t['id'] for t in terr]
    assert EXCLUDED <= set(ids)
    check(f'availability: {len(ids) - len(EXCLUDED)} territories', api('POST', '/v2/appAvailabilities', {
        'data': {'type': 'appAvailabilities', 'attributes': {'availableInNewTerritories': True},
                 'relationships': {'app': {'data': {'type': 'apps', 'id': APP}},
                                   'territoryAvailabilities': {'data': [{'type': 'territoryAvailabilities', 'id': '${' + t + '}'} for t in ids]}}},
        'included': [{'type': 'territoryAvailabilities', 'id': '${' + t + '}', 'attributes': {'available': t not in EXCLUDED},
                      'relationships': {'territory': {'data': {'type': 'territories', 'id': t}}}} for t in ids]}))
