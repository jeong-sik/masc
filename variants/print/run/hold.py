# Draws the PDFs back with programs that did not make them, and holds each against the picture of the same page.
#   python hold.py OUT
import json, os, re, shutil, subprocess, sys
from concurrent.futures import ProcessPoolExecutor
import numpy as np
from PIL import Image
import pypdfium2 as pdfium
Image.MAX_IMAGE_PIXELS = None
out, FINE = sys.argv[1], 2
# Px to a px of the sheet: 300 dots to an inch, as a printer asks for them, and what a window of Firefox shows.
PAPER, WINDOWS = 300 / 96, (0.73, 1, 1.5)
CG = '/tmp/cgpdf' if os.path.exists('/tmp/cgpdf') else None
HOWS = ['poppler', 'pdfium'] + (['quartz'] if CG else [])
# What Evince and Firefox have for it, what stands in many a printer, and one more. They draw only what is handed over.
MORE = ['cairo'] + (['pdfjs'] if os.path.exists('/tmp/js/node_modules/pdfjs-dist') else []) + [how for how in ('gs', 'mutool') if shutil.which(how)]

def sh(*args):
    r = subprocess.run(args, capture_output=True, timeout=240)
    return r.stdout.decode('utf-8', 'replace') if r.returncode == 0 else f'(ended with {r.returncode}: {r.stderr.decode("utf-8", "replace")[:300]})'
def load(path): return np.asarray(Image.open(path).convert('RGB'), dtype=np.int16)
def fit(a, w, h):
    # What is not there comes out in magenta, so that it is not taken for the ground.
    a = a[:h, :w]
    full = np.empty((h, w, 3), dtype=np.int16); full[:] = (255, 0, 255); full[:a.shape[0], :a.shape[1]] = a
    return full
def small(a): h, w = a.shape[0] // FINE, a.shape[1] // FINE; return a[:h * FINE, :w * FINE].reshape(h, FINE, w, FINE, 3).mean(axis=(1, 3))
def draw(pdf, how, fine=FINE):
    to = f'{pdf[:-4]}.{how}.png'
    if how == 'poppler': subprocess.run(['pdftoppm', '-png', '-singlefile', '-r', str(96 * fine), pdf, to[:-4]], check=True, capture_output=True, timeout=240)
    elif how == 'cairo': subprocess.run(['pdftocairo', '-png', '-singlefile', '-r', str(96 * fine), pdf, to[:-4]], check=True, capture_output=True, timeout=240)
    elif how == 'pdfjs': subprocess.run(['node', 'run/pdfjs.mjs', pdf, to, str(96 * fine / 72)], check=True, capture_output=True, timeout=240)
    elif how == 'gs': subprocess.run(['gs', '-q', '-dNOPAUSE', '-dBATCH', '-dSAFER', '-sDEVICE=png16m', '-dTextAlphaBits=4', '-dGraphicsAlphaBits=4', '-dFirstPage=1', '-dLastPage=1', f'-r{96 * fine}', f'-sOutputFile={to}', pdf], check=True, capture_output=True, timeout=240)
    elif how == 'mutool': subprocess.run(['mutool', 'draw', '-q', '-r', str(96 * fine), '-o', to, pdf, '1'], check=True, capture_output=True, timeout=240)
    elif how == 'pdfium': pdfium.PdfDocument(pdf)[0].render(scale=96 * fine / 72).to_pil().save(to)
    else: subprocess.run([CG, pdf, to, str(96 * fine / 72)], check=True, capture_output=True, timeout=240)
    a = load(to); os.remove(to)
    return a
def picture(a, name, across=None):
    p = Image.fromarray(np.clip(a, 0, 255).astype(np.uint8))
    if across and p.width > across: p = p.resize((across, round(p.height * across / p.width)), Image.LANCZOS)
    p.save(name, quality=86)

def less(a, size, box):
    """A part of a picture, with each px the mean of what lies in it."""
    return np.asarray(Image.fromarray(np.clip(a, 0, 255).astype(np.uint8)).resize(size, Image.BOX, box=box), dtype=float)
def farther(folder, w, h, by, goal, base, near):
    """Whether it is as near to the picture at other sizes as it is at x2: on paper, and in windows of Firefox."""
    path, all = f'{folder}/made.pdf', {}
    for how, row in near.items():
        try:
            full = fit(draw(path, how, PAPER), int(np.ceil((w + 2 * by) * PAPER)), int(np.ceil((h + 2 * by) * PAPER)))
            got = less(full, (w, h), (by * PAPER, by * PAPER, (by + w) * PAPER, (by + h) * PAPER)); all[how] = [round(float(np.abs(got - goal).mean()), 2)]
            if all[how][0] > row + 0.3: picture(np.concatenate([goal, got, np.abs(got - goal) * 4], axis=1), f'{folder}/paper.{how}.webp', 2400)
        except Exception as problem: all[how] = [f'FAILED {problem!r:.200}']
    for z in WINDOWS if 'pdfjs' in near and not by else ():
        try:
            size, scale = (int(w * z), int(h * z)), base.shape[1] / w; got = fit(draw(path, 'pdfjs', z), *size)
            want = less(base, size, (0, 0, size[0] / z * scale, size[1] / z * scale)); all['pdfjs'].append(round(float(np.abs(got - want).mean()), 2))
            if all['pdfjs'][-1] > near['pdfjs'] + 1.5: picture(np.concatenate([want, got, np.abs(got - want) * 4], axis=1), f'{folder}/window.{z}.webp', 2400)
        except Exception as problem: all['pdfjs'].append(f'FAILED {problem!r:.200}')
    return all

def sharp(folder, large, w, h, by, say):
    """Whether the large picture is as sharp as the PDF is when it is drawn as large. Where it is not, both are kept beside each other."""
    fine = large.width / w; a = np.asarray(large, dtype=np.int16); got = np.asarray(pdfium.PdfDocument(f'{folder}/made.pdf')[0].render(scale=96 * fine / 72).to_pil().convert('RGB'), dtype=np.int16)
    edge = round(by * fine); got = fit(got[edge:, edge:], large.width, large.height); off = np.abs(a - got).max(axis=2)
    size = round(40 * fine); blocks = off[:off.shape[0] // size * size, :off.shape[1] // size * size].reshape(off.shape[0] // size, size, off.shape[1] // size, size).mean(axis=(1, 3))
    worst = np.dstack(np.unravel_index(np.argsort(-blocks, axis=None)[:4], blocks.shape))[0]
    say(f'the large one against the PDF as large: mean {np.abs(a - got).mean():.2f}, worst at {[[int(x * 40), int(y * 40), round(float(blocks[y, x]), 1)] for y, x in worst]}')
    if blocks[tuple(worst[0])] > 14: picture(np.concatenate([np.concatenate([m[y * size:(y + 1) * size, x * size:(x + 1) * size] for m in (a, got)], axis=1) for y, x in worst], axis=0), f'{folder}/large.webp')

def hold(name):
    lines, table, folder = [f'\n== {name}'], {}, os.path.join(out, name)
    say = lines.append
    about, cells = json.load(open(f'{folder}/about.json')), json.load(open(f'{folder}/cells.json')) if os.path.exists(f'{folder}/cells.json') else None
    w, h, around = about['width'], about['height'], about['around']
    truth = load(f'{folder}/at2.png'); goal, once = small(truth), load(f'{folder}/at1.png').astype(float)
    apart = np.abs(goal - once).mean()
    say(f'the picture x2 against the one that is handed over, x1: mean {apart:.2f}')
    # Skia blurs over 256 dots at most, so a shadow of more than 128 px is right only at x1.
    if apart > 3: goal = once; say('so the PDFs are held against x1')
    if os.path.exists(f'{folder}/large.png'):
        p = Image.open(f'{folder}/large.png').convert('RGB'); far = np.abs(np.asarray(p.resize((w, h), Image.BOX), dtype=float) - once)
        say(f'the large one, {p.width}x{p.height}, against x1: mean {far.mean():.2f}, beyond 48: {(far.max(axis=2) > 48).mean() * 100:.2f}%')
        try: sharp(folder, p, w, h, around, say)
        except Exception as problem: say(f'the large one against the PDF FAILED {problem!r:.300}')
        os.remove(f'{folder}/large.png')
    drawn, near = {}, {}
    for pdf in ('before', 'made'):
        path, by = f'{folder}/{pdf}.pdf', around if pdf == 'made' else 0
        for how in HOWS + (MORE if pdf == 'made' else []):
            try:
                full = draw(path, how); size = full.shape; full = fit(full, (w + 2 * by) * FINE, (h + 2 * by) * FINE)
                if by:
                    ring = np.concatenate([full[:by * FINE].reshape(-1, 3), full[-by * FINE:].reshape(-1, 3), full[:, :by * FINE].reshape(-1, 3), full[:, -by * FINE:].reshape(-1, 3)])
                    say(f'{pdf} {how}: the colours around the sheet {np.unique(ring, axis=0)[:6].tolist()}, the ground of the sheet {truth[0, 0].tolist()}')
                    picture(full, f'{folder}/around.{how}.webp', 1200)
                    full = full[by * FINE:(by + h) * FINE, by * FINE:(by + w) * FINE]
                got = small(full); each = np.abs(got - goal); far = each.max(axis=2)
                blocks = far[:h // 30 * 30, :w // 30 * 30].reshape(h // 30, 30, w // 30, 30).mean(axis=(1, 3)); order = np.dstack(np.unravel_index(np.argsort(-blocks, axis=None)[:3], blocks.shape))[0]
                row = dict(mean=round(float(each.mean()), 2), beyond16=round(float((far > 16).mean() * 100), 2), beyond48=round(float((far > 48).mean() * 100), 2), worst=[[int(x * 30), int(y * 30), round(float(blocks[y, x]), 1)] for y, x in order], size=[size[1], size[0]])
                table.setdefault(pdf, {})[how] = row; drawn[pdf, how] = full; near[pdf, how] = got
                say(f'{pdf:6} {how:8} mean {row["mean"]:6.2f}, beyond 16: {row["beyond16"]:6.2f}%, beyond 48: {row["beyond48"]:6.2f}%, {size[1]}x{size[0]}, worst at {row["worst"]}')
                if cells:
                    parts = [(round(float(each[i // 6 * 150:i // 6 * 150 + 150, i % 6 * 200:i % 6 * 200 + 200].mean()), 1), f'{i + 1} {c}') for i, c in enumerate(cells)]
                    say('   cells that differ: ' + ', '.join(f'{c} {d}' for d, c in sorted(parts, reverse=True) if d >= 1.5))
            except Exception as problem: say(f'{pdf} {how} FAILED {problem!r:.300}')
    others = farther(folder, w, h, around, goal, truth if goal is not once else once, {how: row['mean'] for how, row in table.get('made', {}).items()})
    for how, means in others.items(): table['made'][how]['others'] = means
    say(f'as made, at 300 dots to an inch (and in windows of {WINDOWS}): ' + ', '.join(f'{how} {" ".join(map(str, means))}' for how, means in others.items()))
    # The picture, what comes out of the PDF by two programs, and where the first of them differs, four times as strong.
    shown = [('made', 'pdfium'), ('made', 'quartz') if CG else ('before', 'pdfium')]
    if all(s in near for s in shown):
        gap = np.full((h, 12, 3), 128.0)
        picture(np.concatenate([goal, gap, near[shown[0]], gap, near[shown[1]], gap, np.abs(near['made', 'quartz' if CG else 'pdfium'] - goal) * 4], axis=1), f'{folder}/sheet.webp', 3600)
        strips, R = [], 75
        # Where each of them is farthest from the picture, but for places that are there already.
        places = []
        for how in [h for h in ('pdfium', 'quartz' if CG else 'poppler', *MORE) if h in table['made']]:
            for x, y, _ in table['made'][how]['worst'][:2]:
                if all(abs(x - a) > R or abs(y - b) > R for a, b in places): places.append((x, y))
        for x, y in places[:8]:
                cy, cx = min(max(0, y + 15 - R), h - 2 * R) * FINE, min(max(0, x + 15 - R), w - 2 * R) * FINE
                cut = lambda a: np.kron(a[cy:cy + 2 * R * FINE, cx:cx + 2 * R * FINE], np.ones((2, 2, 1)))
                strips.append(np.concatenate([cut(a) for a in [truth, *[drawn['made', by] for by in HOWS + MORE if ('made', by) in drawn]]], axis=1))
        picture(np.concatenate(strips, axis=0), f'{folder}/close.webp')
    flat, said = (lambda s: re.sub(r'\s+', '', s).lower()), json.load(open(f'{folder}/words.json'))
    want = [flat(x) for x in said]
    for pdf in ('before', 'made'):
        path = f'{folder}/{pdf}.pdf'
        for how, text in [('pdftotext', sh('pdftotext', '-raw', path, '-')), ('pdfium', pdfium.PdfDocument(path)[0].get_textpage().get_text_range())] + ([('pdfkit', sh(CG, path, 'words'))] if CG else []):
            got = flat(text); lost = [said[i] for i, x in enumerate(want) if x not in got]
            table[pdf].setdefault('words', {})[how] = [len(want) - len(lost), len(want)]
            say(f'{pdf:6} {how:9} {len(want) - len(lost)} of {len(want)} runs of words, {len(got)} letters for {sum(map(len, want))}{"; lost " + " | ".join(lost[:10]) if lost else ""}')
    info = sh('pdfinfo', '-box', f'{folder}/made.pdf'); fonts = sh('pdffonts', f'{folder}/made.pdf').splitlines()[2:]
    say('  ' + '; '.join(re.sub(r'\s+', ' ', l) for l in info.splitlines() if re.match(r'(Title|Creator|Producer|CreationDate|Tagged|Pages|Page size|MediaBox|TrimBox)', l)))
    if shutil.which('qpdf'):
        looked = subprocess.run(['qpdf', '--check', f'{folder}/made.pdf'], capture_output=True, timeout=240); say(f'  qpdf says {looked.returncode}' + (': ' + (looked.stdout + looked.stderr).decode('utf-8', 'replace')[-600:] if looked.returncode else ', which is nothing amiss'))
    say(f'  {len(fonts)} fonts, {sum(1 for f in fonts if not re.search(r" yes (yes|no) +(yes|no) +[0-9]+ ", f))} of them not inside')
    if os.path.getsize(f'{folder}/made.pdf') > 6e6: os.remove(f'{folder}/made.pdf')
    # These two are asked about again, as the browser wrote them.
    if name not in ('h24-fades', 'h26-half'): os.remove(f'{folder}/before.pdf')
    os.remove(f'{folder}/at2.png')
    return name, table, lines

def guarded(name):
    try: return hold(name)
    except Exception as problem: return name, {}, [f'\n== {name}', f'FAILED {problem!r:.400}']

if __name__ == '__main__':
    names, tables = [n for n in sorted(os.listdir(out)) if os.path.exists(f'{out}/{n}/about.json')], {}
    with ProcessPoolExecutor(3) as pool:
        for name, table, lines in pool.map(guarded, names):
            tables[name] = table; print('\n'.join(lines), flush=True)
            json.dump(tables, open(f'{out}/held.json', 'w'), indent=1)
    print('\n== mean, beyond 16, beyond 48: as it came, and as it is made')
    for how in HOWS + MORE:
        for name, table in tables.items():
            row = [table.get(pdf, {}).get(how) for pdf in ('before', 'made')]
            if row[1]: row[1]['all'] = ' '.join(map(str, row[1].get('others', [])))
            print(f'{how:8} {name:24} ' + '  ->  '.join(f'{r["mean"]:6.2f} {r["beyond16"]:6.2f}% {r["beyond48"]:6.2f}%' if r else 'none' for r in row) + (f'   at 300: {row[1]["all"]}' if row[1] else ''))
