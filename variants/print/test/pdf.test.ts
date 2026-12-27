import assert from 'node:assert/strict'
import { test } from 'node:test'
import { deflateSync } from 'node:zlib'
import { finish } from '../src/carry/finish.ts'
import { inPageSpace } from '../src/carry/groups.ts'
import { isReference, type Pdf, put, readPdf, rewrite } from '../src/carry/pdf.ts'
import { picturesOn } from '../src/carry/pictured.ts'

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
