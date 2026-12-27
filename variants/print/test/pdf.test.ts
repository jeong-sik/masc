import assert from 'node:assert/strict'
import { test } from 'node:test'
import { deflateSync } from 'node:zlib'
import { alongLines, inOneGrey, ofLinesToo } from '../src/carry/fades.ts'
import { finish } from '../src/carry/finish.ts'
import { inPageSpace } from '../src/carry/groups.ts'
import { isReference, type Pdf, put, readPdf, rewrite } from '../src/carry/pdf.ts'
import { isSmooth, picturesOn } from '../src/carry/pictured.ts'

const stream = (head: string, body: string) => { const packed = deflateSync(body).toString('latin1'); return `<<${head}\n/Filter /FlateDecode\n/Length ${packed.length}>> stream\n${packed}\nendstream` }
/** A PDF as Skia writes one: the objects one after the other, the first of them its root and the last what it tells of itself, and a table of their places. */
function pdfOf(...objects: readonly string[]): Buffer {
  let text = '%PDF-1.4\n%\xD3\xEB\xE9\xE1\n'
  const places = objects.map((object, i) => { const at = text.length; text += `${i + 1} 0 obj\n${object}\nendobj\n`; return at })
  const rows = places.map(at => `${String(at).padStart(10, '0')} 00000 n \n`).join(''), size = objects.length + 1
  return Buffer.from(`${text}xref\n0 ${size}\n0000000000 65535 f \n${rows}trailer\n<</Size ${size}\n/Root 1 0 R\n/Info ${objects.length} 0 R>>\nstartxref\n${text.length}\n%%EOF\n`, 'latin1')
}
/** A page of 200 px by 100 that draws this, and what it names. */
const pageOf = (drawn: string, named: readonly string[], about = '<<>>') => pdfOf(
  '<</Type /Catalog\n/Pages 2 0 R>>', '<</Type /Pages\n/Count 1\n/Kids [3 0 R]>>',
  `<</Type /Page\n/Resources <</XObject <</X5 5 0 R\n/X6 6 0 R>>\n/Pattern <</P7 7 0 R\n/P8 8 0 R>>\n/ExtGState <</G9 9 0 R>>>>\n/MediaBox [0 0 150 75]\n/Contents 4 0 R\n/Parent 2 0 R>>`,
  stream('', drawn), ...named, about)
const PICTURE = '<</Type /XObject\n/Subtype /Image\n/Width 150\n/Height 75>>', INSIDE = '/Resources <</XObject <</X5 5 0 R>>>>\n'
/** Fills with the picture, beginning at this place of the space that it lies in. */
const tiles = (x: number, y: number) => stream(`/PatternType 1\n/BBox [0 0 9 9]\n/XStep 9\n/YStep 9\n/Matrix [1 0 0 -1 ${x} ${y}]\n${INSIDE}`, 'q\n9 0 0 9 0 0 cm\n/X5 Do\nQ\n')
const maskBy = (group: number) => `<</SMask <</S /Luminosity\n/G ${group} 0 R>>>>`
const NAMED = [
  PICTURE, stream(`/Subtype /Form\n/BBox [0 0 9 9]\n/Matrix [1 0 0 1 0 25]\n${INSIDE}`, 'q\n50 0 0 50 0 0 cm\n/X5 Do\nQ\n'),
  // Its first tile lies outside of the page.
  tiles(-900, -900), '<</PatternType 2\n/Shading <</ShadingType 2>>>>', maskBy(6),
]
const seen = (pdf: Pdf) => picturesOn(pdf).map(({ at, dots, as }) => [as, ...[at.x, at.y, at.width, at.height].map(n => Math.round(n * 1000) / 1000), Math.round(dots)])
const told = (drawn: string) => seen(readPdf(pageOf(drawn, NAMED)))

test('a picture is found wherever a PDF has it, with the place where it is seen and how fine it is there', () => {
  // The picture is twice as wide as high, and here it is drawn square.
  assert.deepEqual(told('q\n.5 0 0 .5 0 0 cm\n150 0 0 150 0 0 cm\n/X5 Do\nQ\n'), [['itself', 0, 0, 100, 100, 72]])
  assert.deepEqual(told('1 0 0 1 75 0 cm\n/X6 Do\n'), [['itself', 100, 0, 66.667, 66.667, 108]])
  // What fills something is seen in all of it.
  assert.deepEqual(told('/Pattern cs\n/P7 scn\n0 0 75 37.5 re\nf\n'), [['ground', 0, 50, 100, 50, 600]])
  assert.deepEqual(told('/G9 gs\n0 0 0 rg\n0 0 150 75 re\nf\n'), [['mask', 0, 0, 66.667, 66.667, 108]])
  // What fills letters is seen where they stand: a fifth of their size from there on.
  assert.deepEqual(told('/Pattern cs\n/P7 scn\nBT\n/F1 20 Tf\n1 0 0 1 30 25 Tm\n15 10 Td\n<01> Tj\nET\n'), [['ground', 60, 48, 5.333, 5.333, 600]])
  // A line of px that is drawn out loses nothing: with such lines Skia goes on beyond the edge of a picture.
  assert.deepEqual(seen(readPdf(pageOf('q\n150 0 0 75 0 0 cm\n/X5 Do\nQ\n', [PICTURE.replace('75', '1'), ...NAMED.slice(1)]))), [['itself', 0, 0, 200, 100, 72]])
})

test('nothing else of a PDF is taken for a picture', () => {
  assert.deepEqual(told('/Pattern cs\n/P8 scn\n0 0 75 75 re\nf\nBT\n(\\(/X5 Do\\)) Tj\n<2F583520446F> Tj\nET\n'), [])
  // One that lies beside the page, or outside of what can be seen of it.
  assert.deepEqual(told('q\n75 0 0 75 150 0 cm\n/X5 Do\nQ\nq\n0 0 15 75 re\nW\nn\n1 0 0 1 75 0 cm\n/X6 Do\nQ\n'), [])
  // A colour takes the place of a pattern.
  assert.deepEqual(told('/Pattern cs\n/P7 scn\nq\n0 0 0 rg\n0 0 75 75 re\nf\nQ\n'), [])
})

test('a picture of few pixels is as good as one of many only where nobody can tell them apart', () => {
  const ACROSS = 4, picture = (tells: string, ...light: readonly number[]) => stream(`/Subtype /Image\n/Width ${ACROSS}\n/Height ${light.length / ACROSS}\n${tells}`, String.fromCharCode(...light))
  const smooth = (light: readonly number[], shown?: readonly number[]) => { const pdf = readPdf(pageOf('', [picture(shown ? '/SMask 6 0 R\n' : '', ...light), picture('', ...shown ?? light), PICTURE, PICTURE, '<<>>'])); return isSmooth(pdf, { object: 5 }) }
  assert.deepEqual([smooth([10, 13, 16, 19, 12, 15, 18, 21]), smooth([10, 13, 16, 90, 12, 15, 18, 91]), smooth([10, 13, 16, 19, 90, 93, 96, 99])], [true, false, false])
  // What is not seen has any colour, and what is half seen has half of it.
  assert.deepEqual([smooth([99, 2, 55, 0], [0, 0, 0, 0]), smooth([99, 99, 99, 99], [0, 3, 6, 9]), smooth([99, 99, 99, 99], [0, 0, 99, 99])], [true, true, false])
  // This one is packed in another way, so nobody has looked at it.
  assert.equal(isSmooth(readPdf(pageOf('', NAMED)), { object: 5 }), false)
})

test('an object that is written anew leaves the rest of a PDF where it can be found', () => {
  const file = pageOf('/X6 Do\n', NAMED), before = readPdf(file), { page } = before
  assert.ok(rewrite(file, new Map()).equals(file))
  const words = put(put(before.words(page), '/MediaBox', '[0 .54 150 75]'), '/TrimBox', '[1 1 149 74]')
  const after = readPdf(rewrite(file, new Map([[page.object, { words }], [before.next, { words: '<<>>', body: 'q\n' }]])))
  assert.deepEqual(['/MediaBox', '/TrimBox'].map(name => after.numbers(after.under(after.page, name))), [[0, 0.54, 150, 75], [1, 1, 149, 74]])
  assert.deepEqual([after.body(after.under(after.page, '/Contents')), after.body({ object: before.next })], ['/X6 Do\n', 'q\n'])
  assert.equal(picturesOn(after).length, 1)
})

test('a group lies where it lay, for those too who take its patterns for some of the page', () => {
  // Two groups with one pattern, drawn in 300 dots to an inch from the top as Skia draws them: one is shown, and one is a mask.
  const group = stream('/Type /XObject\n/Subtype /Form\n/BBox [0 0 100 100]\n/Resources <</Pattern <</P7 7 0 R>>>>\n', '/Pattern cs\n/P7 scn\n0 0 100 100 re\nf\n')
  const drawn = '.24 0 0 -.24 0 75 cm\nq\n1 0 0 1 200 50 cm\n/X6 Do\nQ\n/G9 gs\n0 0 0 rg\n0 0 90 90 re\nf\n'
  const file = pageOf(drawn, [PICTURE, group, tiles(5, 9), PICTURE, maskBy(10), group]), before = readPdf(file), after = readPdf(rewrite(file, inPageSpace(before)))
  assert.equal(seen(before).length, 2)
  assert.deepEqual(seen(after), seen(before))
  const stands = (...names: readonly string[]) => after.numbers(after.under(after.page, '/Resources', ...names)).map(n => Math.round(n * 1000) / 1000), shown = ['/XObject', '/X6'], mask = ['/ExtGState', '/G9', '/SMask', '/G'], tile = ['/Pattern', '/P7', '/Matrix']
  // Where the first tile begins on the page: 205 and 59 of those dots from its upper left corner, and 5 and 9.
  assert.deepEqual(stands(...shown, '/Resources', ...tile), [0.24, 0, 0, 0.24, 49.2, 60.84])
  assert.deepEqual(stands(...mask, '/Resources', ...tile), [0.24, 0, 0, 0.24, 1.2, 72.84])
  assert.deepEqual(stands(...tile), [1, 0, 0, -1, 5, 9])
  // How far each of them reaches there. Such a viewer fills all of a soft shadow whose mask reaches somewhere else.
  assert.deepEqual([stands(...shown, '/BBox'), stands(...mask, '/BBox')], [[48, 39, 72, 63], [0, 51, 24, 75]])
})

test('a pattern is chosen in the state that it is painted in', () => {
  // Behind letters that nobody sees, and once inside of a group.
  const chosen = '/Pattern CS/Pattern cs/P7 SCN/P7 scn\n', drawn = `/G20 gs\nBT\n(1) Tj\nET\n${chosen}/G3 gs\n0 0 9 9 re\nf\n${chosen}0 9 9 9 re\nf\n`, group = stream('/Type /XObject\n/Subtype /Form\n/BBox [0 0 9 9]\n', drawn)
  const file = pageOf(`${drawn}/X6 Do\n`, [PICTURE, group, tiles(5, 9), PICTURE, '<<>>']), pdf = readPdf(rewrite(file, inPageSpace(readPdf(file))))
  for (const body of [pdf.body(pdf.under(pdf.page, '/Contents')), pdf.body({ object: 6 })]) assert.ok(body.includes(`ET\n/G3 gs\n${chosen}0 0 9 9 re\nf\n${chosen}0 9`), body)
})

type Program = readonly (string | Program)[]
function programOf(words: string[]): Program {
  const all: (string | Program)[] = []
  for (let word = words.shift(); word !== undefined && word !== '}'; word = words.shift()) all.push(word === '{' ? programOf(words) : word)
  return all
}
function programIn(said: string): Program {
  const [program] = programOf(said.match(/[{}]|[^\s{}]+/g) ?? [])
  assert.ok(typeof program === 'object', said)
  return program
}

type Two = (a: number, b: number) => number | boolean
/** What a program leaves of these numbers (7.10.5), in a viewer that takes `gt` for this. MuPDF knows neither `true` nor `false`, so nobody does here. */
function leaves(program: Program, stack: number[], gt: Two): readonly number[] {
  const pop = () => stack.pop() ?? NaN, run = (part: Program[number] | undefined) => { if (typeof part === 'object') leaves(part, stack, gt) }
  const reckons: Readonly<Record<string, Two>> = { add: (a, b) => a + b, sub: (a, b) => a - b, mul: (a, b) => a * b, div: (a, b) => a / b, le: (a, b) => a <= b, lt: (a, b) => a < b, ge: (a, b) => a >= b, and: (a, b) => a && b, gt }
  for (const [i, word] of program.entries()) {
    const two = typeof word === 'string' ? reckons[word] : undefined
    if (two) { const b = pop(), a = pop(); stack.push(Number(two(a, b))) }
    else if (typeof word === 'string') switch (word) {
      case 'dup': stack.push(stack.at(-1) ?? NaN); break
      case 'pop': pop(); break
      case 'exch': stack.push(...stack.splice(-2).reverse()); break
      case 'abs': stack.push(Math.abs(pop())); break
      case 'sqrt': stack.push(Math.sqrt(pop())); break
      case 'roll': { const by = pop(), top = stack.splice(-pop()); stack.push(...top.slice(-by), ...top.slice(0, -by)); break }
      // A part waits for the word behind it.
      case 'if': if (pop()) run(program[i - 1]); break
      case 'ifelse': run(program[i - (pop() ? 2 : 1)]); break
      default: stack.push(Number(word))
    }
  }
  return stack
}

/** The colours of a light that is gone at .7 of its way, and of a red that becomes a fainter blue, as Skia writes them: each colour as dark as it is faint, and then how much of it is seen. */
const FADES = [
  `dup 0 le {pop .273 .1965 .0764 .2784 0} if
dup dup 0 gt exch 1 le and {
dup .7 le {
0 sub dup -.39 mul .273 add exch dup -.2807 mul .1965 add exch dup -.1091 mul .0764 add exch -.3977 mul .2784 add 
}{
.7 sub pop 0 0 0 0 
} ifelse
0} if
0 gt {0 0 0 0} if
`,
  `dup 0 le {pop .9 .2259 0 .9 0} if
dup dup 0 gt exch 1 le and {
0 sub dup -.9 mul .9 add exch dup -.2008 mul .2259 add exch dup .1 mul exch -.8 mul .9 add 
0} if
0 gt {0 .0251 .1 .1} if
`]

test('a gradient that fades has the same colour everywhere, in a viewer too that takes one word of its program for another', () => {
  const programBy = (finds: string, fades: string) => `{${finds}\n${fades}dup abs 0.00001 lt{ pop pop pop pop 0 0 0 }{ dup 3 1 roll div 4 1 roll dup 3 1 roll div 4 1 roll div 3 1 roll} ifelse\n}`
  const drawnBy = (program: string) => {
    const file = pageOf('/Pattern cs\n/P7 scn\n0 0 75 75 re\nf\n', [PICTURE, PICTURE, '<</Type /Pattern\n/PatternType 2\n/Matrix [60 0 0 -40 30 50]\n/Shading <</Domain [-1 1 -1 1]\n/Function 10 0 R\n/ShadingType 1\n/ColorSpace /DeviceRGB>>>>', PICTURE, '<<>>',
      stream('/FunctionType 4\n/Domain [-1 1 -1 1]\n/Range [0 1 0 1 0 1]', program)])
    return readPdf(rewrite(file, alongLines(readPdf(file))))
  }
  const share = (n: number) => Math.min(1, Math.max(0, n)), alike = (one: readonly number[], other: readonly number[]) => one.length === 3 && one.every((n, i) => Math.abs(n - other[i]!) < 1e-6)
  /** A viewer takes the last three numbers for the colour. */
  const colour = (program: Program, place: number[], gt: Two) => leaves(program, place, gt).slice(-3)
  // Ghostscript before 10.03 takes the first for the second.
  const more: Two = (a, b) => a > b, notLess: Two = (a, b) => a >= b
  for (const finds of ['pop', 'dup mul exch dup mul add sqrt']) for (const fades of FADES) {
    const said = programBy(finds, fades), pdf = drawnBy(said), pattern = pdf.under(pdf.page, '/Resources', '/Pattern', '/P7'), shading = pdf.under(pattern, '/Shading'), at = pdf.numbers(pdf.under(shading, '/Coords')), [wide = 0, , , high = 0, left = 0, low = 0] = pdf.numbers(pdf.under(pattern, '/Matrix'))
    const was = programIn(said), is = programIn(pdf.body(pdf.under(shading, '/Function')))
    /** A line has two ends, and a circle around another one two centres, each with a radius. The place is one of the page. */
    const along = (across: number, up: number) => { const [a = 0, b = 0, c = 0, d = 0, , r = 0] = at, x = (across - left) / wide, y = (up - low) / high; return at.length === 4 ? ((x - a) * (c - a) + (y - b) * (d - b)) / ((c - a) ** 2 + (d - b) ** 2) : (Math.hypot(x - a, y - b) - c) / (r - c) }
    let taken = false
    for (const [x, y] of [[-0.4, 0.3], [0, 0], [0.1, 0.2], [0.5, -0.4], [0.65, 0.05], [0.9, 0.9]] as const) {
      const right = colour(was, [x, y], more), place = share(along(60 * x + 30, 50 - 40 * y))
      for (const gt of [more, notLess]) assert.ok(alike(colour(is, [place], gt), right), `${finds} at ${x}, ${y}: ${colour(is, [place], gt).join(' ')} for ${right.join(' ')}`)
      taken ||= !alike(colour(was, [x, y], notLess), right)
    }
    assert.ok(taken, 'the program of Skia says the same with either word')
    assert.deepEqual([pdf.follow(pdf.under(shading, '/ShadingType')), pdf.numbers(pdf.under(shading, '/Function', '/Domain')), seen(pdf)], [at.length === 4 ? 2 : 3, [0, 1], []])
    // Now and then Firefox makes one dot of a circle around 0,0.
    if (at.length > 4) assert.notDeepEqual(at.slice(0, 2), [0, 0])
  }
  // One that is seen in depth has no such line, so it stays a program of the whole page and can be told.
  assert.deepEqual(seen(drawnBy(programBy('dup .186 mul 2 index -.107 mul 1.05 add add 3 1 roll 2 index div 3 1 roll exch div exch\npop', FADES[0]!))), [['program', 0, 0, 100, 100, 0]])
})

test('in a group it is told by one number how much is seen of a colour, and a colour stays one', () => {
  const lineOf = (...colours: readonly string[]) => `<</Type /Pattern\n/PatternType 2\n/Shading <</Function <</C0 [${colours[0]}]\n/C1 [${colours[1]}]\n/Domain [0 1]\n/FunctionType 2\n/N 1>>\n/Coords [0 0 150 0]\n/ShadingType 2\n/ColorSpace /DeviceRGB>>>>`
  const group = (patterns: string) => stream(`/Type /XObject\n/Subtype /Form\n/BBox [0 0 150 75]\n/Resources <</Pattern <<${patterns}>>>>\n/Group <</S /Transparency\n/CS /DeviceRGB>>\n`, '/Pattern cs\n/P8 scn\n0 0 150 75 re\nf\n')
  const ground = stream('/PatternType 1\n/BBox [0 0 150 75]\n/Resources <</ExtGState <</G9 9 0 R>>>>\n', '/G9 gs\n0 0 150 75 re\nf\n')
  /** What the mask of a ground is filled with, and the page, which has the same greys as a colour. The first group chooses the ground, or only the page does. */
  const filled = (chosen: string, first: string, last: string) => {
    const file = pageOf('/X5 Do\n/Pattern cs\n/P8 scn\n0 0 150 75 re\nf\n', [group(chosen), group('/P8 8 0 R'), ground, lineOf(first, last), maskBy(6)]), pdf = readPdf(rewrite(file, inOneGrey(readPdf(file)))), mask = pdf.under(pdf.page, '/Resources', '/ExtGState', '/G9', '/SMask', '/G')
    assert.ok(pdf.body(mask).includes('/P8 scn'))
    return [mask, pdf.page].map(from => { const shading = pdf.under(from, '/Resources', '/Pattern', '/P8', '/Shading'), lines = pdf.under(shading, '/Function'); return [pdf.under(shading, '/ColorSpace'), ...['/C0', '/C1'].map(name => pdf.numbers(pdf.under(lines, name)))] })
  }
  const asItWas = ['/DeviceRGB', [0.55, 0.55, 0.55], [0, 0, 0]], coloured = ['/DeviceRGB', [0.55, 0.5, 0.55], [0, 0, 0]]
  assert.deepEqual(filled('/P7 7 0 R', '.55 .55 .55', '0 0 0'), [['/DeviceGray', [0.55], [0]], asItWas])
  assert.deepEqual(filled('/P7 7 0 R', '.55 .5 .55', '0 0 0'), [coloured, coloured])
  assert.deepEqual(filled('', '.55 .55 .55', '0 0 0'), [asItWas, asItWas])
})

test('what is filled is seen as much in a viewer that takes it for a line', () => {
  // As Skia writes the state of a filling, that of a line, and that of a mask.
  const file = pageOf('', [PICTURE, PICTURE, '<</ca .502\n/BM /Normal>>', '<</CA .2\n/ca .2\n/LW 20>>', maskBy(6)]), pdf = readPdf(rewrite(file, ofLinesToo(readPdf(file))))
  assert.deepEqual([7, 8, 9].map(object => ['/ca', '/CA'].map(name => pdf.under({ object }, name))), [[0.502, 0.502], [0.2, 0.2], [undefined, undefined]])
  assert.equal(pdf.under({ object: 7 }, '/BM'), '/Normal')
})

test('what lies under a mask is drawn once, and outside of its box only where there is something', () => {
  const state = (mask: string) => `<</SMask ${mask}>>`, timesWith = (box: string) => {
    const file = pageOf('.24 0 0 -.24 0 75 cm\n/X6 Do\n', [
      PICTURE, stream(`/Subtype /Form\n/BBox [0 0 90 60]\n/Resources <</XObject <</X5 5 0 R>>\n/ExtGState <</G10 10 0 R\n/G11 11 0 R\n/G12 12 0 R>>>>\n`, '/G10 gs\n/X5 Do\n/G11 gs\n/G12 gs\n/X5 Do\n/G11 gs\n'), PICTURE, PICTURE, '<<>>',
      state('<</S /Alpha\n/G 13 0 R\n/TR 14 0 R>>'), state('/None'), state('<</S /Alpha\n/G 13 0 R>>'),
      stream('/Subtype /Form\n/BBox [0 0 90 60]\n/Resources <</ExtGState <</G3 15 0 R>>>>\n', `0 0 0 RG 0 0 0 rg\n/G3 gs\n${box} re\nf\n`), stream('/FunctionType 4\n/Domain [0 1]\n/Range [0 1]', '{1 exch sub}'), '<</ca 1>>',
    ])
    return seen(readPdf(rewrite(file, inPageSpace(readPdf(file))))).length
  }
  assert.deepEqual([timesWith('0 0 90 60'), timesWith('0 0 45 60')], [1, 2])
})

test('a page for print is as large as its sheet and the same on every day, and does not tell who made it', () => {
  const made = (day: string, titled: boolean) => finish(pageOf('/X6 Do\n', NAMED, `<</Title (sheet.invalid)\n/Creator (A browser \\(on a machine of somebody\\))\n/CreationDate (D:202612${day}010203+00'00')\n/ModDate (D:202612${day}010203+00'00')>>`), { width: 199, height: 98, titled, bleed: undefined })
  assert.ok(made('26', true).equals(made('27', true)))
  const pdf = readPdf(made('26', false)), tells = (it: Pdf) => { const about = it.under(it.trailer, '/Info'); return isReference(about) ? it.words(about) : '' }
  // The paper of the browser is larger, and nothing is drawn at its right and lower edges.
  assert.deepEqual(pdf.numbers(pdf.under(pdf.page, '/MediaBox')), [0, 1.5, 149.25, 75])
  assert.doesNotMatch(tells(pdf), /somebody|2026|sheet\.invalid/)
  assert.match(tells(readPdf(made('26', true))), /sheet\.invalid/)
})

test('what is cut off around a sheet has its ground, below all that is drawn', () => {
  const pdf = readPdf(finish(pageOf('/X6 Do\n', NAMED), { width: 184, height: 84, titled: true, bleed: { around: 8, colour: [255, 0, 51] } }))
  assert.deepEqual(['/MediaBox', '/BleedBox', '/TrimBox'].map(name => pdf.numbers(pdf.under(pdf.page, name))), [[0, 0, 150, 75], [0, 0, 150, 75], [6, 6, 144, 69]])
  assert.equal(pdf.body(pdf.under(pdf.page, '/Contents')), 'q\n1 0 0.2 rg\n0 0 150 75 re\nf\nQ\n/X6 Do\n')
})
