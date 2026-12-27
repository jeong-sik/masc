// Drawings that are shown smaller than they are. What is seen of one first is
// no more than a screen shows of it, and the same once more without its edges.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { fold } from '../src/board.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { browser, drawing, start } from './program.ts'

test('a page that is shown smaller has no light at its sides that the page itself does not have', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!), LONG = 2555, TALL = 1568
  t.after(() => eyes.close())
  const page = await draw(eyes, `<!doctype html><style>body{margin:0;height:${LONG}px;background:#000}</style>`)
  try {
    const { whole: { width, height } } = await page.see({ width: 1280, height: 800, fixed: false, dark: false })
    // Drawn as high as this it is 785.5 points wide.
    for (const [by, picture] of [['drawn', await page.picture(undefined, TALL / LONG)], ['folded', (await fold(eyes, { picture: await page.picture(), width, height })).picture]] as const) {
      const sheet = await draw(eyes, `<!doctype html><style>body,img{display:block;margin:0}</style><img src="data:image/webp;base64,${picture.toString('base64')}">`)
      try {
        await sheet.see({ width: 1280, height: 800, fixed: false, dark: false })
        const { data, channels } = await sheet.pixels(await sheet.run(() => ({ x: 0, y: 0, width: document.images[0]!.naturalWidth, height: document.images[0]!.naturalHeight })))
        assert.ok(data.every((light, i) => i % channels === 3 || light < 30), `${by}, it has points that are not black`)
      } finally { await sheet.close() }
    }
  } finally { await page.close() }
})

test('from afar a page is what its screen shows, sharp and then blurred', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, ask, told, draft, drawn } = await start(t), eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  await hello()
  // The screen of a phone ends at 844: its upper half is black and its lower half white. Blue is below it.
  const page = '<style>body{margin:0;background:#fff}b,i{display:block;height:422px}b{background:#000}i{margin-top:422px;background:#00c}</style><b></b><i></i>'
  const { frames: [phone] } = await told({ ask: 'draw', draft: await draft(page), frames: ['390'], brief: '' })
  const { picture, width, height } = phone!, cell = { label: '390', picture, width, height }
  const none = await ask({ ask: 'beside', cells: [cell], far: true })
  assert.equal('no' in none && none.no.why, 'bad_question')

  const far = await told({ ask: 'beside', cells: [{ ...cell, frame: '390' }], far: true })
  const sheet = await draw(eyes, `<!doctype html><style>body,img{display:block;margin:0}</style><img src="data:image/webp;base64,${(await drawn.get(far.picture))!.toString('base64')}">`)
  try {
    await sheet.see({ width: far.width, height: far.height, fixed: true, dark: false })
    const { data, channels } = await sheet.pixels(), at = (x: number, y: number) => (y * far.width + x) * channels
    const points = Array.from({ length: far.width * far.height }, (_, i) => i * channels)
    assert.ok(points.some(i => data[i]! > 245) && !points.some(i => data[i + 2]! > 150 && data[i]! < 60), 'only what the screen shows is there')
    // How light the points of a column are, from the top down. The columns of the two pictures are those with much black in them.
    const down = (x: number) => Array.from({ length: far.height }, (_, y) => data[at(x, y)]!), isDark = (light: number) => light < 50
    const dark = Array.from({ length: far.width }, (_, x) => x).filter(x => down(x).filter(isDark).length > 100), second = dark.findIndex((x, i) => i > 0 && x > dark[i - 1]! + 1)
    const [sharp, blurred] = [dark.slice(0, second), dark.slice(second)].map(columns => {
      const column = down(columns[columns.length >> 1]!), top = column.findIndex(isDark), half = (far.height - top) >> 1
      // Where black meets white, a soft edge has all that lies between them.
      return { wide: columns.length, top, soft: column.slice(top + half / 2, top + half * 1.5).filter(light => light > 30 && light < 225).length }
    })
    assert.ok(sharp && blurred)
    assert.ok(Math.abs(sharp.wide - blurred.wide) <= 2 && Math.abs(sharp.top - blurred.top) <= 2, `one stands beside the other and is as large: ${JSON.stringify([sharp, blurred])}`)
    assert.ok(sharp.soft * 2 < blurred.soft, `the second has lost the edges that the first has: ${sharp.soft} and ${blurred.soft} rows between black and white`)
  } finally { await sheet.close() }
})
