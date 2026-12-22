// A WAV of a MIDI performance, played by the host's `fluidsynth` with a
// SoundFont of the operator's. It writes float samples to files; this module
// adds up the ports, ends the sound, levels it and writes the WAV.
import { spawn } from 'node:child_process'
import { closeSync, mkdtempSync, openSync, readSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { basename, dirname, join, resolve } from 'node:path'
import { audioTooLarge, waveHeaderBytes, writeExporterWave } from './audio.mjs'
import { exportMidiSource, exportMidiSourcePattern, importMidiSource, midiSourceFromEvents, midiSourcePattern } from './midi-source.mjs'
import { readSoundFont, unplayedNotes } from './soundfont-instruments.mjs'

// sysexits EX_UNAVAILABLE: this host cannot play the SoundFont it was given.
// An operator fixes that; the score is not at fault.
const exitSoundFontUnplayable = 69

const unplayable = message => Object.assign(new Error(message), { exitCode: exitSoundFontUnplayable })

const sampleRate = 44100
const channels = 2
const frameBytes = channels * Int16Array.BYTES_PER_ELEMENT
const blockFrames = 4096
const stderrMaxLength = 4096
// fluidsynth's own 256 cuts notes off from six parts of full chords on. With
// fifteen such parts this many still loses some, 32 dB under the music, and
// losing none would take twice the time.
const voices = 1024
// The default action of these ends the process without its `finally` blocks.
const stopSignals = ['SIGINT', 'SIGTERM', 'SIGHUP']

const decibels = db => 10 ** (db / 20)
// FluidSynth's own level depends on the SoundFont and on how many parts sound
// together, so a fixed gain is either faint or clipped. The loudest sample is
// set here instead.
const peakLevel = decibels(-1)
// A 16-bit WAV at FluidSynth's own level would hold only zeros under this. A
// score with every part muted still leaves about -114 dB, which must not be
// raised to the level above.
const silence = 0.5 / 32767
// After the last event fluidsynth keeps rendering while held voices and reverb
// die away. The sound ends where it stays this far under the loudest sample.
const tailLevel = decibels(-60)
const fadeFrames = sampleRate / 20

// fluidsynth takes a MIDI file in the font's place for one more song to play,
// and plays it without any font.
function instrumentsOf(path) {
  try { return readSoundFont(path) } catch (error) { throw unplayable(`the SoundFont cannot be read: ${error.message}`) }
}

// A bank number for channel 10, which soundfont_host.py leaves out as well: it
// takes the channel off the drum kit.
const drumBank = ({ kind, bytes }) => kind === 'channel' && bytes[0] === 0xb9 && (bytes[1] === 0 || bytes[1] === 32)

// fluidsynth has sixteen channels and passes over MIDI ports, so every port is
// a file of its own, with the whole performance's tempo and length.
function portFiles({ events, ticks, timing }) {
  // It refuses a whole file for one F7 packet, which plays nothing here.
  const played = events.filter(event => event.kind === 'meta' ? event.type === 0x51 : event.status !== 0xf7 && !drumBank(event))
  const ports = new Set(played.filter(event => event.kind === 'channel').map(event => event.port))
  return [...ports].map(port => exportMidiSource(midiSourceFromEvents([
    ...played.filter(event => event.kind === 'meta' || event.port === port),
    { tick: ticks, kind: 'meta', type: 0x2f, data: [] },
  ], { ppq: timing.ppq })))
}

function play(midiPath, samplesPath, soundfontPath, home, stopped) {
  return new Promise((resolve, reject) => {
    const child = spawn('fluidsynth', ['-q', '-n', '-i', '-r', String(sampleRate),
      '-O', 'float', '-o', 'audio.file.endian=little', '-T', 'raw', '-F', samplesPath,
      // Bank numbers as alphaTab writes them and soundfont_host.py reads them.
      '-o', 'synth.midi-bank-select=mma',
      // Load the instruments that play, not the whole font.
      '-o', 'synth.dynamic-sample-loading=1',
      '-o', `synth.polyphony=${voices}`,
      // Before 2.6.0 fluidsynth plays this one when it cannot load the other.
      '-o', 'synth.default-soundfont=',
      soundfontPath, midiPath],
    // ~/.fluidsynth may load further fonts, which would play over this one.
    { stdio: ['ignore', 'ignore', 'pipe'], env: { ...process.env, HOME: home }, signal: stopped, killSignal: 'SIGKILL' })
    let stderr = ''
    child.stderr.setEncoding('utf8').on('data', text => { stderr = (stderr + text).slice(0, stderrMaxLength) })
    child.on('error', error => reject(unplayable(error.code === 'ENOENT'
      ? 'fluidsynth, which plays the SoundFont, is not on PATH (macOS: brew install fluid-synth)'
      : `fluidsynth did not start: ${error.message}`)))
    child.on('close', (code, signal) => {
      if (code === 0) resolve(stderr.trim())
      else if (signal) reject(new Error(`fluidsynth was stopped by ${signal}`))
      else reject(unplayable(`fluidsynth ended with ${code}: ${stderr.trim()}`))
    })
  })
}

// The samples of all files added up, a block at a time.
function* mixed(paths) {
  const files = paths.map(path => openSync(path, 'r'))
  try {
    const part = new Float32Array(blockFrames * channels), bytes = new Uint8Array(part.buffer)
    for (let playing = true; playing;) {
      const samples = new Float32Array(part.length)
      playing = false
      for (const file of files) {
        const count = readSync(file, bytes) / part.BYTES_PER_ELEMENT
        for (let i = 0; i < count; i++) samples[i] += part[i]
        playing ||= count > 0
      }
      if (playing) yield samples
    }
  } finally { for (const file of files) closeSync(file) }
}

const loudest = values => values.reduce((peak, value) => Math.max(peak, Math.abs(value)), 0)

// `source` is a MIDI source document. [maxBytes] bounds the whole file, header
// included. A score that plays longer than that is refused before it is
// played; one that fits keeps as much of its last note's ring as the limit
// leaves. The result's [unplayed] names the notes the SoundFont has no sample
// for, which are silent in the WAV.
export async function exportFluidWave(source, path, { soundfontPath, pattern, maxBytes } = {}) {
  const instruments = instrumentsOf(soundfontPath)
  // One pattern, in ticks of a quarter note whatever clock the file has.
  const performance = midiSourcePattern(importMidiSource(exportMidiSourcePattern(source, { pattern })))
  const written = Math.ceil(performance.seconds * sampleRate)
  const mostFrames = maxBytes === undefined ? Infinity : Math.floor((maxBytes - waveHeaderBytes) / frameBytes)
  if (written > mostFrames) throw audioTooLarge(maxBytes, Math.max(0, mostFrames) / sampleRate)

  // Beside the output, so a caller that stops the export and removes its folder
  // leaves nothing. fluidsynth would take a relative name in -this form for an
  // option.
  const directory = mkdtempSync(join(dirname(resolve(path)), '.fluid-wave-'))
  const stopping = new AbortController()
  const stop = signal => {
    stopping.abort()
    rmSync(directory, { recursive: true, force: true })
    process.kill(process.pid, signal)
  }
  for (const signal of stopSignals) process.once(signal, stop)
  try {
    const played = [], messages = []
    for (const [index, bytes] of portFiles(performance).entries()) {
      const midiPath = join(directory, `${index}.mid`), samplesPath = join(directory, `${index}.raw`)
      writeFileSync(midiPath, bytes)
      const message = await play(midiPath, samplesPath, resolve(soundfontPath), directory, stopping.signal)
      // fluidsynth ends with 0 on a full disk too.
      const bytesPlayed = statSync(samplesPath, { throwIfNoEntry: false })?.size ?? 0
      if (bytesPlayed < written * channels * Float32Array.BYTES_PER_ELEMENT) {
        throw new Error(`fluidsynth wrote only part of the sound: ${message}`)
      }
      messages.push(message)
      played.push(samplesPath)
    }
    const peaks = Array.from(mixed(played), loudest), peak = loudest(peaks)
    // A song's own SysEx can make fluidsynth read bank numbers as GS, XG or GM
    // does, and then which instrument a note takes is not known here.
    const unread = performance.events.some(event => event.kind === 'sysex')
    const unplayed = unread ? [] : unplayedNotes(performance.events, instruments)
    const silent = peak < silence
    if (silent && performance.notes.length > 0) {
      throw new Error([`${basename(soundfontPath)} made no sound for this score; `
        + (unplayed.length ? `it has no sample for ${unplayed.join('; ')}`
          : 'its parts are muted or too quiet' + (unread ? ', or it has no samples for them' : '')),
      ...messages.filter(Boolean)].join(': '))
    }
    const ringing = (peaks.findLastIndex(value => value > peak * tailLevel) + 1) * blockFrames
    const frames = Math.min(mostFrames, Math.max(written, ringing))
    const gain = silent ? 0 : peakLevel / peak
    const blocks = mixed(played)
    let from = 0
    try {
      const wave = writeExporterWave({ render() {
        if (from >= frames) return
        const samples = blocks.next().value ?? new Float32Array(blockFrames * channels)
        for (let i = 0; i < samples.length; i++) {
          const left = frames - from - Math.floor(i / channels)
          samples[i] *= gain * Math.min(1, Math.max(0, left) / fadeFrames)
        }
        from += blockFrames
        return { samples }
      } }, path, { sampleRate, frames, maxBytes })
      return { ...wave, unplayed }
    } finally { blocks.return() }
  } finally {
    for (const signal of stopSignals) process.off(signal, stop)
    rmSync(directory, { recursive: true, force: true })
  }
}
