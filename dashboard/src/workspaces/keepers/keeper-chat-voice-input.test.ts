import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { MAX_RECORDING_MS } from '../../lib/voice-wav'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperChatVoiceInput } from './keeper-chat-voice-input'

const originalMediaDevices = Object.getOwnPropertyDescriptor(navigator, 'mediaDevices')

beforeEach(() => {
  authSession.value = makeSignedInSession()
  vi.stubGlobal('MediaRecorder', class {})
})

afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  if (originalMediaDevices) Object.defineProperty(navigator, 'mediaDevices', originalMediaDevices)
  else Reflect.deleteProperty(navigator, 'mediaDevices')
})

it('asks for microphone access and opens the file picker only from the file control', async () => {
  const getUserMedia = vi.fn().mockRejectedValue(new DOMException('Permission denied', 'NotAllowedError'))
  Object.defineProperty(navigator, 'mediaDevices', { configurable: true, value: { getUserMedia } })
  const view = render(html`<${KeeperChatVoiceInput} onTranscript=${vi.fn()} />`)
  const picker = view.container.querySelector('input[type=file]') as HTMLInputElement
  const openPicker = vi.spyOn(picker, 'click').mockImplementation(() => {})

  fireEvent.click(view.getByRole('button', { name: '마이크' }))
  expect(getUserMedia).toHaveBeenCalledOnce()
  expect(openPicker).not.toHaveBeenCalled()
  expect(await view.findByRole('alert')).toBeTruthy()

  fireEvent.click(view.getByRole('button', { name: '음성 파일 전사' }))
  expect(openPicker).toHaveBeenCalledOnce()
})

it('releases the microphone when permission is granted after leaving Keeper Chat', async () => {
  let grantPermission!: (stream: MediaStream) => void
  const pendingPermission = new Promise<MediaStream>(resolve => { grantPermission = resolve })
  const stop = vi.fn()
  Object.defineProperty(navigator, 'mediaDevices', {
    configurable: true,
    value: { getUserMedia: () => pendingPermission },
  })
  const onTranscript = vi.fn()
  const view = render(html`<${KeeperChatVoiceInput} onTranscript=${onTranscript} />`)

  fireEvent.click(view.getByRole('button', { name: '마이크' }))
  view.unmount()
  await act(async () => {
    grantPermission({ getTracks: () => [{ stop }] } as unknown as MediaStream)
  })
  expect(stop).toHaveBeenCalledOnce()
  expect(onTranscript).not.toHaveBeenCalled()
})

it('stops an oversized recording without uploading it', async () => {
  vi.useFakeTimers()
  const stop = vi.fn()
  class Recording {
    state: RecordingState = 'inactive'
    start() { this.state = 'recording' }
    stop() { this.state = 'inactive' }
  }
  vi.stubGlobal('MediaRecorder', Recording)
  const fetchAudio = vi.fn()
  vi.stubGlobal('fetch', fetchAudio)
  Object.defineProperty(navigator, 'mediaDevices', {
    configurable: true,
    value: { getUserMedia: async () => ({ getTracks: () => [{ stop }] }) },
  })
  const view = render(html`<${KeeperChatVoiceInput} onTranscript=${vi.fn()} />`)
  await act(async () => { fireEvent.click(view.getByRole('button', { name: '마이크' })) })
  act(() => { vi.advanceTimersByTime(MAX_RECORDING_MS) })
  expect(view.getByRole('alert')).toBeTruthy()
  expect(stop).toHaveBeenCalledOnce()
  expect(fetchAudio).not.toHaveBeenCalled()
})
