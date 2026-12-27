# How far the pictures of one Ghostscript are from what PDFium makes of each PDF as it was: python versions.py PDFS PICTURES
import pathlib, sys
import numpy as np
import pypdfium2 as pdfium
from PIL import Image
pdfs, drawn, WAYS, FINE = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), ('made', 'first', 'now'), (100, 200, 300)
def chrome(path, fine): return np.asarray(pdfium.PdfDocument(str(path))[0].render(scale=fine / 72).to_pil().convert('RGB'), dtype=np.int16)
def apart(a, b): h, w = min(a.shape[0], b.shape[0]), min(a.shape[1], b.shape[1]); return np.abs(a[:h, :w] - b[:h, :w]).mean()
if drawn.name == 'pdfium':
    print('== PDFium itself, moved by (first, now) at 200'); [print(f'  {f.stem}: ' + ' '.join(f'{apart(chrome(pdfs / w / f.name, 200), chrome(f, 200)):5.2f}' for w in WAYS[1:]), flush=True) for f in sorted((pdfs / 'made').glob('*.pdf'))]; sys.exit()
print(f'== {"MuPDF" if drawn.name == "mupdf" else "Ghostscript"} {(drawn / "version").read_text().strip()}: made, first, now at {FINE} dots to an inch')
for f in sorted((pdfs / 'made').glob('*.pdf')):
    row = []
    for fine in FINE:
        goal = chrome(f, fine)
        for way in WAYS:
            try: row.append(f'{apart(np.asarray(Image.open(drawn / f"{way}.{f.stem}.{fine}.png").convert("RGB"), dtype=np.int16), goal):5.2f}')
            except Exception as problem: row.append(f' {type(problem).__name__[:4]}')
        row.append('|')
    print(f'  {f.stem:24}' + ' '.join(row), flush=True)
if (drawn / 'said').exists(): print('  it said: ' + '\n  '.join((drawn / 'said').read_text().splitlines()[:12]))
