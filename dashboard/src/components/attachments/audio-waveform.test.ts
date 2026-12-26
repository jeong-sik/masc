// @vitest-environment happy-dom

import { cleanup, fireEvent, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { createRef } from 'react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  AudioWaveform,
  WAVEFORM_MAX_FILE_BYTES,
  computeWaveformPeaks,
  decodeAudioWaveformPeaks,
  formatAudioTime,
} from './audio-waveform'

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

describe('audio-waveform', () => {
  it('computes clamped stereo peak buckets and silences NaN samples', () => {
    const ch0 = new Float32Array([0.1, -0.8, Number.NaN, 0.25])
    const ch1 = new Float32Array([0.5, 0.2, 1.4, -0.2])
    const peaks = computeWaveformPeaks([ch0, ch1], 2)
    expect(peaks).toHaveLength(2)
    expect(peaks[0]).toBeCloseTo(0.8, 5)
    expect(peaks[1]).toBe(1)
  })

  it('buckets samples per bar, skips NaN and clamps', () => {
    const data = new Float32Array(100)
    data[50] = 0.25
    data[51] = Number.NaN
    data[99] = 2
    const peaks = computeWaveformPeaks([data], 10)
    expect(peaks).toHaveLength(10)
    expect(Math.max(...peaks.slice(0, 5))).toBe(0)
    expect(peaks[5]).toBeCloseTo(0.25)
    expect(peaks[9]).toBe(1)
  })

  it('takes the loudest channel', () => {
    const peaks = computeWaveformPeaks([new Float32Array(10).fill(0.1), new Float32Array(10).fill(0.9)], 4)
    expect(peaks.map((peak) => Number(peak.toFixed(4)))).toEqual([0.9, 0.9, 0.9, 0.9])
  })

  it('returns flat silence for empty input', () => {
    expect(computeWaveformPeaks([], 8)).toEqual(new Array(8).fill(0))
    expect(computeWaveformPeaks([new Float32Array(0)], 8)).toEqual(new Array(8).fill(0))
  })

  it('formats audio time safely for negative, NaN, and minute values', () => {
    expect(formatAudioTime(-5)).toBe('0:00')
    expect(formatAudioTime(Number.NaN)).toBe('0:00')
    expect(formatAudioTime(65.9)).toBe('1:05')
  })

  it('skips decoding empty or oversize buffers without throwing', async () => {
    expect(await decodeAudioWaveformPeaks(new ArrayBuffer(0))).toBeNull()
    const oversized = { byteLength: WAVEFORM_MAX_FILE_BYTES + 1 } as ArrayBuffer
    expect(await decodeAudioWaveformPeaks(oversized)).toBeNull()
  })

  it('renders an inert img waveform when duration is unknown and seekable slider when duration is known', () => {
    const audioRef = createRef<HTMLAudioElement>()
    const fakeAudio = { currentTime: 10 } as HTMLAudioElement
    audioRef.current = fakeAudio

    const inertView = render(html`
      <${AudioWaveform} audioRef=${audioRef} peaks=${[0.2, 0.6, 0.9, 0.4]} currentTime=${0} duration=${0} />
    `)
    const inertWave = inertView.getByTestId('attachment-audio-waveform')
    expect(inertWave.getAttribute('role')).toBe('img')
    expect(inertView.queryByTestId('attachment-audio-waveform-time')).toBeNull()
    inertView.unmount()

    const seekView = render(html`
      <${AudioWaveform} audioRef=${audioRef} peaks=${[0.2, 0.6, 0.9, 0.4]} currentTime=${10} duration=${40} />
    `)
    const slider = seekView.getByTestId('attachment-audio-waveform')
    expect(slider.getAttribute('role')).toBe('slider')
    expect(seekView.getByTestId('attachment-audio-waveform-time').textContent).toBe('0:10 / 0:40')

    fireEvent.keyDown(slider, { key: 'ArrowRight' })
    expect(fakeAudio.currentTime).toBe(15)
    fireEvent.keyDown(slider, { key: 'ArrowLeft' })
    expect(fakeAudio.currentTime).toBe(10)
    fireEvent.keyDown(slider, { key: 'End' })
    expect(fakeAudio.currentTime).toBe(40)
    fireEvent.keyDown(slider, { key: 'Home' })
    expect(fakeAudio.currentTime).toBe(0)

    vi.spyOn(slider, 'getBoundingClientRect').mockReturnValue({
      left: 100,
      width: 200,
      top: 0,
      right: 300,
      bottom: 40,
      height: 40,
      x: 100,
      y: 0,
      toJSON: () => ({}),
    })
    fireEvent.click(slider, { clientX: 250 })
    expect(fakeAudio.currentTime).toBe(30)
  })
})
