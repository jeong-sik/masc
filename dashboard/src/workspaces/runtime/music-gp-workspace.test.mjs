// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import { shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { workspacePanels } from '../../../../tools/alphatex/studio-web/gp-workspace.mjs'

function mount(sheetSize) {
  vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame'] })
  const { dialog, ui } = shell(document.body)
  const observers = new Set()
  const rowsChanged = new Set()
  const scroll = document.createElement('div')
  const sheet = document.createElement('div')
  if (sheetSize) {
    sheet.dataset.overview = 'sheet'
    scroll.append(sheet)
    ui.overview.append(scroll)
    Object.defineProperty(sheet, 'offsetHeight', { get: () => ui.overview.hidden ? 0 : sheetSize.rows })
    Object.defineProperty(ui.overview, 'offsetHeight', {
      get: () => ui.overview.hidden ? 0 : Number(ui.overviewDivider.getAttribute('aria-valuenow') ?? 150),
    })
    Object.defineProperty(scroll, 'clientHeight', { get: () => Math.max(0, ui.overview.offsetHeight - 1 - sheetSize.gutter) })
  }
  vi.stubGlobal('ResizeObserver', class {
    constructor(update) { this.update = update }
    observe(target) {
      observers.add(this.update)
      if (target === sheet) rowsChanged.add(this.update)
    }
    disconnect() {
      observers.delete(this.update)
      rowsChanged.delete(this.update)
    }
  })
  const size = { width: 1360, height: 830 }
  Object.defineProperty(dialog, 'clientWidth', { get: () => size.width })
  Object.defineProperty(dialog, 'clientHeight', { get: () => size.height })
  Object.defineProperty(ui.overviewDivider.parentElement, 'clientHeight', { get: () => size.height - 120 })
  Object.defineProperty(ui.overviewDivider, 'offsetHeight', { get: () => ui.overview.hidden ? 0 : 18 })
  const commit = vi.fn(() => true), changed = vi.fn()
  const panels = workspacePanels(dialog, ui, { commit, changed, exitFocus: () => panels.reading(false) })
  const layout = next => {
    Object.assign(size, next)
    for (const callback of observers) callback()
    vi.advanceTimersToNextFrame()
  }
  layout({})
  onTestFinished(() => {
    panels.destroy()
    dialog.remove()
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })
  const visible = () => [!ui.palette.hidden, !ui.overview.hidden, !ui.inspector.hidden]
  return { ui, visible, panels, layout, commit, changed, observers, rowsChanged }
}

it('fits short track lists and the horizontal scrollbar until the musician sets a height', () => {
  const size = { rows: 64, gutter: 8 }
  const { ui, panels, rowsChanged, layout } = mount(size)
  const handle = ui.overviewDivider
  const height = () => Number(handle.getAttribute('aria-valuenow'))
  const keys = key => handle.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }))
  const resize = (rows, gutter) => {
    Object.assign(size, { rows, gutter })
    const before = height()
    for (const callback of rowsChanged) callback()
    expect(height()).toBe(before)
    vi.advanceTimersToNextFrame()
  }
  expect(height()).toBe(73)
  resize(96, 0)
  expect(height()).toBe(97)
  resize(32 * 13, 8)
  expect(height()).toBe(Math.round((830 - 120 - 18) * 0.22))
  keys('ArrowUp')
  const chosen = height()
  resize(64, 0)
  expect(height()).toBe(chosen)
  panels.reading(true)
  layout({})
  expect(handle.hasAttribute('aria-valuenow')).toBe(false)
  panels.reading(false)
  layout({})
  expect(height()).toBe(chosen)
  keys('Enter')
  expect(height()).toBe(65)
  resize(88, 8)
  expect(height()).toBe(97)
  panels.destroy()
  expect(rowsChanged.size).toBe(0)
})

it('remembers independent panel choices when reading, returning, resizing or rejecting a pending edit', () => {
  const { ui, panels, visible, layout, commit, changed } = mount()
  expect(visible()).toEqual([true, true, true])
  for (const [toggle, panel] of [[ui.showPalette, ui.palette], [ui.showOverview, ui.overview],
    [ui.showInspector, ui.inspector]]) {
    expect(document.getElementById(toggle.getAttribute('aria-controls'))).toBe(panel)
  }
  ui.showInspector.click()
  expect(changed).toHaveBeenLastCalledWith(false)
  commit.mockReturnValueOnce(false)
  ui.showOverview.click()
  expect(visible()).toEqual([true, true, false])
  panels.reading(true)
  expect(visible()).toEqual([false, false, false])
  panels.reading(false)
  expect(visible()).toEqual([true, true, false])
  layout({ width: 390, height: 710 })
  expect(visible()).toEqual([false, false, false])
  ui.showPalette.click()
  expect(ui.palette.classList.contains('is-horizontal')).toBe(true)
  panels.revealInspector()
  expect(visible()).toEqual([true, false, true])
  expect(changed).toHaveBeenLastCalledWith(true)
  layout({ width: 1400, height: 500 })
  ui.showOverview.click()
  expect(visible()).toEqual([false, true, true])
})

it('resizes the overview without shrinking the inspector controls, then cleans up both dividers', () => {
  const { ui, panels, observers, layout } = mount()
  const handle = ui.overviewDivider
  const height = () => Number(handle.getAttribute('aria-valuenow'))
  const before = height()
  expect(before).toBeGreaterThan(0)
  const frame = handle.parentElement
  const key = value => handle.dispatchEvent(new KeyboardEvent('keydown', { key: value, bubbles: true }))
  key('ArrowUp')
  expect(height()).toBe(before + 16)
  expect(frame.style.getPropertyValue('--gp-overview-height')).toBe(height() + 'px')
  expect(frame.style.getPropertyValue('--gp-tools-height')).toBe('')
  layout({ height: 1000 })
  expect(height()).toBe(before + 16)
  key('Enter')
  expect(height()).toBeGreaterThan(before)
  panels.destroy()
  expect(observers.size).toBe(0)
  expect(frame.style.getPropertyValue('--gp-overview-height')).toBe('')
  expect(handle.hasAttribute('aria-controls')).toBe(false)
})
