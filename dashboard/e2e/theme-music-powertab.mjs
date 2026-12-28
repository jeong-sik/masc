import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join, parse } from 'node:path'
import * as engine from '@coderline/alphatab'
import { unzipSync } from 'fflate'
import { powerTabFixture } from '../../tools/alphatex/test/powertab-fixture.mjs'
import { scorePerformance } from '../../tools/alphatex/score-performance.mjs'
import { midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'
import { isPowerTab, powerTabCopy } from '../../tools/alphatex/studio-web/score-formats.mjs'

export function powerTabProject(name, source, firstBar) {
  if (!isPowerTab(name)) return null
  const { score, bytes, warnings } = powerTabCopy(engine, source, { firstBar })
  const gpSource = { name: parse(name).name + '.gp', data: Buffer.from(bytes).toString('base64') }
  return { score, details: { firstBar, warnings, gpSource } }
}

const file = (name, bytes) => ({ name, mimeType: 'application/octet-stream', buffer: Buffer.from(bytes) })
const capo = 2, openB = 59, openE = 64
const quarter = 960
const secondBarTick = choice => choice === 'pickup' ? quarter : 4 * quarter
// The two attacks sound alike on different strings. Rebuilding the GP
// from their MIDI pitches would lose the deliberately chosen fingering.
const source = () => file('Timing.PTB', powerTabFixture({ title: 'Timing', guitar: { capo,
  systems: [{ upper: [{ at: 0, duration: 4, notes: [{ packed: 0x25 }] }] }, {}],
} }))

async function command(page, op, run) {
  const [response] = await Promise.all([
    page.waitForResponse(r => new URL(r.url()).pathname === '/api/v1/music/command' &&
      r.request().method() === 'POST' && r.request().postDataJSON().op === op),
    run(),
  ])
  assert(response.ok(), op + ' returned ' + response.status())
  const result = await response.json()
  assert.equal(result.ok, true)
  return result.value
}

async function download(page, button, name) {
  const [asset] = await Promise.all([page.waitForEvent('download'), button.click()])
  assert.equal(await asset.failure(), null)
  if (name) assert.equal(asset.suggestedFilename(), name)
  return readFile(await asset.path())
}

function verify(bytes, choice, fret) {
  const settings = new engine.Settings()
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(bytes), settings)
  const staff = score.tracks[0].staves[0]
  assert.equal(staff.capo, capo)
  assert.equal(score.masterBars[0].isAnacrusis, choice === 'pickup')
  const heads = staff.bars.map(bar => bar.voices[0].beats[0].notes[0])
  assert.deepEqual(heads.map(n => [n.string, n.fret]), [[5, fret], [6, 0]])
  const { midi, bars } = scorePerformance(engine, { score, settings })
  const next = secondBarTick(choice)
  assert.deepEqual(bars.map(bar => bar.tick), [0, next])
  assert.deepEqual(midiSourcePattern(midi).notes.map(n => [n.start, n.pitch, n.duration]),
    [[0, openB + capo + fret, quarter], [next, openE + capo, quarter]])
}

export async function checkPowerTab(page, app, gp, imports, directory) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const ptb = key => app.locator('[data-ptb="' + key + '"]')
  const panel = ptb('firstBar'), editor = app.locator('.ms-gp-editor')
  const idle = () => app.locator('[data-el=import]:enabled').waitFor({ state: 'attached' })
  const option = id => el('library').locator('option[value="' + id + '"]').waitFor({ state: 'attached' })
  const input = source(), start = imports.length
  async function ask() {
    const before = imports.length
    const [chooser] = await Promise.all([page.waitForEvent('filechooser'), el('import').click()])
    await chooser.setFiles(input)
    await panel.waitFor()
    assert.equal(await ptb('path').textContent(), input.name)
    assert(await ptb('stop').isHidden())
    assert.equal(imports.length, before)
  }
  async function accept(choice) {
    await ask()
    const saved = await command(page, 'import', () => ptb(choice).click())
    await idle()
    await option(saved.id)
    assert.equal(await el('library').inputValue(), saved.id)
    const request = imports.at(-1)
    assert.equal(request.firstBar, choice)
    assert.equal(request.name, input.name)
    assert.deepEqual(Buffer.from(request.data, 'base64'), input.buffer)
    assert.equal(saved.firstBar, choice)
    assert.deepEqual(saved.bars.map(bar => bar.tick), [0, secondBarTick(choice)])
    assert.equal(saved.gpSource.name, 'Timing.gp')
    await el('score').locator('svg').first().waitFor()
    assert(await el('warnings').isVisible())
    return saved.id
  }
  async function menu(key, name) {
    await el('fileMenu').locator('summary').click()
    return download(page, el(key), name)
  }
  async function reopen(id) {
    await el('libraryMenu').locator('summary').click()
    const loaded = await command(page, 'open', () => el('library').selectOption(id))
    assert.equal(loaded.id, id)
    await idle()
    assert.equal(await panel.count(), 0)
    await el('score').locator('svg').first().waitFor()
  }
  async function closeEditor() {
    await gp('close').click()
    await editor.waitFor({ state: 'detached' })
  }
  await closeEditor()
  const previous = await el('library').inputValue()
  await ask()
  await panel.screenshot({ path: join(directory, 'desktop-music-powertab.png') })
  await ptb('cancel').click()
  await idle()
  assert(await el('import').evaluate(button => document.activeElement === button))
  assert.equal(imports.length, start)
  assert.equal(await el('library').inputValue(), previous)

  const pickup = await accept('pickup')
  assert.deepEqual(await menu('original', input.name), input.buffer)
  await el('gpEditor').click()
  await gp('paper').locator('svg').first().waitFor()
  await gp('profile').selectOption('score-tab')
  await gp('paper').press('7')
  await gp('paper').press('Enter')
  assert(await gp('undo').isEnabled())
  const edited = await command(page, 'import', () => gp('save').click())
  await option(edited.id)
  assert.notEqual(edited.id, pickup)
  assert.equal(imports.at(-1).gpCopy, true)
  assert(!Object.hasOwn(imports.at(-1), 'firstBar'))
  await closeEditor()
  await reopen(edited.id)
  await el('gpEditor').click()
  await gp('format').selectOption('gp')
  const reopened = await download(page, gp('download'), edited.source.name)
  assert.deepEqual(reopened, Buffer.from(edited.source.data, 'base64'))
  verify(reopened, 'pickup', 7)
  await closeEditor()
  await reopen(pickup)
  assert.deepEqual(await menu('original', input.name), input.buffer)
  verify(await menu('exportGp', 'Timing.gp'), 'pickup', 5)
  const full = await accept('full')
  assert.notEqual(full, pickup)
  verify(await menu('exportGp', 'Timing.gp'), 'full', 5)

  const batch = key => app.locator('[data-batch="' + key + '"]')
  const viewport = page.viewportSize()
  try {
    await el('libraryMenu').locator('summary').click()
    await el('batch').click()
    await page.setViewportSize({ width: 390, height: 844 })
    await batch('files').setInputFiles([input, { ...input, name: 'Next.ptb' }, file('Complete.ptb', powerTabFixture())])
    await batch('run').click()
    await panel.waitFor()
    assert.equal(await ptb('path').textContent(), input.name)
    assert(await panel.evaluate(node => node.scrollWidth <= node.clientWidth))
    await panel.screenshot({ path: join(directory, 'phone-music-powertab.png') })
    await ptb('stop').click()
    await batch('run').waitFor()
    assert(await batch('download').isHidden())
    await batch('run').click()
    await ptb('path').filter({ hasText: input.name }).waitFor()
    await ptb('cancel').click()
    await ptb('path').filter({ hasText: 'Next.ptb' }).waitFor()
    await ptb('full').click()
    const files = unzipSync(new Uint8Array(await download(page, batch('download'))))
    const report = JSON.parse(new TextDecoder().decode(files['conversion-report.json']))
    assert.deepEqual(report.results.map(row => row.outputs), [[], ['Next.gp'], ['Complete.gp']])
    assert(report.results[0].error)
    verify(files['Next.gp'], 'full', 5)
    await batch('close').click()
    assert.equal(await el('library').inputValue(), full)
    assert.equal(imports.length, start + 3)
  } finally { await page.setViewportSize(viewport) }
  console.info('PowerTab import, pickup and full first bars, independent GP edits and local ZIP retry passed')
}
