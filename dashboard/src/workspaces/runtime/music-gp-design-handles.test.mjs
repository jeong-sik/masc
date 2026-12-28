// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { designHandles } from '../../../../tools/alphatex/studio-web/gp-design-handles.mjs'
import { planWidths, readWidths } from '../../../../tools/alphatex/studio-web/gp-design-widths.mjs'
import { scoreGesture } from '../../../../tools/alphatex/studio-web/gp-gesture.mjs'

function paper() {
  const host = document.createElement('div')
  document.body.append(host)
  onTestFinished(() => host.remove())
  Object.defineProperty(host, 'clientWidth', { value: 500 })
  const handle = index => host.querySelector('[data-gp-boundary="' + index + '"]')
  return { host, handle }
}
function key(node, key, options = {}) {
  const event = new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...options })
  node.dispatchEvent(event)
  return event.defaultPrevented
}
function pointer(node, type, clientX, options = {}) {
  node.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, isPrimary: true,
    button: 0, pointerId: 1, pointerType: 'touch', clientX, ...options }))
}
const x = node => Number.parseFloat(node.style.left)

function measured() {
  const { host, handle } = paper()
  const bars = new Map(), beats = [], weights = [1, 1, 1.5, 1, 1]
  function bar(index, left, y, w, spans) {
    bars.set(index, { x: left, y, w, h: 90 })
    for (const staff of spans) {
      const barBounds = { masterBarBounds: { index } }
      for (const [start, width] of staff)
        beats.push({ barBounds, realBounds: { x: start, w: width } })
    }
  }
  // The clef reserves more space on the first staff than on the second.
  // The first two bars each have 100 px of adjustable space.
  bar(0, 20, 70, 145, [[[62, 40], [102, 60]], [[24, 138]]])
  bar(1, 165, 70, 105, [[[167, 100]]])
  bar(2, 270, 70, 180, [[[280, 150]]])
  bar(3, 20, 235, 165, [[[82, 100]]])
  bar(4, 185, 235, 110, [])
  const save = vi.fn()
  const paint = () => designHandles(host, bars, beats, weights, save)
  paint()
  const grip = handle(0)
  let captured
  Object.assign(grip, {
    setPointerCapture(id) { captured = id },
    hasPointerCapture(id) { return captured === id },
    releasePointerCapture(id) { if (id === captured) captured = undefined },
  })
  const guide = host.querySelector('[data-gp-width-guide]')
  const label = host.querySelector('[data-gp-width-label]')
  return { host, handle, grip, guide, label, save, paint, weights }
}

it('previews a touch drag across adjacent systems and commits just the aligned pair on release', () => {
  const { host, handle, grip, guide, label, save, weights } = measured()
  const leaked = vi.fn()
  for (const type of ['pointerdown', 'pointermove', 'pointerup', 'click']) host.addEventListener(type, leaked)
  expect(handle(2)).toBeNull()
  expect(handle(4)).toBeNull()
  pointer(grip, 'pointerdown', 162)
  expect(grip.hasPointerCapture(1)).toBe(true)
  expect(document.activeElement).toBe(grip)
  pointer(grip, 'pointermove', 180)
  expect(guide.hidden || label.hidden).toBe(false)
  expect(x(guide)).toBe(x(handle(3)))
  expect(x(grip)).toBe(185)
  expect(grip.getAttribute('aria-valuenow')).toBe('165')
  expect(save).not.toHaveBeenCalled()
  pointer(grip, 'pointerup', 180)
  grip.dispatchEvent(new MouseEvent('click', { detail: 3, bubbles: true }))
  expect(leaked).not.toHaveBeenCalled()
  expect(grip.hasPointerCapture(1)).toBe(false)
  expect(guide.hidden && label.hidden).toBe(true)
  expect(save).toHaveBeenCalledTimes(1)
  expect(save).toHaveBeenCalledWith([{ bar: 0, weight: 1.2 }, { bar: 1, weight: 0.8 }])
  expect(weights).toEqual([1, 1, 1.5, 1, 1])
})

it.each(['Escape', 'pointercancel', 'lostpointercapture', 'blur'])('drops an unfinished edit on %s', cancel => {
  const { grip, guide, save } = measured()
  pointer(grip, 'pointerdown', 165)
  pointer(grip, 'pointermove', 243)
  if (cancel === 'Escape') expect(key(grip, 'Escape')).toBe(true)
  else if (cancel === 'blur') grip.blur()
  else pointer(grip, cancel, 243)
  expect(grip.hasPointerCapture(1)).toBe(false)
  expect(guide.hidden).toBe(true)
  expect(x(grip)).toBe(165)
  pointer(grip, 'pointerup', 243)
  expect(save).not.toHaveBeenCalled()
})

it.each(['lostpointercapture', 'redraw'])('prevents a stray bar selection after %s and allows the next real tap', cause => {
  const { host, grip, paint } = measured()
  const select = vi.fn()
  const gesture = scoreGesture(host, { hit: () => ({ bar: 1 }), mode: () => 'bars', select })
  onTestFinished(gesture.destroy)
  pointer(grip, 'pointerdown', 165)
  if (cause === 'redraw') paint()
  else pointer(grip, 'lostpointercapture', 230)
  pointer(host, 'pointerup', 230)
  expect(select).not.toHaveBeenCalled()
  pointer(host, 'pointerdown', 230)
  pointer(host, 'pointerup', 230)
  expect(select).toHaveBeenCalledWith({ bar: 1, anchor: 1 })
})

it('uses the initial grab offset, permits precision drags and ignores other pointers, clicks and stale handles', () => {
  const { host, grip, save, paint } = measured()
  pointer(grip, 'pointerdown', 162)
  pointer(grip, 'pointermove', 220, { pointerId: 2 })
  pointer(grip, 'pointerup', 220, { pointerId: 2 })
  pointer(grip, 'pointerup', 162)
  expect(save).not.toHaveBeenCalled()
  pointer(grip, 'pointerdown', 162)
  host.scrollLeft = 5
  pointer(grip, 'pointermove', 175, { altKey: true })
  expect(x(grip)).toBe(183)
  pointer(grip, 'pointerup', 175, { altKey: true })
  expect(save.mock.calls[0][0][0].weight).toBeCloseTo(1.18)
  pointer(grip, 'pointerdown', 165)
  paint()
  pointer(grip, 'pointerup', 222)
  key(grip, 'ArrowRight')
  expect(save).toHaveBeenCalledTimes(1)
})

it('keeps positive space at both limits and uses the measured neighbor when the other bar has no beats', () => {
  const { host, handle, save } = measured()
  const leaked = vi.fn()
  host.addEventListener('keydown', leaked)
  const last = handle(3)
  expect(key(last, 'ArrowLeft')).toBe(true)
  expect(save.mock.calls[0][0]).toEqual([{ bar: 3, weight: 0.99 }, { bar: 4, weight: 1.01 }])
  key(handle(1), 'Home')
  key(handle(1), 'End')
  const [low, high] = save.mock.calls.slice(1).map(([entries]) => entries.map(entry => entry.weight))
  for (const [left, right] of [low, high]) {
    expect(left).toBeGreaterThan(0)
    expect(right).toBeGreaterThan(0)
    expect(left + right).toBe(2.5)
  }
  expect(low[0]).toBeLessThan(1)
  expect(high[0]).toBeGreaterThan(1)
  expect(leaked).not.toHaveBeenCalled()
})

it('skips missing measures, different staff systems and invalid weights', () => {
  const { host, handle } = paper()
  const ids = [0, 1, 3, 4, 5, 6]
  const bars = new Map(ids.map(i => [i, { x: i * 70, y: 40, w: 70, h: 50 }]))
  const systems = [{ index: 0 }, { index: 1 }]
  const beats = ids.map(index => ({
    barBounds: { masterBarBounds: { index, staffSystemBounds: systems[index === 0 ? 0 : 1] } },
    realBounds: { x: index * 70, w: 70 },
  }))
  designHandles(host, bars, beats, [1, 1, 1, 1, 0, 1, 1], vi.fn())
  for (const id of [0, 1, 3, 4, 6]) expect(handle(id)).toBeNull()
  expect(handle(5)).not.toBeNull()
})

function render(score) {
  const settings = new engine.Settings()
  Object.assign(settings.core, { engine: 'svg', useWorkers: false, includeNoteBounds: true, enableLazyLoading: false })
  Object.assign(settings.display, {
    systemsLayoutMode: engine.SystemsLayoutMode.UseModelLayout,
    staveProfile: engine.StaveProfile.Score, justifyLastSystem: true,
  })
  const renderer = new engine.rendering.ScoreRenderer(settings)
  renderer.width = 900
  try {
    renderer.renderScore(score, [0])
    const rows = score.masterBars.map(bar => renderer.boundsLookup.findMasterBarByIndex(bar.index))
    const bars = new Map(rows.map(row => [row.index, row.visualBounds]))
    return { bars, beats: rows.flatMap(row => row.bars.flatMap(bar => bar.beats)) }
  } finally { renderer.destroy() }
}

it('moves an actual GP barline by the requested pixels and keeps focus and scroll through a full redraw', () => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "Study" \\instrument 25 :4 0.1 r r r | 1.1 r r r | 2.1 r r r | 3.1 r r r',
    new engine.Settings())
  const source = input.readScore()
  source.tracks[0].systemsLayout = [2, 2]
  const open = bytes => openGpArchive(bytes, { engine, zip })
  const editor = open(new engine.exporter.Gp7Exporter().export(source))
  const { host, handle } = paper()
  function paint() {
    const { tree, score } = editor.current
    const { bars, beats } = render(score)
    host.replaceChildren()
    host.scrollTop = host.scrollLeft = 0
    designHandles(host, bars, beats, readWidths(tree, score, 0), entries => {
      editor.edit(planWidths(tree, score, 0, entries).change)
      paint()
    })
  }
  paint()
  const first = handle(0), start = x(first), second = x(handle(2))
  expect(handle(1)).toBeNull()
  first.focus()
  host.scrollTop = 38
  host.scrollLeft = 19
  key(first, 'ArrowRight', { shiftKey: true })
  expect(document.activeElement).toBe(handle(0))
  expect(first.isConnected).toBe(false)
  expect([host.scrollTop, host.scrollLeft]).toEqual([38, 19])
  expect(x(handle(0)) - start).toBeCloseTo(10, 0)
  expect(x(handle(2))).toBeCloseTo(second)
  key(handle(0), 'ArrowLeft')
  const { score, tree } = open(editor.current.bytes).current
  const weights = readWidths(tree, score, 0)
  expect(weights[0] + weights[1]).toBeCloseTo(2)
  expect(weights.slice(2)).toEqual([1, 1])
  expect(render(score).bars.get(1).x - start).toBeCloseTo(9, 0)
})
