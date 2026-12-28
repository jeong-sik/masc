import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'

export async function checkTuning(page, app, dialog, pick, action, control, download, directory, size) {
  await pick('format').selectOption('gp')
  const read = async () => new Uint8Array(await download(page, pick('download'), 'gp'))
  const original = await read()
  const panel = name => dialog.locator('[data-panel="' + name + '"]')
  await panel('transpose').click()
  await control('tuningPreset').selectOption('7현 기타')
  assert.equal(await control('stringCount').inputValue(), '7')
  assert.equal(await control('tuning-7').inputValue(), 'B1')
  await control('tuningLabel').fill('연습용 7현')
  await control('capo').fill('2')
  await control('fretCount').fill('22')
  await control('keep').selectOption('frets')
  await panel('view').click()
  await panel('transpose').click()
  assert.equal(await control('tuningLabel').inputValue(), '연습용 7현')
  assert.equal(await control('keep').inputValue(), 'frets')
  await app.evaluate(({ transport }) => { transport.previewPitches = [] })
  await action('hearString-7').click()
  await page.waitForFunction(({ transport }) => transport.previewPitches.length, app)
  assert.deepEqual(await app.evaluate(({ transport }) => transport.previewPitches), [37])
  await action('retunePreview').click()
  const preview = action('retune').locator('..').locator('output')
  await preview.waitFor()
  assert.equal(await preview.evaluate(node => node.classList.contains('is-error')), false, await preview.textContent())
  await dialog.screenshot({ path: join(directory, size + '-gp-tuning.png') })
  assert.deepEqual(await read(), original)
  await action('retune').click()
  assert(await pick('undo').isEnabled())
  assert.equal(await control('fretCount').inputValue(), '22')
  assert.equal(await control('tuningLabel').inputValue(), '연습용 7현')
  const part = importer.ScoreLoader.loadScoreFromBytes(await read()).tracks[0].staves[0]
  assert.deepEqual([...part.tuning], [64, 59, 55, 50, 45, 40, 35])
  assert.equal(part.capo, 2)
  const note = part.bars[0].voices[0].beats[0].notes[0]
  assert.deepEqual([note.realValue, note.fret, note.string], [66, 0, 7])
  await pick('undo').click()
  assert(await pick('undo').isDisabled())
  assert.equal(await control('stringCount').inputValue(), '6')
  assert.deepEqual(await read(), original)
  console.info(size, 'GP seventh string with capo, preview, fingering, saved score and undo passed')
}

export async function checkTransposition(page, dialog, pick, action, control, download, directory, size) {
  await pick('format').selectOption('gp')
  async function read() {
    const bytes = new Uint8Array(await download(page, pick('download'), 'gp'))
    return importer.ScoreLoader.loadScoreFromBytes(bytes).tracks[0].staves[0].bars
      .map(bar => ({
        key: bar.keySignature,
        notes: bar.voices[0].beats.flatMap(beat => beat.notes.map(note => [note.realValue, beat.playbackStart])),
        chord: bar.voices[0].beats[0].chord?.name,
        strings: bar.voices[0].beats[0].chord?.strings,
      }))
  }
  const before = await read()
  assert.equal(before[0].chord, 'C/E')
  assert.equal(before[0].key, -1)
  await dialog.locator('[data-panel=transpose]').click()
  await control('transposeScope').selectOption('score')
  await control('transposeMode').selectOption('interval')
  await control('transposeNumber').selectOption({ value: '2' })
  await control('transposeQuality').selectOption('major')
  await control('transposeKeys').check()
  await control('transposeChords').check()
  await action('transposePreview').click()
  const result = action('transpose').locator('..').locator('output')
  await result.waitFor()
  assert(!await result.evaluate(node => node.classList.contains('is-error')), await result.textContent())
  await result.scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-transpose.png') })
  assert.deepEqual(await read(), before)
  await action('transpose').click()
  const after = await read()
  assert.equal(after[0].key, 1)
  assert.equal(after[0].chord, 'D/F#')
  assert.deepEqual(after[0].notes, before[0].notes.map(([pitch, time]) => [pitch + 2, time]))
  assert(after[0].strings.some((fret, i) => fret !== before[0].strings[i]))
  assert.deepEqual(after.slice(1), before.slice(1))
  await pick('undo').click()
  assert.deepEqual(await read(), before)
  console.info(size, 'GP transposition kept beat times, moved key, diagram and slash bass, and undid together')
}
