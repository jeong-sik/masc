import * as alphaTab from '@coderline/alphatab'
import { openSync, writeSync, closeSync, readFileSync, unlinkSync } from 'node:fs'
import { createMidiAudioExporter } from './engine.mjs'
import { midiSourcePattern, tempoEvent } from './midi-source.mjs'
import { scoreMidi } from './score-midi.mjs'

export const waveHeaderBytes = 44

export function waveHeader(dataBytes, sampleRate) {
  if (dataBytes > 0xffffffff - 36) throw new Error('audio exceeds the RIFF WAVE size limit')
  const header = Buffer.alloc(waveHeaderBytes)
  header.write('RIFF', 0)
  header.writeUInt32LE(36 + dataBytes, 4)
  header.write('WAVEfmt ', 8)
  header.writeUInt32LE(16, 16)
  header.writeUInt16LE(1, 20) // signed PCM, little endian
  header.writeUInt16LE(2, 22) // alphaSynth renders interleaved stereo
  header.writeUInt32LE(sampleRate, 24)
  header.writeUInt32LE(sampleRate * 4, 28)
  header.writeUInt16LE(4, 32)
  header.writeUInt16LE(16, 34)
  header.write('data', 36)
  header.writeUInt32LE(dataBytes, 40)
  return header
}

export function exportWave(source, path, { tracks, ...options } = {}) {
  return exportMidiWave(scoreMidi(source, { tracks }), path, options)
}

// `source` is a MIDI source document.
export function exportMidiWave(source, path, { soundfontPath, pattern, cancelled = () => false, maxBytes } = {}) {
  const sampleRate = 44100
  const performance = midiSourcePattern(source, { pattern })
  if (performance.timing.kind !== 'ppq') {
    throw new Error('MIDI audio export requires PPQ timing')
  }
  const midi = new alphaTab.midi.MidiFile()
  midi.division = performance.timing.ppq
  const handler = new alphaTab.midi.AlphaSynthMidiFileHandler(midi)
  // Each MIDI port has sixteen channels of its own. AlphaSynth takes them all in
  // one row, but plays its drum kit on channel 9 only and keeps the seventeenth
  // for a metronome, silent here.
  const synthChannel = ({ port, bytes: [status] }) => (status & 15) === 9 ? 9 : port * 17 + (status & 15)
  // General MIDI starts every channel on program 0 so AlphaSynth does not render
  // NaN samples when a file plays before emitting a Program Change.
  for (const channel of new Set(performance.events.filter(event => event.kind === 'channel').map(synthChannel))) {
    handler.addProgramChange(0, 0, channel, 0)
  }
  let sawTempo = false
  for (const event of performance.events) {
    if (event.kind === 'meta') {
      if (event.type === 0x51) {
        midi.addEvent(new alphaTab.midi.TempoChangeEvent(event.tick, tempoEvent(event).micros))
        sawTempo = true
      } else if (event.type === 0x58 && event.data.length === 4) {
        midi.addEvent(new alphaTab.midi.TimeSignatureEvent(
          event.track, event.tick, event.data[0], event.data[1], event.data[2], event.data[3]))
      }
      continue
    }
    if (event.kind !== 'channel') continue
    const [status, d1 = 0, d2 = 0] = event.bytes
    const kind = status & 0xf0
    const channel = synthChannel(event)
    if (kind === 0x90 || kind === 0x80) {
      const Event = kind === 0x90 && (d2 & 0x7f) > 0 ? alphaTab.midi.NoteOnEvent : alphaTab.midi.NoteOffEvent
      midi.addEvent(new Event(event.track, event.tick, channel, d1 & 0x7f, d2 & 0x7f))
    } else if (kind === 0xb0) {
      handler.addControlChange(event.track, event.tick, channel, d1 & 0x7f, d2 & 0x7f)
    } else if (kind === 0xc0) {
      handler.addProgramChange(event.track, event.tick, channel, d1 & 0x7f)
    } else if (kind === 0xe0) {
      handler.addBend(event.track, event.tick, channel, ((d2 & 0x7f) << 7) | (d1 & 0x7f))
    }
  }
  if (!sawTempo) handler.addTempo(0, 120)
  handler.finishTrack(0, performance.ticks)
  const soundfont = soundfontPath ? readFileSync(soundfontPath) : undefined
  const exporter = createMidiAudioExporter(midi, { soundfont, sampleRate })
  return writeExporterWave(exporter, path, { sampleRate, cancelled, maxBytes })
}

// sysexits EX_CANTCREAT: the score plays longer than the file it may make.
export const exitAudioTooLarge = 73

const tooLarge = what => Object.assign(new Error(`${what}; shorten the score or leave audio out`), { exitCode: exitAudioTooLarge })
export const audioTooLarge = (maxBytes, seconds) => tooLarge(`the audio passes ${maxBytes} bytes after ${seconds.toFixed(1)} s`)
export const noRoomForAudio = (bytes, maxBytes) => tooLarge(`the other files take ${bytes} of the ${maxBytes} bytes allowed`)

// [maxBytes] bounds the whole file, header included. Synthesis stops before
// the chunk that would pass it, so the disk never holds more than that, and
// the partial file is removed like any unfinished one.
export function writeExporterWave(exporter, path, { sampleRate = 44100, cancelled = () => false, frames, maxBytes } = {}) {
  // Even an empty WAV is its header.
  if (maxBytes !== undefined && waveHeaderBytes > maxBytes) throw audioTooLarge(maxBytes, 0)
  const fd = openSync(path, 'wx', 0o600)
  let dataBytes = 0
  let peak = 0
  let clippedSamples = 0
  let complete = false
  try {
    writeSync(fd, waveHeader(0, sampleRate))
    for (let chunk; (chunk = exporter.render(500));) {
      if (cancelled()) throw new Error('audio synthesis cancelled')
      const samples = frames === undefined ? chunk.samples.length : Math.min(chunk.samples.length, frames * 2 - dataBytes / 2)
      if (samples <= 0) break
      const pcm = Buffer.alloc(samples * 2)
      for (let i = 0; i < samples; i++) {
        const sample = chunk.samples[i]
        if (!Number.isFinite(sample)) throw new Error('synthesizer produced a non-finite sample')
        peak = Math.max(peak, Math.abs(sample))
        if (sample < -1 || sample > 1) clippedSamples++
        pcm.writeInt16LE(Math.round(Math.max(-1, Math.min(1, sample)) * 32767), i * 2)
      }
      if (maxBytes !== undefined && waveHeaderBytes + dataBytes + pcm.length > maxBytes) throw audioTooLarge(maxBytes, dataBytes / (sampleRate * 4))
      writeSync(fd, pcm)
      dataBytes += pcm.length
      waveHeader(dataBytes, sampleRate) // check the actual container boundary
    }
    writeSync(fd, waveHeader(dataBytes, sampleRate), 0, waveHeaderBytes, 0)
    complete = true
    return { path, durationMs: dataBytes / (sampleRate * 4) * 1000, peak, clippedSamples }
  } finally {
    closeSync(fd)
    if (!complete) unlinkSync(path)
  }
}
