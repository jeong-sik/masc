import { createHash } from 'node:crypto'
import { resolve } from 'node:path'
import { isDeepStrictEqual } from 'node:util'
import { validateCaptureManifest } from './captured-source.mjs'
import { captureClock, readCapture } from './session-data.mjs'

// The writer emits each audio block and MIDI packet to both stdout and
// its own journal. Interleaving between journals is immaterial. Compare
// their ordered values without buffering a second copy of the take.
function journals() {
  const audio = createHash('sha256'), midi = createHash('sha256')
  return {
    add(row) {
      const values = row.kind === 'audio'
        ? [row.frameOffset, row.frameCount, row.deviceSampleTime, row.hostTime, row.peaks]
        : [row.source, row.hostTime, row.protocol, row.timestampOrigin, row.words]
      const stream = row.kind === 'audio' ? audio : midi
      stream.update(JSON.stringify(values)).update('\n')
    },
    finish: () => [audio.digest('hex'), midi.digest('hex')],
  }
}

export function recordingReceipt(event, { directory, input, midi }) {
  const path = resolve(directory)
  const here = value => typeof value === 'string' && value.length > 0 && resolve(value) === path
  const { sampleRate, channels, clock, midiSources, input: device } = structuredClone(event)
  if (event.kind !== 'recording' || !here(event.directory) || device?.id !== input || typeof device.name !== 'string'
      || !Number.isSafeInteger(channels) || channels <= 0 || !Number.isSafeInteger(sampleRate) || sampleRate <= 0
      || !Array.isArray(midiSources) || midiSources.some(s => typeof s?.id !== 'string' || !s.id || typeof s.name !== 'string')) {
    throw new Error('Invalid selected recording acknowledgement')
  }
  const selected = new Set(midiSources.map(s => s.id))
  if (selected.size !== midiSources.length || (midi === 'none' ? selected.size !== 0
    : midi !== 'all' && (selected.size !== 1 || !selected.has(midi)))) {
    throw new Error('Recording acknowledged different MIDI sources')
  }
  captureClock(clock)
  const received = journals()
  let firstAudioHostTime = null
  return {
    observe(row) {
      if (row.kind === 'audio') firstAudioHostTime ??= row.hostTime
      else if (row.kind !== 'midi' || !selected.has(row.source)) throw new Error('Recording packet came from an unselected MIDI source')
      received.add(row)
    },
    stopped({ session, directory }) {
      validateCaptureManifest(session)
      if (!here(directory) || !isDeepStrictEqual(device, session.input) || sampleRate !== session.sampleRate
          || channels !== session.channels || !isDeepStrictEqual(midiSources, session.midiSources)
          || !isDeepStrictEqual({ ...clock, firstAudioHostTime }, session.clock)) {
        throw new Error('Recording result disagrees with the selected take')
      }
    },
    async saved(session) {
      const stored = journals()
      const timeline = await readCapture(path, { onRow: stored.add })
      if (!isDeepStrictEqual(timeline.manifest, session) || !isDeepStrictEqual(stored.finish(), received.finish())) {
        throw new Error('Saved recording disagrees with the completed take')
      }
      return timeline
    },
  }
}
