import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'

const header = 44, rate = 44100, stride = 4
const at = time => header + Math.round(rate * time) * stride

function markerWave(template) {
  const file = Buffer.from(template)
  file.fill(0, header)
  for (let i = at(0.2); i < at(1.8); i += stride) {
    file.writeInt16LE(8192, i)
    file.writeInt16LE(-4096, i + 2)
  }
  return file
}

export async function checkGpBacking(page, app, gp, wave, directory, template) {
  const panel = app.locator('.ms-gp-editor[open]')
  const field = key => gp('recording').locator('[data-backing="' + key + '"]')
  async function download(button) {
    const [file] = await Promise.all([page.waitForEvent('download'), button.click()])
    assert.equal(await file.failure(), null)
    return readFile(await file.path())
  }
  await panel.locator('[data-panel=backing]').click()
  const audio = markerWave(template)
  await field('file').setInputFiles({ name: 'mark.wav', mimeType: 'audio/wav', buffer: audio })
  await field('sound').waitFor()
  await field('pan').fill('-100')
  await field('applySound').click()
  await field('volume').fill('50')
  await field('solo').click()
  assert.equal(await field('solo').getAttribute('aria-pressed'), 'true')
  await field('wave').scrollIntoViewIfNeeded()
  await gp('repeat').click()
  await page.waitForFunction(() => {
    const playhead = document.querySelector('[data-gp=recording] [data-backing=cursor]')
    return playhead?.getAttribute('visibility') === 'visible' && Number(playhead.getAttribute('x1')) > 50
  })
  await gp('repeat').click()
  await panel.screenshot({ path: join(directory, 'desktop-gp-backing.png') })
  const copy = await download(field('embed'))
  const restored = engine.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(copy), new engine.Settings())
  assert(Buffer.from(restored.backingTrack.rawAudioFile).equals(audio))
  await gp('format').selectOption('wav')
  await gp('download').click()
  assert.equal(await wave('backing').isChecked(), false)
  await wave('level').selectOption('playback')
  await wave('backing').check()
  await wave('track').selectOption({ value: '1' })
  assert(await wave('backing').isDisabled())
  await wave('track').selectOption({ value: '0' })
  assert.equal(await wave('backing').isChecked(), false)
  await wave('range').selectOption({ value: '1' })
  await wave('backing').check()
  await app.locator('.ms-wave-export').screenshot({ path: join(directory, 'desktop-gp-backing-mix.png') })
  const mix = await download(wave('run'))
  assert.equal(await wave('backing').isChecked(), false)
  await wave('close').click()
  assert.equal(mix.readUInt32LE(24), rate)
  const sample = time => [mix.readInt16LE(at(time)), mix.readInt16LE(at(time) + 2)]
  assert.deepEqual(sample(0.1), [0, 0])
  assert.deepEqual(sample(2), [0, 0])
  const [left, right] = sample(1)
  // The browser converts between the decoder and export sample rates.
  assert(Math.abs(left - 4096) <= 4, JSON.stringify({ left, right }))
  assert.equal(right, 0)
  await field('remove').click()
  await gp('download').click()
  assert(await wave('backingRow').isHidden())
  await wave('close').click()
  console.info('GP backing clock, original file, solo WAV sample and consent reset passed', { left, right })
}
