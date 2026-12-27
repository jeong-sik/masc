import { adjusted, byKey, clamp, fileTime, handles, inWindow, windowAt } from './backing-wave-time.mjs'
import { waveView } from './backing-wave-view.mjs'

const filePoint = seconds => ({ key: null, seconds, label: '파일 시각' })
const marker = point => typeof point.key === 'number'
const pointerSlack = 3
const linePixels = 16

function timeAt(view, rect, x) {
  if (x <= rect.left) return view.left
  if (x >= rect.left + rect.width) return view.right
  return view.left + (x - rect.left) / rect.width * view.span
}

// The owner keeps the clip and the accepted settings. A gesture edits a
// visual preview only. Its single callback can replace the entire model
// synchronously, so never overwrite a newer update with the proposal.
export function backingWave(wave, { select, move, trim, report }) {
  const display = waveView(wave)
  const { ui } = display, doc = wave.ownerDocument
  const lifetime = new doc.defaultView.AbortController()
  const on = (target, type, run, options) => target.addEventListener(type, run, { ...options, signal: lifetime.signal })
  let model, view, points, selected, playing, drag

  function paint() {
    display.draw(model?.clip, view, points, selected)
    display.position(view, playing)
  }

  function position(seconds) {
    if (lifetime.signal.aborted) return
    playing = seconds
    display.position(view, seconds)
  }

  function release() {
    const old = drag
    drag = null
    if (old && wave.hasPointerCapture?.(old.id)) wave.releasePointerCapture(old.id)
    return old
  }

  function cancel() {
    if (!drag) return
    view = release().view
    paint()
  }

  function update(recording) {
    if (lifetime.signal.aborted) return
    if (drag) view = release().view
    const replaced = !recording || recording.clip !== model?.clip || recording.duration !== model?.duration
    if (replaced) {
      playing = selected = null
      view = recording ? windowAt(recording, 1, 0) : null
    }
    model = recording ? { clip: recording.clip, duration: recording.duration,
      markers: recording.markers.map(point => ({ ...point })), settings: { ...recording.settings } } : null
    points = model ? handles(model) : null
    if (selected && selected.key !== null) selected = points.get(selected.key)
    paint()
  }

  function focus(point) {
    selected = point
    const at = Math.max(0, point.seconds)
    if (!inWindow(view, at)) view = windowAt(model, view.zoom, at - view.span / 2)
    paint()
  }

  function reveal(seconds) {
    if (!view || !Number.isFinite(seconds)) return
    cancel()
    const point = model.markers.find(item => item.seconds === seconds)
    focus(point ? points.get(point.bar) : filePoint(clamp(seconds, 0, view.duration)))
  }

  function pick(point) {
    const before = model
    try {
      const accepted = marker(point) ? select(point.seconds, point.key)
        : point.key === null ? select(point.seconds) : true
      if (before !== model) return
      if (accepted !== false) focus(point)
      else paint()
    } catch (error) { paint(); report(error) }
  }

  function commit(point, seconds) {
    if (seconds === point.seconds) return focus(point)
    const before = model
    const active = doc.activeElement
    const start = point.key === 'in' ? seconds : points.get('in').seconds
    const end = point.key === 'out' ? seconds : points.get('out').seconds
    try {
      const accepted = marker(point) ? move(point.key, seconds) : trim(start, end)
      if (accepted === false) return paint()
      if (model === before) {
        const markers = before.markers.map(item => item.bar === point.key ? { ...item, seconds } : item)
        update({ ...before, markers, settings: { ...before.settings, inSeconds: start, outSeconds: end } })
      }
      if (model?.clip === before.clip && points.has(point.key)) {
        focus(points.get(point.key))
        if (active !== doc.activeElement && wave.contains(active)) active.focus({ preventScroll: true })
      }
    } catch (error) { paint(); report(error) }
  }

  function zoom(direction, time = selected?.seconds) {
    if (!view || drag) return
    const level = direction ? clamp(view.zoom * 2 ** direction, 1, view.maxZoom) : 1
    if (level === view.zoom) return
    const anchor = inWindow(view, time) ? time : view.left + view.span / 2
    view = windowAt(model, level, anchor - (anchor - view.left) * view.zoom / level)
    paint()
  }

  function pan(left) {
    view = windowAt(model, view.zoom, left)
    paint()
  }

  function hit(target) {
    const node = target.closest('[role=slider]')
    if (!node) return null
    const bar = node.getAttribute('data-backing-bar')
    return points.get(bar === null ? node.getAttribute('data-backing-wave') : Number(bar))
  }

  function down(event) {
    if (!view || drag || event.isPrimary === false || event.button !== 0) return
    const rect = wave.getBoundingClientRect()
    if (!rect.width) return
    event.preventDefault()
    const point = hit(event.target)
    const target = point ? event.target.closest('[role=slider]') : wave
    target.focus({ preventScroll: true })
    try { wave.setPointerCapture?.(event.pointerId) }
    catch (error) { report(error); return }
    drag = { id: event.pointerId, start: event.clientX, rect, view, point, moved: false,
      slack: event.pointerType === 'touch' ? pointerSlack : 1 }
    if (point) display.preview(view, point)
  }

  function preview(event) {
    if (!drag || drag.id !== event.pointerId) return
    const dx = event.clientX - drag.start
    const atStart = Math.abs(dx) < drag.slack
    if (!drag.moved && atStart) return
    drag.moved = true
    const delta = atStart ? 0 : dx / drag.rect.width * drag.view.span
    if (drag.point) {
      drag.proposal = atStart ? drag.point.seconds : adjusted(drag.point, drag.point.seconds + delta, view.duration)
      display.preview(view, { ...drag.point, seconds: drag.proposal })
    } else if (drag.view.zoom > 1) pan(drag.view.left - delta)
    else display.preview(view, filePoint(fileTime(timeAt(view, drag.rect, event.clientX), view.duration)))
  }

  function up(event) {
    if (!drag || drag.id !== event.pointerId) return
    preview(event)
    const { moved, proposal, point, rect } = release()
    if (point) {
      if (moved) commit(point, proposal)
      else pick(point)
    } else if (!moved || view.zoom === 1) pick(filePoint(fileTime(timeAt(view, rect, event.clientX), view.duration)))
  }

  function keydown(event) {
    if (!view || drag || event.ctrlKey || event.metaKey || event.altKey || event.isComposing) return
    const point = hit(event.target)
    if (['+', '=', '-', '0'].includes(event.key)) {
      event.preventDefault()
      zoom(event.key === '0' ? 0 : event.key === '-' ? -1 : 1, point?.seconds)
      return
    }
    if (point && (event.key === 'Enter' || event.key === ' ')) {
      event.preventDefault()
      pick(point)
      return
    }
    const base = inWindow(view, selected?.seconds) ? selected.seconds : view.left
    const seconds = byKey(event, point ?? { seconds: base, low: 0, high: view.duration }, view.duration)
    if (seconds === null) return
    event.preventDefault()
    if (point) commit(point, seconds)
    else pick(filePoint(seconds))
  }

  function wheel(event) {
    if (!view || drag || event.ctrlKey || event.metaKey) return
    const rect = wave.getBoundingClientRect()
    if (!rect.width) return
    if (event.altKey && event.deltaY) {
      event.preventDefault()
      zoom(-Math.sign(event.deltaY), timeAt(view, rect, event.clientX))
      return
    }
    const dx = event.shiftKey ? event.deltaY || event.deltaX : event.deltaX
    if (!dx || view.zoom === 1 || !event.shiftKey && Math.abs(event.deltaY) > Math.abs(dx)) return
    event.preventDefault()
    const pixels = event.deltaMode === 2 ? rect.width : event.deltaMode === 1 ? linePixels : 1
    pan(view.left + dx * pixels * view.span / rect.width)
  }

  on(ui.zoomIn, 'click', () => zoom(1))
  on(ui.zoomOut, 'click', () => zoom(-1))
  on(ui.fit, 'click', () => zoom(0))
  on(ui.scroll, 'input', () => { if (view && !drag) pan(ui.scroll.valueAsNumber) })
  on(wave, 'pointerdown', down)
  on(wave, 'pointermove', preview)
  on(wave, 'pointerup', up)
  for (const key of ['pointercancel', 'lostpointercapture'])
    on(wave, key, event => { if (drag && event.pointerId === drag.id) cancel() })
  // A real pointer already selected on release. A second synthetic click
  // may target the SVG rather than the grip that held capture.
  on(wave, 'click', event => {
    if (!view || drag || event.detail || event.pointerType) return
    const point = hit(event.target)
    if (point) return pick(point)
    const rect = wave.getBoundingClientRect()
    if (rect.width) pick(filePoint(fileTime(timeAt(view, rect, event.clientX), view.duration)))
  })
  on(wave, 'keydown', keydown)
  on(wave, 'wheel', wheel, { passive: false })
  // Moving a grip outside a zoomed window can hide the focused element.
  // Escape must still cancel the gesture before the popover closes.
  on(doc, 'keydown', event => {
    if (event.key !== 'Escape' || !drag) return
    event.preventDefault()
    event.stopPropagation()
    cancel()
  }, { capture: true })
  on(doc.defaultView, 'blur', cancel)
  on(doc, 'visibilitychange', () => { if (doc.hidden) cancel() })
  const panel = wave.closest('details')
  if (panel) on(panel, 'toggle', () => { if (!panel.open) cancel() })
  update(null)
  return {
    update, position, reveal,
    destroy() {
      if (lifetime.signal.aborted) return
      lifetime.abort()
      release()
      model = view = points = selected = playing = null
      display.position(null, null)
      display.destroy()
    },
  }
}
