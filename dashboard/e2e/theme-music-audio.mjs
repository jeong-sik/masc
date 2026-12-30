import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { unzipSync } from 'fflate'
import { openTab } from './theme-music-tabs.mjs'

const rate = 44100
const bytesPerFrame = 4
const leadBytes = 44

async function save(page, wave, extension) {
  try {
    const [file] = await Promise.all([
      page.waitForEvent('download', { timeout: 30000 }),
      wave('run').click(),
    ])
    assert(file.suggestedFilename().endsWith('.' + extension))
    assert.equal(await file.failure(), null)
    return await readFile(await file.path())
  } catch (error) {
    console.error('Audio export of', extension, await wave('message').textContent())
    throw error
  }
}

// The standalone fixture is a single note rendered with the actual bundled
// SoundFont. Decode downloads at the producer's rate to avoid resampling.
async function decoded(page, data, reference) {
  return page.evaluate(async ({ data, reference }) => {
    const file = text => Uint8Array.from(atob(text), char => char.charCodeAt(0)).buffer
    const audio = await new OfflineAudioContext(2, 1, 44100).decodeAudioData(file(data))
    const expected = reference ? new DataView(file(reference)) : null
    let peak = 0, mismatch = 0
    for (let ch = 0; ch < audio.numberOfChannels; ch++) {
      const values = audio.getChannelData(ch)
      for (let i = 0; i < values.length; i++) {
        peak = Math.max(peak, Math.abs(values[i]))
        if (expected && Math.round(values[i] * 32768) !== expected.getInt16((2 * i + ch) * 2, true)) mismatch++
      }
    }
    return { rate: audio.sampleRate, frames: audio.length, channels: audio.numberOfChannels, peak, mismatch }
  }, { data: data.toString('base64'), reference: reference?.toString('base64') })
}

export async function checkAudioFiles(page, app, wave, gp, mixed, directory) {
  const samples = mixed.subarray(leadBytes)
  const frames = samples.length / bytesPerFrame
  await wave('format').selectOption('aiff')
  const aiff = await save(page, wave, 'aiff')
  assert.equal(aiff.readUInt32BE(22), frames)
  assert(aiff.subarray(54).swap16().equals(samples), 'AIFF must preserve signed stereo PCM')

  const summary = {}
  for (const kind of ['flac', 'ogg', 'mp3']) {
    await wave('format').selectOption(kind)
    if (kind === 'mp3') {
      await wave('mp3Mode').selectOption('vbr')
      await app.locator('.ms-wave-export').screenshot({ path: join(directory, 'desktop-gp-encoder.png') })
    }
    const file = await save(page, wave, kind)
    const info = await decoded(page, file, kind === 'flac' ? samples : undefined)
    assert.equal(info.rate, rate)
    assert.equal(info.channels, 2)
    assert(info.peak > 0)
    if (kind === 'flac') {
      assert.equal(info.frames, frames)
      assert.equal(info.mismatch, 0)
    } else {
      // Lossy streams may have codec frame padding. Never accept an
      // empty, truncated or header-only stream as a decoded song.
      assert(Math.abs(info.frames - frames) <= 2 * 1152, JSON.stringify(info))
    }
    summary[kind] = { ...info, bytes: file.length }
  }
  console.info('Music encoders reopened', JSON.stringify({ aiff: aiff.length, ...summary }))

  await wave('close').click()
  await openTab(app, 'track')
  await app.locator('[data-gp-action=duplicateTrack]').click()
  assert.equal(await gp('track').locator('option').count(), 2)
  await gp('download').click()
  await wave('track').selectOption('stems')
  await wave('range').selectOption({ index: 1 })
  await wave('countIn').check()
  await wave('metronome').check()
  await wave('level').selectOption('rms')
  await wave('rmsDb').fill('-36')
  await app.locator('.ms-wave-export').screenshot({ path: join(directory, 'desktop-gp-stems.png') })
  // A pointer press commits the edited level before the button receives a click.
  assert(await wave('rmsDb').evaluate(input => input === input.ownerDocument.activeElement),
    'Activate ZIP directly from the edited level without an intermediate blur')
  const archive = unzipSync(new Uint8Array(await save(page, wave, 'zip')))
  const names = Object.keys(archive).sort()
  assert.equal(names.length, 2)
  const barFrames = rate * 4 * 60 / 100
  for (const [i, name] of names.entries()) {
    assert(name.startsWith('0' + (i + 1) + '-') && name.endsWith('.wav'))
    const file = Buffer.from(archive[name])
    assert.equal(file.readUInt32LE(40), 2 * barFrames * bytesPerFrame)
    const half = leadBytes + barFrames * bytesPerFrame
    assert(file.subarray(leadBytes, half).some(byte => byte))
    assert(file.subarray(half).some(byte => byte))
    let energy = 0
    for (let j = leadBytes; j < file.length; j += 2) energy += (file.readInt16LE(j) / 32768) ** 2
    const rms = 10 * Math.log10(energy / (4 * barFrames))
    assert(Math.abs(-36 - rms) < 0.1, 'stereo dBFS ' + rms)
    console.info('Music audio stem', { name, frames: 2 * barFrames, rms })
  }
  await wave('close').click()
  await gp('undo').click()
  assert.equal(await gp('track').locator('option').count(), 1)
}
