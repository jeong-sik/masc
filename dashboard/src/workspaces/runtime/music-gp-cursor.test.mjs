// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { showGpEditor } from '../../../../tools/alphatex/studio-web/gp-editor.mjs'

const parts = '\\track "One" \\instrument 25 :4 0.1 r r r | 0.2 r r r ' +
  '\\track "Two" \\instrument 25 :4 0.1 r r r | 0.2 r r r'

// Provide deterministic note bounds to the real editor. music-gp-screen
// separately exercises the engine's SVG bounds on mixed staves.
function editor(archiveZip = zip) {
  const host = document.createElement('section')
  document.body.append(host)
  const modal = Object.getOwnPropertyDescriptor(HTMLDialogElement.prototype, 'showModal')
  Object.defineProperty(HTMLDialogElement.prototype, 'showModal', {
    configurable: true, value() { this.setAttribute('open', '') },
  })
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  const closed = vi.fn()
  let current
  const drawScore = vi.fn((paper, score, _part, _profile, visit, _origin, { tracks }) => {
    current = score
    paper.replaceChildren(document.createElementNS('http://www.w3.org/2000/svg', 'svg'))
    const boxes = new Map()
    for (const index of tracks) for (const bar of score.tracks[index].staves[0].bars) {
      const x = 10 + 120 * bar.index, y = 10 + index * 120
      boxes.set(bar.index, { x, y: 0, w: 120, h: tracks.length * 120 })
      const row = { bar, visualBounds: { x, y, w: 120, h: 45 }, masterBarBounds: { bars: [] } }
      for (const beat of bar.voices[0].beats) {
        const left = x + beat.index * 30
        const head = { x: left + 5, y: y + 15, w: 10, h: 10 }
        visit({ beat, barBounds: row, onNotesX: left + 10, visualBounds: head,
          realBounds: { x: left, y: y - 10, w: 30, h: 85 },
          notes: beat.notes.map(note => ({ note, noteHeadBounds: head })) })
      }
    }
    return boxes
  })
  const bridge = { notationEngine: engine, signal: new AbortController().signal, drawScore }
  const panel = showGpEditor(host, { bridge, zip: archiveZip, bytes: parts, title: 'Two', position: {}, saved() {}, closed })
  onTestFinished(() => {
    panel.destroy()
    host.remove()
    vi.unstubAllGlobals()
    if (modal) Object.defineProperty(HTMLDialogElement.prototype, 'showModal', modal)
    else Reflect.deleteProperty(HTMLDialogElement.prototype, 'showModal')
  })
  const pick = id => host.querySelector('[data-gp=' + id + ']')
  const paper = pick('paper')
  Object.defineProperties(paper, { clientWidth: { value: 180 }, clientHeight: { value: 60 } })
  const key = (key, modifiers = {}) => !paper.dispatchEvent(new KeyboardEvent('keydown', {
    key, bubbles: true, cancelable: true, ...modifiers,
  }))
  const pointer = (type, x, y) => paper['onpointer' + type]({
    clientX: x, clientY: y, pointerId: 1, button: 0, isPrimary: true, preventDefault() {},
  })
  function click(x, y) {
    pointer('down', x, y)
    pointer('up', x, y)
  }
  const fret = () => current.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].fret
  const view = id => host.querySelector('[data-view="' + id + '"]')
  const tab = id => host.querySelector('[data-panel="' + id + '"]').click()
  return { host, pick, paper, panel, key, click, pointer, closed, drawScore, fret, view, tab }
}

it('applies a document style without a selected beat and never restores a stale proposal on undo', () => {
  const { host, pick, paper, view, tab, drawScore, fret } = editor()
  if (pick('inspector').hidden) pick('showInspector').click()
  pick('clearSelection').click()
  tab('view')
  const style = id => host.querySelector('[data-gp-style="' + id + '"]')
  const ink = () => drawScore.mock.calls.at(-1)[1].stylesheet.hideDynamics
  const before = ink(), pitch = fret()
  const disclosure = host.querySelector('.ms-gp-stylesheet')
  disclosure.open = true
  style('hideDynamics').click()
  expect(style('apply').disabled).toBe(false)
  expect(ink()).toBe(before)
  expect(pick('undo').disabled).toBe(true)
  view('numbers').click()
  tab('mix')
  tab('view')
  expect(host.querySelector('.ms-gp-stylesheet')).toBe(disclosure)
  expect(disclosure.open).toBe(true)
  expect(style('hideDynamics').checked).toBe(!before)
  style('apply').click()
  expect(ink()).toBe(!before)
  expect(fret()).toBe(pitch)
  expect(style('apply').disabled).toBe(true)
  expect(paper.dataset.selected).toBe('false')
  style('extendBarLines').click()
  pick('undo').click()
  expect(ink()).toBe(before)
  expect(pick('undo').disabled).toBe(true)
  expect(style('apply').disabled).toBe(true)
  expect(style('reset').disabled).toBe(false)
  style('reset').click()
  expect(style('hideDynamics').checked).toBe(before)
  pick('redo').click()
  expect(ink()).toBe(!before)
  expect(style('hideDynamics').checked).toBe(!before)
  expect(view('numbers').checked).toBe(false)
})

it('keeps an unapplied style when closing from another panel is cancelled, and closes after reset', () => {
  const { host, pick, panel, closed, tab } = editor()
  const confirm = vi.spyOn(window, 'confirm').mockReturnValue(false)
  onTestFinished(() => confirm.mockRestore())
  if (pick('inspector').hidden) pick('showInspector').click()
  tab('view')
  const control = key => host.querySelector('[data-gp-style="' + key + '"]')
  host.querySelector('.ms-gp-stylesheet').open = true
  const original = control('hideDynamics').checked
  expect(panel.dirty()).toBe(false)
  control('hideDynamics').click()
  expect(panel.dirty()).toBe(true)
  tab('effects')
  expect(control('hideDynamics')).toBeNull()
  pick('close').click()
  expect(confirm).toHaveBeenCalledOnce()
  expect(closed).not.toHaveBeenCalled()
  expect(panel.dirty()).toBe(true)
  tab('view')
  expect(control('hideDynamics').checked).toBe(!original)
  expect(pick('undo').disabled).toBe(true)
  control('reset').click()
  expect(control('hideDynamics').checked).toBe(original)
  expect(panel.dirty()).toBe(false)
  pick('close').click()
  expect(confirm).toHaveBeenCalledOnce()
  expect(closed).toHaveBeenCalledOnce()
})

it('keeps tuning inputs and undo history when reopening a proposed GP fails, then retries in place', () => {
  let corrupt = false
  const { host, pick, panel, tab, drawScore, fret } = editor({
    ...zip, zipSync(files, options) {
      return corrupt ? zip.zipSync({ ...files, 'Content/score.gpif': zip.strToU8('<GPIF>') }, options)
        : zip.zipSync(files, options)
    },
  })
  if (pick('inspector').hidden) pick('showInspector').click()
  tab('transpose')
  const field = () => host.querySelector('[data-gp-field=tuningLabel]')
  const input = field(), submit = host.querySelector('[data-gp-action=retune]')
  const output = input.form.querySelector('output')
  const original = fret(), drawings = drawScore.mock.calls.length
  input.value = 'Stage setup'
  input.dispatchEvent(new Event('input', { bubbles: true }))
  host.querySelector('[data-gp-action=retunePreview]').click()
  expect(output.hidden).toBe(false)
  expect(output.classList.contains('is-error')).toBe(false)
  corrupt = true
  submit.focus()
  submit.click()
  expect(field()).toBe(input)
  expect(document.activeElement).toBe(submit)
  expect(input.value).toBe('Stage setup')
  expect(output.classList.contains('is-error')).toBe(true)
  expect(output.hidden).toBe(false)
  expect(output.textContent).toBe(pick('message').textContent)
  expect(drawScore).toHaveBeenCalledTimes(drawings)
  expect(fret()).toBe(original)
  expect(pick('undo').disabled).toBe(true)
  expect(panel.dirty()).toBe(true)
  corrupt = false
  submit.click()
  expect(field().value).toBe('Stage setup')
  expect(pick('undo').disabled).toBe(false)
  pick('undo').click()
  expect(field().value).not.toBe('Stage setup')
  expect(panel.dirty()).toBe(false)
  expect(fret()).toBe(original)
})

it('reuses mixer controls between beats, clears the grid and curve together and permits a direct mute', () => {
  const { host, pick, panel, paper, key, tab } = editor()
  if (pick('overview').hidden) pick('showOverview').click()
  if (pick('inspector').hidden) pick('showInspector').click()
  tab('mix')
  const button = field => host.querySelector('[data-strip="1"] [data-strip-field="' + field + '"]')
  const curve = host.querySelector('[data-mix=curve]')
  const volume = button('volume')
  const cell = pick('overview').querySelector('[data-overview=cell][data-track="0"][data-bar="1"]')
  cell.click()
  expect(button('volume') === volume).toBe(true)
  expect(pick('bar').value).toBe('2')
  expect(cell.getAttribute('aria-selected')).toBe('true')
  key('Escape')
  expect(paper.dataset.selected).toBe('false')
  expect(curve.hidden).toBe(true)
  expect(pick('overview').querySelector('[aria-current=true],[aria-selected=true]')).toBeNull()
  expect(pick('mix').querySelector('[data-strip-field=select][aria-pressed=true]')).toBeNull()
  expect(panel.dirty()).toBe(false)
  button('Mute').click()
  expect(button('Mute').getAttribute('aria-pressed')).toBe('true')
  expect(curve.hidden).toBe(true)
  expect(paper.dataset.selected).toBe('false')
  button('select').click()
  expect(curve.hidden).toBe(false)
  expect(button('select').getAttribute('aria-pressed')).toBe('true')
  expect(pick('track').value).toBe('1')
})

it('clears all ranges and the fret timer on a blank click, blocks edits, then accepts a new note target', () => {
  const { host, pick, paper, panel, key, click, fret } = editor()
  pick('showPalette').click()
  const palm = host.querySelector('[data-palette=PalmMuted]')
  const playHere = host.querySelector('[data-transport=selection]')
  expect(palm.disabled).toBe(false)
  expect(playHere.disabled).toBe(false)
  key('5')
  expect(pick('entry').classList.contains('is-entering')).toBe(true)
  click(20, 50)
  expect(paper.dataset.selected).toBe('false')
  expect(pick('entry').hidden).toBe(true)
  expect(pick('repeat').disabled).toBe(true)
  expect(pick('note').selectedIndex).toBe(-1)
  expect(pick('beat').selectedIndex).toBe(-1)
  expect(paper.querySelector('.ms-gp-selected-note').hidden).toBe(true)
  expect(paper.querySelector('.ms-gp-selected-bar').hidden).toBe(true)
  expect(palm.disabled).toBe(true)
  expect(playHere.disabled).toBe(true)
  palm.click()
  for (const name of ['Delete', 'Backspace', 'r', 'Insert', '3']) key(name)
  for (const name of ['x', 'd', 'v']) expect(key(name, { ctrlKey: true })).toBe(true)
  key('?')
  for (const action of ['insertBar', 'insertBeforeBar']) {
    const insert = host.querySelector('[data-command-id=' + action + ']')
    expect(insert.getAttribute('aria-disabled')).toBe('true')
    insert.click()
  }
  host.querySelector('[data-command=close]').click()
  expect(panel.dirty()).toBe(false)
  expect(fret()).toBe(0)
  click(20, 30)
  expect(paper.dataset.selected).toBe('true')
  expect(pick('repeat').disabled).toBe(false)
  expect(palm.disabled).toBe(false)
  expect(playHere.disabled).toBe(false)
  expect(pick('note').value).toBe('0')
  key('7')
  key('Enter')
  expect(fret()).toBe(7)
  pick('undo').click()
  expect(fret()).toBe(0)
  expect(panel.dirty()).toBe(false)
})

it('keeps an inactive lower panel detached from the old beat until an explicit selection', () => {
  const { pick, key, paper, click, tab, panel } = editor()
  tab('practice')
  expect(pick('practice').hidden).toBe(false)
  click(20, 50)
  expect(pick('practice').hidden).toBe(true)
  expect(pick('tools').hidden).toBe(true)
  expect(pick('noSelection').parentElement).toBe(pick('inspector'))
  key('d', { ctrlKey: true })
  tab('notes')
  expect(pick('noSelection').parentElement).toBe(pick('tools'))
  expect(paper.dataset.selected).toBe('false')
  tab('practice')
  pick('noSelection').querySelector('button').click()
  expect(pick('noSelection')).toBeNull()
  expect(pick('practice').hidden).toBe(false)
  expect(paper.dataset.selected).toBe('true')
  expect(panel.dirty()).toBe(false)
})

it('cancels input, a dragging preview and the selection before Escape can dismiss the score', () => {
  const { host, paper, key, pointer, pick, panel, closed } = editor()
  key('8')
  expect(key('Escape')).toBe(true)
  expect(paper.dataset.selected).toBe('true')
  pointer('down', 20, 30)
  pointer('move', 140, 30)
  expect(paper.querySelector('.ms-gp-range-bar').hidden).toBe(false)
  expect(key('Escape')).toBe(true)
  pointer('up', 140, 30)
  expect(paper.querySelector('.ms-gp-range-bar').hidden).toBe(true)
  expect(pick('bar').value).toBe('1')
  key('a', { ctrlKey: true })
  expect(pick('span').getAttribute('aria-pressed')).toBe('true')
  expect(key('Escape')).toBe(true)
  expect(paper.dataset.selected).toBe('false')
  expect(paper.querySelector('.ms-gp-range-bar').hidden).toBe(true)
  expect(pick('span').getAttribute('aria-pressed')).toBe('false')
  expect(closed).not.toHaveBeenCalled()
  expect(key('Enter')).toBe(true)
  expect(paper.dataset.selected).toBe('true')
  expect(pick('span').getAttribute('aria-pressed')).toBe('false')
  expect(panel.dirty()).toBe(false)
  const dialog = host.querySelector('.ms-gp-editor')
  key('Escape')
  expect(key('Escape')).toBe(false)
  dialog.dispatchEvent(new Event('cancel', { cancelable: true }))
  expect(closed).toHaveBeenCalledOnce()
})

it('keeps an ensemble and its dropdown mounted on lower-track clicks and a cross-row drag', () => {
  const { paper, pick, click, pointer, drawScore, tab, view } = editor()
  tab('view')
  view('all').click()
  const svg = paper.querySelector('svg'), option = pick('track').options[0]
  drawScore.mockClear()
  view('follow').click()
  view('cursor').value = 'bar'
  view('cursor').dispatchEvent(new Event('change'))
  paper.scrollTop = 120
  click(20, 30)
  expect(pick('track').value).toBe('1')
  expect(paper.scrollTop).toBe(120)
  expect(paper.querySelector('.ms-gp-selected-note').style.top).toBe('145px')
  expect(pick('track').options[0] === option).toBe(true)
  const menu = view('layout')
  click(50, 30)
  expect(pick('beat').value).toBe('1')
  expect(view('layout') === menu).toBe(true)
  expect(view('follow').checked).toBe(false)
  expect(view('cursor').value).toBe('bar')
  pointer('down', 140, 30)
  paper.scrollTop = 0
  pointer('move', 20, 30)
  pointer('up', 20, 30)
  expect(pick('track').value).toBe('1')
  expect(pick('bar').value).toBe('1')
  expect(pick('span').getAttribute('aria-pressed')).toBe('true')
  expect(paper.scrollTop).toBe(0)
  expect(drawScore).not.toHaveBeenCalled()
  expect(paper.querySelector('svg') === svg).toBe(true)
  tab('view')
  view('active').click()
  expect(drawScore).toHaveBeenCalledOnce()
  expect(drawScore.mock.lastCall[6].tracks).toEqual([1])
})
