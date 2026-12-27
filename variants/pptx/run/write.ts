// Writes the words of every design as text boxes, the way a release will do it,
// and what LibreOffice should show of them: where each line begins, and which
// way it goes. A second file has the shapes too, in the order of the page, and
// beside it stands where each of them lies and what is still missing there. The
// pages are those that look.ts has left.
//   node run/write.ts OUT [names]
import { existsSync } from 'node:fs'
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { deck } from '../src/carry/slides/deck.ts'
import type { Fill } from '../src/carry/slides/fills.ts'
import { called } from '../src/carry/slides/looks.ts'
import { type Odd, SAYS } from '../src/carry/slides/odd.ts'
import { painted } from '../src/carry/slides/order.ts'
import { emu, growth, unitOf } from '../src/carry/slides/place.ts'
import { fillXml } from '../src/carry/slides/paints.ts'
import { type Laid, read, wayOf } from '../src/carry/slides/read.ts'
import { shapeXml } from '../src/carry/slides/shape.ts'
import { type Drawn, groundOf, outlineOf, pageGround } from '../src/carry/slides/shapes.ts'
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

/** The room that LibreOffice puts between Hangul and Latin letters: 0.24 em of the one before, instead of the spacing there. */
function gapsIn({ runs }: Text['paragraphs'][number]['lines'][number]): number {
  let room = 0, last: { readonly asian: boolean; readonly size: number; readonly spacing: number } | undefined
  for (const { words, size, spacing } of runs) for (const letter of words) {
    if (!/[\p{L}\p{N}]/u.test(letter)) continue
    const asian = isAsian(letter)
    if (last && last.asian !== asian) room += 0.24 * last.size - last.spacing
    last = { asian, size, spacing }
  }
  return room
}
/** Keeps all that the page told, so that it can be read again without a browser. A photograph in a style is cut short. */
function heard(sheet: Awaited<ReturnType<typeof draw>>) {
  const told: Record<string, unknown> = {}, LONG = 2000
  const kept = JSON.stringify, short = (all: unknown) => JSON.parse(kept(all, (_, v) => (typeof v === 'string' && v.length > LONG ? v.slice(0, 200) : v)))
  return { told, sheet: { ...sheet,
    run: async (work: (...input: never) => unknown, ...input: unknown[]) => { const found = await (sheet.run as any)(work, ...input); told[work.name] = found; return found },
    call: async (method: string, params?: any) => { const found = await sheet.call(method, params); if (method.endsWith('captureSnapshot')) told[method] = short(found); return found },
  } as typeof sheet }
}
/** One that is no colour, or half clear, is not looked for in the drawing. */
const colourOf = (fill: Fill | undefined) => (fill?.kind === 'plain' ? fill.paint : { colour: '000000', alpha: 0 })
const times: number[] = []
for (const name of (await readdir(out)).filter(n => existsSync(join(out, n, 'page.html')) && (!only || only.includes(n))).sort()) {
  const frame = readFrame((await readFile(join(designs, name, 'frames.txt'), 'utf8')).split(',')[0]!)!, sheet = await draw(browser, await readFile(join(out, name, 'page.html'), 'utf8'))
  try {
    await sheet.wants(frame)
    const { told, sheet: listening } = heard(sheet), began = performance.now(), page = await read(listening), seen = performance.now(), odd = new Map<Odd, Set<string>>(), tell = (why: Odd, what: string) => { odd.set(why, (odd.get(why) ?? new Set()).add(what)) }
    const runs = listed(page.root).filter(one => one.pieces.length), dresses = runs.map((one): Dress => ({ stack: stackOf(one.style('font-family')), weight: Number(one.style('font-weight')), italic: one.style('font-style') !== 'normal' })), faces = await facesFor(dresses, fonts, page.draws), opened = performance.now()
    const order = painted(page, one => one.askew), sheetBox = { x: 0, y: 0, width: frame.width, height: frame.height }, texts = order.flatMap(one => (one.what === 'words' ? textsOf(one, page, sheetBox, faces, tell) : [])), boxes = texts.flatMap(t => (t.kind === 'text' ? [t] : [])).filter(({ box, way }) => { const [a, b, c, d, e, f] = way, x = a * (box.x + box.width / 2) + c * (box.y + box.height / 2) + e, y = b * (box.x + box.width / 2) + d * (box.y + box.height / 2) + f; return x > 0 && y > 0 && x < frame.width && y < frame.height })
    const unit = unitOf(frame), file = deck({ title: name, width: emu(frame.width, unit), height: emu(frame.height, unit), lang: 'ko-KR', theme: plainTheme, slides: [{ name, draw: ties => ({ ground: tag('a:solidFill', {}, tag('a:srgbClr', { val: frame.dark ? '444444' : 'EEEEEE' })), shapes: boxes.map((text, i) => textXml(text, i + 2, { theme: plainTheme, unit, lang: 'ko-KR', ties, tell })) }) }] }), done = performance.now()
    await writeFile(join(out, name, 'words.pptx'), file)
    await writeFile(join(out, name, 'read.json'), JSON.stringify({ frame, told }))
    const lineOf = ({ way, align }: Text) => (line: Text['paragraphs'][number]['lines'][number]) => {
      const [a, b, c, d, e, f] = way, [, grown] = growth(way), used = line.runs.flatMap(({ words, latin, asian }) => [...words].filter(l => l.trim()).map(l => (isAsian(l) ? asian : latin)))
      for (const face of used) wantsFont(face)
      return { text: line.runs.map(run => run.words).join('').trim(), align, gap: gapsIn(line) * grown, ...colourOf(line.runs[0]!.look.fill), x: a * line.left + c * line.base + e, y: b * line.left + d * line.base + f, turn: (Math.atan2(b, a) * 180) / Math.PI, width: (line.right - line.left) * grown, size: Math.max(...line.runs.map(run => run.size)) * grown, spacing: (line.runs.at(-1)?.look.spacing ?? 0) * grown, faces: [...new Set(used.map(face => face.typeface))] }
    }
    // The whole slide, but for its pictures.
    const places: { kind: string; name: string; box: number[] }[] = []
    const placeOf = (kind: string, of: Laid, box: { x: number; y: number; width: number; height: number }, more = 0) => {
      const [a, b, c, d, e, f] = wayOf(of), at = [[0, 0], [1, 0], [0, 1], [1, 1]].map(([u = 0, v = 0]) => { const x = box.x - more + u * (box.width + 2 * more), y = box.y - more + v * (box.height + 2 * more); return [a * x + c * y + e, b * x + d * y + f] as const }), xs = at.map(p => p[0]), ys = at.map(p => p[1])
      places.push({ kind, name: called(of), box: [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)] })
    }
    const isText = (one: Drawn | Text): one is Text => one.kind === 'text', beginning = performance.now(), REACH = 80
    const whole = order.flatMap((one): readonly (Drawn | Text)[] => {
      if (one.what === 'ground') return groundOf(one.of, page, sheetBox, tell)
      if (one.what === 'outline') return outlineOf(one.of, page, sheetBox, tell)
      if (one.what === 'words') return textsOf(one, page, sheetBox, faces, tell)
      if (one.what !== 'page') placeOf('missing', one.of, one.of.box, 8)
      return []
    })
    for (const one of whole) if (!isText(one)) placeOf(one.kind === 'picture' ? 'missing' : one.line ? 'line' : one.shade ? 'shadow' : one.fill?.kind ?? 'nothing', one.of, one.kind === 'picture' ? one.of.box : one.area.box, one.kind === 'picture' && (one.part === 'shadow' || one.part === 'cast') ? REACH : 0)
    const ground = pageGround(page, sheetBox)
    if (!ground) placeOf('missing', page.root, sheetBox)
    const slide = deck({ title: name, width: emu(frame.width, unit), height: emu(frame.height, unit), lang: 'ko-KR', theme: plainTheme, slides: [{ name, draw: ties => { const paper = { theme: plainTheme, unit, lang: 'ko-KR', ties, tell }; return { ground: ground ? fillXml(plainTheme, ground) : tag('a:solidFill', {}, tag('a:srgbClr', { val: 'FF00FF' })), shapes: whole.flatMap((one, i) => (isText(one) ? [textXml(one, i + 2, paper)] : one.kind === 'shape' ? [shapeXml(one, i + 2, paper)] : [])) } } }] })
    await writeFile(join(out, name, 'whole.pptx'), slide)
    await writeFile(join(out, name, 'whole.json'), JSON.stringify({ width: frame.width, height: frame.height, places }))
    const shapesMs = Math.round(performance.now() - beginning)
    // One that begins with spaces does not begin with a letter.
    const lines = boxes.flatMap(text => text.paragraphs.flatMap(p => p.lines).filter(line => !/^\s/.test(line.runs[0]?.words ?? ' ')).map(lineOf(text)))
    await writeFile(join(out, name, 'words.json'), JSON.stringify({ width: frame.width, height: frame.height, lines }))
    times.push(done - began)
    const kinds = Object.entries(Object.groupBy(order, one => one.what)).map(([what, all]) => `${all?.length} ${what}`).join(', ')
    console.log(`${name.padEnd(24)} ${kinds}; ${boxes.length} boxes, ${lines.length} lines, ${boxes.reduce((n, t) => n + t.paragraphs.length, 0)} paragraphs, ${texts.filter(t => t.kind === 'picture').length} frozen; ms: read ${Math.round(seen - began)}, fonts ${Math.round(opened - seen)}, written ${Math.round(done - opened)}, whole ${shapesMs}; ${whole.filter(one => !isText(one) && one.kind === 'shape').length} shapes, ${places.filter(p => p.kind === 'missing').length} pictures missing`)
    for (const [why, what] of odd) console.log(`   ${SAYS[why][0]} ${why}: ${[...what].slice(0, 8).join(', ')}${what.size > 8 ? ` and ${what.size - 8} more` : ''}`)
  } catch (problem) { console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack?.split('\n').slice(0, 5).join(' | ') : String(problem)}`) } finally { await sheet.close() }
}
await writeFile(join(out, 'typefaces.json'), JSON.stringify(known, undefined, 1))
await browser.close()
