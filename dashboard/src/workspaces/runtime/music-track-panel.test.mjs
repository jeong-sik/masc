// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import { trackPanel } from '../../../../tools/alphatex/studio-web/track-panel.mjs'

function mount() {
  vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame'] })
  let resize
  const observed = new Set()
  vi.stubGlobal('ResizeObserver', class {
    constructor(callback) { resize = callback }
    observe(node) { observed.add(node) }
    unobserve(node) { observed.delete(node) }
    disconnect() { observed.clear() }
  })

  const area = document.createElement('div')
  const tracks = document.createElement('div')
  const list = document.createElement('div')
  const grip = document.createElement('div')
  const toggle = document.createElement('button')
  const row = document.createElement('div')
  row.className = 'ms-track-row'
  list.append(row)
  tracks.append(list)
  area.append(toggle, tracks, grip)
  document.body.append(area)
  grip.hidden = true
  // Keep the list capped at one row while the number of tracks changes.
  let count = 1, available = 500
  Object.defineProperty(area, 'clientHeight', { get: () => available })
  Object.defineProperty(row, 'offsetHeight', { value: 35 })
  Object.defineProperties(tracks, {
    clientHeight: { get: () => tracks.hidden ? 0 : 35 },
    scrollHeight: { get: () => 35 * count },
  })
  const repaint = vi.fn()
  const panel = trackPanel({ document: area, tracks, trackSize: grip, toggleTracks: toggle }, { list, repaint })
  const open = parts => {
    count = parts
    panel.setTrackCount(parts)
  }
  const deliver = (height = available) => {
    available = height
    if (observed.has(list)) resize([{ target: list }])
  }
  onTestFinished(() => {
    panel.close()
    vi.useRealTimers()
    vi.unstubAllGlobals()
    area.remove()
  })
  return { open, deliver, panel, grip, tracks, toggle, repaint }
}

it('reserves the grip with the tracks and never resizes the score during observer delivery', () => {
  const { open, deliver, grip, panel } = mount()
  open(1)
  expect(grip.hidden).toBe(true)
  open(12)
  expect(grip.hidden).toBe(false)
  deliver()
  open(4)
  deliver()
  vi.advanceTimersToNextFrame()
  expect(grip.getAttribute('aria-valuemax')).toBe('140')
  expect(grip.getAttribute('aria-valuenow')).toBe('35')
  deliver(70)
  expect(grip.hidden).toBe(false)
  vi.advanceTimersToNextFrame()
  expect(grip.hidden).toBe(true)
  deliver(500)
  expect(grip.hidden).toBe(true)
  vi.advanceTimersToNextFrame()
  expect(grip.hidden).toBe(false)
  deliver(70)
  panel.close()
  vi.advanceTimersToNextFrame()
  expect(grip.hidden).toBe(false)
})

it('restores the last scroll offset before paint and cancels obsolete layout changes', () => {
  const { open, deliver, grip, tracks, toggle, repaint } = mount()
  open(6)
  deliver()
  tracks.scrollTop = 105
  toggle.click()
  tracks.scrollTop = 0
  vi.advanceTimersToNextFrame()
  expect(grip.hidden).toBe(true)
  toggle.click()
  toggle.click()
  toggle.click()
  deliver()
  expect(tracks.scrollTop).toBe(105)
  expect(repaint).toHaveBeenCalledOnce()
  expect(grip.hidden).toBe(false)
  open(1)
  expect(grip.hidden).toBe(true)
  vi.advanceTimersToNextFrame()
  expect(grip.hidden).toBe(true)
})
