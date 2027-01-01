import { expect, it, onTestFinished, vi } from 'vitest'
import { scorePages } from '../../../../tools/alphatex/studio-web/score-bars.mjs'
import { scoreFretboard } from '../../../../tools/alphatex/studio-web/score-fingering.mjs'
import { scorePage, stringY, xAt } from '../../../../tools/alphatex/studio-web/score-layout.mjs'
import { scoreSurface } from '../../../../tools/alphatex/studio-web/score-surface.mjs'

const bars = 64, ticks = 1920
const note = (index, duration = 480) => ({
  id: 'n' + index, tick: index * ticks, pitch: 64, duration, velocity: 90,
})
const range = startTick => ({ startTick, endTick: startTick + ticks })
const part = notes => {
  const track = { id: 'guitar', channel: 0, program: 27, notes }
  const fretboard = scoreFretboard(undefined, track)
  return { track, fretboard, instrument: fretboard.instrument }
}

function editor(notes = Array.from({ length: bars }, (_, i) => note(i)), width = 550, inspector) {
  const song = { id: 'song', ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }
  let state = {
    song, ...part(notes), pages: scorePages(song, bars * ticks, 12), sections: [],
    profile: 'score-tab', step: 240, tick: 0, scale: 1, picked: new Set(), writable: true,
  }
  const host = document.createElement('div')
  let capture
  Object.defineProperties(host, {
    clientWidth: { writable: true, value: width }, clientHeight: { writable: true, configurable: true, value: 320 },
    scrollTop: { writable: true, value: 0 }, scrollLeft: { writable: true, value: 0 },
    setPointerCapture: { value(id) { capture = id } },
    hasPointerCapture: { value(id) { return capture === id } },
    releasePointerCapture: { value() { capture = undefined } },
  })
  document.body.append(host)
  function draw(change) {
    state = { ...state, ...change }
    surface.draw(state)
  }
  const actions = {
    pickAt: vi.fn(({ ids, tick, startTick }) => {
      surface.position(tick, true)
      draw({ picked: new Set(ids), tick, range: range(startTick), entry: null })
    }),
    clearSelection: vi.fn(() => draw({ picked: new Set(), range: null, entry: null })),
    select: vi.fn(ids => draw({ picked: new Set(ids), entry: null })),
    selectBeats: vi.fn(ids => draw({ picked: new Set(ids), entry: null })),
    selectRange: vi.fn(start => draw({ range: range(start), entry: null, picked: new Set() })),
    seek: vi.fn(tick => { surface.position(tick, true); draw({ tick }) }),
    place: vi.fn(entry => draw({ picked: new Set(), entry })),
    preview: vi.fn(), move: vi.fn(), resize: vi.fn(), insert: vi.fn(), message: vi.fn(), command: vi.fn(),
  }
  const surface = scoreSurface(host, actions, inspector)
  onTestFinished(() => {
    surface.destroy()
    host.remove()
  })
  draw({})
  const hit = (index, part = 'staff') => host.querySelector('[data-part=' + part + '][data-note-id=n' + index + '] .ms-sheet-hit')
  const center = node => ({
    x: state.scale * (Number(node.getAttribute('x')) + Number(node.getAttribute('width')) / 2) - host.scrollLeft,
    y: state.scale * (Number(node.getAttribute('y')) + Number(node.getAttribute('height')) / 2) - host.scrollTop,
  })
  const pointer = (target, type, { x, y }, extra) => target.dispatchEvent(new PointerEvent(type, {
    bubbles: true, cancelable: true, button: 0, pointerId: 1, clientX: x, clientY: y, ...extra,
  }))
  const click = (target, at = center(target), extra) => {
    pointer(target, 'pointerdown', at, extra)
    pointer(host, 'pointerup', at, extra)
  }
  const press = key => host.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  const scroll = y => {
    host.scrollTop = y
    host.dispatchEvent(new Event('scroll'))
  }
  return { host, actions, surface, draw, hit, press, pointer, center, click, scroll, initial: state }
}

function trackSizes() {
  const deliveries = new Map()
  vi.stubGlobal('ResizeObserver', class {
    constructor(notify) { this.notify = notify }
    observe(node) {
      if (!deliveries.has(this.notify)) deliveries.set(this.notify, new Set())
      deliveries.get(this.notify).add(node)
    }
    disconnect() { deliveries.delete(this.notify) }
  })
  onTestFinished(() => vi.unstubAllGlobals())
  function notify(target) {
    for (const [deliver, nodes] of deliveries) if (nodes.has(target)) deliver([{ target }])
  }
  return { deliveries, notify }
}

function phoneScore() {
  const { notify } = trackSizes()
  const pane = document.createElement('div'), inspector = document.createElement('div')
  pane.dataset.el = 'document'
  Object.defineProperty(pane, 'clientHeight', { value: 375, writable: true })
  pane.append(inspector)
  let edge = 320
  const box = vi.spyOn(inspector, 'getBoundingClientRect').mockImplementation(() => new DOMRect(0, edge, 390, 55))
  const { host, hit, click, center, surface, scroll, draw, pointer, actions } = editor(undefined, 390, inspector)
  pane.prepend(host)
  document.body.append(pane)
  onTestFinished(() => pane.remove())
  click(hit(0, 'tab'))
  const fret = () => center(hit(0, 'tab')).y
  const controlsAt = top => { edge = top }
  return { notify, pane, inspector, controlsAt, box, host, hit, center, surface, scroll, fret, draw, pointer, actions }
}

it('uses the new control edge for the first TAB entry after a whole-bar selection', () => {
  const { draw, controlsAt, notify, inspector, box, fret } = phoneScore()
  draw({ range: range(0), picked: new Set(), entry: null })
  const edge = fret() - 12
  controlsAt(edge)
  notify(inspector)
  box.mockClear()
  draw({ entry: { tick: 0, pitch: 64, string: 1 } })
  expect(fret()).toBeGreaterThan(0)
  expect(fret()).toBeLessThan(edge)
  expect(box).not.toHaveBeenCalled()
})

it.each(['paper', 'document'])('keeps a fret visible when %s scrolls before the height change is delivered', target => {
  const { notify, pane, controlsAt, host, scroll, fret } = phoneScore()
  const edge = fret() - 18
  controlsAt(edge)
  // Layout already has the new height. Scroll arrives before the observer.
  if (target === 'paper') {
    host.clientHeight = edge + 55
    scroll(6)
  } else {
    pane.clientHeight = edge + 55
    pane.scrollTop = 6
    pane.dispatchEvent(new Event('scroll'))
  }
  expect(fret()).toBeGreaterThan(edge)
  notify(target === 'paper' ? host : pane)
  expect(fret()).toBeGreaterThan(0)
  expect(fret()).toBeLessThan(edge)
  expect(document.activeElement).toBe(host)
})

it('does not reveal a manually hidden fret when the controls grow before the pane shrinks', () => {
  const { notify, pane, inspector, controlsAt, host, scroll, fret } = phoneScore()
  const edge = fret() - 18
  controlsAt(edge)
  pane.clientHeight = edge + 55
  notify(pane)
  expect(fret()).toBeLessThan(edge)
  scroll(0)
  expect(fret()).toBeGreaterThan(edge)
  controlsAt(edge - 3)
  notify(inspector)
  controlsAt(edge - 11)
  pane.clientHeight -= 8
  notify(pane)
  expect(host.scrollTop).toBe(0)
})

it('keeps a picked fret above the controls after the window shrinks and follows the next system', () => {
  const { notify, pane, controlsAt, box, host, hit, center, surface, scroll, fret } = phoneScore()
  const initial = fret()
  // The fret remains inside the paper, but the last row now covers it.
  let edge = initial - 20
  controlsAt(edge)
  expect(initial).toBeLessThan(host.clientHeight)
  notify(pane)
  expect(fret()).toBeGreaterThan(0)
  expect(fret()).toBeLessThan(edge)
  // A smaller sheet can leave the same area exposed. Do not move it again.
  const shown = fret()
  host.clientHeight = edge + 40
  notify(host)
  expect(fret()).toBe(shown)
  // Deliberately scroll the selected fret behind the controls, then make
  // the pane a little shorter. This time it must stay where it was left.
  scroll(0)
  expect(fret()).toBeGreaterThan(edge)
  host.clientHeight -= 5
  notify(host)
  expect(host.scrollTop).toBe(0)
  edge -= 5
  controlsAt(edge)
  pane.dispatchEvent(new Event('scroll'))
  notify(pane)
  expect(host.scrollTop).toBe(0)
  // Following playback across several rows uses the same measured edge.
  box.mockClear()
  for (let i = 1; i < 6; i++) {
    surface.position(i * ticks, true)
    const y = center(hit(i, 'tab')).y
    expect(y).toBeGreaterThan(0)
    expect(y).toBeLessThan(edge)
  }
  expect(box).not.toHaveBeenCalled()
})

it('reveals newly visible rows on a height change and paints only the last width after layout', () => {
  const { deliveries, notify: resized } = trackSizes(), frames = new Map()
  let serial = 0
  vi.stubGlobal('requestAnimationFrame', callback => {
    frames.set(++serial, callback)
    return serial
  })
  vi.stubGlobal('cancelAnimationFrame', id => frames.delete(id))
  const { host, surface, hit } = editor()
  const notify = () => resized(host)
  const paper = () => host.querySelector('svg')
  const first = paper()
  expect(hit(63)).toBeNull()
  host.clientHeight = Number(first.getAttribute('height'))
  notify()
  expect(hit(63)).toBeTruthy()
  expect(paper()).toBe(first)
  expect(frames.size).toBe(0)
  host.clientHeight = 320
  notify()
  expect(hit(63)).toBeNull()
  host.clientWidth = 450
  notify()
  host.clientWidth = 640
  notify()
  expect(frames.size).toBe(1)
  expect(paper()).toBe(first)
  const [paint] = frames.values()
  frames.clear()
  paint()
  expect(paper()).not.toBe(first)
  expect(hit(0)).toBeTruthy()
  notify()
  expect(frames.size).toBe(0)
  host.clientWidth = 410
  notify()
  surface.destroy()
  expect(frames.size).toBe(0)
  expect(deliveries.size).toBe(0)
})

it('engraves nearby systems, restores a picked TAB cell, and keeps the first line when the score grows', () => {
  const notes = Array.from({ length: 14 * 16 }, (_, i) => ({ ...note(i, 120), tick: i * 120 }))
  const { host, draw, initial, hit, surface, click, center, actions } = editor(notes)
  const pages = count => scorePages(initial.song, count * ticks, 12)
  draw({ pages: pages(14) })
  const first = hit(0, 'tab')
  expect(first).toBeTruthy()
  expect(hit(9 * 16, 'tab')).toBeNull()
  draw({ pages: pages(15) })
  expect(hit(0, 'tab')).toBe(first)
  surface.position(9 * ticks, true)
  const target = hit(9 * 16, 'tab')
  const point = center(target)
  expect(point.y).toBeGreaterThan(0)
  expect(point.y).toBeLessThan(host.clientHeight)
  expect(hit(0)).toBeNull()
  click(target)
  expect(actions.pickAt).toHaveBeenCalledWith({ ids: ['n144'], tick: 9 * ticks, startTick: 9 * ticks })
  surface.position(13 * ticks, true)
  expect(hit(13 * 16, 'tab')).toBeTruthy()
  expect(hit(9 * 16, 'tab')).toBeNull()
  surface.position(9 * ticks, true)
  expect(hit(9 * 16, 'tab').closest('.is-picked')).toBeTruthy()
  expect(host.querySelector('[data-bar="10"].is-selected')).toBeTruthy()
  expect(center(hit(9 * 16, 'tab')).x).toBe(point.x)
  host.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', shiftKey: true, bubbles: true, cancelable: true }))
  expect(actions.selectBeats).toHaveBeenCalledWith(['n144', 'n143'])
  const previous = hit(143, 'tab')
  expect(previous.closest('.is-picked')).toBeTruthy()
  expect(center(previous).y).toBeGreaterThan(0)
  expect(center(previous).y).toBeLessThan(host.clientHeight)
})

// One bar per line, with the same open string on every downbeat.
function scrollDrag() {
  const controls = editor(undefined, 390), { initial, host } = controls
  const { rows } = scorePage({ ...initial, bars: initial.pages.bars(0) }, host.clientWidth)
  const point = offset => ({ x: xAt(rows[0].bars[0], offset), y: stringY(rows[0], 1) })
  const offset = index => rows[index].top - rows[0].top
  return { ...controls, point, offset }
}

it('previews the same fret under the pointer as the paper scrolls, including a release before scroll delivery', () => {
  const { host, draw, hit, actions, pointer, center, scroll, offset } = scrollDrag()
  const start = hit(0, 'tab'), from = center(start)
  const to = { x: from.x, y: from.y + 16 }
  const marker = () => [...host.querySelectorAll('.ms-sheet-cell')].at(-1)
  const cell = () => center(marker())
  pointer(start, 'pointerdown', from)
  pointer(host, 'pointermove', to)
  expect(cell().y).toBe(to.y)
  const held = marker()
  pointer(host, 'pointermove', { x: to.x + 1, y: to.y })
  expect(marker()).toBe(held)
  scroll(16)
  expect(cell().y).toBe(to.y)
  scroll(offset(6))
  expect(hit(0)).toBeNull()
  expect(cell().y).toBe(to.y)
  draw({ tick: ticks })
  expect(cell().y).toBe(to.y)
  expect(actions.move).not.toHaveBeenCalled()
  host.scrollTop = offset(11)
  pointer(host, 'pointerup', to)
  expect(actions.move).toHaveBeenCalledWith(['n0'], { tick: 11 * ticks, pitch: -5, string: 2 })
  expect(host.querySelector('.ms-sheet-cell')).toBeNull()
})

it('moves the TAB preview with the outer document and cancels a lost pointer without an edit', () => {
  const { pane, host, hit, pointer, center, actions } = phoneScore()
  vi.spyOn(host, 'getBoundingClientRect').mockImplementation(() => new DOMRect(0, -pane.scrollTop, 390, 320))
  const tab = hit(0, 'tab'), { x, y } = center(tab)
  pointer(tab, 'pointerdown', { x, y })
  pointer(host, 'pointermove', { x, y: y + 16 })
  pane.scrollTop = 16
  pane.dispatchEvent(new Event('scroll'))
  const cell = [...host.querySelectorAll('.ms-sheet-cell')].at(-1)
  expect(center(cell).y - pane.scrollTop).toBe(y + 16)
  pointer(host, 'lostpointercapture', { x, y: y + 16 })
  expect(host.querySelector('.ms-sheet-cell')).toBeNull()
  expect(tab.closest('.is-picked')).toBeTruthy()
  expect(actions.move).not.toHaveBeenCalled()
})

it.each([480, 517])('keeps a %i-tick note intact when a grip moves only vertically on a fine grid', duration => {
  const { draw, host, actions, hit, click, pointer, center } = editor([note(0, duration)], 390)
  draw({ step: 60, scale: 2 })
  click(hit(0, 'tab'))
  const grip = () => host.querySelector('[data-grip] .ms-sheet-hit')
  const start = center(grip())
  const from = { x: start.x - 8, y: start.y }, to = { x: from.x, y: from.y + 12 }
  pointer(grip(), 'pointerdown', from)
  pointer(host, 'pointermove', to)
  expect(center(grip())).toEqual(start)
  pointer(host, 'pointerup', to)
  expect(actions.resize).not.toHaveBeenCalled()
})

it('keeps the end of a held note in the same place as a later bar comes into view', () => {
  const { host, actions, hit, click, pointer, center, scroll, point, offset } = scrollDrag()
  click(hit(0, 'tab'))
  const grip = () => host.querySelector('[data-grip] .ms-sheet-hit')
  const to = point(960)
  const start = center(grip())
  pointer(grip(), 'pointerdown', start)
  pointer(host, 'pointermove', to)
  const held = grip(), before = center(held)
  expect(before.x).toBeGreaterThan(start.x)
  pointer(host, 'pointermove', { x: to.x + 1, y: to.y })
  expect(grip()).toBe(held)
  scroll(offset(6))
  expect(center(grip())).toEqual(before)
  expect(actions.resize).not.toHaveBeenCalled()
  pointer(host, 'pointerup', to)
  expect(actions.resize).toHaveBeenCalledWith(['n0'], 6 * ticks + 960 - 480)
})

it('previews a sweep across bars and back to individual notes, and drops it on Escape', () => {
  const { host, actions, hit, pointer, press, scroll, point, offset } = scrollDrag()
  const to = point(0)
  pointer(host, 'pointerdown', point(960))
  pointer(host, 'pointermove', to)
  expect(hit(0).closest('.is-picked')).toBeTruthy()
  scroll(offset(6))
  expect(host.querySelector('[data-bar="7"].is-selected')).toBeTruthy()
  expect(host.querySelector('[data-bar="8"].is-selected')).toBeNull()
  scroll(0)
  expect(hit(0).closest('.is-picked')).toBeTruthy()
  press('Escape')
  pointer(host, 'pointerup', to)
  expect(host.querySelector('.is-selected,.is-picked')).toBeNull()
  expect(actions.pickAt).not.toHaveBeenCalled()
  expect(actions.selectRange).not.toHaveBeenCalled()
})

it('extends a bar sweep from the original Shift anchor both before and after release', () => {
  const { host, draw, pointer, scroll, actions, point, offset } = scrollDrag()
  draw({ range: range(8 * ticks), rangeAnchor: 8 * ticks })
  pointer(host, 'pointerdown', point(960), { shiftKey: true })
  pointer(host, 'pointermove', point(0), { shiftKey: true })
  scroll(offset(6))
  expect(host.querySelector('[data-bar="7"].is-selected')).toBeTruthy()
  expect(host.querySelector('[data-bar="8"].is-selected')).toBeTruthy()
  expect(host.querySelector('[data-bar="6"].is-selected')).toBeNull()
  pointer(host, 'pointerup', point(0))
  expect(actions.selectRange).toHaveBeenCalledWith(8 * ticks, 6 * ticks)
})

it('keeps the dragged fret when its line scrolls out and the destination line is drawn', () => {
  const { host, initial, draw, hit, pointer, scroll, center, actions } = editor([note(0), note(11)], 390)
  draw({ pages: scorePages(initial.song, 12 * ticks, 12) })
  const tab = hit(0, 'tab')
  expect(hit(11, 'tab')).toBeNull()
  pointer(tab, 'pointerdown', center(tab))
  scroll(Number(host.querySelector('svg').getAttribute('height')) - host.clientHeight)
  expect(hit(0, 'tab')).toBeNull()
  expect(host.querySelector('.ms-sheet-cell')).toBeNull()
  const { x, y } = center(hit(11, 'tab'))
  // One string below the other open E, at the start of bar 12.
  pointer(host, 'pointermove', { x, y: y + 16 })
  pointer(host, 'pointerup', { x, y: y + 16 })
  expect(actions.move).toHaveBeenCalledWith(['n0'], { tick: 11 * ticks, pitch: -5, string: 2 })
  expect(actions.pickAt).not.toHaveBeenCalled()
})

it('scrolls past bar 12, keeps the clicked head and range in place, and restores them after a trip to bar 64', () => {
  const { host, actions, hit, center, click, press, scroll } = editor()
  const sheet = host.querySelector('.ms-sheet')
  const end = Number(sheet.getAttribute('height')) - host.clientHeight
  expect(hit(12)).toBeNull()
  for (let y = host.clientHeight; y <= end && !hit(12); y += host.clientHeight) scroll(y)
  const target = hit(12)
  expect(target).toBeTruthy()
  scroll(host.scrollTop + center(target).y - 36)
  const position = host.scrollTop, point = center(target)
  click(target)
  expect(actions.pickAt).toHaveBeenCalledWith({ ids: ['n12'], startTick: 12 * ticks, tick: 12 * ticks })
  expect(host.scrollTop).toBe(position)
  expect(host.querySelector('.ms-sheet')).toBe(sheet)
  expect(hit(12)).toBe(target)
  expect(hit(12, 'tab').closest('.is-picked')).toBeTruthy()
  expect(host.querySelector('[data-bar="13"].is-selected')).toBeTruthy()
  scroll(position - 200)
  const adjacent = [...host.querySelectorAll('[data-part=staff]')].map(n => n.dataset.noteId)
  expect(adjacent[adjacent.indexOf('n12') - 1]).toBe('n11')
  expect(hit(12)).toBe(target)
  scroll(end)
  expect(hit(63)).toBeTruthy()
  expect(hit(12)).toBeNull()
  scroll(position)
  expect(center(hit(12))).toEqual(point)
  expect(hit(12).closest('.is-picked')).toBeTruthy()
  expect(host.querySelector('[data-bar="13"].is-selected')).toBeTruthy()
  const restored = hit(12)
  press('Escape')
  expect(actions.clearSelection).toHaveBeenCalledOnce()
  expect(host.querySelector('.is-picked, .is-selected')).toBeNull()
  expect(hit(12)).toBe(restored)
  expect(host.scrollTop).toBe(position)
  expect(actions.seek).not.toHaveBeenCalled()
  expect(host.querySelector('.ms-sheet')).toBe(sheet)
})

it('draws one bar of a row again for a new pitch, a new accidental or a new place in the bar', () => {
  const { host, draw, hit, initial } = editor(Array.from({ length: bars * 4 }, (_, i) => ({ ...note(i), tick: i * 480 })), 960)
  const blocks = () => [...host.querySelectorAll('.ms-sheet-bar')]
  const row = blocks()[0].closest('.ms-sheet-system').querySelectorAll('.ms-sheet-bar').length
  expect(row).toBeGreaterThan(2)
  let notes = initial.track.notes
  for (const change of [{ pitch: 65 }, { pitch: 66 }, { tick: 5 * 480 + 240, duration: 240 }]) {
    const before = blocks(), inFirst = hit(0), inThird = hit(9)
    notes = notes.map(n => n.id === 'n5' ? { ...n, ...change } : n)
    draw({ ...part(notes), picked: new Set(['n5', 'n9']) })
    expect(blocks().flatMap((block, i) => block === before[i] ? [] : [block.dataset.bar])).toEqual(['2'])
    expect([hit(0), hit(9)]).toEqual([inFirst, inThird])
    expect(hit(5).closest('.is-picked')).toBeTruthy()
    expect(hit(9).closest('.is-picked')).toBeTruthy()
  }
  // A dynamic is written where it changes, so the bar after a quiet one says again how loud it is.
  notes = notes.map(n => n.tick >= ticks && n.tick < 2 * ticks ? { ...n, velocity: 30 } : n)
  draw(part(notes))
  const fresh = editor(notes, 960)
  fresh.draw({ picked: new Set(['n5', 'n9']) })
  expect(host.innerHTML).toBe(fresh.host.innerHTML)
})

it('draws one bar of a numbered row again, without a second mark of the key that the row began with', () => {
  const { host, draw, initial } = editor(Array.from({ length: bars * 4 }, (_, i) => ({ ...note(i), tick: i * 480 })), 960)
  draw({ profile: 'numbered' })
  const blocks = () => [...host.querySelectorAll('.ms-sheet-bar')]
  const before = blocks()
  expect(before[0].closest('.ms-sheet-system').querySelectorAll('.ms-sheet-bar').length).toBeGreaterThan(2)
  const notes = initial.track.notes.map(n => n.id === 'n5' ? { ...n, pitch: 65 } : n)
  draw(part(notes))
  expect(blocks().flatMap((block, i) => block === before[i] ? [] : [block.dataset.bar])).toEqual(['2'])
  const fresh = editor(notes, 960)
  fresh.draw({ profile: 'numbered' })
  expect(host.innerHTML).toBe(fresh.host.innerHTML)
})

it('does not ask for the size of the page for an edit, nor as the music plays on', () => {
  const { host, surface, draw, hit, initial } = editor()
  let asked = 0
  const { clientHeight } = host
  Object.defineProperty(host, 'clientHeight', { configurable: true, get() { asked++; return clientHeight } })
  const before = hit(0)
  draw(part(initial.track.notes.map(n => n.id === 'n0' ? { ...n, pitch: 65 } : n)))
  expect(hit(0)).not.toBe(before)
  for (let tick = 0; tick < 12 * ticks; tick += 240) surface.position(tick, true)
  expect(host.scrollTop).toBeGreaterThan(0)
  expect(asked).toBe(0)
})

it('colors a shared stem for all its notes, a slash for any of them, and clears the last modifier pick', () => {
  const { host, hit, click, actions, draw } = editor([note(0), { ...note(0), id: 'n1', pitch: 67 }])
  const stem = () => host.querySelector('g.is-picked:not(.ms-sheet-note) > line')
  const lower = hit(0), upper = hit(1)
  click(lower)
  expect(stem()).toBeNull()
  click(upper, undefined, { ctrlKey: true })
  expect(actions.select).toHaveBeenCalledWith(['n0', 'n1'])
  expect(stem()).toBeTruthy()
  click(lower, undefined, { ctrlKey: true })
  expect(stem()).toBeNull()
  expect(upper.closest('.is-picked')).toBeTruthy()
  click(upper, undefined, { ctrlKey: true })
  expect(actions.clearSelection).toHaveBeenCalledOnce()
  expect(host.querySelector('.is-picked, .is-selected')).toBeNull()
  draw({ profile: 'slash' })
  const slash = host.querySelector('[data-part=slash]')
  draw({ picked: new Set(['n1']) })
  expect(slash.classList.contains('is-picked')).toBe(true)
  draw({ picked: new Set() })
  expect(slash.classList.contains('is-picked')).toBe(false)
})

it('keeps a tied continuation under the pointer while a separate playback seek follows the attack', () => {
  const { host, surface, actions, click, press } = editor([note(0, bars * ticks)])
  press('PageDown')
  expect(host.scrollTop).toBe(host.clientHeight)
  press('PageUp')
  expect(host.scrollTop).toBe(0)
  press('End')
  const bottom = host.scrollTop
  const tie = [...host.querySelectorAll('[data-part=staff] .ms-sheet-hit')].at(-1)
  click(tie)
  expect(actions.pickAt).toHaveBeenCalledWith({ ids: ['n0'], startTick: (bars - 1) * ticks, tick: 0 })
  expect(host.querySelector('[data-bar="64"].is-selected')).toBeTruthy()
  expect(host.scrollTop).toBe(bottom)
  expect(tie.closest('.is-picked')).toBeTruthy()
  surface.position(0, true)
  expect(host.querySelector('[data-bar="1"]')).toBeTruthy()
  expect(host.scrollTop).toBeLessThan(host.clientHeight)
  surface.position((bars - 1) * ticks, false)
  expect(host.querySelector('[data-bar="64"]')).toBeNull()
  surface.position((bars - 1) * ticks, true)
  expect(host.querySelector('[data-bar="64"].is-selected')).toBeTruthy()
  press('Home')
  expect(host.scrollTop).toBe(0)
})

it('cancels digits and drags before clearing a selection, and treats a blank margin differently from a TAB cell', () => {
  const { host, actions, initial, hit, center, pointer, click, press } = editor()
  const tab = hit(0, 'tab')
  click(tab)
  press('2')
  expect(actions.preview).toHaveBeenCalledWith({ tick: 0, pitch: 66 })
  press('Escape')
  expect(actions.clearSelection).not.toHaveBeenCalled()
  expect(host.querySelector('.ms-sheet-cell')).toBeNull()
  press('9')
  press('9')
  press('Escape')
  expect(actions.message).toHaveBeenCalledOnce()
  expect(actions.clearSelection).not.toHaveBeenCalled()
  const from = center(tab)
  pointer(tab, 'pointerdown', from)
  pointer(host, 'pointermove', { ...from, y: from.y + 16 })
  press('Escape')
  pointer(host, 'pointerup', { ...from, y: from.y + 16 })
  expect(actions.move).not.toHaveBeenCalled()
  expect(actions.clearSelection).not.toHaveBeenCalled()
  expect(tab.closest('.is-picked')).toBeTruthy()
  click(host.querySelector('svg'), { x: 1, y: from.y })
  expect(actions.clearSelection).toHaveBeenCalledOnce()
  expect(actions.place).not.toHaveBeenCalled()
  expect(host.querySelector('.is-picked, .is-selected')).toBeNull()
  click(tab)
  const row = scorePage({ ...initial, bars: initial.pages.bars(0) }, host.clientWidth).rows[0]
  click(host, { x: xAt(row.bars[0], 480), y: stringY(row, 1) })
  expect(actions.place).toHaveBeenLastCalledWith({ tick: 480, pitch: 64, string: 1 })
  expect(host.querySelector('.is-picked')).toBeNull()
  expect(host.querySelector('.ms-sheet-cell')).toBeTruthy()
  press('ArrowRight')
  expect(actions.place).toHaveBeenLastCalledWith({ tick: 720, pitch: 64, string: 1 })
  press('ArrowLeft')
  press('4')
  press('Enter')
  expect(actions.insert).toHaveBeenCalledWith({ tick: 480, pitch: 68, string: 1 })
})

it('puts a typed fret in as the musician moves on, however that is, and drops it only for Escape or Backspace', () => {
  const { host, initial, actions, press, pointer } = editor()
  const row = scorePage({ ...initial, bars: initial.pages.bars(0) }, host.clientWidth).rows[0]
  const cell = (tick, string) => ({ x: xAt(row.bars[0], tick), y: stringY(row, string) })
  const touch = at => { pointer(host, 'pointerdown', at); pointer(host, 'pointerup', at) }
  touch(cell(480, 1))
  press('3')
  press('ArrowRight')
  expect(actions.insert.mock.calls).toEqual([[{ tick: 480, pitch: 67, string: 1 }]])
  // The other strings of the same beat make a chord.
  press('5')
  press('ArrowDown')
  expect(actions.insert).toHaveBeenLastCalledWith({ tick: 480, pitch: 69, string: 1 })
  expect(actions.place).toHaveBeenLastCalledWith({ tick: 480, pitch: 64, string: 2 })
  press('7')
  touch(cell(960, 3))
  expect(actions.insert).toHaveBeenLastCalledWith({ tick: 480, pitch: 66, string: 2 })
  expect(actions.place).toHaveBeenLastCalledWith(expect.objectContaining({ tick: 960, string: 3 }))
  press('2')
  // A blur that leaves the paper active means the window lost focus.
  // Finish the fret by moving focus to a control on the same page.
  const button = document.createElement('button')
  document.body.append(button)
  onTestFinished(() => button.remove())
  expect(document.activeElement).toBe(host)
  button.focus()
  expect(document.activeElement).toBe(button)
  expect(actions.insert).toHaveBeenLastCalledWith({ tick: 960, pitch: 57, string: 3 })
  for (const drop of ['Escape', 'Backspace']) {
    host.focus()
    press('4')
    press(drop)
    button.focus()
  }
  expect(actions.insert).toHaveBeenCalledTimes(4)
  expect(actions.command).not.toHaveBeenCalled()
})

it('keeps the picked note when Backspace drops a fret that is not on the neck, also while the key is held', () => {
  const { host, actions, hit, click, press } = editor()
  click(hit(0, 'tab'))
  press('9')
  press('9')
  expect(actions.message).toHaveBeenCalledOnce()
  press('Backspace')
  host.dispatchEvent(new KeyboardEvent('keydown', { key: 'Backspace', repeat: true, bubbles: true, cancelable: true }))
  expect(actions.command).not.toHaveBeenCalled()
  press('Backspace')
  expect(actions.command.mock.calls).toEqual([['deleteBefore']])
})

it('picks the edited attack of a selected note and the original attack after undo', () => {
  const { initial, hit, click, actions, draw } = editor([note(0), note(1)])
  click(hit(0))
  expect(actions.pickAt).toHaveBeenLastCalledWith({ ids: ['n0'], startTick: 0, tick: 0 })
  draw(part([note(1), { ...note(0), tick: 480 }]))
  expect(hit(0, 'tab').closest('.is-picked')).toBeTruthy()
  click(hit(0))
  expect(actions.pickAt).toHaveBeenLastCalledWith({ ids: ['n0'], startTick: 0, tick: 480 })
  draw({ ...initial, picked: new Set(['n0']) })
  click(hit(0))
  expect(actions.pickAt).toHaveBeenLastCalledWith({ ids: ['n0'], startTick: 0, tick: 0 })
})

it('keeps drag pitch at double zoom, and puts the head where an edit and its undo put the note', () => {
  const { actions, host, initial, hit, center, draw, pointer } = editor()
  draw({ scale: 2 })
  const head = hit(0), from = center(head)
  const to = { ...from, y: from.y - 10 }
  pointer(head, 'pointerdown', from)
  pointer(host, 'pointermove', to)
  pointer(host, 'pointerup', to)
  expect(actions.move).toHaveBeenCalledWith(['n0'], { tick: 0, pitch: 1 })
  draw(part([{ ...note(0), pitch: 65 }]))
  expect(center(hit(0))).toEqual(to)
  draw({ ...initial, scale: 2 })
  expect(center(hit(0))).toEqual(from)
})
