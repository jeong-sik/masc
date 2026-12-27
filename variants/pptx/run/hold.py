# Holds what LibreOffice made of our files against what was asked for, and against the drawings of the engine.
#   python hold.py OUT PDFS
import json, os, subprocess, sys
from concurrent.futures import ProcessPoolExecutor
from math import erf, sqrt
import numpy as np
from PIL import Image
from letters import pages
from tables import answers, by_face, held, middle, written

out, pdfs = sys.argv[1:3]
def drawn(pdf, page, to, dots):
    subprocess.run(['pdftoppm', '-png', '-singlefile', '-f', str(page), '-l', str(page), '-r', str(dots), pdf, to[:-4]], check=True, capture_output=True, timeout=240)
    return np.asarray(Image.open(to).convert('RGB'), dtype=float)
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

def asked(name):
    pdf, asks = f'{pdfs}/{name}.pdf', json.load(open(f'{out}/{name}.json'))
    print(f'\n== {name}: what was asked for, and what came')
    for kind, rows in answers(asks, pages(pdf, 1920)).items(): print(f'-- {kind}'); print('\n'.join(f'   {row}' for row in rows))
    FINE = 2
    for page in sorted({a['page'] for a in asks}):
        seen = drawn(pdf, page, f'{out}/page.png', 72 * 2 * FINE); picture(seen, f'{out}/{name}-{page}.webp')
        soft = [a for a in asks if a['page'] == page and a['ask'] == 'shadow']
        if soft: print('-- shadow'); print('\n'.join(f'   {shadows(a, seen, FINE)}' for a in soft))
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
def boxes(name):
    folder = f'{out}/{name}'; told = json.load(open(f'{folder}/words.json')); rows, lost = written(told['lines'], pages(f'{pdfs}/{name}-words.pdf', told['width'])[0])
    goal = np.asarray(Image.open(f'{folder}/at1.webp').convert('RGB'), dtype=float); points = subprocess.run(['pdfinfo', f'{pdfs}/{name}-words.pdf'], check=True, capture_output=True, text=True).stdout; wide = float([l for l in points.splitlines() if l.startswith('Page size')][0].split()[2])
    seen = drawn(f'{pdfs}/{name}-words.pdf', 1, f'{folder}/seen.png', 72 * told['width'] / wide)[:goal.shape[0], :goal.shape[1]]; os.remove(f'{folder}/seen.png')
    ground = seen[-1, -1]; cover = np.clip(np.abs(seen - ground).max(axis=2) / 90, 0, 1)[..., None]; grey = np.repeat(goal[:seen.shape[0], :seen.shape[1]].mean(axis=2, keepdims=True), 3, axis=2) * 0.7 + 60
    picture(grey * (1 - 0.65 * cover) + np.array([255, 0, 40]) * 0.65 * cover, f'{folder}/words.webp')
    json.dump(dict(rows=rows, lost=lost), open(f'{folder}/words-held.json', 'w'), ensure_ascii=False)
    return name, rows, lost
def boxed(name):
    try: return boxes(name)
    except Exception as problem: return name, [], [f'FAILED {problem!r:.300}']
def guarded(name):
    try: return design(name)
    except Exception as problem: return name, [], [f'FAILED {problem!r:.300}']

if __name__ == '__main__':
    for name in ('ruler', 'faces'):
        try: asked(name)
        except Exception as problem: print(f'{name} FAILED {problem!r:.400}')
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
            everything += rows; far = lambda key: max((abs(r[key]) for r in rows), default=0)
            print(f'{name:24} {len(rows):4} of {len(rows) + len(lost):4} lines; begins {middle([abs(r["x"]) for r in rows]):.2f} {far("x"):.1f}, baseline {middle([abs(r["base"]) for r in rows]):.2f} {far("base"):.1f}, end {middle([abs(r["end"]) for r in rows]):.2f} {far("end"):.1f}, turn {far("turn"):.1f}' + (f'; lost {" | ".join(l[:24] for l in lost[:6])}' if lost else ''), flush=True)
            for r in sorted(rows, key=lambda r: -max(abs(r['x']), abs(r['base']), abs(r['end']) / 3))[:3]:
                if max(abs(r['x']), abs(r['base']), abs(r['end']) / 3) > 2: print(f'     {r["text"][:40]!r} at {r["at"]}, {r["size"]:.0f} px: begins {r["x"]:+.1f}, baseline {r["base"]:+.1f}, end {r["end"]:+.1f} of {r["width"]:.0f}; {" + ".join(r["asked"])} drawn by {", ".join(r["drew"])}')
    print('\n== by the font again'); print('\n'.join(by_face(everything)))
