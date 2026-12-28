import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { unzipSync } from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'

async function download(page, button, extension) {
  const [file] = await Promise.all([page.waitForEvent('download'), button.click()])
  assert.equal(await file.failure(), null)
  assert(file.suggestedFilename().endsWith('.' + extension))
  return readFile(await file.path())
}

export async function checkMeasureRepeats(page, app, el, gp, directory) {
  const tex = new engine.importer.AlphaTexImporter()
  tex.initFromString(String.raw`\track "Guitar" \instrument 25 :4 (0.1 3.2) r r r | :1 r | :1 2.1 | :1 r | :1 r`,
    new engine.Settings())
  const score = tex.readScore()
  score.title = 'Repeat check'
  const measures = score.tracks[0].staves[0].bars
  const { None, Simple, FirstOfDouble, SecondOfDouble } = engine.model.SimileMark
  measures[1].simileMark = Simple
  measures[3].simileMark = FirstOfDouble
  measures[4].simileMark = SecondOfDouble
  const original = Buffer.from(new engine.exporter.Gp7Exporter().export(score))

  await gp('close').click()
  const editor = app.locator('.ms-gp-editor[open]')
  await editor.waitFor({ state: 'detached' })
  await el('file').setInputFiles({ name: 'Repeats.gp', mimeType: 'application/octet-stream', buffer: original })
  await el('name').filter({ hasText: score.title }).waitFor({ state: 'attached' })
  await el('gpEditor').click()
  await gp('paper').locator('svg').first().waitFor()
  await editor.screenshot({ path: join(directory, 'desktop-gp-measure-repeats.png') })
  for (const extension of ['musicxml', 'mxl']) {
    await gp('format').selectOption(extension)
    const file = await download(page, gp('download'), extension)
    const bars = engine.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(file)).tracks[0].staves[0].bars
    assert.deepEqual(bars.map(bar => bar.simileMark), [None, Simple, None, FirstOfDouble, SecondOfDouble])
    // Read the actual download as an application that ignores repeat marks.
    const bytes = extension === 'mxl' ? unzipSync(new Uint8Array(file))['score.musicxml'] : file
    const literal = await page.evaluate(xml => {
      const doc = new DOMParser().parseFromString(xml, 'application/xml')
      for (const style of doc.querySelectorAll('measure-style')) style.remove()
      return new XMLSerializer().serializeToString(doc)
    }, new TextDecoder().decode(bytes))
    const staves = engine.importer.ScoreLoader.loadScoreFromBytes(new TextEncoder().encode(literal)).tracks[0].staves
    const notes = staves[0].bars.map(bar => bar.voices[0].beats.flatMap(beat =>
      beat.notes.map(note => [beat.displayStart, beat.displayDuration, note.string, note.fret])))
    const chord = [[0, 960, 6, 0], [0, 960, 5, 3]]
    const whole = [[0, 3840, 6, 2]]
    assert.deepEqual(notes, [chord, chord, whole, chord, whole])
  }
  await gp('format').selectOption('gp')
  assert((await download(page, gp('download'), 'gp')).equals(original))
  assert(await gp('undo').isDisabled())
  console.info('GP repeat marks, expanded MusicXML and MXL notes, and unchanged GP bytes passed')

  const action = name => editor.locator('[data-gp-action="simile' + name + '"]')
  async function change(name) {
    await action(name).click()
    const status = gp('message')
    assert.equal(await status.evaluate(node => node.classList.contains('is-error')), false, await status.innerText())
    assert(await gp('undo').isEnabled())
  }
  const go = async bar => {
    await gp('bar').fill(String(bar))
    await gp('bar').press('Tab')
    assert.equal(await gp('bar').inputValue(), String(bar))
  }
  const file = async extension => {
    await gp('format').selectOption(extension)
    return new Uint8Array(await download(page, gp('download'), extension))
  }
  const reopen = async () => engine.importer.ScoreLoader.loadScoreFromBytes(await file('gp')).tracks[0].staves[0].bars
  const played = async () => midiSourcePattern(importMidiSource(await file('mid'))).notes
    .map(n => [n.start, n.duration, n.pitch, n.velocity])
  const originalNotes = await played()
  assert.equal(originalNotes.length, 8)
  await editor.locator('[data-panel=measures]').click()
  await go(5)
  await change('Clear')
  await go(2)
  await change('Clear')
  assert((await reopen()).every(bar => !bar.simileMark))
  assert.equal((await played()).length, 3)
  await change('Single')
  await go(4)
  await change('Double')
  assert.deepEqual((await reopen()).map(bar => bar.simileMark), [None, Simple, None, FirstOfDouble, SecondOfDouble])
  assert.deepEqual(await played(), originalNotes)
  await go(5)
  await action('Expand').waitFor()
  await editor.screenshot({ path: join(directory, 'desktop-gp-simile.png') })
  await change('Expand')
  await go(2)
  await change('Expand')
  const expanded = await reopen()
  assert(expanded.every(bar => !bar.simileMark))
  const positions = bar => bar.voices[0].beats.flatMap(b => b.notes.map(n => [n.string, n.fret]))
  assert.deepEqual(expanded.map(positions), [0, 0, 2, 0, 2].map(i => positions(measures[i])))
  assert.deepEqual(await played(), originalNotes)
  await gp('undo').click()
  assert.equal((await reopen())[1].simileMark, Simple)
  await gp('redo').click()
  assert.deepEqual(await played(), originalNotes)
  console.info('GP single and double signs written and expanded from either half with all eight attacks intact')
}
