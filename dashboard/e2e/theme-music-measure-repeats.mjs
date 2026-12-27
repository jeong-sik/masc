import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { unzipSync } from 'fflate'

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
}
