// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import { shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { workspacePanels } from '../../../../tools/alphatex/studio-web/gp-workspace.mjs'

function mount() {
  const { dialog, ui } = shell(document.body)
  const observers = new Set()
  vi.stubGlobal('ResizeObserver', class {
    constructor(update) { this.update = update }
    observe() { observers.add(this.update) }
    disconnect() { observers.delete(this.update) }
  })
  const size = { width: 1360, height: 830 }
  Object.defineProperty(dialog, 'clientWidth', { get: () => size.width })
  Object.defineProperty(dialog, 'clientHeight', { get: () => size.height })
  Object.defineProperty(ui.overviewDivider.parentElement, 'clientHeight', { get: () => size.height - 120 })
  Object.defineProperty(ui.overviewDivider, 'offsetHeight', { get: () => ui.overview.hidden ? 0 : 18 })
  const commit = vi.fn(() => true), changed = vi.fn()
  const panels = workspacePanels(dialog, ui, { commit, changed, exitFocus: () => panels.reading(false) })
  const layout = next => { Object.assign(size, next); for (const callback of observers) callback() }
  layout({})
  onTestFinished(() => {
    panels.destroy()
    dialog.remove()
    vi.unstubAllGlobals()
  })
  const visible = () => [!ui.palette.hidden, !ui.overview.hidden, !ui.inspector.hidden]
  return { ui, visible, panels, layout, commit, changed, observers }
}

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
