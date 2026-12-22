// @vitest-environment node
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import * as alphaTab from '@coderline/alphatab'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { parseSmfBytes, WebAudioSynthOutput } from './alphatab-score'

const soundFont = new Uint8Array(
  readFileSync(createRequire(import.meta.url).resolve('@coderline/alphatab/soundfont/sonivox.sf2')),
)

/** One bar of A4 on an ocarina, whose wave is close to a sine. */
const a4 = Uint8Array.from([
  0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0, 96,
  0x4d, 0x54, 0x72, 0x6b, 0, 0, 0, 16,
  0x00, 0xc0, 79, 0x00, 0x90, 69, 100, 0x83, 0x00, 0x80, 69, 0, 0x00, 0xff, 0x2f, 0x00,
])

describe('WebAudioSynthOutput', () => {
  afterEach(() => { vi.unstubAllGlobals() })

  it('plays at the written pitch on speakers that run at 48 kHz', () => {
    const heard: number[] = []
    let rate = 0
    class Speakers {
      readonly state = 'running'
      readonly destination = {}
      readonly currentTime = 0
      readonly sampleRate: number
      constructor(options?: AudioContextOptions) {
        this.sampleRate = rate = options?.sampleRate ?? 48_000
      }
      createBuffer(channels: number, frames: number) {
        const data = Array.from({ length: channels }, () => new Float32Array(frames))
        return { getChannelData: (channel: number) => data[channel] }
      }
      createBufferSource() {
        const source = {
          buffer: null as ReturnType<Speakers['createBuffer']> | null,
          connect() {},
          disconnect() {},
          start() { heard.push(...source.buffer?.getChannelData(0) ?? []) },
          stop() {},
        }
        return source
      }
      close() { return Promise.resolve() }
    }
    vi.stubGlobal('window', { AudioContext: Speakers, setInterval, clearInterval })

    const synth = new alphaTab.synth.AlphaSynth(new WebAudioSynthOutput(), 320)
    synth.loadSoundFont(soundFont, false)
    synth.loadMidiFile(parseSmfBytes(alphaTab, a4).midiFile)
    expect(synth.play()).toBe(true)
    synth.destroy()

    // One wave lasts from one upward crossing of the axis to the next.
    const crossings = heard.flatMap((value, i) => i > 0 && heard[i - 1]! < 0 && value >= 0 ? [i] : []).slice(-60)
    const hertz = (crossings.length - 1) * rate / (crossings.at(-1)! - crossings[0]!)
    expect(hertz).toBeGreaterThan(430)
    expect(hertz).toBeLessThan(450)
  })
})
