// @vitest-environment jsdom
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'

const SOUND_FONT_BYTES = new Uint8Array(
  readFileSync(createRequire(import.meta.url).resolve('@coderline/alphatab/soundfont/sonivox.sf2')),
)

function buildSmf(tempoUsPerBeat: number, noteKey: number): Uint8Array {
  const b0 = (tempoUsPerBeat >> 16) & 0xff
  const b1 = (tempoUsPerBeat >> 8) & 0xff
  const b2 = tempoUsPerBeat & 0xff
  const track = [
    0x00, 0xff, 0x51, 0x03, b0, b1, b2,
    0x00, 0x90, noteKey, 0x64,
    0x83, 0x60, 0x80, noteKey, 0x00,
    0x00, 0xff, 0x2f, 0x00,
  ]
  return new Uint8Array([
    0x4d, 0x54, 0x68, 0x64, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00, 0x01, 0x01, 0xe0,
    0x4d, 0x54, 0x72, 0x6b, 0x00, 0x00, 0x00, track.length,
    ...track,
  ])
}

// 120 BPM (500_000 us/beat) vs 150 BPM (400_000 us/beat)
const MIDI_A = buildSmf(500_000, 60)
const MIDI_B = buildSmf(400_000, 64)

function createAudioTracker() {
  let opened = 0
  let closed = 0
  const activeIntervals = new Set<number>()
  let nextIntervalId = 1

  class FakeAudioContext {
    readonly sampleRate: number
    readonly destination = {}
    currentTime = 0
    constructor(options?: AudioContextOptions) {
      this.sampleRate = options?.sampleRate ?? 44_100
      opened += 1
    }
    async resume() {}
    async close() {
      closed += 1
    }
    createBuffer(channels: number, frames: number) {
      const data = Array.from({ length: channels }, () => new Float32Array(frames))
      return { getChannelData: (channel: number) => data[channel]! }
    }
    createBufferSource() {
      return {
        buffer: null,
        onended: null as (() => void) | null,
        connect() {},
        disconnect() {},
        start() {},
        stop() {},
      }
    }
  }

  vi.stubGlobal('AudioContext', FakeAudioContext)
  const setIntervalSpy = vi.spyOn(window, 'setInterval').mockImplementation((() => {
    const id = nextIntervalId++
    activeIntervals.add(id)
    return id
  }) as unknown as typeof window.setInterval)
  const clearIntervalSpy = vi.spyOn(window, 'clearInterval').mockImplementation(((id?: string | number | ReturnType<typeof setInterval>) => {
    if (typeof id === 'number') activeIntervals.delete(id)
  }) as typeof window.clearInterval)

  return {
    get opened() { return opened },
    get closed() { return closed },
    get activeIntervalCount() { return activeIntervals.size },
    setIntervalSpy,
    clearIntervalSpy,
  }
}

async function flushAsync() {
  await act(async () => {
    await Promise.resolve()
    await Promise.resolve()
    await Promise.resolve()
  })
}

describe('useMidiSynthPlayer async races & resource cleanup', () => {
  beforeEach(() => {
    vi.resetModules()
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('does not create or play AlphaSynth for bundle A after switching to bundle B while soundfont is loading', async () => {
    const audio = createAudioTracker()
    let resolveSoundFont!: (response: Response) => void
    const fetchMock = vi.fn<typeof fetch>(() => new Promise<Response>((resolve) => {
      resolveSoundFont = resolve
    }))
    vi.stubGlobal('fetch', fetchMock)

    const mod = await import('./alphatab-score')
    const alphaTab = await mod.loadAlphaTab()
    const playSpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'play')
    const loadMidiSpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'loadMidiFile')

    const view = render(html`<${mod.MidiScorePlayer} bytes=${MIDI_A} title="Score A" />`)
    const playBtnA = await view.findByRole('button', { name: '악보 재생' })
    expect(view.getByText('♩=120')).toBeTruthy()

    fireEvent.click(playBtnA)
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))

    // Switch to bundle B before the soundfont fetch resolves.
    view.rerender(html`<${mod.MidiScorePlayer} bytes=${MIDI_B} title="Score B" />`)
    await waitFor(() => expect(view.getByText('♩=150')).toBeTruthy())
    expect(view.getByRole('button', { name: '악보 재생' }).hasAttribute('disabled')).toBe(false)

    // Now resolve the deferred soundfont fetch.
    resolveSoundFont(new Response(SOUND_FONT_BYTES, { status: 200 }))
    await flushAsync()

    expect(playSpy).not.toHaveBeenCalled()
    expect(loadMidiSpy).not.toHaveBeenCalled()
    expect(audio.opened).toBe(0)
    expect(audio.activeIntervalCount).toBe(0)
  })

  it('rejects same-tick double-click on Play and cleans up AudioContext and pump interval on unmount', async () => {
    const audio = createAudioTracker()
    let resolveSoundFont!: (response: Response) => void
    const fetchMock = vi.fn<typeof fetch>(() => new Promise<Response>((resolve) => {
      resolveSoundFont = resolve
    }))
    vi.stubGlobal('fetch', fetchMock)

    const mod = await import('./alphatab-score')
    const alphaTab = await mod.loadAlphaTab()
    const playSpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'play')
    const destroySpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'destroy')

    const view = render(html`<${mod.MidiScorePlayer} bytes=${MIDI_A} title="Score A" />`)
    const playBtn = await view.findByRole('button', { name: '악보 재생' })

    // Fire two synchronous clicks in a single tick before React disables the button on re-render.
    act(() => {
      playBtn.click()
      playBtn.click()
    })
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))

    resolveSoundFont(new Response(SOUND_FONT_BYTES, { status: 200 }))
    await waitFor(() => expect(playSpy).toHaveBeenCalledTimes(1))

    expect(audio.opened).toBe(1)
    expect(audio.activeIntervalCount).toBe(1)

    view.unmount()

    expect(destroySpy).toHaveBeenCalledTimes(1)
    expect(audio.closed).toBe(1)
    expect(audio.activeIntervalCount).toBe(0)
  })

  it('plays only bundle B with a single synth on A -> B -> Play B while soundfont is pending, and leaves zero active pumps after unmount', async () => {
    const audio = createAudioTracker()
    let resolveSoundFont!: (response: Response) => void
    const fetchMock = vi.fn<typeof fetch>(() => new Promise<Response>((resolve) => {
      resolveSoundFont = resolve
    }))
    vi.stubGlobal('fetch', fetchMock)

    const mod = await import('./alphatab-score')
    const alphaTab = await mod.loadAlphaTab()
    const playSpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'play')
    const loadMidiSpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'loadMidiFile')
    const destroySpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'destroy')

    const view = render(html`<${mod.MidiScorePlayer} bytes=${MIDI_A} title="Score A" />`)
    fireEvent.click(await view.findByRole('button', { name: '악보 재생' }))
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))

    // Switch to bundle B and immediately click Play B while soundfont is still pending.
    view.rerender(html`<${mod.MidiScorePlayer} bytes=${MIDI_B} title="Score B" />`)
    await waitFor(() => expect(view.getByText('♩=150')).toBeTruthy())
    fireEvent.click(view.getByRole('button', { name: '악보 재생' }))

    resolveSoundFont(new Response(SOUND_FONT_BYTES, { status: 200 }))
    await waitFor(() => expect(playSpy).toHaveBeenCalledTimes(1))

    expect(loadMidiSpy).toHaveBeenCalledTimes(1)
    const loadedMidi = loadMidiSpy.mock.calls[0]?.[0]
    expect(loadedMidi?.events.some((ev) => 'noteKey' in ev && ev.noteKey === 64)).toBe(true)
    expect(loadedMidi?.events.some((ev) => 'noteKey' in ev && ev.noteKey === 60)).toBe(false)
    expect(audio.opened).toBe(1)
    expect(audio.activeIntervalCount).toBe(1)

    view.unmount()

    expect(destroySpy).toHaveBeenCalledTimes(1)
    expect(audio.closed).toBe(1)
    expect(audio.activeIntervalCount).toBe(0)
  })

  it('recovers cleanly on retry after a soundfont load failure and lets Stop cancel an in-flight soundfont load', async () => {
    const audio = createAudioTracker()
    let resolveRetrySoundFont!: (response: Response) => void
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(new Response(null, { status: 503 }))
      .mockImplementationOnce(() => new Promise<Response>((resolve) => {
        resolveRetrySoundFont = resolve
      }))
    vi.stubGlobal('fetch', fetchMock)

    const mod = await import('./alphatab-score')
    const alphaTab = await mod.loadAlphaTab()
    const playSpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'play')
    const destroySpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'destroy')

    const view = render(html`<${mod.MidiScorePlayer} bytes=${MIDI_A} title="Score A" />`)
    const playBtn = await view.findByRole('button', { name: '악보 재생' }) as HTMLButtonElement
    const stopBtn = view.getByRole('button', { name: '정지' }) as HTMLButtonElement

    // 1. First Play fails soundfont fetch -> error banner shown, Stop disabled, loadingRef reset so retry works.
    fireEvent.click(playBtn)
    await view.findByTestId('alphatab-synth-error')
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(stopBtn.disabled).toBe(true)

    // 2. Retry Play -> Stop while soundfont fetch is still pending -> Play again cleanly.
    fireEvent.click(playBtn)
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(2))
    expect(stopBtn.disabled).toBe(false)

    fireEvent.click(stopBtn)
    expect(playBtn.disabled).toBe(false)

    // Re-entering Play after Stop while the same cached soundfont promise is still pending succeeds once.
    fireEvent.click(playBtn)
    resolveRetrySoundFont(new Response(SOUND_FONT_BYTES, { status: 200 }))
    await waitFor(() => expect(playSpy).toHaveBeenCalledTimes(1))

    expect(audio.opened).toBe(1)
    expect(audio.activeIntervalCount).toBe(1)
    expect(view.queryByTestId('alphatab-synth-error')).toBeNull()

    view.unmount()

    expect(destroySpy).toHaveBeenCalledTimes(1)
    expect(audio.closed).toBe(1)
    expect(audio.activeIntervalCount).toBe(0)
  })

  it('cancels an in-flight soundfont load when Stop is clicked so resolving later never creates or plays AlphaSynth', async () => {
    const audio = createAudioTracker()
    let resolveSoundFont!: (response: Response) => void
    const fetchMock = vi.fn<typeof fetch>(() => new Promise<Response>((resolve) => {
      resolveSoundFont = resolve
    }))
    vi.stubGlobal('fetch', fetchMock)

    const mod = await import('./alphatab-score')
    const alphaTab = await mod.loadAlphaTab()
    const playSpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'play')

    const view = render(html`<${mod.MidiScorePlayer} bytes=${MIDI_A} title="Score A" />`)
    const playBtn = await view.findByRole('button', { name: '악보 재생' }) as HTMLButtonElement
    const stopBtn = view.getByRole('button', { name: '정지' }) as HTMLButtonElement

    fireEvent.click(playBtn)
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))
    expect(stopBtn.disabled).toBe(false)

    fireEvent.click(stopBtn)
    resolveSoundFont(new Response(SOUND_FONT_BYTES, { status: 200 }))
    await flushAsync()

    expect(playSpy).not.toHaveBeenCalled()
    expect(audio.opened).toBe(0)
    expect(audio.activeIntervalCount).toBe(0)
  })

  it('keeps playback started by a click that lands as soon as the Play button appears', async () => {
    const audio = createAudioTracker()
    let resolveSoundFont!: (response: Response) => void
    const fetchMock = vi.fn<typeof fetch>(() => new Promise<Response>((resolve) => {
      resolveSoundFont = resolve
    }))
    vi.stubGlobal('fetch', fetchMock)

    const mod = await import('./alphatab-score')
    const alphaTab = await mod.loadAlphaTab()
    const playSpy = vi.spyOn(alphaTab.synth.AlphaSynth.prototype, 'play')

    // Mutation callbacks run right after the commit that adds the button,
    // before React gets to that commit's passive effects.
    const clickOnAppear = new MutationObserver(() => {
      const button = document.querySelector<HTMLButtonElement>('button[aria-label="악보 재생"]')
      if (!button || button.disabled) return
      clickOnAppear.disconnect()
      button.click()
    })
    clickOnAppear.observe(document.body, { childList: true, subtree: true })

    const view = render(html`<${mod.MidiScorePlayer} bytes=${MIDI_A} title="Score A" />`)
    const stopBtn = await view.findByRole('button', { name: '정지' }) as HTMLButtonElement
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))
    await flushAsync()
    expect(stopBtn.disabled).toBe(false)

    resolveSoundFont(new Response(SOUND_FONT_BYTES, { status: 200 }))
    await waitFor(() => expect(playSpy).toHaveBeenCalledTimes(1))
    expect(audio.opened).toBe(1)
  })
})
