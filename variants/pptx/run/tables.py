# What was asked for and what came, as tables: where lines stand, how letters are spaced, which fonts drew them.
from collections import Counter, defaultdict
from math import cos, radians, sin
from statistics import median
from letters import Page

def first(row): return row[0]
def end(row): return row[-1].x + row[-1].adv
# What LibreOffice leaves below the letters of a .pptx, in em, whatever their font says.
BELOW = 0.2
def rules(face, own):
    """The baseline of a line below its top, in em: as LibreOffice has it, and as ONLYOFFICE has it for PowerPoint."""
    up, down = face['up'], face['down']
    return own - BELOW, max(0.75 * own, min(up, own - down))

def lines(page, a):
    face, size, box = a['face'], a['size'], a['box']; own = a['L'] if a['ask'] == 'lead' else min(a['L'], face['up'] + face['down'])
    rows = [page.find(a['code'] + w) for w in a['lines']]
    if not all(rows): return f'{face["typeface"]} {a["L"]}: a line is not there'
    base = [(first(r).y - box['y']) / size for r in rows]; lo, only = rules(face, own); shift = (a['L'] - own) if a.get('first') else 0
    return (f'{face["typeface"]:20} L {a["L"]:<4} {"room first " if a.get("first") else ""}stands at {base[0]:.3f} em: LibreOffice\'s rule {lo:.3f} ({(base[0] - lo) * size:+.2f} px), ONLYOFFICE\'s {only:.3f} ({(base[0] - only) * size:+.2f} px)'
            + (f', with the room before it {lo + shift:.3f}' if shift else '') + f'; steps {" ".join(f"{b - a:.3f}" for a, b in zip(base, base[1:]))} em; drawn by {"/".join(sorted({l.font for r in rows for l in r}))}')

def large(page, a):
    face, size = a['face'], a['size']; rows = [page.find(a['code'] + w) for w in ('Hx', 'Eg')]
    if not all(rows): return f'{face["typeface"]} {a["L"]}: a line is not there'
    top = a['box']['y'] + 24; base = [(first(r).y - top) / size for r in rows]; lo, only = rules(face, a['L'])
    return f'{face["typeface"]:20} L {a["L"]:<4} stands at {base[0]:.3f} em and {base[1] - a["L"]:.3f}: red {lo:.3f}, blue {only:.3f}; drawn by {"/".join(sorted({l.font for r in rows for l in r}))}'
def share(page, a):
    face, size = a['face'], a['size']; rows = [page.find(a['code'] + w) for w in ('H1', '빵2' if face.get('hangul') else 'E2')]
    if not all(rows): return 'not there'
    tall = face['up'] + face['down']; part = (a.get('share') or 100) / 100
    return f'{face["typeface"]:20} {a.get("share") or "not told":>8}: stands at {(first(rows[0]).y - a["box"]["y"]) / size:.3f} em (its height above is {face["up"]:.3f}), step {(first(rows[1]).y - first(rows[0]).y) / size:.3f} (its height x share {tall * part:.3f})'
def sizes(page, a):
    rows = [page.find(a['code'] + 'H'), page.find(a['code'] + '빵')]
    return 'not there' if not all(rows) else f'{a["sizes"]}: first at {first(rows[0]).y - a["box"]["y"]:.2f} px, second at {first(rows[1]).y - a["box"]["y"]:.2f}; L less 0.2 of the larger is {a["L"] - max(a["sizes"]) * BELOW:.2f}'
def raised(page, a):
    rows = [page.find(a['code'] + 'H'), page.find(a['code'] + '2')]
    if not all(rows): return 'not there'
    return f'{a["baseline"]} of {a["own"]} px beside {a["size"]}: {rows[1][0].size / a["own"]:.3f} of its size, {(first(rows[0]).y - first(rows[1]).y) / a["own"]:+.3f} em up; the line stands at {first(rows[0]).y - a["box"]["y"]:.2f} of 60 px'
def raised_lines(page, a):
    rows = [page.find(a['code'] + w) for w in ('H1', 'H2', 'H4')]
    return 'not there' if not all(rows) else 'lines of %d px stand at %s' % (a['L'], ', '.join(f'{first(r).y - a["box"]["y"]:.2f}' for r in rows))
def scripts(page, a):
    row = page.find(a['code'] + '빵빵aa빵빵11빵빵')
    return 'not there' if not row else f'{a["gap"]} px between letters of {a["size"]}: steps ' + ' '.join(f'{p.text}{q.text} {q.x - p.x:.2f}' for p, q in zip(row[-10:], row[-9:])) + f'; drawn by {"/".join(sorted({l.font for l in row}))}'
def theme(page, a):
    row = page.find(a['code'] + 'Hamburg 빵')
    return 'not there' if not row else f'{a.get("place", "a box")} in the font for {a["voice"]}s, {a["faces"]["latin"]} and {a["faces"]["asian"]}: begins at {first(row).x - a["box"]["x"]:+.2f} px and stands at {first(row).y - a["box"]["y"]:.2f} of {a["L"]} px; drawn by {"/".join(sorted({l.font for l in row}))}'
def signs(page, a):
    row = page.find(a['code'] + a['words'])
    return 'not there' if not row else f'beside {a["beside"]}, {a["latin"]} or {a["asian"]}: ' + ' '.join(f'{l.text}={l.font}' for l in row[-len(a['words']):] if not l.text.isalnum() or l.text in '①℃')
def apart(page, a):
    row = page.find(a['code'] + 'AVATAR 느린빵'); box = a['box']
    if not row: return 'not there'
    return f'{a["side"]:3} gap {a["gap"]:+} in {a["w"]}: begins {first(row).x - box["x"]:+.2f} px from the left of its box, ends {end(row) - box["x"] - a["w"]:+.2f} from its right, {end(row) - first(row).x:.2f} long; first steps ' + ' '.join(f'{q.x - p.x:.2f}' for p, q in zip(row[3:9], row[4:9]))
def look(page, a):
    row = page.find(a['code'] + 'AVATAR 빵')
    return f'{a["look"]}: letters are not text any more' if not row else f'{a["look"]:18} {end(row) - first(row).x:.2f} px long, drawn by {"/".join(sorted({l.font for l in row}))}'
def turned(page, a, flat={}):
    row = page.find(a['code'] + '기운 말')
    if not row: return 'not there'
    box = a['box']; mid = (box['x'] + 60 + 130, box['y'] + 80 + 55); x, y = first(row).x - mid[0], first(row).y - mid[1]
    if a['degrees'] == 0: flat['at'] = (x, y)
    u, v = flat.get('at', (0, 0)); r = radians(a['degrees'])
    return f'{a["degrees"]:4}: turned by {first(row).turn:.1f}, {x - (u * cos(r) - v * sin(r)):+.2f} and {y - (u * sin(r) + v * cos(r)):+.2f} px from where the middle of its box puts it'
def down(page, a):
    row, second = page.find(a['code'] + '세로 AB 글'), page.find('둘째 줄')
    return 'not there' if not row or not second else f'{a["vert"]}: ' + ' '.join(f'{l.text}({l.x - a["box"]["x"]:.0f},{l.y - a["box"]["y"]:.0f},{l.turn:.0f})' for l in row[3:]) + ' | ' + ' '.join(f'{l.text}({l.x - a["box"]["x"]:.0f},{l.y - a["box"]["y"]:.0f})' for l in second)
def points(page, a):
    said = []
    for i in range(3):
        at = page.at; one, two = page.find(a['code'] + '첫째 줄'), page.find(a['code'] + '이어진 줄')
        if not one or not two: return 'not there'
        k = page.said.find(a['code'] + '첫째줄', at); mark = page.letters[at:k]
        said.append(f'mark {"".join(l.text for l in mark)!r} at {mark[0].x - a["box"]["x"]:.1f}, ' * bool(mark) + f'words at {one[0].x - a["box"]["x"]:.1f} and {two[0].x - a["box"]["x"]:.1f}, lines at {one[0].y - a["box"]["y"]:.1f} and {two[0].y - a["box"]["y"]:.1f}')
    return f'{a["bullet"]}: ' + '; '.join(said)
def table(page, a):
    lefts, said, size = [0, 300, 500, 700], [], 32
    for r, cells in enumerate([[(a['code'] + '느린빵', 0, 1, 'l'), ('120개', 1, 2, 'r'), ('3개', 2, 3, 'r')], [(a['code'] + '모퉁이', 0, 2, 'l'), ('18개', 2, 3, 'r')], [(a['code'] + '달빛', 0, 1, 'l'), ('340개', 1, 2, 'ctr'), ('52개', 2, 3, 'r')]]):
        for words, p, q, side in cells:
            row = page.find(words)
            if not row: said.append(f'{words} is not there'); continue
            left, right = first(row).x - a['box']['x'] - lefts[p] - 20, a['box']['x'] + lefts[q] - 20 - end(row)
            said.append(f'{words[-3:]} {left if side == "l" else right if side == "r" else left - right:+.1f} {first(row).y - a["box"]["y"] - (r * 80 + 16 + 48 - BELOW * size):+.1f}')
    return 'from its side and from its line, in px: ' + ', '.join(said)
def face(page, a):
    row = page.find(a['code'] + 'Hamburg 빵')
    if not row: return f'{a["face"]["typeface"]}: not there'
    return f'{a["face"]["typeface"]:28}{" bold" if a["face"].get("bold") else ""}{" italic" if a["face"].get("italic") else ""}: drawn by {"/".join(sorted({l.font for l in row}))}, stands {(first(row).y - a["box"]["y"] - 50) / a["size"] + BELOW:+.3f} em from the rule'

HOW = {'large': large, 'lead': lines, 'before': lines, 'raised lines': raised_lines, 'scripts': scripts, 'signs': signs, 'theme': theme, 'share': share, 'two sizes': sizes, 'raised': raised, 'apart': apart, 'look': look, 'turned': turned, 'down': down, 'points': points, 'table': table, 'face': face}
def answers(asks, pages):
    """A line for each thing asked, by its kind."""
    found, open_ = defaultdict(list), {}
    for a in asks:
        if a['ask'] not in HOW: continue
        page = open_.setdefault(a['page'], Page(pages[a['page'] - 1]))
        try: found[a['ask']].append(HOW[a['ask']](page, a))
        except Exception as problem: found[a['ask']].append(f'{a["code"]} FAILED {problem!r:.200}')
    return found

def held(runs, letters):
    """How far each run of a design lies from where the engine drew it, in px."""
    page, rows, lost = Page(letters), [], []
    for r in runs:
        got = page.find(r['text'])
        if not got: lost.append(r['text']); continue
        rows.append(dict(text=r['text'], x=first(got).x - r['x'], base=first(got).y - r['base'], end=end(got) + r['spacing'] - r['x'] - r['width'], width=r['width'], size=r['size'] * r['scale'], spacing=r['spacing'], asked=r['faces'], drew=sorted({l.font for l in got}), at=[round(r['x']), round(r['y'])]))
    return rows, lost
def written(lines, letters):
    """The same for the lines of the text boxes, which can be turned: how far each begins from where it should, along its way and across it, and how much longer it is. The room that LibreOffice puts between Hangul and Latin letters is not counted."""
    page, rows, lost = Page(letters), [], []
    for l in lines:
        got = page.find(l['text'])
        if not got: lost.append(l['text']); continue
        r = radians(l['turn']); dx, dy = first(got).x - l['x'], first(got).y - l['y']; last = got[-1]; t = radians(last.turn)
        far = (last.x + last.adv * cos(t) - first(got).x) * cos(r) + (last.y + last.adv * sin(t) - first(got).y) * sin(r)
        ahead = {'l': 0, 'ctr': l['gap'] / 2, 'r': l['gap']}[l['align']]
        rows.append(dict(text=l['text'], x=dx * cos(r) + dy * sin(r) + ahead, base=-dx * sin(r) + dy * cos(r), end=dx * cos(r) + dy * sin(r) + ahead + far + l['spacing'] - l['width'] - l['gap'], gap=l['gap'], width=l['width'], size=l['size'], spacing=l['spacing'], asked=l['faces'], drew=sorted({q.font for q in got}), at=[round(l['x']), round(l['y'])], turn=first(got).turn - l['turn']))
    return rows, lost
def middle(values): return median(values) if values else 0.0
def by_face(rows):
    groups, drew = defaultdict(list), defaultdict(Counter)
    for r in rows:
        key = ' + '.join(r['asked']); groups[key].append(r)
        for f in r['drew']: drew[key][f] += 1
    for key, all_ in sorted(groups.items(), key=lambda g: -len(g[1])):
        base, wide = [r['base'] / r['size'] for r in all_], [r['end'] / r['width'] * 100 for r in all_ if r['width'] > 4]
        worst = max(all_, key=lambda r: abs(r['base']) + abs(r['end']))
        yield f'{key[:60]:60} {len(all_):4} runs, baseline {middle(base):+.3f} em (from {min(base):+.3f} to {max(base):+.3f}), length {middle(wide):+.2f}% (from {min(wide, default=0):+.2f} to {max(wide, default=0):+.2f}); drawn by {", ".join(f"{f} {n}" for f, n in drew[key].most_common(3))}; worst {worst["text"][:20]!r} {worst["base"]:+.1f} {worst["end"]:+.1f} px'
