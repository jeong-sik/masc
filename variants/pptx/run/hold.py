# Holds what LibreOffice made of our files against what was asked for, and against the drawings of the engine.
#   python hold.py OUT PDFS [ruler]     (that alone, for the PDF that a person made of ruler.pptx)
import json, os, subprocess, sys
from concurrent.futures import ProcessPoolExecutor
from math import erf, sqrt
import numpy as np
from PIL import Image, ImageFilter
from letters import pages
from tables import answers, by_face, held, middle, written

out, pdfs = sys.argv[1:3]
def drawn(pdf, page, to, dots):
    subprocess.run(['pdftoppm', '-png', '-singlefile', '-f', str(page), '-l', str(page), '-r', str(dots), pdf, to[:-4]], check=True, capture_output=True, timeout=240)
    return np.asarray(Image.open(to).convert('RGB'), dtype=float)
def wide_of(pdf):
    """How wide its pages are, in points. That of PowerPoint need not be as wide as that of LibreOffice."""
    told = subprocess.run(['pdfinfo', pdf], check=True, capture_output=True, text=True).stdout
    return float([l for l in told.splitlines() if l.startswith('Page size')][0].split()[2])
def picture(a, to, quality=88): Image.fromarray(np.clip(a, 0, 255).astype(np.uint8)).save(to, quality=quality, method=4)
def shadows(a, seen, fine):
    """How wide the soft edge is that a program drew, as the blur that CSS would call it, and how far the two halves are from each other."""
    box, inner, blur = a['box'], a['inner'], a['blur']; mid = round((box['y'] + inner['y'] + inner['h'] / 2) * fine); wide = round(105 * fine)
    def profile(left): x = round((box['x'] + left + inner['x']) * fine); return 1 - seen[mid, x - wide:x, 0] / 255
    def fitted(row):
        xs = (np.arange(-wide, 0) + 0.5) / fine
        cover = lambda s: np.array([0.5 * (erf(x / s / sqrt(2)) - erf((x - inner['w']) / s / sqrt(2))) for x in xs]) * erf(inner['h'] / 2 / s / sqrt(2))
        return min((float(np.abs(cover(s) - row).mean()), s * 2) for s in np.arange(0.5, 90, 0.5))
    ours, theirs = fitted(profile(0)), fitted(profile(a['beside'])); y0, y1 = round(box['y'] * fine), round((box['y'] + 305) * fine); L, R = round(box['x'] * fine), round((box['x'] + a['beside']) * fine); w = round(415 * fine)
    apart = np.abs(seen[y0:y1, L:L + w] - seen[y0:y1, R:R + w]).mean()
    return f'blur {blur:3}: looks like a CSS blur of {ours[1]:.0f} px (off by {ours[0]:.3f}); the picture beside it reads as {theirs[1]:.0f} (off by {theirs[0]:.3f}); the two are {apart:.2f} apart on average'

def blended(a, seen, fine):
    x, y, w, h, far = (round(n * fine) for n in (a['box']['x'], a['box']['y'], a['w'], a['h'], a['beside'])); ours, theirs = seen[y + 2:y + h - 2, x + 2:x + w - 2], seen[y + 2:y + h - 2, x + far + 2:x + far + w - 2]
    apart = np.abs(ours - theirs).max(axis=2); return f'{a["angle"]} degrees in {a["w"]}x{a["h"]}: {apart.mean():.1f} of 255 apart from what a browser makes of it on average, {np.percentile(apart, 95):.0f} at the 95th of 100 points'

def asked(name):
    pdf, asks = f'{pdfs}/{name}.pdf', json.load(open(f'{out}/{name}.json'))
    print(f'\n== {name}: what was asked for, and what came')
    for kind, rows in answers(asks, pages(pdf, 1920)).items(): print(f'-- {kind}'); print('\n'.join(f'   {row}' for row in rows))
    FINE = 2
    for page in sorted({a['page'] for a in asks}):
        seen = drawn(pdf, page, f'{out}/page.png', 72 * FINE * 1920 / wide_of(pdf)); picture(seen, f'{out}/{name}-{page}.webp')
        soft = [a for a in asks if a['page'] == page and a['ask'] == 'shadow']
        if soft: print('-- shadow'); print('\n'.join(f'   {shadows(a, seen, FINE)}' for a in soft))
        blends = [a for a in asks if a['page'] == page and a['ask'] == 'gradient']
        if blends: print('-- gradient'); print('\n'.join(f'   {blended(a, seen, FINE)}' for a in blends))
    os.remove(f'{out}/page.png')

def design(name):
    folder = f'{out}/{name}'; told = json.load(open(f'{folder}/runs.json')); rows, lost = held(told['runs'], pages(f'{pdfs}/{name}.pdf', told['width'])[0])
    flat = Image.open(f'{folder}/flat.png' if os.path.exists(f'{folder}/flat.png') else f'{folder}/at1.png').convert('RGB'); goal = np.asarray(flat, dtype=float)
    seen = drawn(f'{pdfs}/{name}.pdf', 1, f'{folder}/seen.png', 72 * 2)[:goal.shape[0], :goal.shape[1]]; os.remove(f'{folder}/seen.png')
    # The engine's picture in grey, and the letters of LibreOffice over it in red.
    ground = seen[-1, -1]; cover = np.clip(np.abs(seen - ground).max(axis=2) / 90, 0, 1)[..., None]; grey = np.repeat(goal[:seen.shape[0], :seen.shape[1]].mean(axis=2, keepdims=True), 3, axis=2) * 0.7 + 60
    picture(grey * (1 - 0.65 * cover) + np.array([255, 0, 40]) * 0.65 * cover, f'{folder}/over.webp')
    for file in ('at1', 'flat'):
        if os.path.exists(f'{folder}/{file}.png'): Image.open(f'{folder}/{file}.png').convert('RGB').save(f'{folder}/{file}.webp', quality=92, method=4); os.remove(f'{folder}/{file}.png')
    json.dump(dict(rows=rows, lost=lost), open(f'{folder}/held.json', 'w'), ensure_ascii=False)
    return name, rows, lost
def unseen(lines, goal):
    """Lines whose colour is nowhere among the points that the engine drew there."""
    for l in lines:
        if l['turn'] or l['alpha'] < 1 or l['size'] < 16: continue
        y0, y1, x0, x1 = (max(0, round(n)) for n in (l['y'] - 0.8 * l['size'], l['y'] + 0.1 * l['size'], l['x'], l['x'] + l['width'])); part = goal[y0:y1, x0:x1]
        if not part.size: continue
        far = np.abs(part - np.array([int(l['colour'][i:i + 2], 16) for i in (0, 2, 4)])).max(axis=2).min()
        if far > 40: yield f'{l["text"][:30]!r} is written in #{l["colour"]}, and the nearest point is {far:.0f} away'
def boxes(name):
    folder = f'{out}/{name}'; told = json.load(open(f'{folder}/words.json')); rows, lost = written(told['lines'], pages(f'{pdfs}/{name}-words.pdf', told['width'])[0])
    goal = np.asarray(Image.open(f'{folder}/at1.webp').convert('RGB'), dtype=float); wide = wide_of(f'{pdfs}/{name}-words.pdf')
    seen = drawn(f'{pdfs}/{name}-words.pdf', 1, f'{folder}/seen.png', 72 * told['width'] / wide)[:goal.shape[0], :goal.shape[1]]; os.remove(f'{folder}/seen.png')
    ground = seen[-1, -1]; cover = np.clip(np.abs(seen - ground).max(axis=2) / 90, 0, 1)[..., None]; grey = np.repeat(goal[:seen.shape[0], :seen.shape[1]].mean(axis=2, keepdims=True), 3, axis=2) * 0.7 + 60
    picture(grey * (1 - 0.65 * cover) + np.array([255, 0, 40]) * 0.65 * cover, f'{folder}/words.webp')
    json.dump(dict(rows=rows, lost=lost), open(f'{folder}/words-held.json', 'w'), ensure_ascii=False)
    return name, rows, lost + [f'COLOUR {one}' for one in unseen(told['lines'], goal)]
def boxed(name):
    try: return boxes(name)
    except Exception as problem: return name, [], [f'FAILED {problem!r:.300}']
def beyond(one, other):
    """How far each point is from all that the other picture has at and around it, so that an edge can lie between two points."""
    im = Image.fromarray(np.clip(other, 0, 255).astype(np.uint8)); low, high = (np.asarray(im.filter(f(3)), dtype=float) for f in (ImageFilter.MinFilter, ImageFilter.MaxFilter))
    return np.maximum(one - high, low - one).clip(0).max(axis=2)
def whole(name):
    """The slide with all of its shapes beside the drawing. What is still missing there is left out of the count."""
    folder = f'{out}/{name}'; told = json.load(open(f'{folder}/whole.json')); W, H = round(told['width']), round(told['height'])
    goal = np.asarray(Image.open(f'{folder}/at1.webp').convert('RGB'), dtype=float)[:H, :W]; pdf = f'{pdfs}/{name}-whole.pdf'
    seen = drawn(pdf, 1, f'{folder}/seen.png', 72 * W / wide_of(pdf)); os.remove(f'{folder}/seen.png'); high, wide = min(goal.shape[0], seen.shape[0]), min(goal.shape[1], seen.shape[1]); goal, seen = goal[:high, :wide], seen[:high, :wide]
    off = np.maximum(beyond(goal, seen), beyond(seen, goal)); counts = np.ones(off.shape, bool)
    at = lambda box: tuple(slice(max(0, int(np.floor(a))), max(0, int(np.ceil(b)))) for a, b in ((box[1], box[3]), (box[0], box[2])))
    for p in told['places']:
        if p['kind'] == 'missing': counts[at(p['box'])] = False
    shapes = []
    for p in told['places']:
        part, there = off[at(p['box'])], counts[at(p['box'])]
        if p['kind'] != 'missing' and there.sum() > 20: shapes.append((float((part[there] > 24).mean()), float(np.percentile(part[there], 95)), p['kind'], p['name'], [round(n) for n in p['box']]))
    picture(np.concatenate([goal, seen, np.repeat(np.where(counts, 255 - np.clip(off * 3, 0, 255), 200)[..., None], 3, axis=2)], axis=1 if high > wide else 0), f'{folder}/whole.webp')
    left = off[counts] if counts.any() else np.zeros(1); return name, (float(counts.mean()), float(left.mean()), float((left > 16).mean()), float((left > 48).mean())), sorted(shapes, reverse=True)
def beside(name):
    try: return whole(name)
    except Exception as problem: return name, None, [f'FAILED {problem!r:.300}']
def guarded(name):
    try: return design(name)
    except Exception as problem: return name, [], [f'FAILED {problem!r:.300}']

if __name__ == '__main__':
    for name in sys.argv[3:] or ('ruler', 'faces'):
        try: asked(name)
        except Exception as problem: print(f'{name} FAILED {problem!r:.400}')
    if sys.argv[3:]: sys.exit()
    names, everything = [n for n in sorted(os.listdir(out)) if os.path.exists(f'{out}/{n}/runs.json')], []
    print('\n== the letters of each design: how far LibreOffice puts them from where the engine drew them, in px (the middle one, and the farthest)')
    with ProcessPoolExecutor(4) as pool:
        for name, rows, lost in pool.map(guarded, names):
            everything += rows; far = lambda key: max((abs(r[key]) for r in rows), default=0)
            print(f'{name:24} {len(rows):4} of {len(rows) + len(lost):4} runs; left {middle([abs(r["x"]) for r in rows]):.2f} {far("x"):.1f}, baseline {middle([abs(r["base"]) for r in rows]):.2f} {far("base"):.1f}, end {middle([abs(r["end"]) for r in rows]):.2f} {far("end"):.1f}' + (f'; lost {" | ".join(l[:24] for l in lost[:6])}' if lost else ''), flush=True)
    print('\n== by the font that was asked for'); print('\n'.join(by_face(everything)))
    print('\n== the text boxes of each design, each line held against the drawing in the same way'); everything = []
    with ProcessPoolExecutor(4) as pool:
        for name, rows, lost in pool.map(boxed, [n for n in names if os.path.exists(f'{out}/{n}/words.json')]):
            everything += rows; far = lambda key: max((abs(r[key]) for r in rows), default=0); colours, lost = [l for l in lost if l.startswith('COLOUR')], [l for l in lost if not l.startswith('COLOUR')]
            for one in colours: print(f'     {name}: {one}')
            print(f'{name:24} {len(rows):4} of {len(rows) + len(lost):4} lines; begins {middle([abs(r["x"]) for r in rows]):.2f} {far("x"):.1f}, baseline {middle([abs(r["base"]) for r in rows]):.2f} {far("base"):.1f}, end {middle([abs(r["end"]) for r in rows]):.2f} {far("end"):.1f}, turn {far("turn"):.1f}' + (f'; lost {" | ".join(l[:24] for l in lost[:6])}' if lost else ''), flush=True)
            for r in sorted(rows, key=lambda r: -max(abs(r['x']), abs(r['base']), abs(r['end']) / 3))[:3]:
                if max(abs(r['x']), abs(r['base']), abs(r['end']) / 3) > 2: print(f'     {r["text"][:40]!r} at {r["at"]}, {r["size"]:.0f} px: begins {r["x"]:+.1f}, baseline {r["base"]:+.1f}, end {r["end"]:+.1f} of {r["width"]:.0f}; {" + ".join(r["asked"])} drawn by {", ".join(r["drew"])}')
    print('\n== by the font again'); print('\n'.join(by_face(everything)))
    print('\n== whole slides without their pictures: the share of the sheet that counts, how far its points are off in the middle, and how many are off by more than 16 and 48 of 255; then the shapes with the most points that are off by more than 24')
    with ProcessPoolExecutor(4) as pool:
        for name, said, shapes in pool.map(beside, [n for n in names if os.path.exists(f'{out}/{n}/whole.json')]):
            if not said: print(f'{name:24} {shapes[0]}'); continue
            print(f'{name:24} {said[0]:4.0%} of it; {said[1]:5.2f} off, {said[2]:6.2%} beyond 16, {said[3]:6.2%} beyond 48', flush=True)
            for share, most, kind, called, box in [s for s in shapes if s[0] > 0.01][:60 if name in ('boxes', 'shapes', 'letters', 'effects') else 6]: print(f'     {share:4.0%} of {kind} {called} at {box}, 95 of 100 within {most:.0f}')
