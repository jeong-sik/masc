// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { withBeatAnchor } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { locate, shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { trackOverview } from '../../../../tools/alphatex/studio-web/gp-overview.mjs'
import { workspacePanels } from '../../../../tools/alphatex/studio-web/gp-workspace.mjs'
import { editPitch } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { addTrack } from '../../../../tools/alphatex/studio-web/gp-track-add.mjs'
import { moveTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { field, gpPlace } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const source = '\\track "Clean" \\instrument 25 :1 0.1 | r | 2.1 | r | r ' +
  '\\track "Bass" \\instrument 33 :1 r | 0.4 | r | r | 2.4'
const at = { track: 0, staff: 0, voice: 0, beat: 0, note: 0, bar: 0, anchor: 0 }
const open = score => openGpArchive(score, { engine, zip })
const heard = editor => midiSourcePattern(importMidiSource(editor.performance({ listen: true }).bytes)).notes
const selected = cell => cell.getAttribute('aria-selected') === 'true'

function mount(data = source, follow = () => true) {
  const editor = open(data)
  const { dialog, ui } = shell(document.body)
  dialog.open = true
  const host = ui.overview
  host.hidden = false
  const dimensions = { width: 900, height: 160, corner: 250 }
  let notify, captured, pos = at
  const disconnect = vi.fn()
  vi.stubGlobal('ResizeObserver', class {
    constructor(resize) { notify = resize }
    observe() {}
    disconnect = disconnect
  })
  function locateBar(change = {}) {
    if (change.unit) ui.unit.value = change.unit
    const score = editor.current.score
    const area = overview.viewport()
    const cursor = locate(ui, score, { ...pos, ...change, anchor: change.anchor ?? change.bar ?? pos.anchor })
    pos = withBeatAnchor(score, cursor, pos, change, ui.unit.value)
    overview.update(editor.current, pos, area)
  }
  const write = (change, move) => {
    editor.edit(change)
    locateBar(move)
    return true
  }
  const actions = { follow, clear: vi.fn(), select: vi.fn(locateBar), apply: vi.fn(write), mix: vi.fn(write), openPanel: vi.fn(),
    commit: vi.fn(() => true), fail: vi.fn(), focus: vi.fn(() => ui.paper.focus()) }
  const overview = trackOverview(host, actions)
  onTestFinished(() => {
    overview.destroy()
    dialog.remove()
    vi.unstubAllGlobals()
  })
  const get = (key, index) => {
    const root = index === undefined ? host : host.querySelector('[data-overview=strip][data-track="' + index + '"]')
    return root.querySelector('[data-overview=' + key + ']')
  }
  const cell = (track, bar) => host.querySelector('[data-overview=cell][data-track="' + track + '"][data-bar="' + bar + '"]')
  const bar = index => host.querySelector('[data-overview=bar][data-bar="' + index + '"]')
  const scroll = get('scroll')
  Object.defineProperties(scroll, {
    clientWidth: { get: () => dimensions.width },
    clientHeight: { get: () => dimensions.height },
    setPointerCapture: { value: id => { captured = id } },
    hasPointerCapture: { value: id => id === captured },
    releasePointerCapture: { value: id => { if (captured === id) captured = undefined } },
  })
  Object.defineProperty(get('corner'), 'offsetWidth', { get: () => dimensions.corner })
  const layout = changes => { Object.assign(dimensions, changes); notify() }
  locateBar()
  layout({})
  return { editor, ui, overview, get, cell, bar, scroll, layout, actions, locateBar,
    capture: () => captured, position: () => pos, disconnect }
}

function key(target, key, options = {}) {
  const event = new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key, ...options })
  target.dispatchEvent(event)
  return event.defaultPrevented
}
function point(target, type, options = {}) {
  target.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true,
    pointerId: 5, isPrimary: true, button: 0, pointerType: 'mouse', ...options }))
}
function click(target, options = {}) {
  target.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, detail: 1, ...options }))
}

it('selects rests, resolves repeated measures and keeps the playback cursor separate from editing', () => {
  const { editor, overview, get, cell, bar, actions, locateBar, position } = mount()
  expect(cell(0, 0).dataset.filled).toBe('true')
  expect(cell(0, 1).dataset.filled).toBe('false')
  expect(cell(1, 0).dataset.filled).toBe('false')
  click(cell(1, 0))
  expect(position()).toMatchObject({ track: 1, bar: 0, anchor: 0 })
  expect(get('name', 1).getAttribute('aria-pressed')).toBe('true')
  click(bar(3))
  expect(position()).toMatchObject({ track: 1, bar: 3, anchor: 3 })
  overview.play(1)
  expect(bar(1).dataset.playing).toBe('true')
  expect(cell(1, 1).dataset.playing).toBe('true')
  expect(cell(1, 3).getAttribute('aria-current')).toBe('true')
  overview.play(4)
  expect(bar(1).hasAttribute('data-playing')).toBe(false)
  overview.play(undefined)
  expect(cell(1, 4).hasAttribute('data-playing')).toBe(false)
  expect(actions.select).toHaveBeenCalledTimes(2)
  editor.edit((tree, score) => {
    field(gpPlace(tree, score, { ...at, bar: 1 }, 'bar').measure, 'SimileMark', 'Simple')
  })
  locateBar()
  expect(cell(0, 1).dataset.filled).toBe('true')
  expect(position()).toMatchObject({ track: 1, bar: 3 })
})

it('previews a backwards drag across rows and commits only the original track and final extent', () => {
  const { cell, capture, position, actions } = mount()
  point(cell(1, 4), 'pointerdown')
  point(cell(0, 1), 'pointermove')
  expect(capture()).toBe(5)
  expect(selected(cell(0, 2))).toBe(true)
  expect(selected(cell(1, 4))).toBe(true)
  expect(selected(cell(1, 0))).toBe(false)
  expect(actions.select).not.toHaveBeenCalled()
  point(window, 'pointerup', { pointerId: 7 })
  expect(capture()).toBe(5)
  point(window, 'pointerup')
  click(cell(1, 1))
  expect(actions.select).toHaveBeenCalledOnce()
  expect(position()).toMatchObject({ track: 1, anchor: 4, bar: 1 })
  expect(capture()).toBeUndefined()
  point(cell(0, 1), 'pointerdown')
  point(cell(1, 0), 'pointermove')
  point(window, 'pointercancel')
  expect(selected(cell(1, 0))).toBe(false)
  expect(actions.commit).toHaveBeenCalledOnce()
})

it('keeps keyboard focus, track and range when the sheet refits on the next frame', () => {
  vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame'] })
  onTestFinished(() => vi.useRealTimers())
  const { ui, get, cell, layout, position } = mount()
  const dialog = ui.overview.closest('dialog'), handle = ui.overviewDivider, sheet = get('sheet')
  // Feed the outer resize separately from the grid's own viewport update.
  let notify, rows = 96
  vi.stubGlobal('ResizeObserver', class {
    constructor(callback) { this.resize = callback }
    observe(node) { if (node === sheet) notify = this.resize }
    disconnect() {}
  })
  Object.defineProperty(dialog, 'clientWidth', { value: 1440 })
  Object.defineProperty(dialog, 'clientHeight', { value: 900 })
  Object.defineProperty(handle.parentElement, 'clientHeight', { value: 678 })
  Object.defineProperty(handle, 'offsetHeight', { value: 14 })
  Object.defineProperty(ui.overview, 'offsetHeight', { get: () => get('scroll').clientHeight + 1 })
  Object.defineProperty(sheet, 'offsetHeight', { get: () => rows })
  const panels = workspacePanels(dialog, ui, { commit: () => true, changed() {}, exitFocus() {} })
  onTestFinished(panels.destroy)
  layout({ height: rows })
  click(cell(1, 2))
  key(cell(1, 2), 'ArrowLeft', { shiftKey: true })
  const active = cell(1, 1)
  expect(document.activeElement).toBe(active)
  expect(handle.getAttribute('aria-valuenow')).toBe('97')
  rows = 132
  notify()
  vi.advanceTimersToNextFrame()
  expect(handle.getAttribute('aria-valuenow')).toBe('133')
  layout({ height: rows })
  expect(document.activeElement).toBe(active)
  expect(position()).toMatchObject({ track: 1, anchor: 2, bar: 1 })
  expect(selected(active) && selected(cell(1, 2))).toBe(true)
  expect(key(active, 'ArrowRight')).toBe(true)
  expect(document.activeElement).toBe(cell(1, 2))
  expect(position()).toMatchObject({ track: 1, anchor: 2, bar: 2 })
})

it('extends with Shift and keyboard, selects all by triple-click and returns to the score with the range intact', () => {
  const { ui, cell, bar, position, get } = mount()
  click(cell(0, 4))
  click(cell(1, 2), { shiftKey: true })
  expect(position()).toMatchObject({ track: 1, anchor: 4, bar: 2 })
  expect(key(cell(1, 2), 'ArrowLeft', { shiftKey: true })).toBe(true)
  expect(document.activeElement).toBe(cell(1, 1))
  expect(position()).toMatchObject({ track: 1, anchor: 4, bar: 1 })
  key(cell(1, 1), 'ArrowUp')
  expect(position()).toMatchObject({ track: 0, anchor: 1, bar: 1 })
  click(bar(2), { detail: 3 })
  expect(position()).toMatchObject({ anchor: 0, bar: 4 })
  expect(selected(cell(1, 3))).toBe(true)
  key(cell(0, 4), 'Enter')
  expect(document.activeElement).toBe(ui.paper)
  expect(position()).toMatchObject({ anchor: 0, bar: 4 })
  key(cell(0, 4), 'Home')
  key(cell(0, 0), 'a', { metaKey: true })
  expect(position()).toMatchObject({ anchor: 0, bar: 4 })
  get('name', 1).click()
  expect(position()).toMatchObject({ track: 1, anchor: 0, bar: 4 })
})

it('routes changes to the live mixer without replacing a beat range, and rolls back rejected changes', () => {
  const { editor, actions, get, locateBar, position } = mount()
  locateBar({ unit: 'beats', bar: 2, anchor: 0, anchorBeat: 0 })
  const saved = position()
  expect(saved.anchorBeat).toBe(0)
  get('mute', 1).click()
  expect(heard(editor).map(note => note.track)).toEqual([0, 0])
  get('solo', 1).click()
  expect(heard(editor).map(note => note.track)).toEqual([1, 1])
  expect(get('mute', 1).getAttribute('aria-pressed')).toBe('false')
  const volume = get('volume', 1)
  volume.focus()
  volume.value = '7'
  volume.dispatchEvent(new Event('input', { bubbles: true }))
  expect(actions.mix).toHaveBeenCalledTimes(2)
  volume.dispatchEvent(new Event('change', { bubbles: true }))
  expect(document.activeElement).toBe(get('volume', 1))
  const pan = get('balance', 1)
  pan.value = '2'
  pan.dispatchEvent(new Event('change', { bubbles: true }))
  expect(open(editor.current.bytes).current.score.tracks[1].playbackInfo).toMatchObject({
    volume: 7, balance: 2, isSolo: true, isMute: false,
  })
  expect(position()).toEqual(saved)
  expect(actions.apply).not.toHaveBeenCalled()
  const before = editor.current
  actions.mix.mockReturnValueOnce(false)
  get('volume', 1).value = '10'
  get('volume', 1).dispatchEvent(new Event('change', { bubbles: true }))
  expect(get('volume', 1).valueAsNumber).toBe(7)
  expect(editor.current).toBe(before)
})

it('uses the existing instrument picker, moves the selected part with its range, and handles a rejected fret', () => {
  const { editor, get, locateBar, position, actions, cell, ui } = mount()
  const picker = document.createElement('select')
  picker.dataset.gpField = 'newTrackKind'
  ui.tools.append(picker)
  get('add').click()
  expect(actions.openPanel).toHaveBeenCalledWith('track')
  expect(document.activeElement).toBe(picker)
  get('mix').click()
  expect(actions.openPanel).toHaveBeenLastCalledWith('mix')
  locateBar({ bar: 1, anchor: 4 })
  get('down').click()
  expect(actions.apply).toHaveBeenCalledOnce()
  expect(open(editor.current.bytes).current.score.tracks.map(track => track.name)).toEqual(['Bass', 'Clean'])
  expect(position()).toMatchObject({ track: 1, bar: 1, anchor: 4 })
  expect(get('down').disabled).toBe(true)
  actions.commit.mockReturnValueOnce(false)
  click(cell(0, 2))
  expect(actions.select).not.toHaveBeenCalled()
  ui.overview.inert = true
  get('up').click()
  expect(actions.apply).toHaveBeenCalledOnce()
})

it('retargets the reopened GP after a fret commit but rejects a different track now in the same slot', () => {
  const { editor, get, actions, locateBar } = mount()
  actions.commit.mockImplementationOnce(() => {
    editor.edit(setTrack(at, { name: 'Edited' }))
    locateBar()
    return true
  })
  get('mute', 0).click()
  expect(editor.current.score.tracks[0].playbackInfo.isMute).toBe(true)
  actions.commit.mockImplementationOnce(() => {
    editor.edit(moveTrack(at, 1))
    locateBar({ track: 1 })
    return true
  })
  get('solo', 0).click()
  expect(actions.mix).toHaveBeenCalledOnce()
  expect(actions.fail).toHaveBeenCalledWith(expect.any(Error))
  expect(editor.current.score.tracks[0].playbackInfo.isSolo).toBe(false)
})

it('supports touch capture, compact controls, cancellation and destruction during a drag', () => {
  const { cell, scroll, layout, get, actions, overview, capture, disconnect, ui } = mount()
  layout({ width: 360, corner: 150 })
  expect(scroll.dataset.compact).toBe('true')
  get('compact').click()
  expect(scroll.dataset.compact).toBe('false')
  get('compact').click()
  const held = cell(1, 2)
  const touch = { pointerType: 'touch', clientX: 225 }
  point(held, 'pointerdown', touch)
  point(held, 'pointermove', { ...touch, clientX: 156 })
  point(held, 'pointerup', { ...touch, clientX: 156 })
  expect(actions.select).toHaveBeenCalledWith(expect.objectContaining({ track: 1, bar: 0, anchor: 2 }))
  point(held, 'pointerdown')
  expect(key(ui.paper, 'Escape')).toBe(true)
  point(held, 'pointerup')
  click(held)
  expect(actions.select).toHaveBeenCalledOnce()
  point(held, 'pointerdown')
  point(cell(0, 4), 'pointermove')
  expect(key(held, 'Escape')).toBe(true)
  expect(capture()).toBeUndefined()
  point(held, 'pointerdown')
  point(cell(0, 4), 'pointermove')
  overview.destroy()
  point(window, 'pointerup')
  expect(capture()).toBeUndefined()
  expect(disconnect).toHaveBeenCalledOnce()
  expect(actions.select).toHaveBeenCalledOnce()
})

it('keeps a keyboard target with no highlighted cell and starts the next selection at the click', () => {
  const { overview, editor, get, cell, scroll, actions, position } = mount()
  overview.update(editor.current, { ...position(), selected: false })
  expect(scroll.querySelector('[aria-selected=true],[aria-current=true]')).toBeNull()
  expect(get('name', 0).getAttribute('aria-pressed')).toBe('false')
  expect(get('down').disabled).toBe(true)
  expect(cell(0, 0).tabIndex).toBe(0)
  click(cell(0, 2), { shiftKey: true })
  expect(actions.select).toHaveBeenCalledWith(expect.objectContaining({ anchor: 2, bar: 2 }))
  expect(selected(cell(0, 2))).toBe(true)
  overview.update(editor.current, { ...position(), selected: false })
  key(cell(0, 2), 'Enter')
  expect(selected(cell(0, 2))).toBe(true)
})

it('respects manual scroll during playback, resize and stop until the next follow or play request', () => {
  let follow = true
  const part = Array(80).fill('0.1').join(' | ')
  const { layout, scroll, overview, cell } = mount('\\instrument 25 :1 ' + part, () => follow)
  layout({ width: 500, corner: 200 })
  overview.play(51)
  expect(scroll.scrollLeft).toBeGreaterThan(0)
  scroll.scrollLeft = 41
  scroll.dispatchEvent(new Event('scroll'))
  overview.play(53)
  layout({ width: 520 })
  expect(scroll.scrollLeft).toBe(41)
  overview.play(undefined)
  expect(scroll.scrollLeft).toBe(41)
  overview.play(62)
  expect(cell(0, 62).dataset.playing).toBe('true')
  const x = scroll.scrollLeft
  follow = false
  overview.play(12)
  expect(scroll.scrollLeft).toBe(x)
  follow = true
  overview.play(13)
  expect(scroll.scrollLeft).toBeLessThan(x)
})

it('pages through a large score and follows playback without losing the editing point', () => {
  const part = Array.from({ length: 80 }, (_, i) => i % 2 ? 'r' : '0.1').join(' | ')
  const { cell, layout, scroll, overview, position } = mount('\\instrument 25 :1 ' + part)
  layout({ width: 500, corner: 200 })
  expect(cell(0, 79)).toBeNull()
  key(cell(0, 0), 'End')
  expect(position().bar).toBe(79)
  expect(scroll.scrollLeft).toBeGreaterThan(0)
  expect(document.activeElement).toBe(cell(0, 79))
  expect(cell(0, 40)).toBeNull()
  overview.play(40)
  expect(cell(0, 40).dataset.playing).toBe('true')
  expect(cell(0, 79).getAttribute('aria-current')).toBe('true')
  overview.play(undefined)
  key(cell(0, 79), 'PageUp', { shiftKey: true })
  expect(position().anchor).toBe(79)
  expect(position().bar).toBeLessThan(79)
  scroll.scrollLeft = 20 * parseFloat(scroll.style.getPropertyValue('--step'))
  scroll.dispatchEvent(new Event('scroll'))
  point(cell(0, 26), 'pointerdown')
  point(scroll, 'pointermove', { clientX: 10 })
  point(window, 'pointerup')
  expect(position()).toMatchObject({ anchor: 26, bar: 20 })
})

it('shows a lower-staff attack when the mixer scrolls vertically and selects that staff', () => {
  const { editor, layout, scroll, locateBar, cell, position } = mount()
  const lower = { ...at, track: 2, staff: 1 }
  editor.edit(addTrack({ kind: 'piano' }, { engine, zip }))
  editor.edit(editBeat(lower, 'insert', { duration: 'Quarter' }))
  editor.edit(editPitch(lower, 'add', { midi: 48 }))
  layout({ height: 64 })
  locateBar()
  expect(cell(2, 0)).toBeNull()
  scroll.scrollTop = 64
  scroll.dispatchEvent(new Event('scroll'))
  expect(cell(2, 0).dataset.filled).toBe('true')
  expect(cell(2, 1).dataset.filled).toBe('false')
  click(cell(2, 0))
  expect(position()).toMatchObject(lower)
})

it('does not nudge a partially scrolled visible column and reveals it again after the next resize', () => {
  const { cell, layout, scroll, locateBar, position, overview } = mount()
  const step = parseFloat(scroll.style.getPropertyValue('--step'))
  const corner = 200
  layout({ width: corner + 3 * step, corner })
  let x = step / 2
  const moves = []
  Object.defineProperty(scroll, 'scrollLeft', {
    get: () => x, set: value => { moves.push(value); x = value },
  })
  scroll.dispatchEvent(new Event('scroll'))
  locateBar({ bar: 2 })
  expect(selected(cell(0, 2))).toBe(true)
  expect(scroll.scrollLeft).toBe(step / 2)
  expect(moves).toEqual([])
  layout({ width: corner + step })
  locateBar({ bar: 3 })
  expect(scroll.scrollLeft).toBe(3 * step)
  expect(selected(cell(0, 3))).toBe(true)
  expect(position().bar).toBe(3)
  overview.play(0)
  expect(scroll.scrollLeft).toBe(0)
  expect(position().bar).toBe(3)
})
