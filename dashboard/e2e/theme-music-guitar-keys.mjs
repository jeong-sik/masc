import assert from 'node:assert/strict'
import { join } from 'node:path'

// Nothing between creating the score and saving it should need a click.
export async function checkGuitarKeys(page, app, directory) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const paper = el('paper')
  const picked = paper.locator('[data-part=tab].is-picked')
  const keys = async (...names) => {
    for (const name of names) await page.keyboard.press(name)
  }
  await el('startGuitar').click()
  await app.locator('[data-el=paper]:focus').waitFor()
  await keys('0', 'ArrowDown', '3', 'ArrowRight', '1', '2', 'Shift+ArrowLeft')
  assert.equal(await picked.count(), 3)
  await keys('Shift+ArrowRight')
  assert.equal(await picked.count(), 1)
  await keys('Shift+ArrowLeft', 'm', 'Control+c', 'ArrowRight')
  assert.equal(await picked.count(), 0)
  assert.equal(await el('seek').getAttribute('max'), '3840')
  await keys('Control+v')
  assert.equal(await el('seek').getAttribute('max'), '7680')
  await keys('Control+z')
  assert.equal(await el('seek').getAttribute('max'), '3840')
  await keys('Control+Shift+z', 'Shift+ArrowLeft')
  assert.equal(await el('seek').getAttribute('max'), '7680')
  await app.screenshot({ path: join(directory, 'desktop-music-guitar-bars.png'), animations: 'disabled' })
  const save = page.waitForRequest(r => r.url().endsWith('/api/v1/music/command') && r.postDataJSON().op === 'save')
  await keys('Control+s')
  const { parts, sheet } = (await save).postDataJSON()
  const strings = new Map(sheet.staves[0].positions.map(p => [p.id, p.string]))
  assert.deepEqual(parts[0].notes.map(n => [n.tick, n.pitch, n.duration, strings.get(n.id)]),
    [0, 3840].flatMap(at => [[at, 64, 480, 1], [at, 62, 480, 2], [at + 480, 71, 480, 2]]))
}
