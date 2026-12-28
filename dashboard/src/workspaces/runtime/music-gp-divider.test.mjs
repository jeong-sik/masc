// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import { panelDivider } from '../../../../tools/alphatex/studio-web/gp-divider.mjs'
import { shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'

function mount() {
  vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame'] })
  const { dialog, ui } = shell(document.body)
  const node = ui.divider, main = node.parentElement, panel = ui.tabs.parentElement
  const dimensions = { frame: 664, tabs: 40, handle: 24, palette: 0, scales: 0 }
  let resize, captured
  const disconnect = vi.fn()
  vi.stubGlobal('ResizeObserver', class {
    constructor(update) { resize = update }
    observe() {}
    disconnect = disconnect
  })
  // jsdom has no layout. Feed the real editor grid its measured row sizes
  // and request each layout change through the same observer as a dialog.
  Object.defineProperty(main, 'clientHeight', { get: () => dimensions.frame })
  Object.defineProperty(ui.tabs, 'offsetHeight', { get: () => dimensions.tabs })
  Object.defineProperty(ui.palette, 'offsetHeight', { get: () => dimensions.palette })
  Object.defineProperty(ui.scales, 'offsetHeight', { get: () => dimensions.scales })
  Object.defineProperties(node, {
    offsetHeight: { get: () => dimensions.handle },
    setPointerCapture: { configurable: true, value(id) { captured = id } },
    hasPointerCapture: { value: id => id === captured },
    releasePointerCapture: { value(id) { if (captured === id) captured = undefined } },
  })
  const destroy = panelDivider(node)
  dialog.open = true
  onTestFinished(() => {
    destroy()
    dialog.remove()
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })
  function layout(page, changes = {}, notify = true) {
    for (const name of ['compose', 'mix', 'practice', 'tools']) ui[name].hidden = name !== page
    Object.assign(dimensions, changes)
    if (notify) {
      resize()
      vi.advanceTimersToNextFrame()
    }
  }
  function key(key, modifiers = {}) {
    const event = new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...modifiers })
    node.dispatchEvent(event)
    return event.defaultPrevented
  }
  function pointer(type, clientY, { target = node, ...options } = {}) {
    target.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, isPrimary: true,
      button: 0, pointerId: 1, pointerType: 'mouse', clientY, ...options }))
  }
  const value = field => Number(node.getAttribute('aria-value' + field))
  const height = () => Number.parseFloat(main.style.getPropertyValue('--gp-tools-height'))
  layout('compose')
  return { dialog, node, panel, ui, height, value, key, pointer, layout, destroy, disconnect, resize }
}

it('finishes delivering simultaneous scale and frame resizes before applying the latest split', () => {
  const { height, layout, resize, destroy } = mount()
  const before = height()
  layout('compose', { scales: 54 }, false)
  resize()
  layout('compose', { frame: 760, scales: 70 }, false)
  resize()
  expect(height()).toBe(before)
  expect(vi.getTimerCount()).toBe(1)
  vi.advanceTimersToNextFrame()
  expect(height()).toBe(40 + (760 - 24 - 40 - 70) / 2)
  resize()
  destroy()
  expect(vi.getTimerCount()).toBe(0)
  vi.advanceTimersToNextFrame()
  expect(height()).toBeNaN()
})

it('exposes the bottom pane height and moves the grip up and down without sending commands to the score', () => {
  const { dialog, panel, node, height, value, key, layout } = mount()
  expect(node.getAttribute('role')).toBe('separator')
  expect(node.getAttribute('aria-orientation')).toBe('horizontal')
  expect(node.tabIndex).toBe(0)
  expect(document.getElementById(node.getAttribute('aria-controls'))).toBe(panel)
  expect(node.getAttribute('aria-label')).toBe(panel.getAttribute('aria-label'))
  const shortcut = vi.fn()
  dialog.addEventListener('keydown', shortcut)
  const initial = height()
  expect(key('ArrowUp')).toBe(true)
  expect(height()).toBe(initial + 16)
  expect(value('now')).toBe(height())
  expect(key('ArrowDown', { shiftKey: true })).toBe(true)
  expect(height()).toBe(initial - 32)
  key('Home')
  expect(height()).toBe(value('min'))
  key('ArrowDown')
  expect(height()).toBe(value('min'))
  key('End')
  expect(height()).toBe(value('max'))
  key('Enter')
  expect(height()).toBe(initial)
  expect(shortcut).not.toHaveBeenCalled()
  for (const modifiers of [{ ctrlKey: true }, { metaKey: true }, { altKey: true }, { isComposing: true }])
    expect(key('ArrowDown', modifiers)).toBe(false)
  expect(key('Escape')).toBe(false)
  expect(height()).toBe(initial)
  layout('mix', { frame: 764 })
  expect(height()).toBe(initial + 50)
})

it('reserves the paper itself below a horizontal palette and a scale after expanding the mixer', () => {
  const { height, value, ui, layout, key } = mount()
  key('End')
  const preferred = height()
  const frame = 405, tabs = 52, handle = 24, palette = 51, scales = 74
  ui.palette.classList.add('is-horizontal')
  layout('tools', { frame, tabs, handle, palette })
  expect(frame - handle - height() - palette).toBe(128)
  layout('tools', { scales })
  expect(height()).toBe(value('max'))
  expect(frame - handle - height() - palette - scales).toBe(102)
  expect(height()).toBeGreaterThan(tabs)
  ui.palette.classList.remove('is-horizontal')
  layout('mix', { frame: 664, tabs: 40, scales: 0, palette: 664 })
  expect(height()).toBe(preferred)
})

it('reserves content on both sides in a short editor and recovers the preferred height when space returns', () => {
  const { height, value, node, layout, key } = mount()
  key('End')
  const preferred = height()
  const frame = 184, tabs = 52, handle = 24
  layout('practice', { frame, tabs, handle })
  expect(height()).toBe(value('max'))
  expect(height()).toBeLessThan(preferred)
  expect(frame - handle - height()).toBeGreaterThan(0)
  expect(value('min')).toBeGreaterThan(tabs)
  expect(value('min')).toBeLessThan(value('max'))
  layout('tools', { handle: 0 })
  expect(node.tabIndex).toBe(-1)
  expect(height()).toBeNaN()
  expect(node.hasAttribute('aria-valuenow')).toBe(false)
  expect(key('ArrowUp')).toBe(false)
  layout('mix', { frame: 664, tabs: 40, handle }, false)
  node.focus()
  expect(node.tabIndex).toBe(0)
  expect(height()).toBe(preferred)
  layout('tools', { frame, tabs })
  key('Home')
  expect(height()).toBeGreaterThan(tabs)
  expect(value('now')).toBe(value('min'))
})

it('captures only the active mouse, pen or touch pointer and resets a committed drag on double click', () => {
  const { height, value, node, pointer, layout } = mount()
  const initial = height()
  pointer('pointerdown', 350, { button: 2 })
  pointer('pointerdown', 350, { isPrimary: false })
  expect(node.hasPointerCapture(1)).toBe(false)
  for (const pointerType of ['mouse', 'touch', 'pen']) {
    pointer('pointerdown', 350, { pointerType })
    expect(node.hasPointerCapture(1)).toBe(true)
    expect(document.activeElement).toBe(node)
    pointer('pointermove', 40, { pointerId: 2, pointerType })
    pointer('pointerup', 40, { pointerId: 2, pointerType })
    expect(height()).toBe(initial)
    pointer('pointermove', 210, { target: window, pointerType })
    expect(height()).toBe(initial + 140)
    expect(value('now')).toBe(height())
    pointer('pointerup', 210, { target: window, pointerType })
    expect(node.hasPointerCapture(1)).toBe(false)
    pointer('pointermove', 400, { pointerType })
    layout('practice')
    expect(height()).toBe(initial + 140)
    node.dispatchEvent(new MouseEvent('dblclick', { bubbles: true }))
    expect(height()).toBe(initial)
  }
})

it('rolls back interrupted drags and ignores late moves after switching to the side inspector', () => {
  const { key, node, layout, pointer, height, value } = mount()
  key('ArrowUp')
  const saved = height()
  for (const cancel of [
    () => pointer('pointercancel', 0),
    () => pointer('lostpointercapture', 0),
    () => expect(key('Escape')).toBe(true),
    () => window.dispatchEvent(new Event('blur')),
    () => {
      layout('tools', { handle: 0 })
      layout('compose', { handle: 24 })
    },
  ]) {
    pointer('pointerdown', 350)
    pointer('pointermove', -1000)
    expect(height()).toBe(value('max'))
    pointer('pointermove', 1000)
    expect(height()).toBe(value('min'))
    cancel()
    expect(node.hasPointerCapture(1)).toBe(false)
    pointer('pointermove', 200)
    pointer('pointerup', 200)
    expect(height()).toBe(saved)
  }
})

it('tracks a pointer without native capture and releases all input and resize listeners on close', () => {
  const { destroy, disconnect, key, node, ui, pointer, layout, height } = mount()
  Object.defineProperty(node, 'setPointerCapture', { value: undefined })
  const initial = height()
  const select = vi.fn()
  ui.paper.addEventListener('pointerup', select)
  const overScore = { target: ui.paper, pointerType: 'touch' }
  pointer('pointerdown', 300, { pointerType: 'touch' })
  pointer('pointermove', 250, overScore)
  pointer('pointerup', 250, overScore)
  expect(height()).toBe(initial + 50)
  expect(select).not.toHaveBeenCalled()
  pointer('pointerup', 250, overScore)
  expect(select).toHaveBeenCalledOnce()
  pointer('pointerdown', 300)
  pointer('pointermove', 230, { target: window })
  expect(height()).toBe(initial + 120)
  destroy()
  expect(disconnect).toHaveBeenCalled()
  pointer('pointermove', 320, { target: window })
  pointer('pointerup', 320, { target: window })
  layout('mix', { frame: 760 })
  expect(key('End')).toBe(false)
  expect(height()).toBeNaN()
})
