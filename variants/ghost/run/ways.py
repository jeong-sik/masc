# Ways to write a mask of light that mean the same, each drawn with Ghostscript and held against what PDFium makes of
# the PDF as it was. Small pictures of one design are kept: python ways.py MADE GS KEPT
import pathlib, re, subprocess, sys, tempfile, zlib
import numpy as np
import pypdfium2 as pdfium
from PIL import Image

made, gs, kept, out = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(sys.argv[3]), pathlib.Path(tempfile.mkdtemp())
FINE = 144

class Pdf:
    def __init__(self, raw):
        self.head, self.data, self.trailer = {}, {}, re.search(rb'trailer\s*<<(.*?)>>\s*startxref', raw, re.S)[1]
        for m in re.finditer(rb'(?:^|\n)(\d+) 0 obj\b(.*?)\bendobj', raw, re.S):
            n, body = int(m[1]), m[2]
            s = re.search(rb'stream\r?\n(.*)\r?\nendstream', body, re.S)
            self.head[n] = body[:s.start()].strip() if s else body.strip()
            if s:
                data = s[1]
                if b'/FlateDecode' in self.head[n] and not re.search(rb'/Subtype /Image\b|/FontFile|/Length1', self.head[n]):
                    data = zlib.decompress(data); self.head[n] = self.head[n].replace(b'/Filter /FlateDecode', b'')
                self.data[n] = data
    def add(self, head, data=None):
        n = max(self.head) + 1; self.head[n] = head
        if data is not None: self.data[n] = data
        return n
    def written(self):
        file, at = b'%PDF-1.4\n%\xd3\xeb\xe9\xe1\n', {}
        for n in sorted(self.head):
            at[n] = len(file); head = self.head[n]
            if n in self.data:
                head = re.sub(rb'/Length \d+(?! 0 R)', b'/Length %d' % len(self.data[n]), head)
                file += b'%d 0 obj\n%s\nstream\n%s\nendstream\nendobj\n' % (n, head, self.data[n])
            else: file += b'%d 0 obj\n%s\nendobj\n' % (n, head)
        size, start = max(at) + 1, len(file)
        file += b'xref\n0 %d\n0000000000 65535 f \n' % size + b''.join(b'%010d 00000 n \n' % at[n] if n in at else b'0000000000 65535 f \n' for n in range(1, size))
        return file + b'trailer\n<<%s>>\nstartxref\n%d\n%%%%EOF\n' % (re.sub(rb'/Size \d+', b'/Size %d' % size, self.trailer), start)

def masks(pdf):
    """The group of each mask of light, and the gradients that it is filled with."""
    groups = {int(g) for h in pdf.head.values() for k, g in re.findall(rb'/SMask <<.*?/S /(\w+).*?/G (\d+) 0 R', h, re.S) if k == b'Luminosity'}
    for group in sorted(groups):
        inner = [int(p) for p in re.findall(rb'/P\d+ (\d+) 0 R', pdf.head[group]) if b'/PatternType 2' in pdf.head[int(p)]]
        if len(inner) == 1: yield group, inner[0]

def own(pdf):
    n = 0
    for k, h in pdf.head.items():
        if b'/PatternType 1' in h and b'/ExtGState <<' in h: pdf.head[k] = h.replace(b'/ExtGState <<', b'/ExtGState <</Opaque <</ca 1 /CA 1>> ', 1); pdf.data[k] = b'/Opaque gs\n' + pdf.data[k]; n += 1
    return n
def grey(pdf, only=None):
    n = 0
    for group, p in masks(pdf):
        if only and b'/ShadingType %d' % only not in pdf.head[p]: continue
        pdf.head[p] = re.sub(rb'/C([01]) \[(\S+) \2 \2\]', rb'/C\1 [\2]', pdf.head[p]).replace(b'/ColorSpace /DeviceRGB', b'/ColorSpace /DeviceGray'); n += 1
    return n
def space(pdf, to):
    n = 0
    for group, p in masks(pdf): pdf.head[group] = pdf.head[group].replace(b'/CS /DeviceRGB', to); n += 1
    return n
def shaded(pdf):
    """Filled by the operator for gradients, in the place of a pattern."""
    n = 0
    for group, p in masks(pdf):
        h = pdf.head[p]; at = h.index(b'/Shading <<') + len(b'/Shading '); depth = 0
        for t in re.finditer(rb'<<|>>', h[at:]):
            depth += 1 if t[0] == b'<<' else -1
            if not depth: shading = h[at:at + t.end()]; break
        matrix = re.search(rb'/Matrix \[([^\]]+)\]', h); m = re.fullmatch(rb'/Pattern CS/Pattern cs/P\d+ SCN/P\d+ scn\n([^\n]+ re)\nf\*?\n', pdf.data[group])
        if not m: continue
        pdf.head[group] = pdf.head[group].replace(b'/Resources <<', b'/Resources <</Shading <</Sh0 ' + shading + b'>> ', 1)
        pdf.data[group] = b'q\n' + m[1] + b'\nW n\n' + (matrix[1] + b' cm\n' if matrix else b'') + b'/Sh0 sh\nQ\n'; n += 1
    return n

WAYS = {
    'as it was': lambda pdf: 1, 'own state': own,
    'grey gradients': lambda pdf: [own(pdf), grey(pdf)][1], 'grey, round ones only': lambda pdf: [own(pdf), grey(pdf, 3)][1], 'grey gradients in a grey group': lambda pdf: [own(pdf), grey(pdf), space(pdf, b'/CS /DeviceGray')][1],
    'a grey group only': lambda pdf: [own(pdf), space(pdf, b'/CS /DeviceGray')][1], 'a group without a space': lambda pdf: [own(pdf), space(pdf, b'')][1],
    'shaded': lambda pdf: [own(pdf), shaded(pdf)][1], 'shaded in grey': lambda pdf: [own(pdf), grey(pdf), shaded(pdf)][2], 'shaded in grey in a grey group': lambda pdf: [own(pdf), grey(pdf), shaded(pdf), space(pdf, b'/CS /DeviceGray')][2],
}
KEPT = ('slide', 'h24-fades')
def ghost(path):
    to = f'{path}.png'; p = subprocess.run([gs, '-q', '-dNOPAUSE', '-dBATCH', '-dSAFER', '-sDEVICE=png16m', '-dTextAlphaBits=4', '-dGraphicsAlphaBits=4', f'-r{FINE}', f'-sOutputFile={to}', str(path)], capture_output=True, timeout=240)
    if p.returncode or p.stdout.strip() or p.stderr.strip(): print('   it said:', (p.stdout + p.stderr).decode('utf-8', 'replace').strip().replace('\n', ' | ')[:300])
    return Image.open(to).convert('RGB')
def chrome(path): return pdfium.PdfDocument(str(path))[0].render(scale=FINE / 72).to_pil().convert('RGB')
def apart(one, two):
    a, b = np.asarray(one, dtype=np.int16), np.asarray(two, dtype=np.int16); h, w = min(a.shape[0], b.shape[0]), min(a.shape[1], b.shape[1]); d = np.abs(a[:h, :w] - b[:h, :w]).mean(axis=2)
    return f'{d.mean():5.2f} ({100 * (d > 16).mean():5.2f}% beyond 16)'
print(subprocess.run([gs, '--version'], capture_output=True, text=True).stdout.strip())
for file in sorted(made.glob('*.pdf')):
    if file.stem.startswith('z-'): continue
    print(f'== {file.stem}'); goal, small = chrome(file), []
    for way, change in WAYS.items():
        try:
            pdf = Pdf(file.read_bytes()); done = change(pdf); path = out / f'{file.stem}.{re.sub("[^a-z]+", "-", way)}.pdf'; path.write_bytes(pdf.written()); drawn = ghost(path)
            print(f'  {way} ({done}): Ghostscript {apart(drawn, goal)}; PDFium itself {apart(chrome(path), goal)}', flush=True); small.append(drawn)
        except Exception as problem: print(f'  {way}: {problem!r}'[:400], flush=True)
    if file.stem in KEPT:
        size = (400, round(400 * goal.height / goal.width)); row = Image.new('RGB', (400 * (len(small) + 1), size[1]))
        for i, one in enumerate([goal, *small]): row.paste(one.resize(size), (400 * i, 0))
        kept.mkdir(parents=True, exist_ok=True); row.save(kept / f'{file.stem}.webp', quality=80)
