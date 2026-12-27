# Writes PDFs of the engine in other ways that mean the same, draws each with Ghostscript, and tells how far it is from
# what PDFium makes of the PDF as it was. In a page that begins with a ground that fades, Ghostscript left that ground out.
#   python vary.py MADE GS
import pathlib, re, subprocess, sys, tempfile, zlib
import numpy as np
import pypdfium2 as pdfium
from PIL import Image

made, gs, out = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(tempfile.mkdtemp())
FINE = 192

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

def times(a, b):
    return (a[0]*b[0]+a[1]*b[2], a[0]*b[1]+a[1]*b[3], a[2]*b[0]+a[3]*b[2], a[2]*b[1]+a[3]*b[3], a[4]*b[0]+a[5]*b[2]+b[4], a[4]*b[1]+a[5]*b[3]+b[5])
def undone(m):
    a, b, c, d, e, f = m; by = a*d - b*c
    return (d/by, -b/by, -c/by, a/by, (c*f - d*e)/by, (b*e - a*f)/by)
def said(m): return b' '.join(re.sub(rb'\.?0+$', b'', b'%.8f' % n) for n in m)

CHOSEN = rb'/Pattern CS/Pattern cs/(P\d+) SCN/P\d+ scn\n(?:/(G\d+) gs\n)?'
FADING = re.compile(CHOSEN + rb'((?:EMC\n/\w+ <</MCID \d+ >>BDC\n)?)([\d.-]+ [\d.-]+ [\d.-]+ [\d.-]+ re)\nf\*?\n')

def holders(pdf):
    """Each stream that draws, and the object that names what it draws with."""
    page = next(n for n, h in pdf.head.items() if re.match(rb'<<\s*/Type /Page\b(?!s)', h))
    yield int(re.search(rb'/Contents (\d+)', pdf.head[page])[1]), page
    for n, h in list(pdf.head.items()):
        if b'/Subtype /Form' in h and n in pdf.data: yield n, n

def fading(pdf, holder):
    """The patterns of this object that have a mask inside, by name."""
    named = re.findall(rb'/(P\d+) (\d+) 0 R', pdf.head[holder])
    return {name: int(n) for name, n in named if b'/PatternType 1' in pdf.head[int(n)] and any(b'/SMask <<' in pdf.head.get(int(g), b'') for g in re.findall(rb'/G\d+ (\d+) 0 R', pdf.head[int(n)]))}

def each(pdf, change):
    """Lets `change` write every ground that fades in another way. It is given the name, the state, what stands between, the box, the number of the pattern, its place in the stream and the matrix there."""
    done = 0
    for stream, holder in holders(pdf):
        names, data = fading(pdf, holder), pdf.data[stream]
        found = [m for m in FADING.finditer(data) if m[1] in names]
        for nth, m in reversed(list(enumerate(found))):
            now, saved = (1, 0, 0, 1, 0, 0), []
            for t in re.finditer(rb'(?<![\w/])(q|Q)(?=\s)|((?:[\d.-]+ ){6})cm\b', data[:m.start()]):
                if t[1] == b'q': saved.append(now)
                elif t[1] == b'Q': now = saved.pop()
                else: now = times(tuple(map(float, t[2].split())), now)
            new = change(pdf, holder, dict(name=m[1], state=m[2], between=m[3], box=m[4], pattern=names[m[1]], nth=nth, of=len(found), at=now, whole=m[0]))
            if new is not None: data = data[:m.start()] + new + data[m.end():]; done += 1
        pdf.data[stream] = data
    return done

gs_of = lambda u: b'/%s gs\n' % u['state'] if u['state'] else b''
choose = lambda u: b'/Pattern CS/Pattern cs/%s SCN/%s scn\n' % (u['name'], u['name'])
fill = lambda u: u['between'] + u['box'] + b'\nf\n'

def order(pdf, holder, u): return gs_of(u) + choose(u) + fill(u)
def saved(pdf, holder, u): return gs_of(u) + b'q\n' + choose(u) + fill(u) + b'Q\n'
def alone(pdf, holder, u): return None if u['nth'] == 0 else gs_of(u) + u['between']
def twice(pdf, holder, u): return gs_of(u) + (choose(u) + fill(u)) * 2 if u['nth'] == 0 else None
def nothing_first(pdf, holder, u): return gs_of(u) + choose(u) + b'0 0 1 1 re\nf\n' + choose(u) + fill(u) if u['nth'] == 0 else None

def as_group(pdf, holder, u):
    """The same without a pattern: a group that is drawn once, where the box cuts it out."""
    head = pdf.head[u['pattern']]
    matrix = tuple(map(float, re.search(rb'/Matrix \[([^\]]+)\]', head)[1].split())) if b'/Matrix' in head else (1, 0, 0, 1, 0, 0)
    box, res = re.search(rb'/BBox (\[[^\]]+\])', head)[1], head[head.index(b'/Resources'):]
    depth, end = 0, 0
    for t in re.finditer(rb'<<|>>', res):
        depth += 1 if t[0] == b'<<' else -1
        if not depth: end = t.end(); break
    group = pdf.add(b'<</Type /XObject /Subtype /Form %s /BBox %s /Matrix [%s] /Group <</Type /Group /S /Transparency /I true>> /Length 0>>' % (res[:end], box, said(matrix)), pdf.data[u['pattern']])
    name, holds = b'X%d' % group, pdf.head[holder]
    pdf.head[holder] = holds.replace(b'/XObject <<', b'/XObject <</%s %d 0 R ' % (name, group), 1) if b'/XObject <<' in holds else holds.replace(b'/Resources <<', b'/Resources <</XObject <</%s %d 0 R>> ' % (name, group), 1)
    return gs_of(u) + u['between'] + b'q\n' + u['box'] + b'\nW n\n' + said(undone(u['at'])) + b' cm\n/%s Do\nQ\n' % name

def step(pdf):
    """A pattern that would come again only far outside of the page."""
    n = 0
    for k, h in pdf.head.items():
        if b'/PatternType 1' in h: pdf.head[k], m = re.subn(rb'/([XY])Step (\d+)', lambda s: b'/%sStep %d' % (s[1], int(s[2]) * 3), h); n += bool(m)
    return n
def colours(pdf):
    """The colours of the groups around it are named, as those of the masks are."""
    n = 0
    for k, h in pdf.head.items():
        if b'/Subtype /Form' in h and b'/S /Transparency' in h and b'/CS' not in h: pdf.head[k] = h.replace(b'/S /Transparency', b'/S /Transparency /CS /DeviceRGB'); n += 1
    return n
def page_group(pdf):
    page = next(n for n, h in pdf.head.items() if re.match(rb'<<\s*/Type /Page\b(?!s)', h))
    if b'/Group' in pdf.head[page]: return 0
    pdf.head[page] = pdf.head[page].rstrip()[:-2] + b' /Group <</Type /Group /S /Transparency /CS /DeviceRGB /I true>>>>'
    return 1

WAYS = {'as it was': lambda pdf: 1, 'the state first': lambda pdf: each(pdf, order), 'each kept to itself': lambda pdf: each(pdf, saved), 'only the first': lambda pdf: each(pdf, alone), 'the first twice': lambda pdf: each(pdf, twice),
        'a dot of it before': lambda pdf: each(pdf, nothing_first), 'as groups': lambda pdf: each(pdf, as_group), 'wide steps': step, 'groups with colours': colours, 'a page with a group': page_group}
MORE = {'as it was, no bands': ('as it was', ['-dMaxBitmap=2000000000']), 'as groups, no bands': ('as groups', ['-dMaxBitmap=2000000000']), 'as it was, patterns kept as dots': ('as it was', ['-dMaxPatternBitmap=1000000000'])}

def drawn(path, more=()):
    to = f'{path}.png'
    p = subprocess.run([gs, '-q', '-dNOPAUSE', '-dBATCH', '-dSAFER', '-sDEVICE=png16m', '-dTextAlphaBits=4', '-dGraphicsAlphaBits=4', f'-r{FINE}', *more, f'-sOutputFile={to}', str(path)], capture_output=True, timeout=240)
    if p.returncode or p.stdout.strip() or p.stderr.strip(): print('   it said:', (p.stdout + p.stderr).decode('utf-8', 'replace').strip().replace('\n', ' | ')[:300])
    return np.asarray(Image.open(to).convert('RGB'), dtype=np.int16)
def pdfium_of(path): return np.asarray(pdfium.PdfDocument(str(path))[0].render(scale=FINE / 72).to_pil().convert('RGB'), dtype=np.int16)
def apart(a, b):
    h, w = min(a.shape[0], b.shape[0]), min(a.shape[1], b.shape[1]); d = np.abs(a[:h, :w] - b[:h, :w]).mean(axis=2)
    return f'{d.mean():6.2f}, beyond 16 {100 * (d > 16).mean():5.2f}%'

print(subprocess.run([gs, '--version'], capture_output=True, text=True).stdout.strip())
for file in sorted(made.glob('*.pdf')):
    print(f'== {file.stem}')
    goal, paths = pdfium_of(file), {}
    for way, change in WAYS.items():
        try:
            pdf = Pdf(file.read_bytes()); done = change(pdf); path = out / f'{file.stem}.{re.sub("[^a-z]+", "-", way)}.pdf'
            path.write_bytes(pdf.written()); paths[way] = path
            print(f'  {way} ({done}): Ghostscript {apart(drawn(path), goal)}; PDFium itself {apart(pdfium_of(path), goal)}', flush=True)
        except Exception as problem: print(f'  {way}: {problem!r}'[:400], flush=True)
    for way, (base, more) in MORE.items():
        try: print(f'  {way}: Ghostscript {apart(drawn(paths[base], more), goal)}', flush=True)
        except Exception as problem: print(f'  {way}: {problem!r}'[:400], flush=True)
