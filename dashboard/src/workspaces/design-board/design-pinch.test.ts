// Fingers that come apart make the drafts larger, around the place under the pointer. Fingers that go together scroll.

import { act, cleanup, render, waitFor } from '@testing-library/react'
import { useRef } from 'react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { zoomBy } from './design-lie'
import { usePinch } from './design-pinch'
import { useStand } from './design-stand'

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

const POINTER = { clientX: 200, clientY: 300 }
/** Whether the browser may go on with it. */
const turn = (stage: Element, deltaY: number, ctrlKey: boolean) => stage.dispatchEvent(
  Object.assign(new WheelEvent('wheel', { deltaY, bubbles: true, cancelable: true }), { ctrlKey, ...POINTER }))

it('takes a pinch before the browser does, and leaves a wheel alone that only scrolls', async () => {
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 400, 800))
  const grow = vi.fn()
  function Stage() {
    const stage = useRef<HTMLDivElement>(null)
    usePinch({ stage, zoomBy: grow })
    return html`<div ref=${stage}><div className="db-pane"><div className="db-sheet" /></div></div>`
  }
  const stage = render(html`<${Stage} />`).container.firstElementChild!

  expect(turn(stage, 40, false)).toBe(true)
  expect(turn(stage, -10, true)).toBe(false)
  expect(turn(stage, -15, true)).toBe(false)
  // All that comes within one frame of the screen is one step.
  await waitFor(() => expect(grow).toHaveBeenCalledOnce())
  expect(grow.mock.lastCall?.[0]).toBeCloseTo(Math.exp(0.25))
})

it('grows without steps up to eight times, and shrinks past what fits until all of them are small', () => {
  const scales = { fit: 0.5, whole: 0.25 }
  expect(zoomBy('fit', 1.25, scales)).toBe(0.625)
  expect(zoomBy(4, 3, scales)).toBe(8)
  expect(zoomBy(0.625, 0.5, scales)).toBe(0.3125)
  expect(zoomBy('whole', 0.75, scales)).toBe(0.1875)
  expect(zoomBy(0.1875, 0.5, scales)).toBe(0.125)
})

it('brings back what was under the pointer at the first turn, whatever became of it meanwhile', async () => {
  let room = 500
  let scale = 0
  const watchers: (() => void)[] = []
  vi.stubGlobal('ResizeObserver', class {
    constructor(tell: () => void) { watchers.push(tell) }
    observe() { return undefined }
    disconnect() { return undefined }
  })
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockImplementation(() => room)
  function Stage() {
    const stage = useRef<HTMLDivElement>(null)
    const stand = useStand({ stage, count: 1, page: 1000, tall: 2000, chosen: null, hasPanel: false })
    usePinch(stand)
    scale = stand.scale
    return html`
      <div ref=${stand.stage} data-free=${stand.isFree || undefined}>
        <div className="db-pane"><div className="db-sheet" /></div>
      </div>`
  }
  const stage = render(html`<${Stage} />`).container.firstElementChild!
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect')
    .mockImplementation(() => new DOMRect(-stage.scrollLeft, -stage.scrollTop, 1000 * scale, 2000 * scale))
  /** What a browser tells when it has laid something out, before it draws it. */
  const laidOut = () => act(() => watchers.forEach(tell => tell()))
  const step = async () => {
    const was = scale
    turn(stage, -25, true)
    await waitFor(() => expect(scale).toBeGreaterThan(was))
    laidOut()
  }
  /** Where the pointer is on the page, in hundredths of its width and of its height. */
  const under = () => [
    (POINTER.clientX + stage.scrollLeft) / (10 * scale), (POINTER.clientY + stage.scrollTop) / (20 * scale),
  ].map(Math.round)

  expect(under()).toEqual([40, 30])
  await step()
  expect(under()).toEqual([40, 30])
  // The larger page brings a scroll bar, and that takes some of the width.
  room = 485
  laidOut()
  expect(under()).toEqual([40, 30])
  // Something took the stage back across.
  stage.scrollLeft = 0
  await step()
  expect(under()).toEqual([40, 30])

  // Whoever scrolls means another place from then on.
  turn(stage, 40, false)
  stage.scrollLeft = 300
  const now = under()
  await step()
  expect(under()).toEqual(now)
})
