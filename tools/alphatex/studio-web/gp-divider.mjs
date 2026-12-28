// Same keyboard increments as the dashboard's SplitHandle. The add-on
// measures the space left by the toolbars after the dialog opens.
const step = 16
const largeStep = 48
const scoreRoom = 128
const toolRoom = 96
let nextId = 0

export function panelDivider(node, { size = '--gp-tools-height', heightLabel = '도구', initial = 0.5,
  minimum = toolRoom, remaining = scoreRoom, content } = {}) {
  const main = node.parentElement, panel = node.nextElementSibling
  const tabs = panel.querySelector(':scope > nav')
  // Only the inspector shares its available height with the score.
  // The outer divider moves the whole score and inspector together.
  const score = main.querySelector(':scope > .ms-gp-score-area')
  const palette = score?.querySelector('[data-gp=palette]')
  const scales = score?.querySelector('[data-gp=scales]')
  const doc = node.ownerDocument, view = doc.defaultView
  const events = new view.AbortController()
  const { signal } = events
  const generatedId = !panel.id
  if (generatedId) {
    let id
    do { id = 'ms-gp-tools-' + ++nextId } while (doc.getElementById(id))
    panel.id = id
  }
  const named = panel.hasAttribute('aria-label')
  if (!named) panel.setAttribute('aria-label', tabs?.getAttribute('aria-label') ?? heightLabel)
  node.setAttribute('role', 'separator')
  node.setAttribute('aria-label', panel.getAttribute('aria-label'))
  node.setAttribute('aria-controls', panel.id)
  node.setAttribute('aria-orientation', 'horizontal')
  node.title = heightLabel + ' 높이 조절 · ↑ ↓로 이동, Shift로 크게 이동, Enter 또는 두 번 클릭으로 초기화'
  node.setAttribute('aria-description', node.title)
  let limits, height, preferred, drag

  function paint(value) {
    if (!limits) return
    const next = Math.max(limits.min, Math.min(limits.max, Math.round(value ?? limits.initial)))
    if (next === height) return
    height = next
    main.style.setProperty(size, height + 'px')
    node.setAttribute('aria-valuenow', String(height))
    node.setAttribute('aria-valuetext', heightLabel + ' 높이 ' + height + '픽셀')
  }

  function finish(commit) {
    if (!drag) return
    const { id, start } = drag
    drag = null
    if (commit && height !== start) preferred = height
    delete node.dataset.dragging
    if (node.hasPointerCapture?.(id)) node.releasePointerCapture(id)
    paint(preferred)
  }

  function deactivate() {
    limits = null
    finish(false)
    height = undefined
    node.tabIndex = -1
    node.removeAttribute('aria-valuenow')
    node.removeAttribute('aria-valuetext')
    node.removeAttribute('aria-valuemin')
    node.removeAttribute('aria-valuemax')
    main.style.removeProperty(size)
  }

  function measure() {
    if (signal.aborted) return
    const rail = node.offsetHeight, navigation = tabs?.offsetHeight ?? 0
    const tools = palette?.classList.contains('is-horizontal') ? palette.offsetHeight : 0
    const room = main.clientHeight - rail - navigation - tools - (scales?.offsetHeight ?? 0)
    // CSS removes the handle for the desktop side inspector. Its two
    // columns never consume the stored height of the last bottom panel.
    if (!rail || room < 2) return deactivate()
    // Fixed rows stay outside both scroll areas. A previously enlarged
    // inspector must still leave room for the staff when these rows open.
    const reserve = Math.max(1, Math.floor(room / 3))
    const paper = score ? Math.max(1, Math.floor(room / 2)) : reserve
    // The sheet has its own intrinsic row height. The scroll viewport is
    // constrained by this divider and includes any horizontal scrollbar.
    const rows = content?.offsetHeight
    const fit = rows ? rows + panel.offsetHeight - content.parentElement.clientHeight : room
    const target = Math.round(room * (typeof initial === 'function' ? initial() : initial))
    limits = {
      min: navigation + Math.min(minimum, reserve, fit),
      max: navigation + room - Math.min(remaining, paper),
      initial: navigation + Math.min(target, fit),
    }
    node.tabIndex = 0
    node.setAttribute('aria-valuemin', String(limits.min))
    node.setAttribute('aria-valuemax', String(limits.max))
    paint(drag ? drag.proposed : preferred)
  }

  function reset() {
    if (!limits) return
    finish(false)
    preferred = undefined
    paint(preferred)
  }
  // A tab switch can focus the divider before the resize observer runs.
  node.addEventListener('focus', measure, { signal })
  node.addEventListener('dblclick', reset, { signal })
  node.addEventListener('keydown', event => {
    if (!limits || event.defaultPrevented || event.isComposing || event.altKey || event.metaKey || event.ctrlKey) return
    if (drag) {
      if (event.key !== 'Escape') return
      finish(false)
    } else {
      const delta = event.shiftKey ? largeStep : step
      switch (event.key) {
        case 'ArrowUp': paint(height + delta); break
        case 'ArrowDown': paint(height - delta); break
        case 'Home': paint(limits.min); break
        case 'End': paint(limits.max); break
        case 'Enter': reset(); break
        default: return
      }
      if (event.key !== 'Enter') preferred = height
    }
    event.preventDefault()
    event.stopPropagation()
  }, { signal })

  node.addEventListener('pointerdown', event => {
    if (drag || event.button !== 0 || !event.isPrimary) return
    measure()
    if (!limits) return
    event.preventDefault()
    node.focus({ preventScroll: true })
    // The view listeners below cover a pointer outside the grip even
    // when capture is unavailable or focus changed the active pointer.
    try { node.setPointerCapture?.(event.pointerId) } catch (error) {
      if (error.name !== 'NotFoundError') throw error
    }
    drag = { id: event.pointerId, y: event.clientY, start: height, proposed: height }
    node.dataset.dragging = 'true'
  }, { signal })
  const tracking = { signal, capture: true }
  view.addEventListener('pointermove', event => {
    if (!drag || event.pointerId !== drag.id) return
    if (event.target !== node) event.stopPropagation()
    drag.proposed = drag.start + drag.y - event.clientY
    paint(drag.proposed)
  }, tracking)
  view.addEventListener('pointerup', event => {
    if (!drag || event.pointerId !== drag.id) return
    // Without capture, a touch ending over the score would select a note.
    if (event.target !== node) event.stopPropagation()
    finish(true)
  }, tracking)
  function cancel(event) {
    if (drag && event.pointerId === drag.id) finish(false)
  }
  node.addEventListener('lostpointercapture', cancel, { signal })
  view.addEventListener('pointercancel', cancel, tracking)
  view.addEventListener('blur', () => finish(false), { signal })

  // A change in the sheet or scale strip resizes a shallower sibling
  // (the main area or paper). Write the split after resize delivery so
  // its observers receive the new geometry on the following layout.
  let frame = null
  const observer = new ResizeObserver(() => {
    if (signal.aborted || frame !== null) return
    frame = view.requestAnimationFrame(() => {
      frame = null
      measure()
    })
  })
  observer.observe(main)
  observer.observe(node)
  if (content) observer.observe(content)
  if (tabs) observer.observe(tabs)
  if (palette) observer.observe(palette)
  if (scales) observer.observe(scales)
  measure()
  return () => {
    if (signal.aborted) return
    events.abort()
    observer.disconnect()
    if (frame !== null) view.cancelAnimationFrame(frame)
    deactivate()
    node.removeAttribute('aria-controls')
    if (generatedId) panel.removeAttribute('id')
    if (!named) panel.removeAttribute('aria-label')
  }
}
