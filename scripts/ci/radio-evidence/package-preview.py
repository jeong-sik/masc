"""Package the original test outputs for offline viewing. No image or media conversion."""
from pathlib import Path
import base64
import hashlib
import json

root = Path(__file__).parent
inbox = root / 'inbox-52232559692'
studio = root / 'studio-52233912137'
together = root / 'pair-52234039049'
assets = {
    'CLIP': studio / 'radio-preview.webm',
    'INBOX': inbox / '390-inbox.png',
    'REPLAY': inbox / '390-inbox-replay.png',
    'DESK': studio / '1440-cut.png',
    'FIREFOX': together / 'firefox-resumed.png',
    'WEBKIT': together / 'webkit-receipt.png',
}
template = (root / 'preview-template.html').read_text()
inbox_head, studio_head, tree = (together/'source.txt').read_text().splitlines()
clip = json.loads((studio / 'results.txt').read_text().splitlines()[0])['clip']
sources = [(directory/'source.txt').read_text().splitlines()[0] for directory in [inbox, studio]]
if [inbox_head, studio_head] != sources:
    raise ValueError('These screenshots came from another revision')
page = template.replace('@@SECONDS@@', f"{clip['seconds']:.2f}").replace('@@INBOX_HEAD@@', inbox_head[:11])
page = page.replace('@@STUDIO_HEAD@@', studio_head[:11])
records = []
for token, source in assets.items():
    data = source.read_bytes()
    if token == 'CLIP' and len(data) != clip['bytes']:
        raise ValueError("The recording size differs from the browser's report")
    mime = 'video/webm' if token == 'CLIP' else 'image/png'
    encoded = base64.b64encode(data).decode('ascii')
    page = page.replace('@@' + token + '@@', f'data:{mime};base64,' + encoded)
    records.append({'file': source.relative_to(root).as_posix(), 'size': len(data),
                    'mime': mime, 'sha256': hashlib.sha256(data).hexdigest()})
if '@@' in page:
    raise ValueError('An asset is missing from this report')
path = root / 'preview.html'
path.write_text(page, encoding='utf-8')
summary = {'feature_commits':sources, 'combined_tree':tree,'measurements':clip,'files':records,
           'report':{'file':path.name, 'size':path.stat().st_size, 'sha256':hashlib.sha256(path.read_bytes()).hexdigest()}}
(root / 'preview-identity.json').write_text(json.dumps(summary, indent=2)+'\n', encoding='utf-8')
print(path.name, path.stat().st_size, len(records))
