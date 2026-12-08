"""No-charge live conversion smoke; write only to the acceptance run directory."""
import io
import json
import os
from pathlib import Path

import requests
from PIL import Image, ImageDraw
from pillow_heif import register_heif_opener

register_heif_opener(thumbnails=False)
run = Path(os.environ['ACCEPTANCE_RUN_DIR'])
picture = Image.new('RGB', (160, 240), '#177858')
ImageDraw.Draw(picture).rectangle((20, 25, 140, 100), fill='#d8efdf')
fixture = run / 'work' / 'iphone-photo.HEIC'
picture.save(fixture, format='HEIF', quality=85)
response = requests.post('https://try.jsnanshuo.com/api/v1/images/normalize', files={'image': (fixture.name, fixture.read_bytes(), 'image/heic')}, timeout=60, allow_redirects=False)
assert response.status_code == 200, response.status_code
assert response.headers['Content-Type'] == 'image/jpeg'
assert response.headers['Cache-Control'] == 'no-store'
with Image.open(io.BytesIO(response.content)) as converted:
    assert converted.format == 'JPEG' and converted.size == (160, 240)
    assert not converted.getexif()
bad = requests.post('https://try.jsnanshuo.com/api/v1/images/normalize', files={'image': ('broken.heic', b'not an image', 'image/heic')}, timeout=20, allow_redirects=False)
assert bad.status_code == 400, bad.status_code
report = {'heic_to_jpeg': 'pass', 'no_redirect': True, 'bad_input_400': True, 'paid_generation_submitted': False, 'fixture': str(fixture)}
(run / 'reports' / 'heic-live.json').write_text(json.dumps(report, indent=2))
print(json.dumps(report))
