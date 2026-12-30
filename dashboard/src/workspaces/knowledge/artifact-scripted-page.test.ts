// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ScriptedArtifactPage } from './artifact-scripted-page'

const page = '<!doctype html><p>움직이는 글</p><script>run()</script>'
const frame = () => screen.queryByTitle('페이지') as HTMLIFrameElement | null

function mount() {
  return render(html`
    <${ScriptedArtifactPage} title="페이지" className="frame" epoch=${sessionEpoch.peek()} page=${() => page}>
      <p>멈춘 글</p>
    <//>
  `)
}

/** What the frame's document does when it has loaded. */
function ready(port: { postMessage: (page: string) => void; close: () => void }) {
  const event = new Event('message')
  Object.assign(event, {
    source: frame()!.contentWindow, origin: 'null', ports: [port],
    data: { kind: 'masc-page-frame-v1', id: new URL(frame()!.src).hash.slice(1) },
  })
  act(() => { window.dispatchEvent(event) })
}

beforeEach(() => {
  authSession.value = makeSignedInSession()
  bumpSessionEpoch()
})
afterEach(() => {
  cleanup()
  vi.useRealTimers()
  Reflect.deleteProperty(document, 'fullscreenEnabled')
  Reflect.deleteProperty(HTMLIFrameElement.prototype, 'requestFullscreen')
})

/** jsdom has no full screen. */
function screenThatAnswers(answer: () => Promise<void>) {
  const asked: Element[] = []
  Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, value: true })
  Object.defineProperty(HTMLIFrameElement.prototype, 'requestFullscreen', {
    configurable: true,
    value(this: HTMLIFrameElement) {
      asked.push(this)
      return answer()
    },
  })
  return asked
}

it('says what may leave the browser before the page can be started', () => {
  mount()
  expect(screen.getByText('멈춘 글')).toBeTruthy()
  expect(frame()).toBeNull()
  expect(screen.getByText(/페이지 내용, 여기에 입력한 글, IP 주소가 밖으로 전송될 수 있습니다/)).toBeTruthy()
})

it('gives the page to the frame when started and takes the frame away when stopped', () => {
  mount()
  fireEvent.click(screen.getByRole('button', { name: '움직이기' }))
  expect(screen.queryByText('멈춘 글')).toBeNull()
  const port = { postMessage: vi.fn(), close: vi.fn() }
  ready(port)
  expect(port.postMessage).toHaveBeenCalledWith(page)

  fireEvent.click(screen.getByRole('button', { name: '멈추기' }))
  expect(frame()).toBeNull()
  expect(screen.getByText('멈춘 글')).toBeTruthy()
})

it('gives nothing to the frame after the reader has signed out', () => {
  mount()
  fireEvent.click(screen.getByRole('button', { name: '움직이기' }))
  bumpSessionEpoch()
  const port = { postMessage: vi.fn(), close: vi.fn() }
  ready(port)
  expect(port.postMessage).not.toHaveBeenCalled()
})

it('shows the still page again when the frame does not answer', () => {
  vi.useFakeTimers()
  mount()
  fireEvent.click(screen.getByRole('button', { name: '움직이기' }))
  act(() => { vi.runOnlyPendingTimers() })
  expect(frame()).toBeNull()
  expect(screen.getByText('멈춘 글')).toBeTruthy()
  expect(screen.getByRole('alert')).toBeTruthy()

  fireEvent.click(screen.getByRole('button', { name: '움직이기' }))
  expect(screen.queryByRole('alert')).toBeNull()
  expect(frame()).not.toBeNull()
})

it('fills the screen with the running page, which then takes the keys', () => {
  const asked = screenThatAnswers(() => Promise.resolve())
  mount()
  expect(screen.queryByRole('button', { name: '전체 화면' })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: '움직이기' }))
  fireEvent.click(screen.getByRole('button', { name: '전체 화면' }))
  expect(asked).toEqual([frame()])
  expect(document.activeElement).toBe(frame())
  expect(['allow', 'allowfullscreen'].filter(name => frame()!.hasAttribute(name))).toEqual([])

  fireEvent.click(screen.getByRole('button', { name: '멈추기' }))
  expect(screen.queryByRole('button', { name: '전체 화면' })).toBeNull()
})

it('keeps the page running when the browser refuses the screen', async () => {
  screenThatAnswers(() => Promise.reject(new TypeError('refused')))
  mount()
  fireEvent.click(screen.getByRole('button', { name: '움직이기' }))
  const running = frame()
  fireEvent.click(screen.getByRole('button', { name: '전체 화면' }))
  expect((await screen.findByRole('alert')).textContent).toContain('전체 화면')
  expect(frame()).toBe(running)
})

it('offers no full screen where the browser has none', () => {
  mount()
  fireEvent.click(screen.getByRole('button', { name: '움직이기' }))
  expect(frame()).not.toBeNull()
  expect(screen.queryByRole('button', { name: '전체 화면' })).toBeNull()
})
