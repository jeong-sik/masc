import { panelDivider } from './gp-divider.mjs'

// These choices belong to the open window. Neither a resize nor a change
// of score revision writes them into GPIF or the Studio project.
const paletteWidth = 1100
const overviewWidth = 960
const overviewHeight = 650
const compactHeight = 570
const sizes = { size: '--gp-overview-height', heightLabel: '전체 트랙', initial: 0.22, minimum: 78, remaining: 280 }

export function workspacePanels(dialog, ui, { commit, exitFocus, changed }) {
  const removeTools = panelDivider(ui.divider)
  const removeOverview = panelDivider(ui.overviewDivider, sizes)
  const controls = { palette: ui.showPalette, overview: ui.showOverview, inspector: ui.showInspector }
  const choices = new Map()
  let reading = false, disposed = false
  ui.palette.id = ui.inspector.id + '-palette'
  for (const [name, button] of Object.entries(controls)) {
    button.setAttribute('aria-controls', ui[name].id)
    button.onclick = () => {
      if (!commit()) return
      const visible = !ui[name].hidden
      exitFocus()
      const opening = !visible
      choices.set(name, opening)
      // On a short display two extra panels can leave the staff shorter
      // than a single line of music. Let the last requested one use it.
      if (opening && name !== 'inspector' && dialog.clientHeight < compactHeight)
        choices.set(name === 'overview' ? 'palette' : 'overview', false)
      layout()
    }
  }
  function layout() {
    if (disposed) return
    const width = dialog.clientWidth, height = dialog.clientHeight
    const initial = {
      palette: width >= paletteWidth && height >= compactHeight,
      overview: width >= overviewWidth && height >= overviewHeight,
      inspector: true,
    }
    ui.palette.classList.toggle('is-horizontal', width < paletteWidth || height < compactHeight)
    const wasHidden = ui.inspector.hidden
    for (const [name, button] of Object.entries(controls)) {
      const shown = !reading && (choices.get(name) ?? initial[name])
      button.setAttribute('aria-pressed', String(shown))
      ui[name].hidden = !shown
    }
    ui.divider.hidden = ui.inspector.hidden
    ui.overviewDivider.hidden = ui.overview.hidden
    if (ui.inspector.hidden !== wasHidden) changed(!ui.inspector.hidden)
  }
  const observer = new ResizeObserver(layout)
  observer.observe(dialog)
  layout()
  return {
    layout,
    reading(on) {
      reading = on
      layout()
    },
    revealInspector() {
      if (!ui.inspector.hidden) return
      choices.set('inspector', true)
      layout()
    },
    destroy() {
      disposed = true
      observer.disconnect()
      removeTools()
      removeOverview()
    },
  }
}
