import { afterEach, expect, it, vi } from 'vitest'
import { previewSurface } from '../../../../tools/alphatex/studio-web/gp-preview.mjs'

afterEach(() => {
  vi.unstubAllGlobals()
  document.body.replaceChildren()
})

function preview() {
  const host = document.createElement('section')
  document.body.append(host)
  let width = 380
  Object.defineProperty(host, 'clientWidth', { get: () => width })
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
  const draw = vi.fn(node => {
    node.replaceChildren()
    return new Map([[0, { x: 0, y: 0, w: node.clientWidth, h: 60 }]])
  })
  const score = { masterBars: [{}] }
  const surface = previewSurface(host, draw, vi.fn(), {
    plan: () => ({ score, tracks: [0] }), string: () => null, mode: () => "bars", moveString: vi.fn(),
    clear: vi.fn(), begin: () => true,
  })
  surface.paint(score, { track: 0, bar: 0, beat: 0, note: 0 }, 'score')
  return {
    host, surface, draw, frames,
    marker: () => host.querySelector('.ms-gp-selected-bar'),
    resize(next) { width = next; notify() },
    advance() {
      const pending = [...frames.values()]
      frames.clear()
      for (const callback of pending) callback()
    },
  }
}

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
