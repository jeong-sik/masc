// Draws every design with the engine's own hand and keeps what a slide would be
// written from: the snapshot of the page, what only the page knows, the fonts of
// its letters, and its picture. Then writes each run of letters as a text box of
// its own, where the snapshot has it, so that somebody can say how far
// LibreOffice puts them from there.
//   node run/look.ts OUT [names]
import { existsSync, mkdirSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { deck, KERNED } from '../src/carry/slides/deck.ts'
import { tag, text, type Xml } from '../src/carry/slides/xml.ts'
import type { Asset } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw, type Drawing, type Frame } from '../src/eyes/look.ts'
import { FAR, holdLeft, letGo } from '../src/eyes/side.ts'
import { families, type Family } from '../src/faces.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts, styleFor } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { levelled } from '../src/level.ts'
import { orderOf } from '../src/order.ts'
import { type Font, glyphOf } from '../src/sfnt.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'
import { plainTheme } from './plain.ts'

const out = process.argv[2]!, only = process.argv[3]?.split(',')
mkdirSync(out, { recursive: true })
const guarded = async <T>(what: string, work: () => Promise<T>, longest = 150_000): Promise<T | undefined> => {
  const late = new AbortController()
  try { return await Promise.race([work(), pause(longest, undefined, { signal: late.signal }).then(() => { throw new Error(`took more than ${longest / 1000} s`) })]) }
  catch (problem) { console.log(`FAILED ${what}: ${problem instanceof Error ? problem.stack?.split('\n').slice(0, 5).join(' | ') : String(problem)}`); return undefined } finally { late.abort() }
}

const browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts)
console.log(browser.product)

const assets = new Map<string, Asset>()
await guarded('assets', async () => {
  const page = await browser.open()
  const paint = (css: string) => page.run((style: string) => { document.documentElement.style.background = 'none'; document.body.style.cssText = `margin:0;width:640px;height:400px;${style}` }, css)
  await page.call('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } })
  const take = async (format: string) => Buffer.from(String((await page.call('Page.captureScreenshot', { format, quality: 90, clip: { x: 0, y: 0, width: 640, height: 400, scale: 1 } })).data), 'base64')
  await paint('background:radial-gradient(circle at 30% 30%,#fc3,transparent 40%),conic-gradient(from 40deg,#248,#3a6,#e33,#248)')
  assets.set('photo.jpg', { name: 'photo.jpg', type: 'image/jpeg', data: await take('jpeg') })
  await paint('background:linear-gradient(90deg,#248,transparent)')
  assets.set('fade.webp', { name: 'fade.webp', type: 'image/webp', data: await take('webp') })
  await page.close()
})

/** What the snapshot is asked for. A name that this browser does not know would refuse the whole question. */
const ASKED = [
  'display', 'position', 'float', 'z-index', 'visibility', 'opacity', 'overflow-x', 'overflow-y', 'overflow-clip-margin', 'clip', 'clip-path', 'mask-image', 'mask-border-source', '-webkit-mask-box-image-source', 'filter', 'backdrop-filter', 'mix-blend-mode', 'isolation', 'transform', 'transform-origin', 'transform-box', 'transform-style', 'rotate', 'scale', 'translate', 'perspective', 'backface-visibility', 'offset-path', 'zoom', 'box-sizing', 'contain', 'content-visibility', 'width', 'height',
  'background-color', 'background-image', 'background-size', 'background-position', 'background-position-x', 'background-position-y', 'background-repeat', 'background-origin', 'background-clip', 'background-attachment', 'background-blend-mode',
  ...['top', 'right', 'bottom', 'left'].flatMap(side => [`border-${side}-width`, `border-${side}-style`, `border-${side}-color`, `padding-${side}`]),
  'border-top-left-radius', 'border-top-right-radius', 'border-bottom-right-radius', 'border-bottom-left-radius', 'corner-top-left-shape', 'border-image-source', 'border-collapse', 'border-spacing', 'empty-cells', 'caption-side', 'table-layout',
  'box-shadow', 'outline-width', 'outline-style', 'outline-color', 'outline-offset',
  'color', 'font-family', 'font-size', 'font-weight', 'font-style', 'font-stretch', 'font-variant-caps', 'font-variant-numeric', 'font-variant-ligatures', 'font-variant-position', 'font-feature-settings', 'font-variation-settings', 'font-optical-sizing', 'font-kerning', 'font-synthesis-weight', 'font-size-adjust', 'letter-spacing', 'word-spacing', 'line-height', 'text-align', 'text-align-last', 'text-justify', 'text-indent', 'text-transform', 'text-wrap-mode', 'white-space-collapse', 'word-break', 'overflow-wrap', 'hyphens', 'tab-size', 'text-overflow', '-webkit-line-clamp', 'vertical-align', 'baseline-shift', 'direction', 'unicode-bidi', 'writing-mode', 'text-orientation', 'text-combine-upright',
  'text-decoration-line', 'text-decoration-style', 'text-decoration-color', 'text-decoration-thickness', 'text-underline-offset', 'text-underline-position', 'text-emphasis-style', 'text-shadow', '-webkit-text-stroke-width', '-webkit-text-stroke-color', '-webkit-text-fill-color', 'paint-order',
  'list-style-type', 'list-style-image', 'list-style-position', 'content', 'counter-increment',
  'object-fit', 'object-position', 'object-view-box', 'image-rendering', 'image-orientation', 'fill', 'fill-opacity', 'stroke', 'stroke-width', 'text-anchor', 'dominant-baseline', 'accent-color', 'appearance', 'color-scheme',
]
const STYLES = await (async () => {
  const page = await browser.open()
  try { const known = await page.run((names: readonly string[]) => names.filter(name => CSS.supports(name, 'inherit')), ASKED); console.log(`not known here: ${ASKED.filter(name => !known.includes(name)).join(', ') || 'none'}`); return known } finally { await page.close() }
})()

/** Numbers every element, tells how it is turned, and lays it flat. A box that is turned by nothing stays what it was for the order of painting. */
function layFlat() {
  const held: { nth: number; called: string; matrix: number[]; origin: string; flat: boolean; perspective: string; box: number[]; styles: string[] }[] = []
  document.head.appendChild(document.createElement('style')).textContent = '*, ::before, ::after { transition: none !important }'
  const all = [...document.querySelectorAll<HTMLElement | SVGElement>('*')]
  for (const [nth, e] of all.entries()) e.setAttribute('data-nth', String(nth))
  const was = all.map((e, nth) => {
    const s = getComputedStyle(e)
    if (e instanceof SVGElement && !(e instanceof SVGSVGElement && !(e.parentElement instanceof SVGElement))) return undefined
    if ([s.transform, s.rotate, s.scale, s.translate].every(way => way === 'none')) return undefined
    const m = new DOMMatrix(), size = [parseFloat(s.width) || 0, parseFloat(s.height) || 0]
    const lengths = s.translate === 'none' ? [] : s.translate.split(/\s+(?![^(]*\))/).map((l, i) => (l.endsWith('%') ? (parseFloat(l) * size[i]!) / 100 : parseFloat(l)))
    m.translateSelf(lengths[0] ?? 0, lengths[1] ?? 0, lengths[2] ?? 0)
    if (s.rotate !== 'none') { const p = s.rotate.split(/\s+/), deg = parseFloat(p.at(-1)!); if (p.length === 1) m.rotateSelf(deg); else if (p.length === 2) m.rotateAxisAngleSelf(p[0] === 'x' ? 1 : 0, p[0] === 'y' ? 1 : 0, p[0] === 'z' ? 1 : 0, deg); else m.rotateAxisAngleSelf(Number(p[0]), Number(p[1]), Number(p[2]), deg) }
    if (s.scale !== 'none') { const [x = 1, y = x, z = 1] = s.scale.split(/\s+/).map(Number); m.scaleSelf(x, y, z) }
    if (s.transform !== 'none') m.multiplySelf(new DOMMatrix(s.transform))
    const box = e.getBoundingClientRect()
    return { nth, called: `${e.localName}.${e.getAttribute('class') ?? ''}`, matrix: m.is2D ? [m.a, m.b, m.c, m.d, m.e, m.f] : [...m.toFloat64Array()], origin: s.transformOrigin, flat: m.is2D, perspective: e.parentElement ? getComputedStyle(e.parentElement).perspective : 'none', box: [box.x, box.y, box.width, box.height], styles: [s.transform, s.rotate, s.scale, s.translate] }
  })
  for (const one of was) if (one) {
    held.push(one)
    for (const [i, [name, still]] of ([['transform', 'matrix(1, 0, 0, 1, 0, 0)'], ['rotate', '0deg'], ['scale', '1'], ['translate', '0px']] as const).entries()) if (one.styles[i] !== 'none') all[one.nth]!.style.setProperty(name, still, 'important')
  }
  return held
}

/** What the snapshot does not have: the boxes of what stands in a line, the letters of drawings, and how large pictures are. */
function readBeside() {
  const of = (r: DOMRect) => [r.x, r.y, r.width, r.height], all = [...document.querySelectorAll<HTMLElement | SVGElement>('[data-nth]')], nth = (e: Element) => Number(e.getAttribute('data-nth'))
  const inline = all.flatMap(e => (getComputedStyle(e).display === 'inline' && !(e instanceof SVGElement) ? [{ nth: nth(e), rects: [...e.getClientRects()].map(of) }] : []))
  const letters = [...document.querySelectorAll<SVGTextElement>('text')].flatMap(e => {
    const count = e.getNumberOfChars(), m = e.getScreenCTM()
    if (!m) return []
    const at = (p: DOMPoint) => [p.x, p.y], each = Array.from({ length: count }, (_, i) => i)
    return [{ nth: nth(e), said: e.textContent, matrix: [m.a, m.b, m.c, m.d, m.e, m.f], starts: each.map(i => at(e.getStartPositionOfChar(i))), ends: each.map(i => at(e.getEndPositionOfChar(i))), turns: each.map(i => e.getRotationOfChar(i)) }]
  })
  const pictures = [...document.querySelectorAll('img')].map(e => ({ nth: nth(e), width: e.naturalWidth, height: e.naturalHeight, alt: e.getAttribute('alt'), begins: e.currentSrc.slice(0, 40) }))
  // The first and the last letter of each text, to hold the lines of the snapshot against.
  const range = document.createRange(), walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), texts: { nth: number; said: string; rects: number[][] }[] = []
  for (let node = walk.nextNode() as Text | null; node; node = walk.nextNode() as Text | null) if (node.data.trim() && node.parentElement?.checkVisibility() && !node.parentElement.closest('style, script, title')) { range.selectNodeContents(node); texts.push({ nth: nth(node.parentElement), said: node.data.slice(0, 200), rects: [...range.getClientRects()].map(of) }) }
  const called = all.map(e => `${e.localName}${e.id && `#${e.id}`}${[...e.classList].slice(0, 2).map(name => `.${name}`).join('')}`)
  return { inline, letters, pictures, texts, called, links: [...document.links].map(e => ({ nth: nth(e as HTMLElement), href: (e as HTMLAnchorElement).href, says: e.getAttribute('href') })), title: document.title, lang: document.documentElement.lang }
}

/** How high each font stands, in the words of a canvas. */
function heights(all: readonly string[]) {
  const pen = document.createElement('canvas').getContext('2d')!
  return all.map(font => { pen.font = font; const m = pen.measureText('가H'); return [m.fontBoundingBoxAscent, m.fontBoundingBoxDescent] })
}
/** Colours in sRGB, from 0 to 1, without what a canvas rounds. */
function inSrgb(all: readonly string[]) {
  const swatch = document.head.appendChild(document.createElement('i'))
  const found = all.map(colour => { swatch.style.color = ''; swatch.style.color = `color(from ${colour} srgb r g b / alpha)`; return getComputedStyle(swatch).color })
  swatch.remove()
  return found
}

interface Raw {
  readonly documents: readonly {
    readonly nodes: { readonly parentIndex: number[]; readonly nodeName: number[]; readonly attributes: number[][] }
    readonly layout: { readonly nodeIndex: number[]; readonly styles: number[][]; readonly bounds: number[][]; readonly text: number[] }
    readonly textBoxes: { readonly layoutIndex: number[]; readonly bounds: number[][]; readonly start: number[]; readonly length: number[] }
  }[]
  readonly strings: string[]
}

/** What an installed font is found by: its own names, which are not always those of Google Fonts. */
function namesOf({ bytes, tables }: Font): ReadonlyMap<number, string> {
  const at = tables.get('name')!, store = at + bytes.readUInt16BE(at + 4), WINDOWS = 3, ENGLISH = 0x409, found = new Map<number, string>()
  for (let row = at + 6, left = bytes.readUInt16BE(at + 2); left--; row += 12) {
    const [platform, , language, id, length, from] = Array.from({ length: 6 }, (_, i) => bytes.readUInt16BE(row + 2 * i)) as [number, number, number, number, number, number]
    if (platform === WINDOWS && language === ENGLISH) found.set(id, Buffer.from(bytes.subarray(store + from, store + from + length)).swap16().toString('utf16le'))
  }
  return found
}
const WEIGHTS: Readonly<Record<number, string>> = { 100: 'Thin', 200: 'ExtraLight', 300: 'Light', 500: 'Medium', 600: 'SemiBold', 800: 'ExtraBold', 900: 'Black' }
interface Face { readonly typeface: string; readonly bold: boolean; readonly italic: boolean; readonly family: string; readonly weight: number; readonly scale: number; readonly up: number; readonly down: number; readonly varies: boolean; readonly file: string }
const faces = new Map<string, Face>(), known = new Map<string, Promise<{ readonly font: Font; readonly face: Face } | undefined>>()

const kept = async (family: Family, style: { weight: string; italic: boolean }) => (JSON.parse(await readFile('/tmp/fonts/fonts.json', 'utf8')) as Record<string, { weight: string; italic: boolean; file: string }[]>)[family.family]!.find(k => k.weight === style.weight && k.italic === style.italic)!.file
/** The font of a family that is taken for this weight, and what it is called where it is installed. */
function fontFor(family: Family, wanted: number, italic: boolean) {
  const key = `${family.family}|${wanted}|${italic}`, before = known.get(key)
  if (before) return before
  const style = styleFor(family, { weight: wanted, italic }), one = (async () => {
    const font = await fonts.find(family, style)
    if (!font) return undefined
    const [low, high = low] = style.weight.split(' ').map(Number), drawn = Math.min(Math.max(wanted, low!), high!), names = namesOf(font), varies = font.tables.has('fvar')
    // Of two weights that are as near as each other the heavier one.
    const weight = varies ? [...family.weights].sort((a, b) => Math.abs(a - drawn) - Math.abs(b - drawn) || b - a)[0]! : drawn, own = names.get(16) ?? names.get(1)!, bold = varies ? weight === 700 : /Bold/.test(names.get(2)!) && !/(Semi|Extra)/.test(names.get(2)!)
    const hhea = font.tables.get('hhea')!, em = font.bytes.readUInt16BE(font.tables.get('head')! + 18)
    const face: Face = { typeface: varies ? (WEIGHTS[weight] ? `${own} ${WEIGHTS[weight]}` : own) : names.get(1)!, bold, italic, family: family.family, weight, scale: family.level ? levelled(family.level).scale : 1, up: font.bytes.readInt16BE(hhea + 4) / em, down: -font.bytes.readInt16BE(hhea + 6) / em, varies, file: await kept(family, style) }
    faces.set(`${face.typeface}|${bold}|${style.italic}`, { ...face, italic: style.italic })
    return { font, face }
  })()
  known.set(key, one)
  return one
}
const HANGUL = /[\u1100-\u11ff\u2e80-\u9fff\uac00-\ud7ff\uf900-\ufaff\ufe30-\ufe4f\uff00-\uffef]/

/** The font that draws a letter: the first of the list that has it. */
async function faceOf(letter: string, stack: readonly string[], wanted: number, italic: boolean): Promise<Face | undefined> {
  for (const name of stack) {
    const family = families.get(name.toLowerCase()), found = family && await fontFor(family, wanted, italic)
    if (found && glyphOf(found.font, letter)) return found.face
  }
  return undefined
}

const EMU = 6350, solid = (colour: string) => tag('a:solidFill', {}, tag('a:srgbClr', { val: colour }))
const hex = (srgb: string) => { const [r = 0, g = 0, b = 0] = (/\(srgb ([^)/]+)/.exec(srgb)?.[1] ?? '').split(' ').map(Number); return [r, g, b].map(n => Math.round(Math.min(1, Math.max(0, n)) * 255).toString(16).padStart(2, '0')).join('').toUpperCase() }
const px = (n: number) => Math.round(n * EMU)

interface Run { readonly text: string; readonly x: number; readonly y: number; readonly width: number; readonly height: number; readonly base: number; readonly size: number; readonly spacing: number; readonly colour: string; readonly faces: readonly (Face | undefined)[] }
/** One line of letters as a text box of its own, its baseline where LibreOffice is thought to put it. */
function boxOf(run: Run, id: number): Xml {
  const parts: { latin: Face | undefined; asian: Face | undefined; text: string }[] = []
  for (const [i, letter] of [...run.text].entries()) {
    const face = run.faces[i], asian = HANGUL.test(letter), last = parts.at(-1), key = asian ? 'asian' : 'latin'
    if (last && (last[key] === undefined || !face || last[key]!.typeface === face.typeface)) { last.text += letter; last[key] ??= face } else parts.push({ latin: asian ? undefined : face, asian: asian ? face : undefined, text: letter })
  }
  const first = run.faces.find(f => f) ?? { scale: 1, up: 0.9, down: 0.3 }, tall = run.size * first.scale, lead = Math.min(run.height, (first.up + first.down) * tall)
  // LibreOffice: the baseline of an exact line lies its height less a fifth of its largest letters below its top.
  const top = run.base - (lead - 0.2 * Math.max(...run.faces.map(f => (f ? run.size * f.scale : 0)), tall))
  const runs = parts.map(({ latin, asian, text: words }) => {
    const face = latin ?? asian, other = asian ?? latin
    return tag('a:r', {}, tag('a:rPr', { lang: 'ko-KR', sz: Math.round(run.size * (face?.scale ?? 1) * 50), b: face?.bold ? 1 : 0, i: face?.italic ? 1 : 0, kern: KERNED, spc: Math.round(run.spacing * 50) }, solid(run.colour), tag('a:latin', { typeface: face?.typeface ?? 'Noto Sans KR' }), tag('a:ea', { typeface: other?.typeface ?? 'Noto Sans KR' })), tag('a:t', {}, text(words)))
  })
  return tag('p:sp', {}, tag('p:nvSpPr', {}, tag('p:cNvPr', { id, name: `run ${id}` }), tag('p:cNvSpPr', { txBox: 1 }), tag('p:nvPr')),
    tag('p:spPr', {}, tag('a:xfrm', {}, tag('a:off', { x: px(run.x), y: px(top) }), tag('a:ext', { cx: px(run.width * 1.05 + 4), cy: px(lead) })), tag('a:prstGeom', { prst: 'rect' }), tag('a:noFill')),
    tag('p:txBody', {}, tag('a:bodyPr', { wrap: 'none', lIns: 0, tIns: 0, rIns: 0, bIns: 0 }), tag('a:lstStyle'), tag('a:p', {}, tag('a:pPr', {}, tag('a:lnSpc', {}, tag('a:spcPts', { val: Math.round(lead * 50) }))), ...runs)))
}

async function pictureOf(page: Drawing, { width, height }: Frame, scale: number): Promise<Buffer> {
  const left = await page.run(holdLeft, FAR), { data } = await page.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: left, y: 0, width, height, scale } })
  if (left) await page.run(letGo)
  return Buffer.from(String(data), 'base64')
}

const letters = new Set<string>(), PLAIN = ' !"#$%&\'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[]_abcdefghijklmnopqrstuvwxyz~·…—“”‘’가나다라마바사아자차카타파하밤새부푼빵을벽에굽는'
for (const letter of PLAIN) letters.add(letter)
const designs = join(import.meta.dirname, 'designs'), names = (await readdir(designs)).filter(n => existsSync(join(designs, n, 'page.html')) && (!only || only.includes(n))).sort()
for (const name of names) await guarded(name, async () => {
  const folder = join(designs, name), read = (file: string) => readFile(join(folder, file), 'utf8'), html = await read('page.html'), frame = readFrame((await read('frames.txt')).split(',')[0]!)!, times = [performance.now()], passed = () => { times.push(performance.now()) }
  const parts = existsSync(join(folder, 'parts')) ? await Promise.all((await readdir(join(folder, 'parts'))).map(async f => ({ name: f.replace(/\.html$/, ''), html: await read(join('parts', f)) }))) : []
  let foundation: Parameters<ReturnType<typeof openHand>['make']>[0]['foundation']
  if (existsSync(join(folder, 'foundation.txt'))) {
    const told = readFoundation(await read('foundation.txt'))
    if (!told.ok) throw new Error(told.problems.map(p => `line ${p.line}: ${p.why}`).join('; '))
    const order = orderOf(needs(told.value))
    if (order.kind !== 'ordered') throw new Error(`the foundation has no order: ${JSON.stringify(order)}`)
    const values = settle(told.value, order.names)
    if (!values.ok) throw new Error(values.problems.map(p => p.why).join('; '))
    foundation = { read: told.value, values: values.value }
  }
  await fetcher.bring(wantedBy([html, ...parts.map(p => p.html)], foundation?.values ?? new Map()))
  const made = await openHand(browser, fonts).make({ html, lang: 'ko', foundation, parts, assets, frames: [frame] }), to = (file: string) => join(out, name, file)
  await mkdir(join(out, name), { recursive: true })
  await writeFile(to('page.html'), made.page)
  passed()

  const page = await draw(browser, made.page), { width, height, dark } = frame
  try {
    await page.wants(frame)
    await writeFile(to('at1.png'), await pictureOf(page, frame, 1))
    passed()
    const turned = await page.run(layFlat)
    await page.settle()
    if (turned.length) await writeFile(to('flat.png'), await pictureOf(page, frame, 1))
    passed()
    await page.call('DOMSnapshot.enable')
    const raw = await page.call('DOMSnapshot.captureSnapshot', { computedStyles: STYLES, includePaintOrder: true }) as unknown as Raw
    passed()
    const beside = await page.run(readBeside), { strings, documents: [doc] } = raw, at = (i: number) => (i < 0 ? '' : strings[i] ?? ''), style = (layout: number, property: string) => at(doc!.layout.styles[layout]?.[STYLES.indexOf(property)] ?? -1)
    const fontOf = (layout: number) => [style(layout, 'font-style'), style(layout, 'font-weight'), style(layout, 'font-size'), style(layout, 'font-family')].join(' ')
    const used = [...new Set(doc!.textBoxes.layoutIndex.map(fontOf))], tall = new Map((await page.run(heights, used)).map((h, i) => [used[i]!, h] as const))
    const COLOUR = /(?:rgba?|oklch|oklab|lab|lch|color|hsla?|hwb|color-mix)\([^()]*(?:\([^()]*\)[^()]*)*\)/g, colours = [...new Set(doc!.layout.styles.flat().flatMap(i => at(i).match(COLOUR) ?? []))], srgb = new Map((await page.run(inSrgb, colours)).map((c, i) => [colours[i]!, c] as const))
    passed()
    // Which families a browser says that it drew an element with.
    await page.call('DOM.enable'); await page.call('CSS.enable')
    const { root } = await page.call('DOM.getDocument', { depth: 0 }) as { root: { nodeId: number } }, drew: Record<string, unknown> = {}
    const nthOf = (node: number) => { const list = doc!.nodes.attributes[node] ?? []; for (let i = 0; i < list.length; i += 2) if (at(list[i]!) === 'data-nth') return at(list[i + 1]!); return undefined }
    for (const nth of new Set(doc!.textBoxes.layoutIndex.map(i => nthOf(doc!.nodes.parentIndex[doc!.layout.nodeIndex[i]!] ?? -1)))) if (nth) {
      const { nodeId } = await page.call('DOM.querySelector', { nodeId: root.nodeId, selector: `[data-nth="${nth}"]` }) as { nodeId: number }
      drew[nth] = nodeId ? (await page.call('CSS.getPlatformFontsForNode', { nodeId })).fonts : []
    }
    // Long texts are fonts and pictures, which lie in page.html.
    const short = strings.map(s => (s.length > 4000 ? `${s.slice(0, 200)}… (${s.length} letters)` : s))
    await writeFile(to('snapshot.json'), JSON.stringify({ frame, styles: STYLES, raw: { ...raw, strings: short }, turned, beside, heights: Object.fromEntries(tall), colours: Object.fromEntries(srgb), drew }))

    const runs: Run[] = []
    for (const [i, layout] of doc!.textBoxes.layoutIndex.entries()) {
      const words = at(doc!.layout.text[layout]!).slice(doc!.textBoxes.start[i]!, doc!.textBoxes.start[i]! + doc!.textBoxes.length[i]!).replace(/\s/g, ' ').trimEnd(), [x = 0, y = 0, wide = 0, high = 0] = doc!.textBoxes.bounds[i]!, down = !style(layout, 'writing-mode').startsWith('horizontal')
      for (const letter of words) letters.add(letter)
      if (!words.trim() || down || x >= width || y >= height || x + wide <= 0 || y + high <= 0) continue
      const stack = style(layout, 'font-family').split(',').map(f => f.replace(/["']/g, '').trim()), weight = Number(style(layout, 'font-weight')), italic = style(layout, 'font-style') !== 'normal', [above = 0] = tall.get(fontOf(layout)) ?? []
      runs.push({ text: words, x, y, width: wide, height: high, base: y + above, size: parseFloat(style(layout, 'font-size')), spacing: parseFloat(style(layout, 'letter-spacing')) || 0, colour: hex(srgb.get(style(layout, 'color')) ?? ''), faces: await Promise.all([...words].map(letter => faceOf(letter, stack, weight, italic))) })
    }
    for (const { said } of beside.letters) for (const letter of said ?? '') letters.add(letter)
    const file = deck({ title: name, width: width * EMU, height: height * EMU, lang: 'ko-KR', theme: plainTheme, slides: [{ name, draw: () => ({ ground: solid(dark ? '444444' : 'EEEEEE'), shapes: runs.map((run, i) => boxOf(run, i + 2)) }) }] })
    await writeFile(to('runs.pptx'), file)
    await writeFile(to('runs.json'), JSON.stringify({ width, height, runs: runs.map(({ faces: all, ...run }) => ({ ...run, faces: [...new Set(all.map(f => f?.typeface ?? '?'))], scale: all.find(f => f)?.scale ?? 1 })) }))
    const [made0 = 0, drawn = 0, flat = 0, seen = 0, asked = 0] = times.slice(1).map((t, i) => Math.round(t - times[i]!))
    console.log(`${name.padEnd(24)} ${width}x${height}: ${doc!.nodes.nodeName.length} nodes, ${doc!.layout.nodeIndex.length} laid out, ${runs.length} runs of letters, ${turned.length} turned, ${beside.letters.length} texts in drawings, snapshot ${(JSON.stringify(raw).length / 1e6).toFixed(2)} MB; ms: made ${made0}, drawn ${drawn}, laid flat ${flat}, snapshot ${seen}, asked ${asked}`)
  } finally { await page.close() }
})
await writeFile(join(out, 'typefaces.json'), JSON.stringify([...faces.values()], undefined, 1))
await writeFile(join(out, 'letters.txt'), [...letters].sort().join(''))
await browser.close()
