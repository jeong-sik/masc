"""Compare the final report with the unmodified browser artifacts and the two source manifests."""
import base64
import hashlib
from html.parser import HTMLParser
import json
from pathlib import Path

class SavedMedia(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.artifacts: list[tuple[str,bytes]] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str,str | None]]) -> None:
        if tag not in ('img','video'):
            return
        src = dict(attrs)['src']
        if not src:
            raise ValueError(tag)
        prefix, value = src.split(',', 1)
        self.artifacts.append((prefix, base64.b64decode(value, validate=True)))

root = Path(__file__).parent
result = json.loads((root/'preview-identity.json').read_bytes())
page = (root/result['report']['file']).read_bytes()
assert hashlib.sha256(page).hexdigest() == result['report']['sha256']
evidence = SavedMedia()
evidence.feed(page.decode('utf-8'))
evidence.close()
for source,(prefix, embedded) in zip(result['files'],evidence.artifacts,strict=True):
    data = (root / source['file']).read_bytes()
    assert prefix == 'data:' + source['mime'] + ';base64'
    assert len(data) == source['size']
    assert hashlib.sha256(data).hexdigest() == source['sha256']
    assert data == embedded
    print('identical', source['file'], len(data))
inbox,studio = result['feature_commits']
assert (root/'inbox-52232559692/source.txt').read_text().splitlines()[0] == inbox
assert (root/'studio-52233912137/source.txt').read_text().splitlines()[0] == studio
assert (root/'pair-52234039049/source.txt').read_text().splitlines() == [inbox,studio,result['combined_tree']]
print('Embedded evidence matches. Browser playback is covered in the linked CI run.')
