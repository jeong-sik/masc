import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { once } from 'node:events'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { writeExporterWave } from '../audio.mjs'
import { exportMidiSource, midiSourceFromEvents } from '../midi-source.mjs'

const viewer = fileURLToPath(new URL('../viewer.mjs', import.meta.url))
const riff = '\\title "Riff"\n.\n:4 3.6{b (0 4)} 5.6 7.6 5.6 | 3.5 5.5 7.5 5.5\n'

function exportScore(args, { source = riff, env = process.env } = {}) {
  const directory = mkdtempSync(join(tmpdir(), 'alphatex-export-'))
  const score = join(directory, 'riff.atex')
  writeFileSync(score, source)
  const run = spawnSync(process.execPath, [viewer, score, ...args(directory)], { encoding: 'utf8', env })
  return { directory, run }
}

test('--export-midi writes a Standard MIDI File without a terminal', () => {
  const { directory, run } = exportScore(directory => ['--export-midi', join(directory, 'riff.mid')])
  try {
    assert.equal(run.status, 0, run.stderr)
    assert.equal(JSON.parse(run.stdout).bars, 2)
    const midi = readFileSync(join(directory, 'riff.mid'))
    assert.equal(midi.subarray(0, 4).toString('latin1'), 'MThd')
    assert.equal(midi.readUInt16BE(8), 0, 'SMF format 0')
    assert.equal(midi.subarray(14, 18).toString('latin1'), 'MTrk')
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('a score that does not parse exits 65 with its diagnostics', () => {
  const directory = mkdtempSync(join(tmpdir(), 'alphatex-export-'))
  try {
    const score = join(directory, 'bad.atex')
    writeFileSync(score, '\\title "Bad"\n.\n:4 3.6 }}}\n')
    const run = spawnSync(process.execPath, [viewer, score, '--export-midi', join(directory, 'bad.mid')], { encoding: 'utf8' })
    assert.equal(run.status, 65, run.stderr)
    assert.match(run.stderr, /AT202/)
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('--export-midi does not overwrite an existing file', () => {
  const { directory, run } = exportScore(directory => {
    writeFileSync(join(directory, 'taken.mid'), 'kept')
    return ['--export-midi', join(directory, 'taken.mid')]
  })
  try {
    assert.equal(run.status, 1)
    assert.equal(readFileSync(join(directory, 'taken.mid'), 'utf8'), 'kept')
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('--audio-max-bytes stops a WAV that would pass the limit and leaves no file', () => {
  const { directory, run } = exportScore(directory => ['--audio', join(directory, 'riff.wav'), '--audio-max-bytes', '50000'])
  try {
    assert.equal(run.status, 73, run.stderr)
    assert.match(run.stderr, /passes 50000 bytes/)
    assert.equal(existsSync(join(directory, 'riff.wav')), false)
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('--audio-max-bytes lets a WAV within the limit through', () => {
  const limit = 20 * 1024 * 1024
  const { directory, run } = exportScore(directory => ['--audio', join(directory, 'riff.wav'), '--audio-max-bytes', String(limit)])
  try {
    assert.equal(run.status, 0, run.stderr)
    const size = statSync(join(directory, 'riff.wav')).size
    assert.ok(size > 44 && size <= limit, `a WAV of ${size} bytes`)
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('a limit that is not a positive integer is refused before any file is written', () => {
  const { directory, run } = exportScore(directory => ['--export-midi', join(directory, 'riff.mid'), '--audio', join(directory, 'riff.wav'), '--audio-max-bytes', '0'])
  try {
    assert.equal(run.status, 1)
    assert.match(run.stderr, /--audio-max-bytes must be a positive integer/)
    assert.equal(existsSync(join(directory, 'riff.mid')), false)
    assert.equal(existsSync(join(directory, 'riff.wav')), false)
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('--audio-max-bytes counts the whole file, header included', () => {
  const free = exportScore(directory => ['--audio', join(directory, 'riff.wav')])
  let size
  try {
    assert.equal(free.run.status, 0, free.run.stderr)
    size = statSync(join(free.directory, 'riff.wav')).size
  } finally { rmSync(free.directory, { recursive: true, force: true }) }
  const exact = exportScore(directory => ['--audio', join(directory, 'riff.wav'), '--audio-max-bytes', String(size)])
  try {
    assert.equal(exact.run.status, 0, exact.run.stderr)
    assert.equal(statSync(join(exact.directory, 'riff.wav')).size, size)
  } finally { rmSync(exact.directory, { recursive: true, force: true }) }
  const short = exportScore(directory => ['--audio', join(directory, 'riff.wav'), '--audio-max-bytes', String(size - 1)])
  try {
    assert.equal(short.run.status, 73, short.run.stderr)
    assert.equal(existsSync(join(short.directory, 'riff.wav')), false)
  } finally { rmSync(short.directory, { recursive: true, force: true }) }
})

test('a limit below the 44-byte header refuses even an empty render and writes no file', () => {
  const directory = mkdtempSync(join(tmpdir(), 'alphatex-export-'))
  const silent = { render: () => null }
  try {
    const path = join(directory, 'empty.wav')
    assert.throws(() => writeExporterWave(silent, path, { maxBytes: 43 }), error => error.exitCode === 73)
    assert.equal(existsSync(path), false)
    assert.equal(writeExporterWave(silent, path, { maxBytes: 44 }).durationMs, 0)
    assert.equal(statSync(path).size, 44)
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('--midi-file with --audio synthesizes a read-only WAV without a terminal or library flags', () => {
  const { directory, run: midiRun } = exportScore(directory => ['--export-midi', join(directory, 'riff.mid')])
  try {
    assert.equal(midiRun.status, 0, midiRun.stderr)
    const midiPath = join(directory, 'riff.mid')
    const wavPath = join(directory, 'riff.wav')
    const audioRun = spawnSync(process.execPath, [viewer, '--midi-file', midiPath, '--audio', wavPath], { encoding: 'utf8' })
    assert.equal(audioRun.status, 0, audioRun.stderr)
    assert.ok(JSON.parse(audioRun.stdout).durationMs > 0)
    const wav = readFileSync(wavPath)
    assert.equal(wav.subarray(0, 4).toString('latin1'), 'RIFF')
    assert.equal(wav.subarray(8, 12).toString('latin1'), 'WAVE')
    const refused = spawnSync(process.execPath,
      [viewer, '--midi-file', midiPath, '--audio', join(directory, 'blocked.wav'), '--project-root', join(directory, 'projects')],
      { encoding: 'utf8' })
    assert.equal(refused.status, 1)
    assert.match(refused.stderr, /Read-only MIDI audio export cannot be combined/)
    assert.equal(existsSync(join(directory, 'blocked.wav')), false)
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

// fluidsynth plays the one SoundFont this package has: alphaTab's own.
const font = fileURLToPath(import.meta.resolve('@coderline/alphatab/soundfont/sonivox.sf2'))
const riffSeconds = 4 // two 4/4 bars at alphaTex's default 120 bpm
const wavBytes = seconds => 44 + Math.round(seconds * 44100) * 4
const loudest = (wav, from, to) => {
  let peak = 0
  for (let at = wavBytes(from); at < Math.min(wavBytes(to), wav.length); at += 2) peak = Math.max(peak, Math.abs(wav.readInt16LE(at)))
  return peak
}

test('--soundfont plays the WAV with fluidsynth and lets the last note ring out', () => {
  const { directory, run } = exportScore(directory => ['--audio', join(directory, 'riff.wav'), '--soundfont', font])
  try {
    assert.equal(run.status, 0, run.stderr)
    assert.deepEqual(JSON.parse(run.stdout).audio, { engine: 'fluidsynth', soundfont: 'sonivox.sf2' })
    const wav = readFileSync(join(directory, 'riff.wav'))
    const end = (wav.length - 44) / (44100 * 4)
    assert.ok(end > riffSeconds, `the WAV ends at ${end} s`)
    const whole = loudest(wav, 0, end)
    assert.ok(Math.abs(20 * Math.log10(whole / 32767) + 1) < 0.01, 'the loudest sample sits at -1 dB')
    assert.ok(loudest(wav, riffSeconds, end) > whole / 100, 'the last note still sounds after the last bar')
    assert.ok(loudest(wav, end - 0.001, end) <= whole / 1000, 'the file ends when the note has died away')
    assert.deepEqual(readdirSync(directory).sort(), ['riff.atex', 'riff.wav'])
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('without --soundfont alphaTab plays the WAV and the export says so', () => {
  const { directory, run } = exportScore(directory => ['--audio', join(directory, 'riff.wav')])
  try {
    assert.equal(run.status, 0, run.stderr)
    assert.deepEqual(JSON.parse(run.stdout).audio, { engine: 'alphaSynth', soundfont: 'sonivox.sf2' })
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('--audio-max-bytes shortens the ring of a fluidsynth WAV but refuses to cut the score', () => {
  const limited = (limit, ...flags) => exportScore(directory => ['--audio', join(directory, 'riff.wav'),
    '--soundfont', font, '--audio-max-bytes', String(limit), ...flags])
  const roomForTheScore = wavBytes(riffSeconds) + 1000
  const kept = limited(roomForTheScore)
  try {
    assert.equal(kept.run.status, 0, kept.run.stderr)
    const wav = readFileSync(join(kept.directory, 'riff.wav')), end = (wav.length - 44) / (44100 * 4)
    assert.ok(wav.length >= wavBytes(riffSeconds) && wav.length <= roomForTheScore, `a WAV of ${wav.length} bytes`)
    assert.ok(loudest(wav, end - 0.0005, end) < loudest(wav, 0, end) / 50, 'the shortened ring fades out')
  } finally { rmSync(kept.directory, { recursive: true, force: true }) }
  const refused = limited(wavBytes(riffSeconds) - 1000)
  try {
    assert.equal(refused.run.status, 73, refused.run.stderr)
    assert.deepEqual(readdirSync(refused.directory), ['riff.atex'])
  } finally { rmSync(refused.directory, { recursive: true, force: true }) }
})

test('--audio-max-bytes counts the picture and the MIDI file of the same export', () => {
  const limit = wavBytes(riffSeconds) + 50_000
  const { directory, run } = exportScore(directory => ['--render', join(directory, 'riff.png'),
    '--export-midi', join(directory, 'riff.mid'), '--audio', join(directory, 'riff.wav'),
    '--soundfont', font, '--audio-max-bytes', String(limit)])
  try {
    assert.equal(run.status, 0, run.stderr)
    const bytes = ['riff.png', 'riff.mid', 'riff.wav'].reduce((sum, name) => sum + statSync(join(directory, name)).size, 0)
    assert.ok(bytes <= limit && bytes > limit - 4, `files of ${bytes} bytes`)
  } finally { rmSync(directory, { recursive: true, force: true }) }
})

test('a SoundFont this host cannot play exits 69 and writes no file', () => {
  const missing = exportScore(directory => ['--audio', join(directory, 'riff.wav'), '--soundfont', join(directory, 'absent.sf2')])
  try {
    assert.equal(missing.run.status, 69, missing.run.stderr)
    assert.deepEqual(readdirSync(missing.directory), ['riff.atex'])
  } finally { rmSync(missing.directory, { recursive: true, force: true }) }
  // fluidsynth itself would take a MIDI file in the font's place and play nothing.
  const midi = exportScore(directory => ['--export-midi', join(directory, 'riff.mid')])
  try {
    const run = spawnSync(process.execPath, [viewer, join(midi.directory, 'riff.atex'), '--audio', join(midi.directory, 'riff.wav'),
      '--soundfont', join(midi.directory, 'riff.mid')], { encoding: 'utf8' })
    assert.equal(run.status, 69, run.stderr)
    assert.match(run.stderr, /is not a SoundFont/)
    assert.deepEqual(readdirSync(midi.directory).sort(), ['riff.atex', 'riff.mid'])
  } finally { rmSync(midi.directory, { recursive: true, force: true }) }
  const withoutPlayer = exportScore(directory => ['--audio', join(directory, 'riff.wav'), '--soundfont', font],
    { env: { ...process.env, PATH: tmpdir() } })
  try {
    assert.equal(withoutPlayer.run.status, 69, withoutPlayer.run.stderr)
    assert.match(withoutPlayer.run.stderr, /fluidsynth, which plays the SoundFont, is not on PATH/)
    assert.deepEqual(readdirSync(withoutPlayer.directory), ['riff.atex'])
  } finally { rmSync(withoutPlayer.directory, { recursive: true, force: true }) }
})

test('sound that fluidsynth cut short, as on a full disk, makes no WAV', () => {
  const bin = mkdtempSync(join(tmpdir(), 'alphatex-bin-'))
  try {
    writeFileSync(join(bin, 'fluidsynth'), '#!/bin/sh\nexit 0\n', { mode: 0o755 })
    const { directory, run } = exportScore(directory => ['--audio', join(directory, 'riff.wav'), '--soundfont', font],
      { env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } })
    try {
      assert.equal(run.status, 1, run.stderr)
      assert.match(run.stderr, /wrote only part of the sound/)
      assert.deepEqual(readdirSync(directory), ['riff.atex'])
    } finally { rmSync(directory, { recursive: true, force: true }) }
  } finally { rmSync(bin, { recursive: true, force: true }) }
})

test('stopping the export stops the player and leaves nothing behind', async t => {
  const directory = mkdtempSync(join(tmpdir(), 'alphatex-stop-')), bin = join(directory, 'bin'), pidFile = join(bin, 'pid')
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  mkdirSync(bin)
  writeFileSync(join(bin, 'fluidsynth'), `#!/bin/sh\necho $$ > '${pidFile}'\nexec sleep 60\n`, { mode: 0o755 })
  writeFileSync(join(directory, 'riff.atex'), riff)
  const run = spawn(process.execPath, [viewer, join(directory, 'riff.atex'), '--audio', join(directory, 'riff.wav'), '--soundfont', font],
    { env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } })
  while (!existsSync(pidFile) || !readFileSync(pidFile, 'utf8')) await setTimeout(20)
  run.kill('SIGTERM')
  await once(run, 'exit')
  assert.throws(() => process.kill(Number(readFileSync(pidFile, 'utf8')), 0), { code: 'ESRCH' })
  assert.deepEqual(readdirSync(directory).sort(), ['bin', 'riff.atex'])
})

// A muted part leaves about -114 dB, which raising the loudest sample to a set
// level would turn into full-scale noise.
test('a muted score is refused and a score of rests is silent, not amplified', () => {
  const audio = directory => ['--audio', join(directory, 'riff.wav'), '--soundfont', font]
  const muted = exportScore(audio, { source: '\\track "Muted" {volume 0}\n:4 3.6 5.6 7.6 5.6\n' })
  try {
    assert.equal(muted.run.status, 1, muted.run.stderr)
    assert.match(muted.run.stderr, /made no sound for this score; its parts are muted or too quiet/)
    assert.deepEqual(readdirSync(muted.directory), ['riff.atex'])
  } finally { rmSync(muted.directory, { recursive: true, force: true }) }
  const rests = exportScore(audio, { source: ':1 r | r\n' })
  try {
    assert.equal(rests.run.status, 0, rests.run.stderr)
    const wav = readFileSync(join(rests.directory, 'riff.wav'))
    assert.equal(wav.length, wavBytes(riffSeconds))
    assert.equal(loudest(wav, 0, riffSeconds), 0)
  } finally { rmSync(rests.directory, { recursive: true, force: true }) }
})

const channel = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
const port = (tick, number) => ({ tick, kind: 'meta', type: 0x21, data: [number] })
const note = (status, key) => [channel(0, 0x90 | status, key, 100), channel(960, 0x80 | status, key, 0)]
const end = { tick: 1920, kind: 'meta', type: 0x2f, data: [] }

// What fluidsynth plays of a MIDI file with these events, and what the export says of it.
function exportMidi(t, events, env = process.env) {
  const directory = mkdtempSync(join(tmpdir(), 'alphatex-midi-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  writeFileSync(join(directory, 'song.mid'), exportMidiSource(midiSourceFromEvents([...events, end], { ppq: 480 })))
  const run = spawnSync(process.execPath, [viewer, '--midi-file', join(directory, 'song.mid'), '--audio', join(directory, 'song.wav'),
    '--soundfont', font], { encoding: 'utf8', env })
  assert.equal(run.status, 0, run.stderr)
  return { wav: readFileSync(join(directory, 'song.wav')), audio: JSON.parse(run.stdout).audio }
}
const played = (...song) => exportMidi(...song).wav
// A second synthesizer adds its own silence, which may move a sample by one step.
function sameSound(a, b, message) {
  let apart = Math.abs(a.length - b.length)
  for (let at = 44; at < Math.min(a.length, b.length); at += 2) apart = Math.max(apart, Math.abs(a.readInt16LE(at) - b.readInt16LE(at)))
  assert.ok(apart <= 1, `${message}: ${apart} steps apart`)
}

test('a part on the second MIDI port keeps its own instrument', t => {
  const flute = [channel(0, 0xc0, 73), ...note(0, 72)], volume = channel(0, 0xb0, 7, 100)
  sameSound(played(t, [port(0, 0), volume, port(0, 1), flute[0], port(0, 0), channel(0, 0xc0, 0), port(0, 1), ...flute.slice(1)]),
    played(t, flute), 'the flute beside a silent piano')
})

test('a MIDI file with a packet of raw bytes plays as it does without', t => {
  const raw = { tick: 0, kind: 'sysex', status: 0xf7, data: [0x7e] }
  sameSound(played(t, [raw, ...note(0, 60)]), played(t, note(0, 60)), 'the note')
})

test('the export names the notes its SoundFont has no sample for', t => {
  const hit = (tick, key) => [channel(tick, 0x99, key, 100), channel(tick + 240, 0x89, key, 0)]
  assert.deepEqual(exportMidi(t, [...hit(0, 38), ...hit(480, 90), ...hit(960, 90), ...hit(1440, 20)]).audio.unplayed,
    ['Standard: 3 notes at MIDI 20, 90'])
  assert.equal(exportMidi(t, note(9, 38)).audio.unplayed, undefined)
})

test('channel 10 plays drums when the file names bank 0 for it', t => {
  sameSound(played(t, [channel(0, 0xb9, 0, 0), channel(0, 0xb9, 32, 0), channel(0, 0xc9, 0), ...note(9, 38)]), played(t, note(9, 38)), 'the snare')
})

test('the WAV is the same whatever the personal fluidsynth settings say', t => {
  const home = mkdtempSync(join(tmpdir(), 'alphatex-home-'))
  t.after(() => rmSync(home, { recursive: true, force: true }))
  writeFileSync(join(home, '.fluidsynth'), 'cc 0 10 0\n') // pan the first channel left
  sameSound(played(t, note(0, 60), { ...process.env, HOME: home }), played(t, note(0, 60)), 'the note with personal settings')
})
