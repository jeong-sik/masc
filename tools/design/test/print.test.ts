import assert from 'node:assert/strict'
import { test } from 'node:test'
import { edgeOf } from '../src/carry/finish.ts'
import { dotsOn, enlarged, fineOn, readSize } from '../src/carry/sizes.ts'
import { TALLEST } from '../src/eyes/look.ts'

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
  for (const text of ['', '4320', '0x5400', '-297x420mm', '297x420cm', '297x420mm@', '1e3x1e3']) assert.equal(readSize(text), undefined, text)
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

test('a sheet has a colour of its own around it only when all of its edge has it', () => {
  const [width, height] = [5, 4], sheet = (...other: readonly (readonly [x: number, y: number])[]) => {
    const data = Buffer.alloc(width * height * 3, 200)
    for (const [x, y] of other) data[(y * width + x) * 3 + 1] = 90
    return edgeOf({ width, height, channels: 3, data })
  }
  assert.deepEqual(sheet([1, 1], [2, 2], [3, 1]), { colour: [200, 200, 200] })
  for (const place of [[2, 0], [2, 3], [0, 2], [4, 1]] as const) assert.deepEqual(sheet(place), { other: place })
})
