// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { html } from 'htm/preact'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { BoardTypedMediaList, WAVEFORM_BAR_COUNT, WAVEFORM_MAX_FILE_BYTES, waveformPeaks } from '../../components/attachments/board-typed-media'
import { authSession } from '../../core/auth'
import { decodeBoardPost } from './types'

const SHA = 'c'.repeat(64)

function rawPost(attachments: unknown) {
  return { id: 'post-typed-1', title: '데모', body: '들어보세요', author: 'sangsu', meta: { attachments } }
}

const STORED_WAV = {
  kind: 'audio',
  artifact: { _blob: { sha256: SHA, bytes: 4, mime: 'application/octet-stream', preview: '' } },
  name: 'take-1.wav',
}

/** 960 samples of silence with a 0.5 pulse across the second half (bars 48..95 of 96). */
const SECOND_HALF_PULSE = (() => {
  const data = new Float32Array(960)
  for (let i = 480; i < data.length; i++) data[i] = 0.5
  return data
})()

function stubOfflineAudioContext(channels: Float32Array[] | { reject: Error }) {
  const decodeAudioData = 'reject' in channels
    ? vi.fn().mockRejectedValue(channels.reject)
    : vi.fn().mockResolvedValue({
        numberOfChannels: channels.length,
        getChannelData: (index: number) => channels[index]!,
      })
  class FakeOfflineAudioContext {
    decodeAudioData = decodeAudioData
  }
  vi.stubGlobal('OfflineAudioContext', FakeOfflineAudioContext)
  // The component resolves the constructor off `window`; stubGlobal covers
  // the global binding, this pins the window property both ways.
  ;(window as unknown as { OfflineAudioContext?: unknown }).OfflineAudioContext = FakeOfflineAudioContext
  return { decodeAudioData }
}

async function loadStoredAudioView() {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(new Uint8Array(64))))
  vi.stubGlobal('URL', Object.assign(URL, {
    createObjectURL: vi.fn(() => 'blob:stored-audio'),
    revokeObjectURL: vi.fn(),
  }))
  const post = decodeBoardPost(rawPost([STORED_WAV]))
  const view = render(html`<${BoardTypedMediaList} media=${post!.typedMedia} />`)
  fireEvent.click(view.getByText('불러오기'))
  await waitFor(() => {
    expect(view.container.querySelector('audio')?.getAttribute('src')).toBe('blob:stored-audio')
  })
  return view
}

function stubAudioClock(audio: HTMLMediaElement, duration: number) {
  let currentTime = 0
  Object.defineProperty(audio, 'duration', { configurable: true, get: () => duration })
  Object.defineProperty(audio, 'currentTime', {
    configurable: true,
    get: () => currentTime,
    set: (value: number) => { currentTime = value },
  })
  audio.dispatchEvent(new Event('durationchange'))
  return {
    get currentTime() { return currentTime },
    set currentTime(value: number) { currentTime = value },
  }
}

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  delete (window as unknown as { OfflineAudioContext?: unknown }).OfflineAudioContext
})

describe('Board typed audio and MIDI attachments', () => {
  it('decodes audio and midi from meta.attachments and leaves other kinds out', () => {
    const post = decodeBoardPost(rawPost([
      STORED_WAV,
      { kind: 'midi', url: 'https://example.com/theme.mid' },
      { kind: 'image', url: 'https://example.com/a.png' },
      { kind: 'audio', url: 'http://example.com/insecure.mp3' },
    ]))

    expect(post?.typedMedia).toEqual([
      { kind: 'audio', label: 'take-1.wav', source: { kind: 'artifact', sha256: SHA, bytes: 4 } },
      {
        kind: 'midi',
        label: 'https://example.com/theme.mid',
        source: { kind: 'url', url: 'https://example.com/theme.mid' },
      },
    ])
    expect(post?.attachments).toEqual([])
  })

  it('gives a URL audio entry playback controls without fetching it first', () => {
    const fetchSpy = vi.fn()
    vi.stubGlobal('fetch', fetchSpy)
    const post = decodeBoardPost(rawPost([{ kind: 'audio', url: 'https://example.com/a.mp3' }]))

    const view = render(html`<${BoardTypedMediaList} media=${post!.typedMedia} />`)

    const audio = view.container.querySelector('audio')
    expect(audio?.getAttribute('src')).toBe('https://example.com/a.mp3')
    expect(audio?.hasAttribute('controls')).toBe(true)
    expect(audio?.getAttribute('preload')).toBe('none')
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('loads stored audio from the artifact bytes route and then shows controls', async () => {
    const fetchSpy = vi.fn().mockResolvedValue(new Response(new Uint8Array([82, 73, 70, 70])))
    vi.stubGlobal('fetch', fetchSpy)
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => 'blob:stored-audio'),
      revokeObjectURL: vi.fn(),
    }))
    const post = decodeBoardPost(rawPost([STORED_WAV]))

    const view = render(html`<${BoardTypedMediaList} media=${post!.typedMedia} />`)
    fireEvent.click(view.getByText('불러오기'))

    await waitFor(() => {
      expect(view.container.querySelector('audio')?.getAttribute('src')).toBe('blob:stored-audio')
    })
    expect(String(fetchSpy.mock.calls[0]?.[0])).toContain(`/api/v1/artifact-bytes/${SHA}`)
  })

  it('offers no player on a multi-account installation and keeps the source link', () => {
    const before = authSession.value
    authSession.value = { ...before, kind: 'multi_account_signed_in' } as typeof authSession.value
    try {
      const post = decodeBoardPost(rawPost([STORED_WAV, { kind: 'audio', url: 'https://example.com/a.mp3' }]))
      const view = render(html`<${BoardTypedMediaList} media=${post!.typedMedia} />`)

      expect(view.container.querySelector('audio')).toBeNull()
      expect(view.queryByText('불러오기')).toBeNull()
      expect(view.getAllByText('다중 계정 설치에서는 여기서 재생할 수 없습니다.')).toHaveLength(2)
      expect(view.getByText('원본 열기').getAttribute('href')).toBe('https://example.com/a.mp3')
    } finally {
      cleanup()
      authSession.value = before
    }
  })

  it('does not blame admin login for an external server refusing a MIDI URL', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response('', { status: 403 })))
    const post = decodeBoardPost(rawPost([{ kind: 'midi', url: 'https://example.com/theme.mid' }]))

    const view = render(html`<${BoardTypedMediaList} media=${post!.typedMedia} />`)
    fireEvent.click(view.getByText('불러오기'))

    await waitFor(() => {
      expect(view.getByRole('alert').textContent).toContain('HTTP 403')
    })
    expect(view.getByRole('alert').textContent).not.toContain('관리자')
  })

  it('says so when the stored file needs admin', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response('', { status: 403 })))
    const post = decodeBoardPost(rawPost([STORED_WAV]))

    const view = render(html`<${BoardTypedMediaList} media=${post!.typedMedia} />`)
    fireEvent.click(view.getByText('불러오기'))

    await waitFor(() => {
      expect(view.getByRole('alert').textContent).toContain('관리자 로그인')
    })
    expect(view.container.querySelector('audio')).toBeNull()
  })
})

describe('Board stored audio waveform', () => {
  it('draws bars once a stored audio is fetched and keeps URL audio plain', async () => {
    const { decodeAudioData } = stubOfflineAudioContext([SECOND_HALF_PULSE])
    const view = await loadStoredAudioView()

    const wave = await waitFor(() => {
      const el = view.getByTestId('board-typed-waveform')
      expect(el.children).toHaveLength(WAVEFORM_BAR_COUNT)
      return el
    })
    expect(decodeAudioData).toHaveBeenCalledTimes(1)
    const heights = Array.from(wave.children)
      .map((bar) => Number((bar as HTMLElement).style.height.replace('%', '')))
    expect(Math.max(...heights.slice(0, WAVEFORM_BAR_COUNT / 2))).toBe(8)
    expect(Math.max(...heights.slice(WAVEFORM_BAR_COUNT / 2))).toBe(50)

    // A URL entry is never fetched by us, so it stays without a waveform.
    const urlPost = decodeBoardPost(rawPost([{ kind: 'audio', url: 'https://example.com/a.mp3' }]))
    const urlView = render(html`<${BoardTypedMediaList} media=${urlPost!.typedMedia} />`)
    expect(urlView.container.querySelector('audio')).not.toBeNull()
    // Scoped to this render: queries search all of document.body, which
    // still holds the stored entry's waveform above.
    expect(urlView.container.querySelector('[data-testid="board-typed-waveform"]')).toBeNull()
  })

  it('shows the position, seeks on click, and colors played bars', async () => {
    stubOfflineAudioContext([SECOND_HALF_PULSE])
    const view = await loadStoredAudioView()
    const audio = view.container.querySelector('audio') as HTMLMediaElement
    const clock = stubAudioClock(audio, 12)

    const wave = await waitFor(() => {
      expect(view.getByText('0:00 / 0:12')).toBeTruthy()
      return view.getByTestId('board-typed-waveform')
    })

    wave.getBoundingClientRect = () => ({
      left: 0, width: 100, height: 40, top: 0, right: 100, bottom: 40, x: 0, y: 0, toJSON: () => ({}),
    } as DOMRect)
    fireEvent.click(wave, { clientX: 25 })
    await waitFor(() => expect(clock.currentTime).toBeCloseTo(3))

    clock.currentTime = 6
    fireEvent(audio, new Event('timeupdate'))
    await waitFor(() => expect(view.getByText('0:06 / 0:12')).toBeTruthy())
    expect(wave.querySelectorAll('.att-wave-bar.is-played')).toHaveLength(WAVEFORM_BAR_COUNT / 2)
  })

  it('seeks with arrow and Home/End keys on the waveform', async () => {
    stubOfflineAudioContext([SECOND_HALF_PULSE])
    const view = await loadStoredAudioView()
    const audio = view.container.querySelector('audio') as HTMLMediaElement
    const clock = stubAudioClock(audio, 12)
    const wave = await waitFor(() => view.getByTestId('board-typed-waveform'))

    fireEvent.keyDown(wave, { key: 'ArrowRight' })
    expect(clock.currentTime).toBe(5)
    clock.currentTime = 10
    fireEvent.keyDown(wave, { key: 'ArrowRight' })
    expect(clock.currentTime).toBe(12)
    fireEvent.keyDown(wave, { key: 'ArrowLeft' })
    expect(clock.currentTime).toBe(7)
    fireEvent.keyDown(wave, { key: 'End' })
    expect(clock.currentTime).toBe(12)
    fireEvent.keyDown(wave, { key: 'Home' })
    expect(clock.currentTime).toBe(0)
    fireEvent.keyDown(wave, { key: 'Enter' })
    expect(clock.currentTime).toBe(0)
  })

  it('keeps the plain player for stored audio above the decode budget', async () => {
    const { decodeAudioData } = stubOfflineAudioContext([SECOND_HALF_PULSE])
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(new Uint8Array(64))))
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => 'blob:big-audio'),
      revokeObjectURL: vi.fn(),
    }))
    const big = {
      kind: 'audio',
      artifact: { _blob: { sha256: 'd'.repeat(64), bytes: WAVEFORM_MAX_FILE_BYTES + 1, mime: 'audio/wav', preview: '' } },
      name: 'big.wav',
    }
    const post = decodeBoardPost(rawPost([big]))
    const view = render(html`<${BoardTypedMediaList} media=${post!.typedMedia} />`)
    fireEvent.click(view.getByText('불러오기'))
    await waitFor(() => {
      expect(view.container.querySelector('audio')?.getAttribute('src')).toBe('blob:big-audio')
    })
    expect(view.queryByTestId('board-typed-waveform')).toBeNull()
    expect(decodeAudioData).not.toHaveBeenCalled()
  })

  it('stays plain when the environment cannot decode audio', async () => {
    // jsdom ships no OfflineAudioContext, and this test stubs none.
    const view = await loadStoredAudioView()
    expect(view.queryByTestId('board-typed-waveform')).toBeNull()
    expect(view.queryByRole('alert')).toBeNull()
  })

  it('quietly keeps the plain player when decoding fails', async () => {
    const { decodeAudioData } = stubOfflineAudioContext({ reject: new Error('decode failed') })
    const view = await loadStoredAudioView()
    await waitFor(() => expect(decodeAudioData).toHaveBeenCalled())
    expect(view.queryByTestId('board-typed-waveform')).toBeNull()
    expect(view.queryByRole('alert')).toBeNull()
  })

  it('never draws a waveform for a stored MIDI attachment', async () => {
    const { decodeAudioData } = stubOfflineAudioContext([SECOND_HALF_PULSE])
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(new Uint8Array([77, 84, 104, 100]))))
    const midi = {
      kind: 'midi',
      artifact: { _blob: { sha256: 'e'.repeat(64), bytes: 4, mime: 'audio/midi', preview: '' } },
      name: 'a-minor.mid',
    }
    const post = decodeBoardPost(rawPost([midi]))
    const view = render(html`<${BoardTypedMediaList} media=${post!.typedMedia} />`)
    fireEvent.click(view.getByText('불러오기'))
    await waitFor(() => {
      // The bytes reach the MIDI player; garbage bytes end in its own error card.
      expect(view.container.querySelector('[data-testid="midi-player"], [data-testid="midi-player-error"]')).not.toBeNull()
    })
    expect(view.queryByTestId('board-typed-waveform')).toBeNull()
    expect(decodeAudioData).not.toHaveBeenCalled()
  })
})

describe('waveformPeaks', () => {
  it('buckets samples per bar, skips NaN and clamps', () => {
    const data = new Float32Array(100)
    data[50] = 0.25
    data[51] = Number.NaN
    data[99] = 2
    const peaks = waveformPeaks([data], 10)
    expect(peaks).toHaveLength(10)
    expect(Math.max(...peaks.slice(0, 5))).toBe(0)
    expect(peaks[5]).toBeCloseTo(0.25)
    expect(peaks[9]).toBe(1)
  })

  it('takes the loudest channel', () => {
    const peaks = waveformPeaks([new Float32Array(10).fill(0.1), new Float32Array(10).fill(0.9)], 4)
    expect(peaks.map((peak) => Number(peak.toFixed(4)))).toEqual([0.9, 0.9, 0.9, 0.9])
  })

  it('returns flat silence for empty input', () => {
    expect(waveformPeaks([], 8)).toEqual(new Array(8).fill(0))
    expect(waveformPeaks([new Float32Array(0)], 8)).toEqual(new Array(8).fill(0))
  })
})
