import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'
import { openTab } from './theme-music-tabs.mjs'

export async function checkDesign(page, studio, dialog, pick, download, directory, size) {
  const paper = pick('paper')
  const view = name => dialog.locator('[data-view="' + name + '"]')
  const handle = paper.locator('[data-gp-boundary="0"]')
  await pick('format').selectOption('gp')
  const read = async () => {
    const data = new Uint8Array(await download(page, pick('download'), 'gp'))
    const score = importer.ScoreLoader.loadScoreFromBytes(data)
    const part = score.tracks[0], bars = part.staves[0].bars
    return {
      counts: part.systemsLayout, widths: bars.map(bar => bar.displayScale),
      notes: bars.flatMap(bar => bar.voices[0].beats.flatMap(b =>
        b.notes.map(n => [bar.index, b.playbackStart, b.playbackDuration, n.realValue, n.fret]))),
    }
  }
  await pick('bar').fill('1')
  await pick('bar').press('Tab')
  await openTab(dialog, 'view')
  await view('design').click()
  assert.equal(await view('layout').inputValue(), 'source')
  const initial = await read()
  assert.deepEqual(initial.widths, [1, 1])
  await handle.scrollIntoViewIfNeeded()
  const start = await handle.boundingBox()
  const x = start.x + start.width / 2, y = start.y + start.height / 2
  await page.mouse.move(x, y)
  await page.mouse.down()
  try {
    await page.mouse.move(x + 32, y, { steps: 4 })
    await paper.locator('[data-gp-width-guide]').waitFor()
    assert(await pick('undo').isDisabled())
    await dialog.screenshot({ path: join(directory, size + '-gp-design.png') })
  } finally { await page.mouse.up() }
  const resized = await read()
  assert.equal(await pick('bar').inputValue(), '1')
  assert.deepEqual(resized.notes, initial.notes)
  assert(resized.widths[0] > 1 && resized.widths[1] < 1)
  assert(Math.abs(resized.widths[0] + resized.widths[1] - 2) < 1e-10)
  const offset = await handle.evaluate(node => parseFloat(node.style.left))
  await handle.press('Shift+ArrowLeft')
  assert(await handle.evaluate((node, old) => parseFloat(node.style.left) < old, offset))
  assert(await handle.evaluate(node => document.activeElement === node))
  await pick('undo').click()
  assert.deepEqual(await read(), resized)

  await view('designBreak').click()
  await handle.waitFor({ state: 'detached' })
  const split = await read()
  assert.deepEqual(split, { ...resized, counts: [1, 1] })
  await pick('print').click()
  const print = studio.locator('.ms-gp-print[open]')
  const output = key => print.locator('[data-gp-print="' + key + '"]')
  const toggle = output('toggle')
  if (!await output('layout').isVisible()) await toggle.click()
  await output('layout').selectOption('source')
  if (await toggle.isVisible() && (await toggle.getAttribute('aria-pressed')) === 'true') await toggle.click()
  const rows = output('preview').locator('g[data-first-bar]')
  await rows.nth(1).waitFor()
  assert.deepEqual(await rows.evaluateAll(nodes => nodes.map(n => [n.dataset.firstBar, n.dataset.lastBar])),
    [['1', '1'], ['2', '2']])
  await output('close').click()
  await pick('undo').click()
  await handle.waitFor()
  await pick('undo').click()
  assert.deepEqual(await read(), initial)
  assert(await pick('undo').isDisabled())
  await view('reset').click()
  assert.equal(await handle.count(), 0)
  assert.equal(await view('layout').inputValue(), 'auto')
  console.info(size, 'GP dragged and keyed spacing, printed two rows and restored the score', resized.widths)
}
