import { cleanup, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { PageFrame } from './page-frame'

afterEach(cleanup)

const mount = (page: string, failed: () => void) => html`
  <${PageFrame} page=${page} title="페이지" className="frame" allowed=${() => true} failed=${failed} />`

/** What the frame's document does when it is ready. */
function ready(frame: HTMLIFrameElement) {
  const port = { postMessage: vi.fn(), close: vi.fn() }
  const event = new Event('message')
  Object.assign(event, { source: frame.contentWindow, origin: 'null', ports: [port],
    data: { kind: 'masc-page-frame-v1', id: new URL(frame.src).hash.slice(1) } })
  window.dispatchEvent(event)
  return port
}

it('gives another page a frame of its own, because a frame takes one page', () => {
  const view = render(mount('<p>첫째</p>', () => {}))
  const first = screen.getByTitle<HTMLIFrameElement>('페이지')
  expect(ready(first).postMessage).toHaveBeenCalledWith('<p>첫째</p>')

  view.rerender(mount('<p>둘째</p>', () => {}))
  const second = screen.getByTitle<HTMLIFrameElement>('페이지')
  expect(second).not.toBe(first)
  expect(ready(second).postMessage).toHaveBeenCalledWith('<p>둘째</p>')
})

it('leaves a delivered page alone when only the callbacks change', () => {
  vi.useFakeTimers()
  try {
    const failed = vi.fn()
    const view = render(mount('<p>첫째</p>', failed))
    const frame = screen.getByTitle<HTMLIFrameElement>('페이지')
    const address = frame.src
    ready(frame)
    view.rerender(mount('<p>첫째</p>', () => failed()))
    vi.runAllTimers()
    expect(screen.getByTitle<HTMLIFrameElement>('페이지').src).toBe(address)
    expect(failed).not.toHaveBeenCalled()
  } finally {
    vi.useRealTimers()
  }
})
