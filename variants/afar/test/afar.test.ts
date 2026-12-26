// What is seen of a drawing first: no more than a screen shows of it, and the
// same once more without its edges.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { browser, drawing, start } from './program.ts'

test('from afar a page is what its screen shows, sharp and then blurred', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, ask, told, draft, drawn } = await start(t), eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  await hello()
  // Blue is below the screen of a phone, which ends at 844.
  const page = '<style>body{margin:0;background:#fff}b,i{display:block;height:422px}b{background:#c00}i{margin-top:422px;background:#00c}</style><b></b><i></i>'
  const { frames: [phone] } = await told({ ask: 'draw', draft: await draft(page), frames: ['390'], brief: '' })
  const { picture, width, height } = phone!, cell = { label: '390', picture, width, height }
  const none = await ask({ ask: 'beside', cells: [cell], far: true })
  assert.equal('no' in none && none.no.why, 'bad_question')

  const far = await told({ ask: 'beside', cells: [{ ...cell, frame: '390' }], far: true })
  const sheet = await draw(eyes, `<!doctype html><style>body,img{display:block;margin:0}</style><img src="data:image/webp;base64,${(await drawn.get(far.picture))!.toString('base64')}">`)
  try {
    await sheet.see({ width: far.width, height: far.height, fixed: true, dark: false })
    const { data, channels } = await sheet.pixels(), at = (x: number, y: number) => (y * far.width + x) * channels
    const red = (i: number) => data[i]! > 150 && data[i + 1]! < 60, blue = (i: number) => data[i + 2]! > 150 && data[i]! < 60, white = (i: number) => data[i]! > 245 && data[i + 1]! > 245
    const points = Array.from({ length: far.width * far.height }, (_, i) => i * channels)
    assert.ok(points.some(red) && points.some(white) && !points.some(blue), 'only what the screen shows is there')
    // Down a column through the middle of each: between red and white the blurred one has all that lies between them.
    const across = Array.from({ length: far.width }, (_, x) => x), between = (x: number) => Array.from({ length: far.height }, (_, y) => at(x, y)).filter(i => data[i]! > 200 && data[i + 1]! > 60 && data[i + 1]! < 200).length
    const shown = across.filter(x => Array.from({ length: far.height }, (_, y) => at(x, y)).filter(red).length > 100), [first, last] = [shown[0]!, shown.at(-1)!], quarter = Math.round((last - first) / 4)
    const sharp = between(first + quarter), blurred = between(last - quarter)
    assert.ok(sharp * 2 < blurred, `the second has lost the edges that the first has: ${sharp} and ${blurred} rows between two colours`)
  } finally { await sheet.close() }
})
