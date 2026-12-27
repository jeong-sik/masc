// Writes the words of every design as text boxes, the way a release will do it,
// and what LibreOffice should show of them: where each line begins, and which
// way it goes. The pages are those that look.ts has left.
//   node run/write.ts OUT [names]
import { existsSync } from 'node:fs'
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { deck } from '../src/carry/slides/deck.ts'
import { type Odd, SAYS } from '../src/carry/slides/odd.ts'
import { painted } from '../src/carry/slides/order.ts'
import { emu, growth, unitOf } from '../src/carry/slides/place.ts'
import { type Laid, read } from '../src/carry/slides/read.ts'
import { textXml } from '../src/carry/slides/text.ts'
import { type Dress, type Face, facesFor, isAsian, stackOf } from '../src/carry/slides/typefaces.ts'
import { type Text, textsOf } from '../src/carry/slides/words.ts'
import { tag } from '../src/carry/slides/xml.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { families } from '../src/faces.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts, styleFor } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { plainTheme } from './plain.ts'

const out = process.argv[2]!, only = process.argv[3]?.split(','), designs = join(import.meta.dirname, 'designs'), fonts = openFonts('/tmp/fonts'), browser = await startBrowser((await findBrowser(undefined))!)
const listed = (one: Laid): Laid[] => { const all = [one]; for (const each of all) all.push(...each.inside); return all }
const known = JSON.parse(await readFile(join(out, 'typefaces.json'), 'utf8')) as { typeface: string; bold: boolean; italic: boolean }[], kept = JSON.parse(await readFile('/tmp/fonts/fonts.json', 'utf8')) as Record<string, { weight: string; italic: boolean; file: string }[]>
/** A font that this names and look.ts did not has to be installed too. */
function wantsFont(face: Face) {
  const family = face.family === undefined ? undefined : families.get(face.family.toLowerCase())
  if (!family || known.some(k => k.typeface === face.typeface && k.bold === face.bold && k.italic === face.italic)) return
  const style = styleFor(family, face), file = kept[family.family]?.find(k => k.weight === style.weight && k.italic === style.italic)?.file
  if (file) { known.push({ ...face, varies: !!family.axes.wght, file } as (typeof known)[number]); console.log(`   one more font: ${face.typeface}${face.bold ? ' bold' : ''}${face.italic ? ' italic' : ''}`) }
}

const times: number[] = []
for (const name of (await readdir(out)).filter(n => existsSync(join(out, n, 'page.html')) && (!only || only.includes(n))).sort()) {
  const frame = readFrame((await readFile(join(designs, name, 'frames.txt'), 'utf8')).split(',')[0]!)!, sheet = await draw(browser, await readFile(join(out, name, 'page.html'), 'utf8'))
  try {
    await sheet.wants(frame)
    const began = performance.now(), page = await read(sheet), seen = performance.now(), odd = new Map<Odd, Set<string>>(), tell = (why: Odd, what: string) => { odd.set(why, (odd.get(why) ?? new Set()).add(what)) }
    const runs = listed(page.root).filter(one => one.pieces.length), dresses = runs.map((one): Dress => ({ stack: stackOf(one.style('font-family')), weight: Number(one.style('font-weight')), italic: one.style('font-style') !== 'normal' })), faces = await facesFor(dresses, fonts), opened = performance.now()
    const order = painted(page), texts = order.flatMap(one => (one.what === 'words' ? [textsOf(one, page, faces, tell)] : [])), boxes = texts.flatMap(t => (t === 'frozen' ? [] : t)).filter(({ box, way }) => { const [a, b, c, d, e, f] = way, x = a * (box.x + box.width / 2) + c * (box.y + box.height / 2) + e, y = b * (box.x + box.width / 2) + d * (box.y + box.height / 2) + f; return x > 0 && y > 0 && x < frame.width && y < frame.height })
    const unit = unitOf(frame), file = deck({ title: name, width: emu(frame.width, unit), height: emu(frame.height, unit), lang: 'ko-KR', theme: plainTheme, slides: [{ name, draw: ties => ({ ground: tag('a:solidFill', {}, tag('a:srgbClr', { val: frame.dark ? '444444' : 'EEEEEE' })), shapes: boxes.map((text, i) => textXml(text, i + 2, { theme: plainTheme, unit, lang: 'ko-KR', ties, tell })) }) }] }), done = performance.now()
    await writeFile(join(out, name, 'words.pptx'), file)
    const lineOf = ({ way }: Text) => (line: Text['paragraphs'][number]['lines'][number]) => {
      const [a, b, c, d, e, f] = way, [, grown] = growth(way), used = line.runs.flatMap(({ words, latin, asian }) => [...words].filter(l => l.trim()).map(l => (isAsian(l) ? asian : latin)))
      for (const face of used) wantsFont(face)
      return { text: line.runs.map(run => run.words).join('').trim(), x: a * line.left + c * line.base + e, y: b * line.left + d * line.base + f, turn: (Math.atan2(b, a) * 180) / Math.PI, width: (line.right - line.left) * grown, size: Math.max(...line.runs.map(run => run.size)) * grown, spacing: (line.runs.at(-1)?.look.spacing ?? 0) * grown, faces: [...new Set(used.map(face => face.typeface))] }
    }
    const lines = boxes.flatMap(text => text.paragraphs.flatMap(p => p.lines).map(lineOf(text)))
    await writeFile(join(out, name, 'words.json'), JSON.stringify({ width: frame.width, height: frame.height, lines }))
    times.push(done - began)
    const kinds = Object.entries(Object.groupBy(order, one => one.what)).map(([what, all]) => `${all?.length} ${what}`).join(', ')
    console.log(`${name.padEnd(24)} ${kinds}; ${boxes.length} boxes, ${lines.length} lines, ${boxes.reduce((n, t) => n + t.paragraphs.length, 0)} paragraphs, ${texts.filter(t => t === 'frozen').length} frozen; ms: read ${Math.round(seen - began)}, fonts ${Math.round(opened - seen)}, written ${Math.round(done - opened)}`)
    for (const [why, what] of odd) console.log(`   ${SAYS[why][0]} ${why}: ${[...what].slice(0, 8).join(', ')}${what.size > 8 ? ` and ${what.size - 8} more` : ''}`)
  } catch (problem) { console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack?.split('\n').slice(0, 5).join(' | ') : String(problem)}`) } finally { await sheet.close() }
}
await writeFile(join(out, 'typefaces.json'), JSON.stringify(known, undefined, 1))
await browser.close()
