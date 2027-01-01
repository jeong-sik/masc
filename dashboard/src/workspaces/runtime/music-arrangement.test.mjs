import { expect, it, onTestFinished, vi } from 'vitest'
import { arrangementView } from '../../../../tools/alphatex/studio-web/piano-roll.mjs'

it('keeps the ruler in time as bars are appended and the editor changes width', () => {
  let resize
  vi.stubGlobal('ResizeObserver', class {
    constructor(notify) { resize = notify }
    observe() {}
    disconnect() {}
  })
  onTestFinished(() => vi.unstubAllGlobals())
  const ruler = document.createElement('div'), seek = vi.fn()
  let secondary = 'silver'
  const view = arrangementView(document.createElement('div'), ruler, () => ({ secondary }), { seek })
  onTestFinished(view.close)
  const canvas = ruler.querySelector('canvas')
  vi.stubGlobal('devicePixelRatio', 2)
  let width = 200, grid, font, label, visible, transform
  const prepare = vi.fn(value => { font = value })
  vi.spyOn(canvas, 'getBoundingClientRect').mockImplementation(() => new DOMRect(0, 0, width, 24))
  const ink = {
    set font(value) { prepare(value) },
    setTransform() {}, clearRect() {},
    fillText(bar, x) { label = { bar, x, font, color: this.fillStyle } },
    fillRect(x) { grid = Math.floor(x) },
  }
  const screen = {
    setTransform(...matrix) { transform = matrix },
    clearRect() { visible = undefined },
    drawImage(layer, x, y) {
      expect(layer).not.toBe(canvas)
      expect([layer.width, layer.height, x, y]).toEqual([width * 2, 48, 0, 0])
      expect(transform).toEqual([1, 0, 0, 1, 0, 0])
      visible = { grid, label }
    },
  }
  const context = vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(function () {
    return this === canvas ? screen : ink
  })
  onTestFinished(() => context.mockRestore())
  const draw = length => view.draw({ tracks: [], length, ppq: 100, marks: () => [{ tick: 400, bar: 2 }] })
  const check = x => {
    expect(visible).toEqual({ grid: x, label: { bar: '2', x: x + 4.5, font: expect.any(String), color: secondary } })
    canvas.onpointerdown({ button: 0, clientX: visible.grid })
    expect(seek).toHaveBeenLastCalledWith(400)
  }
  draw(800)
  check(100)
  draw(1600)
  check(50)
  secondary = 'blue'
  view.repaint()
  check(50)
  expect(prepare).toHaveBeenCalledOnce()
  // A resized canvas loses its text settings.
  font = undefined
  width = 320
  resize()
  check(80)
  expect(prepare).toHaveBeenCalledTimes(2)
})

// A tick maps to a tenth of a pixel. Record the note marks separately
// from the background, the heading and the grid.
function lane() {
  const root = document.createElement('div')
  const view = arrangementView(root, document.createElement('div'), () => ({ tracks: ['blue'] }), {})
  onTestFinished(view.close)
  const grid = { ppq: 100, selected: 'a', mute: new Set(), solo: new Set(), marks: () => [] }
  const draw = (notes, length = 1000) => view.draw({ ...grid, length, tracks: [{ id: 'a', name: 'Keys', channel: 0, notes }] })
  draw([])
  const canvas = root.querySelector('.ms-track-lane canvas')
  const marks = []
  let interval
  const clearRect = vi.fn(() => { marks.length = 0; interval = undefined })
  const context = {
    setTransform() {}, clearRect,
    fillRect(x, y, width, height) {
      if (y === 3 && height > 2) interval = [x, x + width]
      if (height === 2 && y > 3) marks.push({ from: x, to: x + width, y })
    },
  }
  vi.spyOn(canvas, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 100, 35))
  vi.spyOn(canvas, 'getContext').mockReturnValue(context)
  const covers = (x, row) => marks.some(({ from, to, y }) => from <= x && x < to && row === y)
  return { draw, marks, clearRect, covers, interval: () => interval }
}

it('spans the earliest attack through the longest release across moved notes', () => {
  const { draw, interval, covers } = lane()
  const held = { tick: 300, duration: 600, pitch: 48 }
  const start = { tick: 100, duration: 50, pitch: 72 }
  const last = { tick: 700, duration: 50, pitch: 60 }
  draw([held, start, last])
  expect(interval()).toEqual([10, 90])
  expect(covers(85, 28)).toBe(true)
  // The same number of notes can move and change the scale in one edit.
  const reordered = [last, { ...start, tick: 200 }, held]
  draw(reordered, 2000)
  expect(interval()).toEqual([10, 45])
  expect(covers(11, 8)).toBe(true)
  draw(reordered)
  expect(interval()).toEqual([20, 90])
  expect(covers(11, 8)).toBe(false)
  draw([start, last])
  expect(interval()).toEqual([10, 75])
  expect(covers(85, 28)).toBe(false)
  draw([])
  expect(interval()).toBeUndefined()
  draw([last])
  expect(interval()).toEqual([70, 75])
})

it('centers a single pitch again after undoing an edit that widened the pitch range', () => {
  const { draw, interval, marks, covers } = lane()
  const first = { tick: 0, duration: 100, pitch: 0 }
  const held = { tick: 200, duration: 500, pitch: 0 }
  const last = { tick: 900, duration: 100, pitch: 0 }
  const original = [first, held, last]
  draw(original)
  const middle = marks[0].y
  function expectOriginal() {
    expect(interval()).toEqual([0, 100])
    for (const x of [1, 21, 91]) expect(covers(x, middle)).toBe(true)
  }
  expectOriginal()

  // Both outer attacks move inside the held note. Its release now ends
  // the strip, even though the highest note has a later attack.
  draw([{ ...first, tick: 500, pitch: 127 }, held, { ...last, tick: 300 }])
  expect(interval()).toEqual([20, 70])
  expect(covers(51, marks.find(({ y }) => y < middle)?.y)).toBe(true)
  expect(covers(68, marks.find(({ y }) => y > middle)?.y)).toBe(true)
  expect(covers(51, middle)).toBe(false)

  draw(original)
  expectOriginal()
})

it('keeps rests and pitch rows separate even after notes cross in both directions', () => {
  const { draw, marks, covers } = lane()
  const notes = Array.from({ length: 200 }, (_, i) => [
    { tick: i < 100 ? 800 - i : i, pitch: 48, duration: 1 },
    { tick: 400 + i, pitch: 72, duration: 1 },
  ]).flat()
  draw(notes)
  const low = 28, high = 8
  expect([10.5, 20, 70.5, 81].every(x => covers(x, low))).toBe(true)
  expect(covers(45, low)).toBe(false)
  expect(covers(45, high)).toBe(true)
  expect(covers(15, high)).toBe(false)
  expect(marks.length).toBeLessThan(notes.length / 2)
  draw([{ tick: 800, pitch: 48, duration: 1 }, { tick: 400, pitch: 72, duration: 1 }])
  expect(covers(15, low)).toBe(false)
  expect(covers(81, low)).toBe(true)
  draw([])
  expect(marks).toHaveLength(0)
})

it('keeps the overview on velocity edits and paints moves, stretches and undo', () => {
  const { draw, covers, clearRect } = lane()
  const original = { tick: 100, pitch: 48, duration: 40, velocity: 80 }
  const loud = { ...original, velocity: 110 }
  const moved = { ...loud, tick: 600 }
  const higher = { ...moved, pitch: 72 }
  const fixed = { tick: 900, pitch: 60, duration: 20 }
  draw([original, fixed])
  expect(covers(11, 28)).toBe(true)
  clearRect.mockClear()
  draw([loud, fixed])
  expect(clearRect).not.toHaveBeenCalled()
  draw([moved, fixed])
  expect(covers(11, 28)).toBe(false)
  expect(covers(61, 28)).toBe(true)
  draw([higher, fixed])
  expect(covers(61, 8)).toBe(true)
  expect(covers(70, 8)).toBe(false)
  draw([{ ...higher, duration: 150 }, fixed])
  expect(covers(70, 8)).toBe(true)
  draw([original, fixed])
  expect(covers(70, 8)).toBe(false)
  expect(covers(11, 28)).toBe(true)
})
