// @vitest-environment node
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import * as alphaTab from '@coderline/alphatab'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { parseSmfBytes, WebAudioSynthOutput } from './alphatab-score'

const soundFont = new Uint8Array(
  readFileSync(createRequire(import.meta.url).resolve('@coderline/alphatab/soundfont/sonivox.sf2')),
)
const OCARINA = 79
const WOOD_BLOCK = 115
const BEAT = 96

/** A song at 120 beats a minute. Each note is [tick, length, key, velocity]. */
function song(program: number, notes: readonly (readonly [number, number, number, number])[]): Uint8Array {
  const events = notes.flatMap(([tick, length, key, velocity]) => [
    { tick, bytes: [0x90, key, velocity] },
    { tick: tick + length, bytes: [0x80, key, 0] },
  ]).sort((a, b) => a.tick - b.tick)
  const track = [0, 0xc0, program]
  let tick = 0
  for (const event of events) {
    const wait = event.tick - tick
    track.push(0x80 | wait >> 7, wait & 0x7f, ...event.bytes)
    tick = event.tick
  }
  track.push(0, 0xff, 0x2f, 0)
  return Uint8Array.from([
    0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0, BEAT,
    0x4d, 0x54, 0x72, 0x6b, 0, 0, 0, track.length, ...track,
  ])
}

class Piece {
  buffer: { getChannelData(channel: number): Float32Array } | null = null
  onended: (() => void) | null = null
  at = Infinity
  taken = false
  connect() {}
  disconnect() {}
  start(when: number) { this.at = when }
  stop() { this.taken = true }
}

/**
 * Speakers that run at 48 kHz unless the page asks for another rate. `run` moves their clock.
 * As in Safari and Firefox, `state` changes only after the page's own code has run.
 */
class Speakers {
  static opened: Speakers
  readonly destination = {}
  readonly heard: number[] = []
  readonly sampleRate: number
  currentTime = 0
  state = 'running'
  pump = () => {}
  private standing = false
  private pieces: Piece[] = []
  constructor(options?: AudioContextOptions) {
    this.sampleRate = options?.sampleRate ?? 48_000
    Speakers.opened = this
  }
  async suspend() { await this.stand(true) }
  async resume() { await this.stand(false) }
  private async stand(still: boolean) {
    this.standing = still
    await null
    this.state = still ? 'suspended' : 'running'
  }
  async close() {}
  createBuffer(channels: number, frames: number) {
    const data = Array.from({ length: channels }, () => new Float32Array(frames))
    return { getChannelData: (channel: number) => data[channel]! }
  }
  createBufferSource() {
    const piece = new Piece()
    this.pieces.push(piece)
    return piece
  }
  run(seconds: number) {
    const last = this.currentTime + seconds
    while (!this.standing && this.currentTime < last) {
      const now = this.currentTime + 0.045
      const pieces = this.pieces
      this.pieces = []
      for (const piece of pieces) {
        const data = piece.buffer!.getChannelData(0), first = Math.round(piece.at * this.sampleRate)
        if (!piece.taken) data.forEach((value, i) => { if ((first + i) / this.sampleRate < now) this.heard[first + i] = value })
        if (piece.taken || piece.at + data.length / this.sampleRate <= now) piece.onended?.()
        else this.pieces.push(piece)
      }
      this.currentTime = now
      this.pump()
    }
  }
  /** When each sound begins, in seconds. */
  onsets() {
    const loud = Array.from(this.heard, (value, i) => Math.abs(value ?? 0) > 0.1 ? i / this.sampleRate : -1).filter(at => at >= 0)
    return loud.filter((at, i) => i === 0 || at - loud[i - 1]! > 0.05)
  }
}

function player(bytes: Uint8Array) {
  const synth = new alphaTab.synth.AlphaSynth(new WebAudioSynthOutput(), 320)
  synth.loadSoundFont(soundFont, false)
  synth.loadMidiFile(parseSmfBytes(alphaTab, bytes).midiFile)
  return { synth, speakers: Speakers.opened }
}

describe('WebAudioSynthOutput', () => {
  beforeEach(() => {
    vi.stubGlobal('window', {
      AudioContext: Speakers,
      setInterval: (pump: () => void) => { Speakers.opened.pump = pump; return 1 },
      clearInterval: () => { Speakers.opened.pump = () => {} },
    })
  })
  afterEach(() => { vi.unstubAllGlobals() })

  it('plays at the written pitch on speakers that run at 48 kHz', () => {
    const { synth, speakers } = player(song(OCARINA, [[0, 4 * BEAT, 69, 100]]))
    synth.play()
    speakers.run(0.6)
    // One wave lasts from one upward crossing of the axis to the next.
    const crossings = speakers.heard.flatMap((value, i, all) => i > 0 && all[i - 1]! < 0 && value >= 0 ? [i] : []).slice(-100)
    const hertz = (crossings.length - 1) * speakers.sampleRate / (crossings.at(-1)! - crossings[0]!)
    expect(hertz).toBeGreaterThan(430)
    expect(hertz).toBeLessThan(450)
  })

  // A knock an eighth of a second before the second beat ends, and one long after.
  const knock = song(WOOD_BLOCK, [[1.75 * BEAT, 10, 76, 127], [8 * BEAT, 10, 76, 127]])

  it('repeats a range to its end after the playhead was moved', () => {
    const { synth, speakers } = player(knock)
    synth.playbackRange = { startTick: 0, endTick: 2 * BEAT }
    synth.isLooping = true
    synth.play()
    speakers.run(0.3)
    synth.tickPosition = BEAT / 2
    speakers.run(4)
    expect(speakers.onsets()).toHaveLength(4)
  })

  it('goes on after a pause where the sound stopped', () => {
    const { synth, speakers } = player(knock)
    synth.play()
    speakers.run(0.5)
    synth.pause()
    const paused = speakers.currentTime
    speakers.run(0.5)
    const away = speakers.currentTime - paused
    synth.play()
    speakers.run(1)
    expect(speakers.onsets()[0]! - away).toBeCloseTo(0.875 + 0.03, 1)
  })

  it.each([
    ['moved during a pause', (synth: alphaTab.synth.AlphaSynth) => { synth.pause(); synth.tickPosition = 4 * BEAT }, 2],
    ['stopped', (synth: alphaTab.synth.AlphaSynth) => { synth.stop() }, 0.875],
  ])('plays nothing of the place it left after it was %s', (_, leave, untilKnock) => {
    const { synth, speakers } = player(knock)
    synth.play()
    // The first knock waits by now, and has not been heard.
    speakers.run(0.7)
    leave(synth)
    const again = speakers.currentTime
    synth.play()
    speakers.run(untilKnock + 0.5)
    expect(speakers.onsets().map(at => at - again)).toEqual([expect.closeTo(untilKnock + 0.03, 1)])
  })

  it('goes on when play follows a pause at once', () => {
    const { synth, speakers } = player(knock)
    synth.play()
    speakers.run(0.5)
    synth.pause()
    synth.play()
    speakers.run(0.5)
    expect(speakers.onsets()).toEqual([expect.closeTo(0.875 + 0.03, 1)])
  })
})
