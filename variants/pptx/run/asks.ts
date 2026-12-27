// Asks a program how it reads what a slide is written with: where a line
// stands, how letters are spaced, how soft a shadow is. A person opens
// ruler.pptx in PowerPoint and saves it as a PDF, which is then read like that
// of LibreOffice. All but its last two slides are in fonts that come with
// Office or with the machine. What was asked for lies beside it as ruler.json,
// in px of a slide of 1920x1080.
//   node run/asks.ts OUT [typefaces.json]
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { deck, KERNED, type Slide, type Ties } from '../src/carry/slides/deck.ts'
import type { Theme } from '../src/carry/slides/theme.ts'
import { tag, text, type Xml } from '../src/carry/slides/xml.ts'
import { png, shadeOf } from './paint.ts'
import { plainTheme } from './plain.ts'

const out = process.argv[2]!, listOfFaces = process.argv[3], EMU = 6350, px = (n: number) => Math.round(n * EMU), pt = (n: number) => Math.round(n * 50)
mkdirSync(out, { recursive: true })
interface Face { readonly typeface: string; /** What draws its Hangul, if that is another font. */ readonly asian?: string; readonly bold?: boolean; readonly italic?: boolean; readonly up: number; readonly down: number; readonly hangul?: boolean }
/** Five of ours, with the heights that their files have. */
const OURS: readonly Face[] = [{ typeface: 'Noto Sans KR', up: 1.16, down: 0.288, hangul: true }, { typeface: 'IBM Plex Sans KR', up: 1.085, down: 0.415, hangul: true }, { typeface: 'Black Han Sans', up: 0.79, down: 0.21, hangul: true }, { typeface: 'Dongle', up: 0.85, down: 0.598, hangul: true }, { typeface: 'Archivo', up: 0.878, down: 0.21 }]
/** And those that Windows and a Mac have both. The heights of the last one were not read from a file. */
const THEIRS: readonly Face[] = [{ typeface: 'Arial', up: 0.9053, down: 0.2119 }, { typeface: 'Times New Roman', up: 0.8911, down: 0.2163 }, { typeface: 'Georgia', up: 0.917, down: 0.2192 }, { typeface: 'Courier New', up: 0.8325, down: 0.3003 }, { typeface: 'Comic Sans MS', up: 1.1021, down: 0.2915 }, { typeface: 'Malgun Gothic', up: 1.0884, down: 0.2417, hangul: true }]
const HANGUL = THEIRS[5]!, FIRST: Face = { ...THEIRS[0]!, asian: HANGUL.typeface, hangul: true }

const solid = (colour: string, alpha = 100_000) => tag('a:solidFill', {}, tag('a:srgbClr', { val: colour }, alpha < 100_000 ? tag('a:alpha', { val: alpha }) : undefined))
type Say = Readonly<Record<string, string | number | undefined>>
interface Words { readonly words: string; readonly face?: Face; readonly size?: number; readonly says?: Say; readonly fill?: Xml; readonly more?: { readonly ln?: Xml; readonly effect?: Xml; readonly mark?: Xml } }
const run = ({ words, face = FIRST, size = 40, says = {}, fill = solid('112233'), more = {} }: Words) => tag('a:r', {},
  tag('a:rPr', { lang: 'ko-KR', sz: pt(size), b: face.bold ? 1 : 0, i: face.italic ? 1 : 0, kern: KERNED, ...says }, more.ln, fill, more.effect, more.mark, tag('a:latin', { typeface: face.typeface }), tag('a:ea', { typeface: face.asian ?? face.typeface })), tag('a:t', {}, text(words)))
const exact = (px: number | undefined, before = 0, says: Say = {}, ...more: readonly Xml[]) => tag('a:pPr', says, px === undefined ? undefined : tag('a:lnSpc', {}, tag('a:spcPts', { val: pt(px) })), before ? tag('a:spcBef', {}, tag('a:spcPts', { val: pt(before) })) : undefined, ...more)
const breakOf = (size: number, face = FIRST) => tag('a:br', {}, tag('a:rPr', { lang: 'ko-KR', sz: pt(size), kern: KERNED }, tag('a:latin', { typeface: face.typeface }), tag('a:ea', { typeface: face.asian ?? face.typeface })))
interface Box { readonly x: number; readonly y: number; readonly w: number; readonly h: number }
const at = ({ x, y, w, h }: Box, says: Say = {}) => tag('a:xfrm', says, tag('a:off', { x: px(x), y: px(y) }), tag('a:ext', { cx: px(w), cy: px(h) }))
const kindOf = (kind: string, ...adjusts: readonly number[]) => tag('a:prstGeom', { prst: kind }, tag('a:avLst', {}, ...adjusts.map((n, i) => tag('a:gd', { name: adjusts.length > 1 ? `adj${i + 1}` : 'adj', fmla: `val ${Math.round(n)}` }))))
const about = (id: number, name: string, says: Say = {}) => tag('p:nvSpPr', {}, tag('p:cNvPr', { id, name }), tag('p:cNvSpPr', says), tag('p:nvPr'))
const words = (id: number, box: Box, paragraphs: readonly Xml[], { body = {}, turned = {}, frame = false }: { readonly body?: Say; readonly turned?: Say; readonly frame?: boolean } = {}) => tag('p:sp', {}, about(id, `ask ${id}`, { txBox: 1 }),
  tag('p:spPr', {}, at(box, turned), kindOf('rect'), tag('a:noFill'), frame ? tag('a:ln', { w: px(0.5) }, solid('FF8800')) : undefined), tag('p:txBody', {}, tag('a:bodyPr', { wrap: 'none', lIns: 0, tIns: 0, rIns: 0, bIns: 0, ...body }), tag('a:lstStyle'), ...paragraphs))
const shape = (id: number, box: Box, geometry: Xml, ...look: readonly (Xml | undefined)[]) => tag('p:sp', {}, about(id, `ask ${id}`), tag('p:spPr', {}, at(box), geometry, ...look))
const pictured = (id: number, box: Box, tie: string, { crop, geometry = kindOf('rect'), clear, turned = {} }: { readonly crop?: Say; readonly geometry?: Xml; readonly clear?: number; readonly turned?: Say } = {}) => tag('p:pic', {},
  tag('p:nvPicPr', {}, tag('p:cNvPr', { id, name: `ask ${id}`, descr: 'four colours' }), tag('p:cNvPicPr', {}, tag('a:picLocks', { noChangeAspect: 1 })), tag('p:nvPr')),
  tag('p:blipFill', {}, tag('a:blip', { 'r:embed': tie }, clear === undefined ? undefined : tag('a:alphaModFix', { amt: clear })), crop && tag('a:srcRect', crop), tag('a:stretch', {}, tag('a:fillRect'))), tag('p:spPr', {}, at(box, turned), geometry))

interface Ask { readonly say: Record<string, unknown>; readonly draw: (id: number, box: Box, code: string, ties: Ties) => readonly Xml[] }
/** A file of questions. `sheet` lays those of one slide out in rows, and gives each a code that is found again in a PDF. */
function book() {
  const slides: Slide[] = [], asked: Record<string, unknown>[] = [], PLACES = 8
  return {
    add: (slide: Slide) => { slides.push(slide) },
    sheet(name: string, across: number, down: number, all: readonly Ask[], ground: (ties: Ties) => Xml = () => solid('FFFFFF')): void {
      const COLUMNS = Math.floor(1880 / across), page = slides.length + 1
      if (all.length > COLUMNS * Math.floor(1050 / down)) throw new Error(`${name} has ${all.length} of them, which is more than a slide holds`)
      slides.push({ name, draw: ties => ({ ground: ground(ties), shapes: all.flatMap(({ say, draw }, i) => {
        const box = { x: 30 + (i % COLUMNS) * across, y: 20 + Math.floor(i / COLUMNS) * down, w: across - 40, h: down - 30 }, code = `${page}${String.fromCharCode(97 + Math.floor(i / 26))}${String.fromCharCode(97 + (i % 26))}`
        asked.push({ page, code, ...say, box })
        return draw(i * PLACES + 2, box, code, ties)
      }) }) })
    },
    write(file: string): void {
      writeFileSync(join(out, `${file}.pptx`), deck({ title: file, width: px(1920), height: px(1080), lang: 'ko-KR', theme: rulerTheme, slides }))
      writeFileSync(join(out, `${file}.json`), JSON.stringify(asked, undefined, 1))
      console.log(`${file}: ${slides.length} slides with ${asked.length} things asked`)
    },
  }
}

/** One font for titles and another for the text, so that a PDF tells them apart. */
const rulerTheme: Theme = { ...plainTheme, title: { faces: { latin: 'Georgia', asian: 'Malgun Gothic' }, size: 4000 }, text: { faces: { latin: 'Courier New', asian: 'Malgun Gothic' }, size: 1800 } }
const ruler = book(), LEADS = [0.9, 1, 1.16, 1.4, 1.6, 2], SIZE = 40
const lineOf = (id: number, x: number, y: number, w: number, colour: string) => shape(id, { x, y, w, h: 0.75 }, kindOf('rect'), solid(colour))
/** Red where LibreOffice puts the baseline of a line that is `L` high, and blue where ONLYOFFICE has it for PowerPoint, if that is elsewhere. */
const guides = (id: number, { x, y }: Box, { up, down }: Face, own: number, step: number, count: number, size = SIZE, wide = 210) => Array.from({ length: count }, (_, i) => i).flatMap(i => {
  const red = (own - 0.2) * size, blue = Math.max(0.75 * own, Math.min(up, own - down)) * size, top = y + i * step * size
  return [lineOf(id + 2 * i, x - 8, top + red, wide, 'FF2222'), ...(Math.abs(red - blue) > 0.25 ? [lineOf(id + 2 * i + 1, x - 8, top + blue, wide, '2255FF')] : [])]
})
/** Three lines, or two where a third would stand among the letters of what is asked below. */
const said = (face: Face, L = 1) => { const ROOM = 172, all = ['H1', face.hangul ? '빵2' : 'E2', 'p3']; return L * SIZE * all.length > ROOM ? all.slice(0, 2) : all }
/** The lines of one paragraph, broken by hand. */
const lead = (face: Face, L: number): Ask => ({ say: { ask: 'lead', face, L, size: SIZE, lines: said(face, L) }, draw: (id, box, code) => [...guides(id + 1, box, face, L, L, said(face, L).length),
  words(id, box, [tag('a:p', {}, exact(L * SIZE), ...said(face, L).flatMap((w, i) => [...(i ? [breakOf(SIZE, face)] : []), run({ words: code + w, face, size: SIZE })]))])] })
/** A line for each paragraph: as high as the font at most, and the rest before it. `first` has room before its first line too, which LibreOffice leaves out. */
const before = (face: Face, L: number, first: boolean): Ask => { const own = Math.min(L, face.up + face.down), rest = L - own; return { say: { ask: 'before', face, L, size: SIZE, first, lines: said(face, L) }, draw: (id, box, code) => [...guides(id + 1, box, face, own, L, said(face, L).length),
  words(id, box, said(face, L).map((w, i) => tag('a:p', {}, exact(own * SIZE, i || first ? rest * SIZE : 0), run({ words: code + w, face, size: SIZE }))))] } }
/** Two lines that are large enough to be read by eye. */
const large = (face: Face, L: number): Ask => { const size = 84; return { say: { ask: 'large', face, L, size }, draw: (id, box, code) => { const inside = { ...box, y: box.y + 24 }; return [...guides(id + 1, inside, face, L, L, 2, size, 560),
  words(id, inside, [tag('a:p', {}, exact(L * size), run({ words: `${code}Hx`, face, size }), breakOf(size, face), run({ words: `${code}Eg`, face, size }))]),
  words(id + 6, { ...box, h: 20 }, [tag('a:p', {}, exact(20), run({ words: `${face.typeface}, line ${L}`, size: 15, fill: solid('888888') }))])] } } }

const NOTE = [
  '이 파일은 PowerPoint 가 글자와 그림자를 어디에 그리는지 재는 자입니다. 고칠 것은 없습니다.',
  '1. PowerPoint 로 엽니다. 파일을 복구하겠느냐고 물으면 그 화면을 찍어 주세요.', '2. 그대로 PDF 로 저장합니다.', '3. 그 PDF 와 PowerPoint 의 버전을 보내 주세요. Windows 인지 Mac 인지도 적어 주세요.',
  '2쪽의 빨간 줄과 파란 줄: 글자가 어느 줄 위에 서 있는지가 가장 궁금합니다.', '마지막 두 쪽은 fonts.google.com 의 글꼴 다섯 개가 있어야 맞습니다. 없으면 그대로 두셔도 됩니다.', '(Noto Sans KR, IBM Plex Sans KR, Black Han Sans, Dongle, Archivo)',
]
ruler.add({ name: 'read me', draw: () => ({ ground: solid('FFFFFF'), shapes: [words(2, { x: 80, y: 80, w: 1760, h: 900 }, NOTE.map(line => tag('a:p', {}, exact(80), run({ words: line, size: 32 }))), { body: { wrap: 'square' } })] }) })
ruler.sheet('which line the letters stand on', 620, 345, [THEIRS[3]!, THEIRS[4]!, THEIRS[0]!].flatMap(face => [1, 1.4, 1.8].map(L => large(face, L))))
ruler.sheet('exact lines', 300, 170, THEIRS.flatMap(face => LEADS.map(L => lead(face, L))))
ruler.sheet('room before', 300, 170, THEIRS.flatMap(face => [1, 1.4, 1.8, 2.2].flatMap(L => (L > 1.5 ? [false, true] : [false]).map(first => before(face, L, first)))))
/** Lines as high as the font has them, by share, and in two sizes. */
ruler.sheet('other lines', 460, 200, [
  ...THEIRS.flatMap(face => [undefined, 90].map((share): Ask => ({ say: { ask: 'share', face, share, size: SIZE }, draw: (id, box, code) => [words(id, box, said(face).slice(0, 2).map(w => tag('a:p', {}, tag('a:pPr', {}, share ? tag('a:lnSpc', {}, tag('a:spcPct', { val: share * 1000 })) : undefined), run({ words: code + w, face, size: SIZE }))))] }))),
  ...[[24, 60], [60, 24]].map(([a = 0, b = 0]): Ask => ({ say: { ask: 'two sizes', face: FIRST, sizes: [a, b], L: 70 }, draw: (id, box, code) => [words(id, box, [tag('a:p', {}, exact(70), run({ words: `${code}H`, size: a }), run({ words: `${code}빵`, size: b }))])] })),
  ...([[30_000, SIZE], [-25_000, SIZE], [46_000, SIZE], [16_000, 64]] as const).map(([baseline, own]): Ask => ({ say: { ask: 'raised', face: FIRST, size: SIZE, own, baseline }, draw: (id, box, code) => [words(id, box, [tag('a:p', {}, exact(60), run({ words: `${code}H`, size: SIZE }), run({ words: `${code}2`, size: own, says: { baseline } }))])] })),
  // Whether raised letters push their line, or the next one.
  { say: { ask: 'raised lines', size: SIZE, L: 48 }, draw: (id, box, code) => [words(id, box, [tag('a:p', {}, exact(48), run({ words: `${code}H1` }), breakOf(SIZE), run({ words: `${code}H2` }), run({ words: '3', says: { baseline: 46_000 } }), breakOf(SIZE), run({ words: `${code}H4` }), run({ words: '5', says: { baseline: -20_000 } }))])] },
])
/** How far apart letters of two scripts are, and which of its two fonts a text takes for a sign. */
const MIXED: Face = { ...THEIRS[3]!, asian: HANGUL.typeface }, SIGNS = ['“', '”', '‘', '’', '…', '·', '—', '①', '→', '×', '°', '℃', '※'], around = (letter: string, next: string) => SIGNS.map((sign, i) => `${i % 2 ? next : letter}${sign}`).join('') + letter
const inTheme = (place: 'mj' | 'mn'): Face => ({ ...FIRST, typeface: `+${place}-lt`, asian: `+${place}-ea` })
ruler.sheet('scripts and signs', 940, 130, [
  ...[0, 4].map((gap): Ask => ({ say: { ask: 'scripts', gap, size: 48 }, draw: (id, box, code) => [words(id, box, [tag('a:p', {}, exact(70), run({ words: `${code}빵빵aa빵빵11빵빵`, face: HANGUL, size: 48, says: { spc: pt(gap) } }))])] })),
  ...([['Latin', 'a', 'b'], ['Hangul', '가', '빵']] as const).map(([beside, one, next]): Ask => ({ say: { ask: 'signs', beside, latin: MIXED.typeface, asian: MIXED.asian, words: around(one, next) }, draw: (id, box, code) => [words(id, box, [tag('a:p', {}, exact(60), run({ words: code + around(one, next), face: MIXED, size: 40 }))])] })),
  // The fonts of the theme by their place, and whether a title stands where any other box would.
  ...([['mj', 'title'], ['mn', 'text']] as const).map(([place, voice]): Ask => ({ say: { ask: 'theme', voice, faces: rulerTheme[voice].faces, L: 60, size: 40 }, draw: (id, box, code) => [words(id, box, [tag('a:p', {}, exact(60), run({ words: `${code}Hamburg 빵`, face: inTheme(place) }))])] })),
  { say: { ask: 'theme', voice: 'title', faces: rulerTheme.title.faces, L: 60, size: 40, place: 'the place of a title' }, draw: (id, box, code) => [tag('p:sp', {}, tag('p:nvSpPr', {}, tag('p:cNvPr', { id, name: 'title' }), tag('p:cNvSpPr'), tag('p:nvPr', {}, tag('p:ph', { type: 'title' }))),
    tag('p:spPr', {}, at(box), kindOf('rect'), tag('a:noFill')), tag('p:txBody', {}, tag('a:bodyPr', { wrap: 'none', lIns: 0, tIns: 0, rIns: 0, bIns: 0, anchor: 't' }), tag('a:lstStyle'), tag('a:p', {}, exact(60), run({ words: `${code}Hamburg 빵`, face: inTheme('mj') }))))] },
])
/** Letters set apart, on each side, in a box that is wide enough and in one that is not. The box is drawn. */
ruler.sheet('letters apart', 460, 90, (['l', 'ctr', 'r'] as const).flatMap(side => [0, 4, -2].flatMap(gap => [380, 120].map((w): Ask => ({ say: { ask: 'apart', side, gap, w, size: 36, face: FIRST }, draw: (id, box, code) => [words(id, { ...box, w }, [tag('a:p', {}, exact(48, 0, { algn: side }), run({ words: `${code}AVATAR 느린빵`, size: 36, says: { spc: pt(gap) } }))], { frame: true })] })))))
const across = (...stops: readonly (readonly [number, string, number?])[]) => tag('a:gradFill', { rotWithShape: 1 }, tag('a:gsLst', {}, ...stops.map(([pos, colour, alpha = 100_000]) => tag('a:gs', { pos: pos * 1000 }, tag('a:srgbClr', { val: colour }, alpha < 100_000 ? tag('a:alpha', { val: alpha }) : undefined)))), tag('a:lin', { ang: 0, scaled: 0 }))
const downwards = (...colours: readonly string[]) => tag('a:gradFill', { rotWithShape: 1 }, tag('a:gsLst', {}, ...colours.map((colour, i) => tag('a:gs', { pos: Math.round((i / (colours.length - 1)) * 100_000) }, tag('a:srgbClr', { val: colour })))), tag('a:lin', { ang: 5_400_000, scaled: 0 }))
const cast = (blur: number, away: number, degrees: number, colour: string, alpha: number) => tag('a:effectLst', {}, tag('a:outerShdw', { blurRad: px(blur), dist: px(away), dir: Math.round(degrees * 60_000), algn: 'ctr', rotWithShape: 0 }, tag('a:srgbClr', { val: colour }, tag('a:alpha', { val: alpha }))))
const LOOKS: readonly (readonly [string, Omit<Words, 'words'>])[] = [
  ['marked', { more: { mark: tag('a:highlight', {}, tag('a:srgbClr', { val: 'FFE27A' })) } }], ['underlined', { says: { u: 'sng' } }], ['struck', { says: { strike: 'sngStrike' } }], ['gradient', { fill: across([0, 'CC0033'], [100, '0066CC']) }],
  ['outlined', { more: { ln: tag('a:ln', { w: px(2) }, solid('CC0033')) }, fill: solid('FFFFFF') }], ['shadow', { more: { effect: cast(0, 4, 45, 'FFCC33', 100_000) } }], ['soft shadow', { more: { effect: cast(10, 4, 90, '000000', 50_000) } }], ['half there', { fill: solid('112233', 50_000) }], ['not kerned', { says: { kern: 0 } }], ['no word of kerning', { says: { kern: undefined } }],
]
ruler.sheet('looks of letters', 460, 120, LOOKS.map(([look, how]): Ask => ({ say: { ask: 'look', look }, draw: (id, box, code) => [words(id, box, [tag('a:p', {}, exact(70), run({ ...how, words: `${code}AVATAR 빵`, size: 52 }))])] })))
/** Turned boxes, and letters that run down. */
ruler.sheet('turned', 460, 330, [
  ...[0, -8, 90].map((degrees): Ask => ({ say: { ask: 'turned', degrees }, draw: (id, box, code) => [words(id, { x: box.x + 60, y: box.y + 80, w: 260, h: 110 }, [tag('a:p', {}, exact(50), run({ words: `${code}기운 말`, size: 40 }))], { turned: { rot: Math.round(((degrees + 360) % 360) * 60_000) }, frame: true })] })),
  ...['eaVert', 'vert', 'vert270'].map((vert): Ask => ({ say: { ask: 'down', vert }, draw: (id, box, code) => [words(id, { ...box, w: 160 }, [tag('a:p', {}, exact(50), run({ words: `${code}세로 AB 글`, size: 36 })), tag('a:p', {}, exact(50), run({ words: '둘째 줄', size: 36 }))], { body: { vert }, frame: true })] })),
])
/** A box with nothing but a black shadow around it, and beside it a picture of what a browser makes of the same blur. */
ruler.sheet('shadows', 900, 340, [8, 16, 32, 64, 100].map((blur): Ask => ({ say: { ask: 'shadow', blur, inner: { x: 110, y: 85, w: 200, h: 140 }, beside: 430 }, draw: (id, { x, y }, _code, ties) => {
  const W = 200, H = 140, LEFT = 110, TOP = 85, wide = W + 2 * LEFT, high = H + 2 * TOP - 1, shade = shadeOf(blur, W, H)
  const seen = png(wide * 2, high * 2, (a, b) => { const u = a / 2 - LEFT, v = b / 2 - TOP; return u > 0 && u < W && v > 0 && v < H ? [0x33, 0x77, 0xcc, 255] : [0, 0, 0, 255 * shade(u, v)] })
  return [shape(id, { x: x + LEFT, y: y + TOP, w: W, h: H }, kindOf('rect'), solid('3377CC'), cast(blur, 0, 0, '000000', 100_000)), pictured(id + 1, { x: x + 430, y, w: wide, h: high }, ties.picture({ data: seen, type: 'png' }))]
} })))
const corner = (w: number, h: number, [a, b, c, d]: readonly [number, number, number, number]) => {
  const p = (x: number, y: number) => tag('a:pt', { x: px(x), y: px(y) }), QUARTER = 5_400_000, arc = (r: number, from: number) => (r ? tag('a:arcTo', { wR: px(r), hR: px(r), stAng: from * QUARTER, swAng: QUARTER }) : undefined), to = (x: number, y: number) => tag('a:lnTo', {}, p(x, y))
  return tag('a:custGeom', {}, tag('a:avLst'), tag('a:gdLst'), tag('a:ahLst'), tag('a:cxnLst'), tag('a:rect', { l: 0, t: 0, r: 'r', b: 'b' }), tag('a:pathLst', {}, tag('a:path', { w: px(w), h: px(h) }, tag('a:moveTo', {}, p(0, a)), arc(a, 2), to(w - b, 0), arc(b, 3), to(w, h - c), arc(c, 0), to(d, h), arc(d, 1), tag('a:close'))))
}
const line = (w: number, colour: string, ...more: readonly Xml[]) => tag('a:ln', { w: px(w) }, solid(colour), ...more), empty = tag('a:noFill')
const KINDS: readonly (readonly [string, (w: number, h: number) => readonly Xml[]])[] = [
  ['corners alike', (_w, h) => [kindOf('roundRect', (24 / h) * 100_000), solid('9AB8DC'), line(3, '224488')]], ['corners apart', (w, h) => [corner(w, h, [30, 0, 30, 8]), solid('9AB8DC'), line(3, '224488')]], ['oval', () => [kindOf('ellipse'), solid('9AB8DC')]],
  ['half there', () => [kindOf('rect'), solid('CC0033', 40_000), tag('a:ln', { w: px(6) }, solid('224488', 50_000))]], ['across', () => [kindOf('rect'), across([0, 'CC0033'], [20, 'CC0033'], [20, 'FFCC33'], [60, 'FFCC33'], [100, '0066CC'])]], ['fades', () => [kindOf('rect'), across([0, 'CC0033', 0], [100, 'CC0033'])]],
  ['down', () => [kindOf('rect'), downwards('CC0033', 'FFFFFF', '0066CC')]], ['dashes', () => [kindOf('rect'), empty, line(3, '224488', tag('a:prstDash', { val: 'dash' }))]],
  ['dots', () => [kindOf('rect'), empty, tag('a:ln', { w: px(4), cap: 'rnd' }, solid('224488'), tag('a:custDash', {}, tag('a:ds', { d: 1000, sp: 200_000 })))]], ['mitred', () => [kindOf('rect'), empty, line(10, '224488', tag('a:miter', { lim: 800_000 }))]],
]
ruler.sheet('shapes', 300, 220, KINDS.map(([kind, how]): Ask => ({ say: { ask: 'shape', kind }, draw: (id, box) => { const [geometry, ...look] = how(200, 130); return [shape(id, { ...box, w: 200, h: 130 }, geometry!, ...look)] } })), () => downwards('FFFFFF', 'DDE6F0'))
/** A gradient at an angle, and beside it a picture of what a browser makes of the same one: its line is as long as the box is in that direction, so that the first and the last colour lie in two corners. */
const BLEND: readonly (readonly [number, readonly [number, number, number]])[] = [[0, [204, 0, 51]], [25, [204, 0, 51]], [25, [255, 204, 51]], [100, [0, 102, 204]]]
const blended = (angle: number, w: number, h: number) => png(w * 2, h * 2, (a, b) => {
  const turn = (angle * Math.PI) / 180, [c, d] = [Math.cos(turn), Math.sin(turn)], along = 100 * (((a / 2 - w / 2) * c + (b / 2 - h / 2) * d) / (Math.abs(w * c) + Math.abs(h * d)) + 0.5), above = BLEND.findIndex(([at]) => at > along), next = above < 0 ? BLEND.length - 1 : Math.max(1, above), [from, to] = [BLEND[next - 1]!, BLEND[next]!], t = (along - from[0]) / (to[0] - from[0] || 1)
  const [red = 0, green = 0, blue = 0] = from[1].map((v, i) => v + (to[1][i]! - v) * t)
  return [red, green, blue, 255]
})
ruler.sheet('gradients', 900, 340, ([[45, 380, 130], [135, 380, 130], [30, 380, 260], [330, 380, 130], [200, 200, 260]] as const).map(([angle, w, h]): Ask => ({ say: { ask: 'gradient', angle, w, h, beside: 430 }, draw: (id, box, _code, ties) => [
  shape(id, { ...box, w, h }, kindOf('rect'), tag('a:gradFill', { rotWithShape: 1 }, tag('a:gsLst', {}, ...BLEND.map(([pos, colour]) => tag('a:gs', { pos: pos * 1000 }, tag('a:srgbClr', { val: Buffer.from(colour).toString('hex').toUpperCase() })))), tag('a:lin', { ang: angle * 60_000, scaled: 0 }))),
  pictured(id + 1, { ...box, x: box.x + 430, w, h }, ties.picture({ data: blended(angle, w, h), type: 'png' })),
] })))
const four = png(240, 160, (x, y) => (Math.abs(x - 120) < 3 || Math.abs(y - 80) < 3 ? [255, 255, 255, 255] : x < 120 ? (y < 80 ? [204, 0, 51, 255] : [255, 204, 51, 255]) : y < 80 ? [0, 102, 204, 255] : [40, 160, 90, 255]))
const VIEWS: readonly (readonly [string, Parameters<typeof pictured>[3]])[] = [['whole', {}], ['cropped', { crop: { l: 25_000, t: 10_000, r: 15_000, b: 0 } }], ['round corners', { geometry: kindOf('roundRect', 20_000) }], ['oval', { geometry: kindOf('ellipse') }], ['half there', { clear: 50_000 }], ['turned', { turned: { rot: 21_120_000 } }]]
const paper = png(480, 270, (x, y) => { const v = 236 + 10 * Math.sin(x / 9) * Math.sin(y / 9); return [v, v, v - 8, 255] })
ruler.sheet('pictures', 460, 330, VIEWS.map(([view, how]): Ask => ({ say: { ask: 'picture', view }, draw: (id, box, _code, ties) => [pictured(id, { x: box.x + 40, y: box.y + 40, w: 300, h: 200 }, ties.picture({ data: four, type: 'png' }), how)] })), ties => tag('a:blipFill', { dpi: 0, rotWithShape: 1 }, tag('a:blip', { 'r:embed': ties.picture({ data: paper, type: 'png' }) }), tag('a:srcRect'), tag('a:stretch', {}, tag('a:fillRect'))))
/** Points of a list, and a table. */
const point = (i: number, code: string, bullet: Xml) => tag('a:p', {}, tag('a:pPr', { marL: px(44), indent: px(-44) }, tag('a:lnSpc', {}, tag('a:spcPts', { val: pt(50) })), i ? tag('a:spcBef', {}, tag('a:spcPts', { val: pt(10) })) : undefined, tag('a:buClr', {}, tag('a:srgbClr', { val: 'CC0033' })), bullet), run({ words: `${code}첫째 줄`, size: 34 }), breakOf(34), run({ words: `${code}이어진 줄`, size: 34 }))
const none = (name: string) => tag(`a:${name}`, { w: 0 }, empty)
const cell = (w: string, says: Say = {}, side: 'l' | 'r' | 'ctr' = 'l', ground?: string) => tag('a:tc', says, tag('a:txBody', {}, tag('a:bodyPr'), tag('a:lstStyle'), tag('a:p', {}, exact(48, 0, { algn: side }), ...(w ? [run({ words: w, size: 32 })] : []))), tag('a:tcPr', { marL: px(20), marR: px(20), marT: px(16), marB: px(16) }, none('lnL'), none('lnR'), none('lnT'), tag('a:lnB', { w: px(2) }, solid('888888')), ground ? solid(ground) : empty))
const row = (...cells: readonly Xml[]) => tag('a:tr', { h: px(80) }, ...cells), WIDTHS = [300, 200, 200]
const table = (code: string) => tag('a:tbl', {}, tag('a:tblPr'), tag('a:tblGrid', {}, ...WIDTHS.map(w => tag('a:gridCol', { w: px(w) }))),
  row(cell(`${code}느린빵`), cell('120개', {}, 'r', 'FBE6B4'), cell('3개', {}, 'r')), row(cell(`${code}모퉁이`, { gridSpan: 2 }), cell('', { hMerge: 1 }), cell('18개', {}, 'r')), row(cell(`${code}달빛`), cell('340개', {}, 'ctr'), cell('52개', {}, 'r')))
ruler.sheet('lists and tables', 900, 480, [
  ...([['disc', tag('a:buChar', { char: '•' })], ['numbers', tag('a:buAutoNum', { type: 'arabicPeriod' })]] as const).map(([bullet, mark]): Ask => ({ say: { ask: 'points', bullet }, draw: (id, box, code) => [words(id, box, [0, 1, 2].map(i => point(i, code, mark)))] })),
  { say: { ask: 'table', columns: WIDTHS, rows: [80, 80, 80] }, draw: (id, box, code) => [tag('p:graphicFrame', {}, tag('p:nvGraphicFramePr', {}, tag('p:cNvPr', { id, name: 'table' }), tag('p:cNvGraphicFramePr', {}, tag('a:graphicFrameLocks', { noGrp: 1 })), tag('p:nvPr')), tag('p:xfrm', {}, tag('a:off', { x: px(box.x), y: px(box.y) }), tag('a:ext', { cx: px(700), cy: px(240) })),
    tag('a:graphic', {}, tag('a:graphicData', { uri: 'http://schemas.openxmlformats.org/drawingml/2006/table' }, table(code))))] },
])
// And ours, which have to be installed.
ruler.sheet('exact lines in our fonts', 300, 170, OURS.flatMap(face => LEADS.map(L => lead(face, L))))
ruler.sheet('room before in our fonts', 300, 170, OURS.flatMap(face => [1, 1.4, 1.8, 2.2].flatMap(L => (L > 1.5 ? [false, true] : [false]).map(first => before(face, L, first)))))
ruler.write('ruler')

// Every face of the designs by the name of its file, as people have it who installed it.
if (listOfFaces) {
  const faces = JSON.parse(readFileSync(listOfFaces, 'utf8')) as readonly Face[], all = book(), HOLDS = 40
  for (let i = 0; i < faces.length; i += HOLDS) all.sheet(`faces ${i / HOLDS + 1}`, 460, 100, faces.slice(i, i + HOLDS).map((face): Ask => ({ say: { ask: 'face', face, size: 36 }, draw: (id, box, code) => [words(id, box, [tag('a:p', {}, exact(50), run({ words: `${code}Hamburg 빵`, face, size: 36 }))])] })))
  all.write('faces')
}
