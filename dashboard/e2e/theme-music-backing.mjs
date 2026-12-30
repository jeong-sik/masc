import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
import * as engine from '@coderline/alphatab'
import { embeddedBacking } from '../../tools/alphatex/studio-web/backing-gp.mjs'
import { takeOut } from './theme-music-buttons.mjs'

// The page's own limit runs in its frames, and a page that is stuck runs none.
// Firefox before 164 can stick here on PulseAudio (bug 2087988).
const STUCK_MS = 25_000
async function answeredByPage(answer) {
  const stuck = wait(STUCK_MS, undefined, { ref: false }).then(() => {
    throw new Error('The page stopped answering while it played the backing')
  })
  await Promise.race([answer, stuck])
}

// Use the one-note fixture just rendered by the real Studio worker.
// No user recording, host audio input, filesystem permission or external song.
export async function checkBacking(page, app, url, directory, audio, bars) {
  const panel = app.locator('[data-el=backing]')
  const field = key => panel.locator('[data-backing="' + key + '"]')
  const wave = key => panel.locator('[data-backing-wave="' + key + '"]')
  const ready = async () => {
    await panel.locator('section:not([inert])').waitFor()
    assert.equal(await panel.locator('[role=alert]').textContent(), '')
  }
  const save = async key => {
    const [file] = await Promise.all([page.waitForEvent('download'), field(key).click()])
    assert.equal(await file.failure(), null)
    return readFile(await file.path())
  }
  await takeOut(app, 'backing')
  await panel.locator('summary').click()
  await field('file').setInputFiles({ name: 'signal.wav', mimeType: 'audio/wav', buffer: audio })
  await ready()
  const grip = panel.locator('[data-backing-bar="1"]')
  await grip.scrollIntoViewIfNeeded()
  const box = await field('wave').boundingBox()
  const start = box.x + 5, y = box.y + 8
  await page.mouse.move(start, y)
  await page.mouse.down()
  await page.mouse.move(start + box.width / 8, y, { steps: 4 })
  await page.mouse.up()
  const seconds = Number(await grip.getAttribute('aria-valuenow'))
  assert(Math.abs(seconds - (audio.length - 44) / (44100 * 4 * 8)) < 0.015, 'dragged first bar to ' + seconds)
  await wave('in').press('Shift+ArrowRight')
  assert.equal(Number(await field('inSeconds').inputValue()), 0.1)
  await field('undo').click()
  assert.equal(Number(await field('inSeconds').inputValue()), 0)
  await field('redo').click()
  await wave('zoomIn').click()
  assert(await wave('scroll').isVisible())
  await wave('fit').click()
  await field('mode').selectOption('elastic')
  await field('semitones').fill('1')
  await field('cents').fill('-7')
  await field('pan').fill('-20')
  await field('filter').selectOption('cutBass')
  await field('applySound').click()
  await ready()
  await field('solo').click()
  assert.equal(await field('solo').getAttribute('aria-pressed'), 'true')
  await field('percent').fill('50')
  await field('seconds').fill('1.2')
  await field('apply').click()
  const middle = panel.locator('[data-backing-bar="1"][data-backing-position="0.5"]')
  await middle.press('Shift+ArrowRight')
  assert.equal(Number(await middle.getAttribute('aria-valuenow')), 1.3)
  assert.equal(Number(await panel.locator('[data-backing-position="0"]').getAttribute('aria-valuenow')), seconds)
  const controls = await save('saveSettings')
  const saved = JSON.parse(controls.toString('utf8'))
  assert.equal(saved.settings.cents, 93)
  assert.equal(saved.settings.inSeconds, 0.1)
  assert.equal(saved.settings.pan, -0.2)
  assert.equal(saved.settings.filter, 'cutBass')
  assert.equal(saved.settings.solo, true)
  assert.deepEqual(saved.markers, [{ bar: 1, seconds }, { bar: 1, position: 0.5, seconds: 1.3 }])
  assert(!Object.hasOwn(saved, 'bytes') && !Object.hasOwn(saved, 'name'))
  await field('dry').click()
  await ready()
  assert.equal(await field('mode').inputValue(), 'tape')
  await field('reset').click()
  assert.equal(await middle.count(), 0)
  await field('settingsFile').setInputFiles({ name: 'settings.json', mimeType: 'application/json', buffer: controls })
  await ready()
  assert.equal(Number(await middle.getAttribute('aria-valuenow')), 1.3)
  assert.equal(await field('mode').inputValue(), 'elastic')
  assert.equal(await field('solo').getAttribute('aria-pressed'), 'true')
  await field('wave').scrollIntoViewIfNeeded()
  await page.screenshot({ path: join(directory, 'desktop-music-backing.png') })
  const gp = await save('embed')
  const reopened = engine.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(gp), new engine.Settings())
  const back = embeddedBacking(reopened, bars)
  assert(Buffer.from(back.bytes).equals(audio))
  assert.equal(Math.round(back.markers[0].seconds * 44100), Math.round(seconds * 44100))
  assert.equal(back.markers.length, 2)
  assert.deepEqual(back.markers[1], { bar: 1, position: 0.5, seconds: 1.3 })
  const play = app.locator('[data-el=play]')
  await play.click()
  await answeredByPage(field('cursor').evaluate(node => new Promise((resolve, reject) => {
    const limit = performance.now() + 15000
    function frame() {
      if (node.getAttribute('visibility') === 'visible' && Number(node.getAttribute('x1')) > 85) return resolve()
      if (performance.now() >= limit) return reject(new Error('No audio position from the real backing worklet'))
      requestAnimationFrame(frame)
    }
    frame()
  })))
  if (await play.getAttribute('data-mode') === 'playing') await play.click()
  await field('remove').click()
  assert(await field('sound').isHidden())
  await panel.locator('summary').click()
  const levels = await page.evaluate(async base => {
    const { originalSound, filteredClip } = await import(base + 'studio-web/backing-sound.mjs')
    const sampleRate = 48000
    const tone = hz => Float32Array.from({ length: sampleRate }, (_, i) => 0.4 * Math.sin(2 * Math.PI * i * hz / sampleRate))
    const clip = { sampleRate, channels: [tone(80), tone(2000)] }
    const output = await filteredClip(clip, { ...originalSound(1), filter: 'bass' })
    return output.channels.map(channel => {
      const settled = channel.subarray(sampleRate / 2)
      return Math.sqrt(settled.reduce((sum, x) => sum + x * x, 0) / settled.length)
    })
  }, url)
  assert(levels[0] > 0.24 && levels[1] < 0.01, 'low pass levels ' + JSON.stringify(levels))
  console.info('Music backing waveform, tuning, worklet and GP roundtrip', { seconds, levels, bytes: back.bytes.length })
}
