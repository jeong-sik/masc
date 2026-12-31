import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { MicrophonePanel } from './microphone-panel'

const originalMediaDevices = Object.getOwnPropertyDescriptor(navigator, 'mediaDevices')

afterEach(() => {
  cleanup()
  if (originalMediaDevices) {
    Object.defineProperty(navigator, 'mediaDevices', originalMediaDevices)
  } else {
    Reflect.deleteProperty(navigator, 'mediaDevices')
  }
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('MicrophonePanel microphone test', () => {
  it.each(['stop', 'unmount'] as const)('releases a microphone acquired after %s', async cancel => {
    let grant!: (stream: MediaStream) => void
    const getUserMedia = vi.fn(() => new Promise<MediaStream>(resolve => { grant = resolve }))
    Object.defineProperty(navigator, 'mediaDevices', {
      configurable: true,
      value: { getUserMedia, enumerateDevices: vi.fn(async () => []) },
    })
    const AudioContext = vi.fn(function FakeAudioContext() {})
    vi.stubGlobal('AudioContext', AudioContext)

    const stop = vi.fn()
    const view = render(h(MicrophonePanel, {}))
    const button = view.getByTestId('mic-test-btn')
    fireEvent.click(button)
    expect(getUserMedia).toHaveBeenCalledTimes(1)

    if (cancel === 'unmount') view.unmount()
    else fireEvent.click(button)
    grant({ getTracks: () => [{ stop }] } as unknown as MediaStream)

    await waitFor(() => expect(stop).toHaveBeenCalledTimes(1))
    expect(AudioContext).not.toHaveBeenCalled()
  })

  it('keeps labeled devices from a newer enumerateDevices call when an earlier call settles late', async () => {
    const resolvers: Array<{
      readonly resolve: (devices: MediaDeviceInfo[]) => void
      readonly reject: (err: Error) => void
    }> = []
    const enumerateDevices = vi.fn(() => new Promise<MediaDeviceInfo[]>((resolve, reject) => {
      resolvers.push({ resolve, reject })
    }))
    const stop = vi.fn()
    const getUserMedia = vi.fn(async () => ({ getTracks: () => [{ stop }] } as unknown as MediaStream))
    Object.defineProperty(navigator, 'mediaDevices', {
      configurable: true,
      value: { getUserMedia, enumerateDevices },
    })
    const close = vi.fn(async () => undefined)
    vi.stubGlobal('AudioContext', vi.fn(function FakeAudioContext() {
      return {
        createMediaStreamSource: () => ({ connect() {}, disconnect() {} }),
        createAnalyser: () => ({ fftSize: 256, getByteTimeDomainData() {} }),
        close,
      }
    }))
    vi.stubGlobal('requestAnimationFrame', vi.fn(() => 1))
    vi.stubGlobal('cancelAnimationFrame', vi.fn())

    const view = render(h(MicrophonePanel, {}))
    expect(enumerateDevices).toHaveBeenCalledTimes(1)

    // Click "말해 보기" to grant permission and trigger call #2 while call #1 is still pending.
    fireEvent.click(view.getByTestId('mic-test-btn'))
    await waitFor(() => expect(enumerateDevices).toHaveBeenCalledTimes(2))

    // Call #2 resolves first with labeled Studio Mic.
    await act(async () => {
      resolvers[1]!.resolve([
        { deviceId: 'mic-1', kind: 'audioinput', label: 'Studio Mic', groupId: 'g1', toJSON: () => ({}) },
      ])
    })

    const select = view.getByLabelText('쓸 마이크') as HTMLSelectElement
    expect(Array.from(select.options).map((o) => o.textContent)).toContain('Studio Mic')

    // Stale call #1 resolves late with unlabeled device -> must NOT overwrite Studio Mic.
    await act(async () => {
      resolvers[0]!.resolve([
        { deviceId: 'mic-1', kind: 'audioinput', label: '', groupId: 'g1', toJSON: () => ({}) },
      ])
    })

    expect(Array.from(select.options).map((o) => o.textContent)).toContain('Studio Mic')
    expect(Array.from(select.options).map((o) => o.textContent)).not.toContain('마이크 1')
    expect(view.queryByRole('alert')).toBeNull()

    // Trigger a third call, then fail a superseded call -> must NOT surface stale error alert.
    const refreshBtn = view.getByRole('button', { name: '새로고침' })
    fireEvent.click(refreshBtn)
    await waitFor(() => expect(enumerateDevices).toHaveBeenCalledTimes(3))
    fireEvent.click(refreshBtn)
    await waitFor(() => expect(enumerateDevices).toHaveBeenCalledTimes(4))

    await act(async () => {
      resolvers[3]!.resolve([
        { deviceId: 'mic-1', kind: 'audioinput', label: 'Studio Mic', groupId: 'g1', toJSON: () => ({}) },
      ])
    })
    await act(async () => {
      resolvers[2]!.reject(new Error('stale enumeration failure'))
    })
    expect(view.queryByRole('alert')).toBeNull()
    expect(Array.from(select.options).map((o) => o.textContent)).toContain('Studio Mic')
  })
})
