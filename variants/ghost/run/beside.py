# Draws the PDFs that the engine made and those that it makes now with Ghostscript, and tells how far each is from what
# PDFium makes of the first: python beside.py MADE NOW GS
import pathlib, subprocess, sys, tempfile
import numpy as np
import pypdfium2 as pdfium
from PIL import Image
made, now, gs, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3], pathlib.Path(tempfile.mkdtemp())
FINE = 192
def ghost(path):
    to = out / 'one.png'; p = subprocess.run([gs, '-q', '-dNOPAUSE', '-dBATCH', '-dSAFER', '-sDEVICE=png16m', '-dTextAlphaBits=4', '-dGraphicsAlphaBits=4', f'-r{FINE}', f'-sOutputFile={to}', str(path)], capture_output=True, timeout=240)
    if p.returncode or p.stdout.strip() or p.stderr.strip(): print('   it said:', (p.stdout + p.stderr).decode('utf-8', 'replace').strip().replace('\n', ' | ')[:300])
    return np.asarray(Image.open(to).convert('RGB'), dtype=np.int16)
def chrome(path): return np.asarray(pdfium.PdfDocument(str(path))[0].render(scale=FINE / 72).to_pil().convert('RGB'), dtype=np.int16)
def poppler(path):
    subprocess.run(['pdftoppm', '-png', '-singlefile', '-r', str(FINE), str(path), str(out / 'two')], check=True, capture_output=True, timeout=240); return np.asarray(Image.open(out / 'two.png').convert('RGB'), dtype=np.int16)
def apart(a, b):
    h, w = min(a.shape[0], b.shape[0]), min(a.shape[1], b.shape[1]); d = np.abs(a[:h, :w] - b[:h, :w]).mean(axis=2)
    return f'{d.mean():5.2f} ({100 * (d > 16).mean():.2f}% beyond 16)'
print(subprocess.run([gs, '--version'], capture_output=True, text=True).stdout.strip())
for file in sorted(made.glob('*.pdf')):
    other = now / file.name; goal = chrome(file)
    try: print(f'{file.stem}: Ghostscript {apart(ghost(file), goal)}, now {apart(ghost(other), goal)}; PDFium moved by {apart(chrome(other), goal)}; poppler moved by {apart(poppler(other), poppler(file))}', flush=True)
    except Exception as problem: print(f'{file.stem}: {problem!r}'[:400], flush=True)
