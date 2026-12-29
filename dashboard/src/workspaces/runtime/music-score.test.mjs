// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import { drawWrittenScore } from '../../../../tools/alphatex/studio-web/gp-preview.mjs'
import { parseAlphaTexScore, renderScoreToSvgChunks, resolveAlphaTabThemePalette } from '../../components/common/alphatab-score'
import { sanitizeHtml } from '../../lib/dompurify'
import { studioScoreRenderer } from './music-score'

const width = 880, height = 360, measures = 64
function setup() {
  let notify
  vi.stubGlobal('ResizeObserver', class {
    constructor(callback) { notify = callback }
    observe() {}
    unobserve() {}
    disconnect() {}
  })
  const abort = new AbortController()
  const host = document.createElement('div')
  Object.defineProperties(host, {
    clientWidth: { value: width, configurable: true }, clientHeight: { value: height, configurable: true },
  })
  document.body.append(host)
  onTestFinished(() => {
    abort.abort()
    host.remove()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })
  const part = Array(measures).fill(':4 0.1 r 0.1 r').join(' | ')
  const score = parseAlphaTexScore(engine, '\\track "Part" \\instrument 25 ' + part)
  const draw = studioScoreRenderer(engine, abort.signal)
  return { host, score, draw, abort, resize: () => notify([{ target: host }]) }
}

function jump(host, box) {
  host.scrollTop = box.y
  host.scrollLeft = box.x
  host.dispatchEvent(new Event('scroll'))
}

function glyphs(root) {
  return [...root.querySelectorAll('text, path')].map(node => [node.textContent, node.getAttribute('d')])
}

function originalTracks() {
  const { host, draw, abort } = setup()
  host.dataset.el = 'score'
  const score = parseAlphaTexScore(engine, [0, 1, 2].map(i =>
    '\\track "Part ' + i + '" \\instrument 25 ' + Array(measures).fill(':4 ' + i + '.1 r 0.1 r').join(' | ')).join(' '))
  const layout = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'renderScore')
  const destroy = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'destroy')
  function choose(track, profile = 'tab') {
    host.scrollTop = host.scrollLeft = 0
    return drawWrittenScore(host, draw, score, track, profile)
  }
  return { host, choose, layout, destroy, abort }
}

it('resumes the last original with its SVG, fresh bar map and unfinished systems', () => {
  const { host, choose, layout, destroy, abort } = originalTracks()
  const first = choose(0)
  const ink = host.querySelector('path')
  const empty = [...host.children].find(node => !node.hasChildNodes())
  expect(ink).not.toBeNull()
  expect(empty).toBeDefined()
  // A viewer that expands rests may change the returned map.
  first.clear()
  choose(1)
  expect(ink.isConnected).toBe(false)
  const back = choose(0)
  expect(layout).toHaveBeenCalledTimes(2)
  expect(host.querySelector('path')).toBe(ink)
  expect(back.size).toBe(measures)
  jump(host, { x: 0, y: parseFloat(empty.style.top) })
  expect(empty.hasChildNodes()).toBe(true)
  expect(destroy).not.toHaveBeenCalled()

  choose(2)
  expect(destroy).toHaveBeenCalledTimes(1)
  choose(1)
  expect(layout).toHaveBeenCalledTimes(4)
  abort.abort()
  expect(destroy).toHaveBeenCalledTimes(4)
})

it('discards both layouts on reflow, a profile change or clearing the original', async () => {
  const { host, choose, layout, destroy } = originalTracks()
  choose(0)
  choose(1)
  Object.defineProperty(host, 'clientWidth', { value: width - 130 })
  choose(0)
  expect(destroy).toHaveBeenCalledTimes(2)
  choose(1)
  choose(0, 'score')
  expect(destroy).toHaveBeenCalledTimes(4)
  choose(1, 'score')
  host.replaceChildren()
  await vi.waitFor(() => expect(destroy).toHaveBeenCalledTimes(6))
  choose(0, 'score')
  expect(layout).toHaveBeenCalledTimes(7)
})

it('does not restore an earlier colour scheme or a track cleared in this turn', () => {
  const { host, choose, layout, destroy } = originalTracks()
  host.dataset.theme = 'light'
  choose(0)
  choose(1)
  host.dataset.theme = 'dark'
  choose(0)
  expect(destroy).toHaveBeenCalledTimes(2)
  choose(1)
  host.replaceChildren()
  choose(0)
  expect(destroy).toHaveBeenCalledTimes(4)
  expect(layout).toHaveBeenCalledTimes(5)
})

it('drops both tracks before preparing a neighbour of a detached original', () => {
  const { host, choose, destroy } = originalTracks()
  const advance = animationFrames()
  choose(0)
  choose(1)
  const paint = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'renderResult')
  host.remove()
  expect(advance()).toBe(1)
  expect(destroy).toHaveBeenCalledTimes(2)
  vi.runOnlyPendingTimers()
  expect(paint).not.toHaveBeenCalled()
})

for (const flow of ['page', 'row']) {
  it('keeps the last TAB measure playable before its glyphs are painted in ' + flow, () => {
    const { host, score, draw } = setup()
    const view = { tracks: [0], configure(settings) {
      settings.display.layoutMode = flow === 'row' ? engine.LayoutMode.Horizontal : engine.LayoutMode.Page
      settings.display.barsPerRow = 4
    } }
    const baseline = document.createElement('div'), boxes = new Map(), original = []
    const start = performance.now()
    const chunks = renderScoreToSvgChunks(engine, score, width, 'tab', resolveAlphaTabThemePalette(host),
      0, (index, box) => boxes.set(index, box), beat => original.push(beat.realBounds), undefined, view)
    baseline.innerHTML = sanitizeHtml(chunks.join(''))
    const eagerMs = performance.now() - start
    const beats = []
    const begin = performance.now()
    const bars = drawWrittenScore(host, draw, score, 0, 'tab', beat => beats.push(beat.realBounds), view)
    const openMs = performance.now() - begin
    const firstNodes = host.querySelectorAll('*').length
    const allNodes = baseline.querySelectorAll('*').length
    console.info('TAB_OPEN', JSON.stringify({ flow, width, height, measures, firstNodes, allNodes, openMs, eagerMs }))
    expect(firstNodes).toBeLessThan(allNodes)
    expect(bars.size).toBe(measures)
    expect(bars).toEqual(boxes)
    expect(beats).toEqual(original)
    const systems = [...host.children]
    expect(systems.length).toBe(chunks.length)
    const end = bars.get(measures - 1)
    const axis = flow === 'page' ? 'top' : 'left'
    const last = systems.findIndex(node => {
      const start = parseFloat(node.style[axis])
      const size = parseFloat(node.getAttribute(flow === 'page' ? 'height' : 'width'))
      const center = flow === 'page' ? end.y + end.h / 2 : end.x + end.w / 2
      return start <= center && center < start + size
    })
    expect(last).toBeGreaterThan(0)
    expect(glyphs(systems[last])).toHaveLength(0)
    jump(host, end)
    const actual = glyphs(systems[last])
    expect(actual.length).toBeGreaterThan(0)
    expect(actual).toEqual(glyphs(baseline.children[last]))
    const note = systems[last].querySelector('text')
    jump(host, bars.get(0))
    jump(host, end)
    expect(systems[last].querySelector('text')).toBe(note)
    expect(host.children[last]).toBe(systems[last])
  })
}

function animationFrames() {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  onTestFinished(() => vi.useRealTimers())
  const frames = new Map()
  let id = 0
  vi.stubGlobal('requestAnimationFrame', callback => {
    frames.set(id, callback)
    return id++
  })
  vi.stubGlobal('cancelAnimationFrame', key => frames.delete(key))
  return () => {
    const ready = [...frames.keys()]
    for (const key of ready) {
      const run = frames.get(key)
      frames.delete(key)
      run?.(performance.now())
    }
    return ready.length
  }
}

it('prepares the nearest system between frames and follows a jump instead of the old edge', () => {
  const { host, draw, score, abort } = setup()
  const advance = animationFrames()
  const bars = drawWrittenScore(host, draw, score, 0, 'tab', undefined, {
    tracks: [0], configure(settings) { settings.display.barsPerRow = 4 },
  })
  const systems = [...host.children]
  const y = node => parseFloat(node.style.top)
  const above = systems.filter(node => y(node) <= height)
  const nearby = systems.filter(node => height < y(node) && y(node) <= 2 * height)
  expect(above.some(node => node.querySelector('path'))).toBe(true)
  expect(nearby.length).toBeGreaterThan(1)
  expect(nearby.some(node => node.hasChildNodes())).toBe(false)
  const render = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'renderResult')
  advance()
  expect(render).not.toHaveBeenCalled()
  vi.runOnlyPendingTimers()
  expect(render).toHaveBeenCalledTimes(1)
  expect(nearby[0].hasChildNodes()).toBe(false)
  advance()
  expect(nearby[0].hasChildNodes()).toBe(true)
  expect(nearby[1].hasChildNodes()).toBe(false)

  render.mockClear()
  jump(host, { x: 0, y: y(nearby[0]) + 1 - height })
  expect(render).not.toHaveBeenCalled()
  advance()
  vi.runOnlyPendingTimers()
  expect(nearby[1].hasChildNodes()).toBe(false)
  render.mockClear()
  jump(host, bars.get(measures - 1))
  expect(render).toHaveBeenCalled()
  advance()
  expect(nearby[1].hasChildNodes()).toBe(false)
  jump(host, { x: 0, y: 0 })
  abort.abort()
  expect(advance()).toBe(0)
  expect(nearby[1].hasChildNodes()).toBe(false)
})

it('retires queued engraving on redraw and reports an error in the new page only once', () => {
  const { host, draw, score } = setup()
  const advance = animationFrames()
  drawWrittenScore(host, draw, score, 0, 'tab')
  const old = [...host.children].find(node => !node.hasChildNodes())
  advance()
  drawWrittenScore(host, draw, score, 0, 'score-tab')
  const render = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'renderResult')
    .mockImplementation(() => { throw new Error('bad neighbour') })
  vi.runOnlyPendingTimers()
  expect(render).not.toHaveBeenCalled()
  expect(advance()).toBe(1)
  vi.runOnlyPendingTimers()
  expect(old.hasChildNodes()).toBe(false)
  expect(host.querySelector('[role=alert]')?.textContent).toBe('bad neighbour')
  expect(advance()).toBe(0)
  expect(render).toHaveBeenCalledTimes(1)
})

it('shows more bars on resize and releases previous pages on a redraw, close or studio exit', () => {
  const { host, draw, score, resize, abort } = setup()
  const first = drawWrittenScore(host, draw, score, 0, 'score-tab')
  const old = [...host.children].find(node => !node.hasChildNodes())
  expect(old).toBeDefined()
  drawWrittenScore(host, draw, score, 0, 'tab')
  const next = [...host.children].find(node => !node.hasChildNodes())
  Object.defineProperty(host, 'clientHeight', { value: first.get(measures - 1).y + height })
  resize()
  expect(next.hasChildNodes()).toBe(true)
  expect(old.hasChildNodes()).toBe(false)
  Object.defineProperty(host, 'clientHeight', { value: height })
  for (const exit of [() => { host.remove(); resize() }, () => abort.abort()]) {
    document.body.append(host)
    const bars = drawWrittenScore(host, draw, score, 0, 'score-tab')
    const visible = host.querySelectorAll('*').length
    exit()
    jump(host, bars.get(measures - 1))
    expect(host.querySelectorAll('*').length).toBe(visible)
    host.scrollTop = 0
  }
})

it('retires an unfinished sheet when a project without notation clears the host', () => {
  const { host, draw, score, resize } = setup()
  const bars = drawWrittenScore(host, draw, score, 0, 'tab')
  const render = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'renderResult')
  host.replaceChildren()
  resize()
  jump(host, bars.get(measures - 1))
  expect(render).not.toHaveBeenCalled()
  expect(host.childElementCount).toBe(0)
})

it('releases an idle preview when its page is cleared without scrolling or resizing', async () => {
  const { host, draw, score, abort, resize } = setup()
  const bars = drawWrittenScore(host, draw, score, 0, 'tab')
  const destroy = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'destroy')
  const render = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'renderResult')
  const marker = document.createElement('span')
  host.append(marker)
  await Promise.resolve()
  expect(destroy).not.toHaveBeenCalled()
  host.replaceChildren(marker)
  await Promise.resolve()
  expect(destroy).toHaveBeenCalledTimes(1)
  jump(host, bars.get(measures - 1))
  resize()
  abort.abort()
  expect(render).not.toHaveBeenCalled()
  expect(host.firstElementChild).toBe(marker)
  expect(destroy).toHaveBeenCalledTimes(1)
})

it('keeps a working sheet if the replacement delivers no SVG for its first system', () => {
  const { host, draw, score } = setup()
  drawWrittenScore(host, draw, score, 0, 'tab')
  const ink = host.querySelector('svg text')
  expect(ink).not.toBeNull()
  vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'renderResult').mockImplementationOnce(() => {})
  expect(() => drawWrittenScore(host, draw, score, 0, 'score-tab')).toThrow()
  expect(host.querySelector('svg text')).toBe(ink)
})

it('reports a deferred engraving failure and stops the broken page', () => {
  const { host, draw, score } = setup()
  const bars = drawWrittenScore(host, draw, score, 0, 'tab')
  const failure = vi.spyOn(engine.rendering.ScoreRenderer.prototype, 'renderResult')
    .mockImplementation(() => { throw new Error('bad system') })
  jump(host, bars.get(measures - 1))
  expect(host.querySelector('[role=alert]')?.textContent).toBe('bad system')
  jump(host, bars.get(measures - 1))
  expect(failure).toHaveBeenCalledTimes(1)
})
