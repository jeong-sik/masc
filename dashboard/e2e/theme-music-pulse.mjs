import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { importMidiSource, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'

const rate = 44100
const bytesPerFrame = 4
const leadBytes = 44

function energy(bytes, from, to) {
  const start = leadBytes + Math.round(rate * from) * bytesPerFrame
  const end = leadBytes + Math.round(rate * to) * bytesPerFrame
  let sum = 0
  for (let i = start; i < end; i += 2) sum += bytes.readInt16LE(i) ** 2
  return Math.sqrt(sum / ((end - start) / 2))
}

export async function checkPedalAndPulse(page, app, gp, wave, directory) {
  const panel = app.locator('.ms-gp-editor[open]')
  const tab = key => panel.locator('[data-panel="' + key + '"]')
  const field = key => panel.locator('[data-gp-field="' + key + '"]')
  const action = key => panel.locator('[data-gp-action="' + key + '"]')
  const practice = key => gp('practice').locator('[data-practice="' + key + '"]')
  const transport = key => gp('transport').locator('[data-transport="' + key + '"]')
  async function download(button) {
    const [file] = await Promise.all([page.waitForEvent('download'), button.click()])
    assert.equal(await file.failure(), null)
    return readFile(await file.path())
  }
  async function audio() {
    await gp('format').selectOption('wav')
    await gp('download').click()
    await wave('master').selectOption('dry')
    const data = await download(wave('run'))
    await wave('close').click()
    assert.equal(data.readUInt32LE(24), rate)
    return data
  }

  // Use a continuous organ tone. Its release can be heard in the three
  // rests after this quarter at 100 BPM, even without a live MIDI device.
  await tab('track').click()
  await field('trackProgram').selectOption('19')
  await action('setTrack').click()
  assert.equal(await field('trackProgram').inputValue(), '19')
  const dry = await audio()
  await tab('text').click()
  for (const [position, value] of [['75', 'up'], ['0', 'down']]) {
    await field('position').fill(position)
    await field('position').press('Tab')
    await field('pedal').selectOption(value)
    await action('pedal').click()
  }
  await gp('format').selectOption('mid')
  const bytes = await download(gp('download'))
  const { events, notes } = midiSourcePattern(importMidiSource(new Uint8Array(bytes)))
  const controls = events.filter(e => e.kind === 'channel' && (e.bytes[0] & 0xf0) === 0xb0 && e.bytes[1] === 64)
  assert.deepEqual(controls.map(e => [e.tick, e.bytes[2]]), [[0, 127], [2880, 0]])
  assert.deepEqual(notes.map(n => [n.start, n.duration]), [[0, 960]])
  const held = await audio()
  assert.equal(held.length, dry.length)
  assert(dry.subarray(leadBytes, leadBytes + Math.round(rate / 2) * bytesPerFrame)
    .equals(held.subarray(leadBytes, leadBytes + Math.round(rate / 2) * bytesPerFrame)))
  const off = energy(dry, 1.1, 1.6), on = energy(held, 1.1, 1.6), after = energy(held, 2.2, 2.4)
  assert(on > off && on > after, JSON.stringify({ on, off, after }))
  console.info('GP pedal WAV RMS before, held and released', { off, on, after })

  await tab('practice').click()
  await practice('settings').locator('summary').press('Space')
  await practice('clickVolume').press('Home')
  assert.equal(await practice('clickVolume').inputValue(), '0')
  await practice('countInBars').selectOption('2')
  await practice('visualMetronome').click()
  await practice('countIn').click()
  await practice('metronome').click()
  const position = () => Promise.all(['track', 'bar', 'voice', 'beat'].map(key => gp(key).inputValue()))
  const selected = await position()
  await gp('repeat').click()
  const phase = value => panel.locator('[data-practice=pulse][data-phase=' + value + ']')
  await phase('counting').waitFor()
  await transport('stop').click()
  assert(await practice('pulse').isHidden())
  assert.deepEqual(await position(), selected)
  await gp('repeat').click()
  await phase('counting').waitFor()
  await page.waitForFunction(() => document.querySelector(
    '.ms-gp-editor[open] [data-practice=pulse][data-phase=counting] [data-practice=phase]')?.textContent.includes('2/2'))
  await phase('playing').waitFor()
  assert.equal(await practice('pulse').getAttribute('aria-valuemax'), '4')
  await panel.screenshot({ path: join(directory, 'desktop-gp-pulse.png') })
  await tab('text').click()
  await field('tempo').fill('60')
  await action('tempo').click()
  assert.equal(await transport('tempo').textContent(), '♩60')
  await gp('undo').click()
  assert.equal(await transport('tempo').textContent(), '♩100')
  assert.equal(await gp('transport').getAttribute('data-state'), 'playing')
  assert.deepEqual(await position(), selected)
  await tab('practice').click()
  await phase('playing').waitFor()
  await transport('pause').click()
  await phase('paused').waitFor()
  await transport('pause').click()
  await phase('playing').waitFor()
  // Nothing is restarted here. Only a return to the chosen range can
  // produce another count after disabling the opening count.
  await practice('countIn').click()
  await practice('countBetween').click()
  assert.equal(await practice('countIn').getAttribute('aria-pressed'), 'false')
  await phase('counting').waitFor()
  assert.equal(await gp('transport').getAttribute('data-state'), 'playing')
  assert.deepEqual(await position(), selected)
  await page.waitForFunction(() => document.querySelector(
    '.ms-gp-editor[open] [data-practice=pulse][data-phase=counting] [data-practice=phase]')?.textContent.includes('2/2'))
  await panel.screenshot({ path: join(directory, 'desktop-gp-count-between.png') })
  await phase('playing').waitFor()
  await practice('countBetween').click()
  assert.deepEqual(await position(), selected)
  await transport('stop').click()
  assert(await practice('pulse').isHidden())
  // Practice settings stay outside score history. Undo the two pedal
  // changes and verify their effect before restoring the original program.
  await gp('undo').click()
  await gp('undo').click()
  await gp('format').selectOption('mid')
  const restored = midiSourcePattern(importMidiSource(new Uint8Array(await download(gp('download')))))
  assert(!restored.events.some(e => e.kind === 'channel' && (e.bytes[0] & 0xf0) === 0xb0 && e.bytes[1] === 64))
  await gp('undo').click()
  assert(await gp('undo').isDisabled())
  console.info('GP silent opening and repeat counts, live worklet meter, tempo undo, pause, resume and stop passed')
}
