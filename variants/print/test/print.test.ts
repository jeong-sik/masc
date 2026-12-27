import assert from 'node:assert/strict'
import { test } from 'node:test'
import { edgeOf } from '../src/carry/finish.ts'
import type { Printed } from '../src/carry/print.ts'
import { dotsOn, enlarged, fineOn, readBleed, readSize } from '../src/carry/sizes.ts'
import { type Frame, TALLEST } from '../src/eyes/look.ts'
import { readFrame } from '../src/frames.ts'
import type { Why } from '../src/protocol.ts'
import { Refused } from '../src/serve/refused.ts'
import { type Asked, printedIn, sheetsOf, wishOf } from '../src/serve/wish.ts'
import type { Page } from '../src/specimen.ts'

type Sides = Parameters<typeof enlarged>[0]
const POSTER = { width: 1080, height: 1350 }, SLIDE = { width: 1920, height: 1080 }
/** How large the picture of a sheet is when this is asked for, how fine it is on the paper that was meant, and whether that is all that was asked for. */
function made(sheet: Sides, asked?: string): readonly [across: number, down: number, dots: number, enough: boolean] {
  const { scale, paper, enough } = enlarged(sheet, asked === undefined ? undefined : readSize(asked)), across = Math.round(sheet.width * scale)
  return [across, Math.round(sheet.height * scale), dotsOn(across, paper), enough]
}

test('a picture for print is as large as it was asked for', () => {
  assert.deepEqual(made(POSTER), [4320, 5400, 369, true])
  assert.deepEqual(made(POSTER, '1620x9999'), [1620, 2025, 139, true])
  // Whole px for each px of the drawing, so that its lines stay sharp.
  assert.deepEqual(made(POSTER, '210x297mm'), [3240, 4050, 392, true])
  // Paper lies the way that the sheet does.
  for (const paper of ['297x420mm@300', '420x297mm']) assert.deepEqual(made(SLIDE, paper), [5760, 3240, 348, true])
  assert.equal(fineOn(4320, POSTER), '369 dots to an inch on A3 and 523 on A4')
  for (const text of ['', '4320', '0x5400', '-297x420mm', '297x420cm', '297x420mm@', '1e3x1e3', '4320x5400@300', 'A', 'A7', 'B2', 'A3@']) assert.equal(readSize(text), undefined, text)
})

test('paper is asked for by its name or in mm, however somebody writes that', () => {
  for (const [names, across, down, dots] of [[['A3', 'a3', '297x420mm', '297 × 420 mm', 'A3@300dpi'], 297, 420, 300], [['A4@200', '210x297mm @ 200'], 210, 297, 200], [['A0'], 841, 1189, 300], [['A6'], 105, 148, 300]] as const) {
    for (const name of names) assert.deepEqual(readSize(name), { unit: 'mm', width: across, height: down, dots }, name)
  }
  assert.deepEqual(readSize('4320x5400 px'), readSize('4320x5400'))
  assert.deepEqual(['3mm', '2.5 mm', '0mm', '3', '3cm', '-3mm', '300mm', ''].map(readBleed), [3, 2.5, 0, undefined, undefined, undefined, undefined, undefined])
})

test('whoever asks for print hears how to ask, before anything is drawn', () => {
  const page: Page = { html: '<p>Slow bread</p>' }, bare: Page = { ...page, specimen: true }, poster = readFrame('1080x1350')!, wide = readFrame('390')!
  // What nobody asked for is no reason to refuse.
  assert.deepEqual([sheetsOf(page, [wide, poster], undefined), sheetsOf(page, [wide], undefined), sheetsOf(bare, [poster], undefined)], [[poster], [], []])
  const asks = (asked: Asked, of: Page, frame: Frame) => () => { wishOf(asked); sheetsOf(of, [frame], asked) }
  assert.doesNotThrow(asks({ size: 'A3', bleed: '3mm' }, page, poster))
  for (const [ask, says] of [
    [asks({ size: 'A33' }, page, poster), /"A33"[^]*A3 or 297x420mm/], [asks({ bleed: '3' }, page, poster), /"3"[^]*3mm/],
    [asks({}, page, wide), /fixed size[^]*1080x1350/], [asks({ size: 'A3' }, bare, poster), /no page yet/],
  ] as const) assert.throws(ask, (problem: unknown) => problem instanceof Refused && problem.why === 'unreadable' && says.test(problem.message))
})

test('no picture for print is larger than a browser can draw, and one that is too small is told', () => {
  for (const [sheet, asked, enough] of [
    [POSTER, '99999x99999', false], [{ width: 794, height: 1123 }, '594x841mm@300', false], [{ width: 1080, height: 6000 }, '2000x99999', true],
    [{ width: 5000, height: 7000 }, '841x1189mm@300', false], [{ width: 900, height: TALLEST }, undefined, true],
  ] as const) {
    const [across, down, , whole] = made(sheet, asked), what = `${sheet.width}x${sheet.height} for ${asked}`
    assert.equal(whole, enough, what)
    assert.ok(Math.max(across, down) <= TALLEST && across >= sheet.width && (across * down <= 50_000_000 || across === sheet.width), `${what} is ${across}x${down}`)
  }
})

test('a sheet that takes too much leaves what had come of it by then', async () => {
  const poster = readFrame('1080x1350')!, picture: Printed = { files: [{ name: 'images/1080x1350.png', data: Buffer.alloc(0) }], lost: [], say: [] }
  async function* parts(...made: readonly Printed[]) { yield* made; throw new Error('the browser is gone') }
  /** The turn of a drawing ends like this when its browser is ended for it. */
  const ended = (why: Why) => async (work: () => Promise<void>) => { await assert.rejects(work); throw new Refused(why, ['it took 3100 MB']) }
  for (const made of [[], [picture]]) {
    const came = await printedIn(ended('too_heavy'), poster, parts(...made))
    assert.deepEqual(came.flatMap(p => p.files), made.flatMap(p => p.files))
    assert.deepEqual(came.flatMap(p => p.lost.map(l => [l.what, l.outcome, l.say.includes('it took 3100 MB')])), [['1080x1350', 'dropped', true]])
  }
  // Another try can go well, so nothing goes out yet.
  await assert.rejects(printedIn(ended('browser_ended'), poster, parts(picture)), (problem: unknown) => problem instanceof Refused && problem.why === 'browser_ended')
})

test('a sheet has a colour of its own around it only when all of its edge has it', () => {
  const [width, height] = [5, 4], sheet = (...other: readonly (readonly [x: number, y: number])[]) => {
    const data = Buffer.alloc(width * height * 3, 200)
    for (const [x, y] of other) data[(y * width + x) * 3 + 1] = 90
    return edgeOf({ width, height, channels: 3, data })
  }
  assert.deepEqual(sheet([1, 1], [2, 2], [3, 1]), { colour: [200, 200, 200] })
  for (const place of [[2, 0], [2, 3], [0, 2], [4, 1]] as const) assert.deepEqual(sheet(place), { other: place })
})
