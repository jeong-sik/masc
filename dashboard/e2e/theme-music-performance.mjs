import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'
import { importMidiSource, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'

const heard = midi => midiSourcePattern(midi).notes
  .map(({ start, duration, velocity, pitch, channel, port }) => [start, duration, velocity, pitch, channel, port])
  .sort(([a], [b]) => a - b)

async function checkKeyboardExport(page, base) {
  const result = await page.evaluate(async base => {
    const engine = await import(base + 'alphaTab.mjs')
    const zip = await import(base + 'fflate.mjs')
    const { openGpArchive } = await import(base + 'studio-web/gp-archive.mjs')
    const { editPitch, tieForward } = await import(base + 'studio-web/gp-pitches.mjs')
    const { studioGp } = await import(base + 'studio-web/gp-staff-input.mjs')
    const { setAutomation } = await import(base + 'studio-web/gp-measures.mjs')
    const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
    const open = input => openGpArchive(input, { engine, zip })
    const keys = open('\\staff {score} \\tuning piano \\instrument 0 :2 c4 c4')
    keys.edit(setAutomation(at, 'Tempo', 0, 93.75, false, '2'))
    keys.edit(tieForward(at))
    keys.edit(editPitch({ ...at, beat: 1 }, 'add', { midi: 61 }))
    const copy = studioGp(engine, zip, keys.current.score)
    const raw = engine.importer.ScoreLoader.loadScoreFromBytes(copy, new engine.Settings())
    const [first, second] = raw.tracks[0].staves[0].bars[0].voices[0].beats
    const restored = open(copy)
    const staff = restored.current.score.tracks[0].staves[0]
    const midi = [...restored.performance().bytes]
    keys.undo()
    return { bpm: raw.masterBars[0].tempoAutomations[0].value, slots: new Set(second.notes.map(n => n.string)).size,
      tied: first.notes[0].tieDestination === second.notes.find(n => n.isTieDestination), keys: !staff.isStringed,
      undo: keys.current.score.tracks[0].staves[0].bars[0].voices[0].beats[1].notes.length, midi }
  }, base)
  const { midi, ...summary } = result
  assert.deepEqual(summary, { bpm: 93.75, slots: 2, tied: true, keys: true, undo: 1 })
  const notes = midiSourcePattern(importMidiSource(new Uint8Array(midi))).notes
  assert.deepEqual(notes.map(n => [n.pitch, n.start, n.duration]), [[60, 0, 3840], [61, 1920, 1920]])
  assert.equal(notes[1].seconds, 1.28)
  console.info('GP keyboard tie, new note and fractional tempo', summary)
}

async function checkPickupReturn(page, base) {
  const result = await page.evaluate(async base => {
    const engine = await import(base + 'alphaTab.mjs')
    const zip = await import(base + 'fflate.mjs')
    const { openGpArchive } = await import(base + 'studio-web/gp-archive.mjs')
    const { setMeasure } = await import(base + 'studio-web/gp-measures.mjs')
    const open = input => openGpArchive(input, { engine, zip })
    const song = open('\\track "Pick" \\instrument 25 :8 0.1 | :1 1.1 | :1 2.1')
    const at = bar => ({ track: 0, staff: 0, voice: 0, bar, beat: 0, note: 0 })
    song.edit(setMeasure(at(0), { pickup: true }))
    song.edit(setMeasure(at(1), { target: 'Fine' }))
    song.edit(setMeasure(at(2), { jump: 'DaCapoAlFine' }))
    const output = open(song.current.bytes).performance()
    return { bars: output.bars.map(b => b.index), bytes: [...output.bytes] }
  }, base)
  const notes = midiSourcePattern(importMidiSource(Uint8Array.from(result.bytes))).notes
  const attacks = notes.map(note => [note.start, note.pitch])
  assert.deepEqual(result.bars, [0, 1, 2, 1])
  assert.deepEqual(attacks, [[0, 64], [480, 65], [4320, 66], [8160, 65]])
  console.info('GP pickup and D.C. al Fine', JSON.stringify({ bars: result.bars, attacks }))
}

export async function checkPerformance(page, base, dialog, pick, action, field, download, directory, size) {
  if (size === 'desktop') {
    await checkKeyboardExport(page, base)
    await checkPickupReturn(page, base)
  }
  const reopen = async gp => importMidiSource(new Uint8Array(await page.evaluate(async ({ base, encoded }) => {
    const engine = await import(base + 'alphaTab.mjs')
    const zip = await import(base + 'fflate.mjs')
    const { openGpArchive } = await import(base + 'studio-web/gp-archive.mjs')
    const source = Uint8Array.from(atob(encoded), c => c.charCodeAt(0))
    return [...openGpArchive(source, { engine, zip }).performance().bytes]
  }, { base, encoded: gp.toString('base64') })))
  const tab = name => dialog.locator('[data-panel="' + name + '"]')
  const get = async format => {
    await pick('format').selectOption(format)
    return download(page, pick('download'), format)
  }
  const plain = heard(importMidiSource(await get('mid')))
  assert.deepEqual(plain[0].slice(0, 2), [0, 960])
  await pick('bar').fill('1')
  await pick('bar').press('Tab')
  await pick('beat').selectOption('0')
  await pick('paper').press('Shift+f')
  assert(await field('performanceDuration').evaluate(el => document.activeElement === el))
  await field('performanceScope').selectOption('note')
  await field('performanceDuration').fill('50')
  await field('performanceOffset').fill('120')
  await field('performanceDb').fill('-6')
  await action('applyPerformance').click()
  assert.equal(await action('resetPerformance').isEnabled(), true)
  await field('interpretationAccent').fill('3')
  await action('applyInterpretation').click()
  await field('performanceScope').scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-performance.png') })
  const midi = heard(importMidiSource(await get('mid')))
  assert.deepEqual(midi[0].slice(0, 4), [120, 480, Math.round(plain[0][2] * 10 ** (-6 / 20)), plain[0][3]])
  assert.equal(midi[1][0], 960)
  assert(midi[2][2] > plain[2][2])
  const gp = await get('gp')
  const written = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(gp))
  const beat = written.tracks[0].staves[0].bars[0].voices[0].beats[0]
  assert.deepEqual([beat.displayStart, beat.displayDuration], [0, 960])
  assert.deepEqual(heard(await reopen(gp)), midi)
  for (let i = 0; i < 2; i++) await pick('undo').click()
  assert.deepEqual(heard(importMidiSource(await get('mid'))), plain)
  await tab('track').click()
  await field('newTrackKind').selectOption('drums')
  await action('addTrack').click()
  await tab('notes').click()
  await action('addBeat').click()
  // GP articulation numbers and output keys can differ. Adding a hit can
  // also rebuild the kit and reorder its option values.
  for (const key of [36, 38]) {
    const option = field('drum').getByRole('option', { name: 'MIDI ' + key + ' ·' }).first()
    const id = await option.getAttribute('value')
    assert.notEqual(id, null)
    await field('drum').selectOption(id)
    await action('addNote').click()
  }
  await tab('drums').click()
  await field('drumPan-36').fill('-24')
  await field('drumPan-38').fill('24')
  await action('drumMix').click()
  await dialog.screenshot({ path: join(directory, size + '-gp-drum-mix.png') })
  const kit = midiSourcePattern(importMidiSource(await get('mid')))
  const drums = kit.notes.filter(n => n.channel === 9).sort((a, b) => a.pitch - b.pitch)
  assert.deepEqual(drums.map(n => n.pitch), [36, 38])
  assert.notEqual(drums[0].port, drums[1].port)
  const pans = drums.map(hit => kit.events.findLast(e => e.kind === 'channel' && e.port === hit.port &&
    e.tick <= hit.start && e.bytes[0] === 0xb9 && e.bytes[1] === 10).bytes[2])
  assert.equal(pans[1] - pans[0], 48)
  const copy = await reopen(await get('gp'))
  assert.deepEqual(heard(copy), heard(importMidiSource(await get('mid'))))
  for (let i = 0; i < 5; i++) await pick('undo').click()
  assert.equal(await pick('undo').isDisabled(), true)
  assert.equal(await pick('track').locator('option').count(), 1)
  await pick('format').selectOption('gp')
  console.info(size, 'Music note sound, accent, TAB and GP/MIDI drum ports', {
    start: midi[0][0], length: midi[0][1], pans, ports: drums.map(d => d.port),
  })
}
