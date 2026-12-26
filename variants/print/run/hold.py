# Draws the PDFs back with other programs than the one that made them, and holds each against the picture.
#   python hold.py OUT
import json, os, re, subprocess, sys, time
from concurrent.futures import ProcessPoolExecutor
import numpy as np
from PIL import Image
import pypdfium2 as pdfium
Image.MAX_IMAGE_PIXELS = None
out, FINE = sys.argv[1], 4
CG = '/tmp/cgpdf' if os.path.exists('/tmp/cgpdf') else None
# Which PDFs are drawn back, and by whom. All of them are asked for their words.
DRAWN = dict(poppler=['sized', 'sized-raised', 'framed1', 'framed1-raised', 'framed2-raised', 'framed4-raised'], pdfium=['sized', 'sized-raised', 'framed1-raised'], quartz=['sized', 'sized-raised', 'framed1-raised'])
lines = []
def say(line): lines.append(line)
def sh(*args, **more):
    r = subprocess.run(args, capture_output=True, timeout=240, **more)
    return r.stdout.decode('utf-8', 'replace') if r.returncode == 0 else f'(ended with {r.returncode}: {r.stderr.decode("utf-8", "replace")[:300]})'
def load(path): return np.asarray(Image.open(path).convert('RGB'), dtype=np.int16)
def small(a, w, h):
    # A PDF of whole points can be a row longer than its frame. What is beyond is looked at by itself.
    a = a[:h * FINE, :w * FINE]
    if a.shape[0] < h * FINE or a.shape[1] < w * FINE: a = np.pad(a, ((0, h * FINE - a.shape[0]), (0, w * FINE - a.shape[1]), (0, 0)), mode='edge')
    return a.reshape(h, FINE, w, FINE, 3).mean(axis=(1, 3))
def draw(pdf, how, times):
    to = f'{pdf[:-4]}.{how}.png'; dots = FINE / times
    if how == 'poppler': subprocess.run(['pdftoppm', '-png', '-singlefile', '-r', str(96 * dots), pdf, to[:-4]], check=True, capture_output=True, timeout=240)
    elif how == 'pdfium': pdfium.PdfDocument(pdf)[0].render(scale=96 * dots / 72).to_pil().save(to)
    else: subprocess.run([CG, pdf, to, str(96 * dots / 72)], check=True, capture_output=True, timeout=240)
    return to
def hold(name):
    lines.clear(); table = {}
    folder = os.path.join(out, name)
    truth = load(f'{folder}/at4.png'); h, w = truth.shape[0] // FINE, truth.shape[1] // FINE; goal = small(truth, w, h)
    said = json.load(open(f'{folder}/words.json')) if os.path.exists(f'{folder}/words.json') else []
    cells = json.load(open(f'{folder}/cells.json')) if os.path.exists(f'{folder}/cells.json') else None
    say(f'\n== {name} {w}x{h}')
    once = load(f'{folder}/at1.png').astype(float)
    say(f'the picture x4, made small, against the picture x1: {np.abs(goal - once).mean():.2f} of 255')
    if os.path.exists(f'{folder}/raised.png'): say(f'the page with finer grounds, against the page: {np.abs(load(f"{folder}/raised.png").astype(float) - once).mean():.3f} of 255, {(np.abs(load(f"{folder}/raised.png") - once).max(axis=2) > 16).mean() * 100:.2f}% of the pixels beyond 16')
    for pdf in sorted(f for f in os.listdir(folder) if f.endswith('.pdf')):
        path, times = f'{folder}/{pdf}', int(re.match(r'framed(\d)', pdf).group(1)) if pdf.startswith('framed') else 1
        row = table.setdefault(name, {}).setdefault(pdf[:-4], {})
        for how in ['poppler', 'pdfium'] + (['quartz'] if CG else []):
            if pdf[:-4] not in DRAWN[how]: continue
            try:
                t = time.time(); drawn = draw(path, how, times); full = load(drawn); got = small(full, w, h); far = np.abs(got - goal).max(axis=2)
                blocks = far[:h // 30 * 30, :w // 30 * 30].reshape(h // 30, 30, w // 30, 30).mean(axis=(1, 3)); worst = np.dstack(np.unravel_index(np.argsort(-blocks, axis=None)[:4], blocks.shape))[0]
                row[how] = dict(mean=round(float(np.abs(got - goal).mean()), 3), beyond16=round(float((far > 16).mean() * 100), 3), beyond48=round(float((far > 48).mean() * 100), 3), worst=[[int(x * 30), int(y * 30), round(float(blocks[y, x]), 1)] for y, x in worst], size=[full.shape[1], full.shape[0]], seconds=round(time.time() - t, 1))
                say(f'{pdf[:-4]:18} {how:8} mean {row[how]["mean"]:.2f}, beyond 16: {row[how]["beyond16"]:.2f}%, beyond 48: {row[how]["beyond48"]:.2f}%, {full.shape[1]}x{full.shape[0]}, worst at {row[how]["worst"]}')
                if cells and pdf in ('sized.pdf', 'sized-raised.pdf', 'framed1.pdf', 'framed1-raised.pdf'):
                    by = [(round(float(np.abs(got - goal)[i // 6 * 150:i // 6 * 150 + 150, i % 6 * 200:i % 6 * 200 + 200].mean()), 1), f'{i + 1} {c}') for i, c in enumerate(cells)]
                    row[how]['cells'] = by; say('   cells that differ: ' + ', '.join(f'{c} {d}' for d, c in sorted(by, reverse=True) if d >= 1.0))
                if how == 'poppler' or (how == 'quartz' and pdf in ('sized.pdf', 'framed1-raised.pdf', 'sized-raised.pdf')):
                    Image.fromarray(np.clip(np.abs(got - goal) * 3, 0, 255).astype(np.uint8)).save(f'{path[:-4]}.{how}.differs.webp', quality=80)
                    if pdf in ('sized.pdf', 'sized-raised.pdf', 'framed1-raised.pdf', 'framed2-raised.pdf'):
                        strips = []
                        for y, x in worst[:3]:
                            cy, cx = min(max(0, y * 30 - 60), h - 150) * FINE, min(max(0, x * 30 - 60), w - 150) * FINE
                            strips.append(np.concatenate([truth[cy:cy + 600, cx:cx + 600], np.pad(full, ((0, 700), (0, 700), (0, 0)))[cy:cy + 600, cx:cx + 600]], axis=1))
                        Image.fromarray(np.concatenate(strips, axis=0).astype(np.uint8)).save(f'{path[:-4]}.{how}.close.webp', quality=88)
                if not (how == 'poppler' and pdf in ('sized.pdf', 'framed1-raised.pdf', 'sized-raised.pdf')): os.remove(drawn)
                else: Image.open(drawn).convert('RGB').save(drawn[:-4] + '.webp', quality=88); os.remove(drawn)
            except Exception as problem: say(f'{pdf[:-4]:18} {how:8} FAILED {problem!r:.300}')
        info = sh('pdfinfo', '-box', path); fonts = sh('pdffonts', path); images = sh('pdfimages', '-list', path)
        open(f'{path[:-4]}.tools.txt', 'w').write(info + '\n' + fonts + '\n' + images + '\n--- struct\n' + sh('pdfinfo', '-struct-text', path))
        flat = lambda s: re.sub(r'\s+', '', s)
        want = [flat(x) for x in said]
        for how, text in [('pdftotext', sh('pdftotext', path, '-')), ('raw', sh('pdftotext', '-raw', path, '-')), ('pdfium', pdfium.PdfDocument(path)[0].get_textpage().get_text_range())] + ([('pdfkit', sh(CG, path, 'words'))] if CG else []):
            open(f'{path[:-4]}.{how}.txt', 'w').write(text)
            got = flat(text); lost = [x for x in want if x not in got]; at, ordered = 0, 0
            for x in want:
                i = got.find(x, at)
                if i >= 0: at, ordered = i + len(x), ordered + 1
            twice = sum(1 for x in set(want) if len(x) > 3 and got.count(x) > want.count(x))
            row[how] = dict(lost=len(lost), of=len(want), ordered=ordered, twice=twice)
            say(f'{"":18} {how:9} {len(want) - len(lost)} of {len(want)} runs of words, {ordered} in order, {twice} twice, {len(got)} letters for {sum(map(len, want))}{"; lost " + ", ".join(lost[:12]) if lost else ""}')
    return name, table.get(name), list(lines)
if __name__ == '__main__':
    names, all, text = [n for n in sorted(os.listdir(out)) if os.path.exists(f'{out}/{n}/at4.png')], {}, []
    with ProcessPoolExecutor(3) as pool:
        for name, table, lines_ in pool.map(hold, names):
            all[name] = table; text += lines_; print('\n'.join(lines_), flush=True)
            json.dump(all, open(f'{out}/held.json', 'w'), indent=1); open(f'{out}/held.txt', 'w').write('\n'.join(text) + '\n')
