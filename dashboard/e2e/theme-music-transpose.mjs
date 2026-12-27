import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'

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
