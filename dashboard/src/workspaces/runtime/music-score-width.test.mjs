import { afterEach, expect, it, vi } from 'vitest'
import { previewSurface } from '../../../../tools/alphatex/studio-web/gp-preview.mjs'
import { originalViewport, watchScoreWidth } from '../../../../tools/alphatex/studio-web/score-width.mjs'

afterEach(() => {
  vi.unstubAllGlobals()
  document.body.replaceChildren()
})

function scrollport() {
  const host = document.createElement('section')
  document.body.append(host)
  let width = 380, height = 640
  Object.defineProperty(host, 'clientWidth', { get: () => width })
  Object.defineProperty(host, 'clientHeight', { get: () => height })
  const frames = new Map()
  let serial = 0
  let notify
  vi.stubGlobal('ResizeObserver', class {
    constructor(callback) { notify = callback }
    observe(node) { expect(node).toBe(host) }
    disconnect() { notify = undefined }
  })
  vi.stubGlobal('requestAnimationFrame', callback => {
    const id = ++serial
    frames.set(id, callback)
    return id
  })
  vi.stubGlobal('cancelAnimationFrame', id => frames.delete(id))
  function resize(next, tall = height) {
    width = next
    height = tall
    notify()
  }
  function advance() {
    const pending = [...frames.values()]
    frames.clear()
    for (const callback of pending) callback()
  }
  return { host, frames, resize, advance }
}

function preview() {
  const { host, frames, resize, advance } = scrollport()
  const draw = vi.fn(node => {
    node.replaceChildren()
    return new Map([[0, { x: 0, y: 0, w: node.clientWidth, h: 60 }]])
  })
  const score = { masterBars: [{}] }
  const surface = previewSurface(host, draw, vi.fn(), {
    plan: () => ({ score, tracks: [0] }), string: () => null, mode: () => 'bars', moveString: vi.fn(),
    clear: vi.fn(), begin: () => true,
  })
  surface.paint(score, { track: 0, bar: 0, beat: 0, note: 0 }, 'score')
  return {
    host, surface, draw, frames,
    marker: () => host.querySelector('.ms-gp-selected-bar'),
    resize, advance,
  }
}

it('keeps both scroll limits and reveals the same notation on a jump or a taller viewport', () => {
  const { host, resize } = scrollport()
  const viewport = originalViewport(host)
  function part(left, top) {
    const node = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    Object.assign(node.style, { position: 'absolute', left: left + 'px', top: top + 'px' })
    node.setAttribute('width', '380px')
    node.setAttribute('height', '640px')
    node.append(document.createElementNS(node.namespaceURI, 'path'))
    host.append(node)
    return node
  }
  const first = part(0, 0), far = part(3800, 0), end = part(0, 6400)
  const across = part(1900.5, 0), down = part(0, 1920.5)
  const ink = across.firstChild
  const visible = () => [...host.children].filter(node => !node.hasAttribute('data-distant'))
  viewport.leave()
  expect(visible()).toEqual([first, far, end])
  host.hidden = true
  host.scrollLeft = 1900
  host.dispatchEvent(new Event('scroll'))
  expect(visible()).toEqual([first, far, end])
  host.hidden = false
  resize(380)
  expect(visible()).toEqual([first, far, end, across])
  expect(across.firstChild).toBe(ink)
  host.scrollLeft = 0
  host.dispatchEvent(new Event('scroll'))
  resize(380, 2100)
  expect(visible()).toContain(down)
  viewport.leave()
  host.scrollLeft = 1900
  host.dispatchEvent(new Event('scroll'))
  expect(visible()).toContain(across)
  viewport.leave()
  viewport.clear()
  expect(visible()).toHaveLength(5)
})

it('uses the final height when the width returns to its painted size before the next frame', () => {
  const p = scrollport()
  const paint = vi.fn()
  const place = vi.fn(() => p.host.clientHeight)
  const stop = watchScoreWidth(p.host, () => 380, paint, place)
  p.resize(365, 510)
  p.resize(380, 480)
  expect(place).not.toHaveBeenCalled()
  p.advance()
  expect(paint).not.toHaveBeenCalled()
  expect(place).toHaveBeenCalledOnce()
  expect(place).toHaveReturnedWith(480)
  p.resize(380, 480)
  expect(p.frames.size).toBe(0)
  p.resize(375, 460)
  p.advance()
  expect(paint).toHaveBeenCalledOnce()
  expect(place).toHaveBeenCalledOnce()
  stop()
})

it('updates the selected bar once at the final width, outside resize delivery', () => {
  const p = preview()
  const initial = p.marker()
  p.resize(380)
  expect(p.frames.size).toBe(0)
  p.resize(372)
  p.resize(720)
  expect(p.marker()).toBe(initial)
  expect(p.frames.size).toBe(1)
  p.advance()
  expect(p.marker().style.width).toBe('720px')
  expect(p.draw).toHaveBeenCalledTimes(2)
  p.resize(720)
  expect(p.frames.size).toBe(0)
  p.surface.destroy()
})

it('keeps an edit that already repainted the new width and skips hidden and detached sheets', () => {
  const p = preview()
  p.resize(372)
  p.surface.repaint()
  const edit = p.marker()
  expect(edit.style.width).toBe('372px')
  p.advance()
  p.resize(720)
  p.resize(0)
  p.advance()
  p.resize(600)
  p.host.remove()
  p.advance()
  expect(p.marker()).toBe(edit)
  expect(p.draw).toHaveBeenCalledTimes(2)
  p.surface.destroy()
})

it('cancels the pending draw when the editor closes before its next frame', () => {
  const p = preview()
  p.resize(900)
  p.surface.destroy()
  expect(p.frames.size).toBe(0)
  p.advance()
  expect(p.draw).toHaveBeenCalledOnce()
})
