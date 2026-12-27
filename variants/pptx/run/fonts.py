# Installs the fonts that a file of ours names: one weight each, under the name that the bare font has for it. A font
# that varies becomes a font of one weight with the letters of the run, as Google gives them to people.
#   python fonts.py FOLDER TYPEFACES.json OUT FILE...     (every letter in those files is kept)
import json, os, shutil, sys, time
from concurrent.futures import ProcessPoolExecutor
from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

folder, faces, out, *said = sys.argv[1:]

def install(job):
    n, face = job
    began, path, to = time.time(), os.path.join(folder, face['file']), os.path.join(out, f'{n:03d}.ttf')
    if not face['varies']:
        shutil.copy(path, to)
        return f'{face["typeface"]}: as it came'
    font, options = TTFont(path), subset.Options()
    options.layout_features, options.notdef_outline, options.name_IDs, options.hinting = ['*'], True, ['*'], False
    cut = subset.Subsetter(options); cut.populate(text=''.join(open(file, encoding='utf8').read() for file in said)); cut.subset(font)
    axes = {a.axisTag: a.defaultValue for a in font['fvar'].axes}; others = {t: v for t, v in axes.items() if t != 'wght'}
    instancer.instantiateVariableFont(font, {**axes, 'wght': face['weight']}, inplace=True)
    bold, italic, names = face['bold'], face['italic'], font['name']
    style = ' '.join(w for w, on in (('Bold', bold), ('Italic', italic)) if on) or 'Regular'
    names.names = [n for n in names.names if n.nameID not in (1, 2, 3, 4, 6, 16, 17, 21, 22, 25)]
    for i, words in ((1, face['typeface']), (2, style), (3, f'{face["typeface"]} {style} run'), (4, f'{face["typeface"]} {style}'), (6, f'{face["typeface"].replace(" ", "")}-{style.replace(" ", "")}')): names.setName(words, i, 3, 1, 0x409)
    font['OS/2'].usWeightClass = face['weight']
    font['OS/2'].fsSelection = font['OS/2'].fsSelection & ~0b1100001 | (32 if bold else 0) | (1 if italic else 0) | (0 if bold or italic else 64)
    font['head'].macStyle = (1 if bold else 0) | (2 if italic else 0)
    font.save(to)
    return f'{face["typeface"]} {style}: {face["weight"]} of {face["family"]}, {os.path.getsize(to) // 1024} KB in {time.time() - began:.1f} s' + (f', with {others}' if others else '')

if __name__ == '__main__':
    os.makedirs(out, exist_ok=True)
    with ProcessPoolExecutor(4) as pool:
        jobs = [pool.submit(install, job) for job in enumerate(json.load(open(faces)))]
        for job in jobs:
            try: print(job.result(), flush=True)
            except Exception as problem: print(f'FAILED {problem!r:.300}', flush=True)
