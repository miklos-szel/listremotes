#!/usr/bin/env python3
"""Put captions on raw simulator captures and write the App Store screenshots.

    python3 appstore/tools/compose.py <raw-dir>

<raw-dir> holds iphone/*.png (1320x2868, iPhone 6.9") and ipad/*.png (2064x2752, iPad 13"), named after
the entries in SHOTS. Writes appstore/media/<slot>/1.jpg, 2.jpg, ... in display order. Needs Chrome and
ImageMagick.
"""
import os, pathlib, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
CHROME = os.environ.get('CHROME_PATH', '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
SLOTS = {'iphone': ('iphone-6.9', 1320, 2868, 92, 1060, 120), 'ipad': ('ipad-13', 2064, 2752, 112, 1640, 52)}
SHOTS = [
    ('remotes', 'All your remotes in one place'),
    ('browse', 'Browse your files anywhere'),
    ('preview', 'Preview without leaving the app'),
    ('actions', 'Save, share or stream to VLC'),
    ('favorites', 'Keep favorite folders close'),
]
raw = pathlib.Path(sys.argv[1]).resolve()
for dev, (slot, w, h, font, shot_w, radius) in SLOTS.items():
    out = ROOT / 'appstore/media' / slot
    out.mkdir(parents=True, exist_ok=True)
    for n, (name, title) in enumerate(SHOTS, 1):
        with tempfile.TemporaryDirectory() as tmp:
            page, png = pathlib.Path(tmp, 'p.html'), pathlib.Path(tmp, 'p.png')
            page.write_text(f'''<!DOCTYPE html><meta charset="utf-8"><style>
              * {{ margin: 0; box-sizing: border-box; }}
              body {{ width: {w}px; height: {h}px; overflow: hidden; text-align: center;
                background: linear-gradient(#0a4f9c, #061a44 60%, #030c26); }}
              h1 {{ height: {round(h * 0.145)}px; padding: 0 {round(w * 0.07)}px; display: flex; align-items: center;
                justify-content: center; color: #fff; font: 700 {font}px/1.12 'Avenir Next', sans-serif;
                letter-spacing: -0.02em; text-wrap: balance; }}
              img {{ width: {shot_w}px; border-radius: {radius}px; box-shadow: 0 0 0 12px #0b1730, 0 0 0 16px #4fb8f5,
                0 40px 120px rgba(0, 0, 0, 0.55); }}
            </style><h1>{title}</h1><img src="{(raw / dev / (name + '.png')).as_uri()}">''')
            subprocess.run([CHROME, '--headless=new', '--disable-gpu', '--hide-scrollbars', '--allow-file-access-from-files',
                            '--force-device-scale-factor=1', f'--user-data-dir={tmp}/profile', f'--window-size={w},{h}',
                            f'--screenshot={png}', page.as_uri()], check=True, capture_output=True, timeout=60)
            subprocess.run(['magick', str(png), '-crop', f'{w}x{h}+0+0', '+repage', '-alpha', 'off', '-quality', '92',
                            str(out / f'{n}.jpg')], check=True)
        print('wrote', (out / f'{n}.jpg').relative_to(ROOT))
