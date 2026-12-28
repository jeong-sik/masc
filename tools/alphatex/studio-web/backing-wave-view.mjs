import { waveform, waveWidth } from './backing-track-grid.mjs'
import { clamp, column, inWindow } from './backing-wave-time.mjs'

const svg = 'http://www.w3.org/2000/svg'
const height = 64
const gripHeight = 25
const gripWidth = 44
const time = seconds => seconds.toFixed(3) + '초'

function make(parent, name, attrs) {
  const node = parent.ownerDocument.createElementNS(svg, name)
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, String(value))
  parent.append(node)
  return node
}

function restore(node, key, value) {
  if (value === null) node.removeAttribute(key)
  else node.setAttribute(key, value)
}

function line(node, view, seconds) {
  const visible = view && inWindow(view, seconds)
  node.setAttribute('visibility', visible ? 'visible' : 'hidden')
  if (visible) {
    const x = String(column(view, seconds))
    node.setAttribute('x1', x)
    node.setAttribute('x2', x)
  }
}

// Keep the caller's overview intact. A viewport touches at most two
// adjacent tiles of its own width. Scrolling within them only translates
// the paths, and a zoom reads the actual samples in the new intervals.
function detailTiles(layer) {
  const tiles = new Map()
  let file, level
  return (clip, view) => {
    if (file !== clip || level !== view?.zoom) {
      layer.replaceChildren()
      tiles.clear()
      file = clip
      level = view?.zoom
    }
    if (!file || level === 1) return
    const start = view.left / view.span
    const first = Math.min(level - 1, Math.floor(start))
    const last = Math.min(level - 1, Math.ceil(start))
    for (const [key, path] of tiles) if (key < first || key > last) {
      path.remove()
      tiles.delete(key)
    }
    const samples = clip.channels[0].length
    for (let index = first; index <= last; index++) {
      if (!tiles.has(index)) {
        const from = Math.floor(index * samples / level), to = Math.ceil((index + 1) * samples / level)
        const channels = clip.channels.map(data => data.subarray(from, to))
        tiles.set(index, make(layer, 'path', { d: waveform({ channels }) }))
      }
      tiles.get(index).setAttribute('transform', 'translate(' + (index - start) * waveWidth + ' 0)')
    }
  }
}

function handle(layer, point) {
  const marker = point.address
  const group = make(layer, 'g', { 'data-backing-wave': marker ? 'marker' : point.key,
    'data-backing-key': point.key, role: 'slider', 'aria-label': point.label, 'aria-orientation': 'horizontal' })
  if (marker) {
    group.setAttribute('data-backing-bar', marker.bar)
    group.setAttribute('data-backing-position', marker.position ?? 0)
  }
  const title = make(group, 'title', {})
  const hit = make(group, 'rect', { width: gripWidth, height: gripHeight, y: marker ? 0 : height - gripHeight })
  const pin = marker ? 'M-11 1H11V12L0 22L-11 12Z' : 'M0 42L18 50V63H0Z'
  make(group, 'path', { d: pin, transform: point.key === 'out' ? 'scale(-1 1)' : 'scale(1)' })
  function show(view, current, active) {
    const { seconds, low, high, label } = current
    // The first bar may precede the recording. Pin its handle to zero
    // without changing the signed offset shown to the musician.
    const at = Math.max(0, seconds)
    const visible = inWindow(view, at)
    group.setAttribute('visibility', visible ? 'visible' : 'hidden')
    group.setAttribute('tabindex', visible ? '0' : '-1')
    group.setAttribute('aria-hidden', String(!visible))
    group.classList.toggle('is-selected', active)
    group.setAttribute('aria-valuenow', seconds)
    group.setAttribute('aria-valuetext', time(seconds))
    group.setAttribute('aria-valuemin', Number.isFinite(low) ? low : Math.min(-view.duration, seconds))
    group.setAttribute('aria-valuemax', high)
    title.textContent = label + ' · ' + time(seconds)
    if (!visible) return
    const x = column(view, at)
    // A negative first marker and the following marker at file time zero
    // must both remain reachable even when they share the same column.
    const signed = seconds < 0
    const band = (height - gripHeight * 2) / gripHeight
    group.setAttribute('transform', signed ? 'translate(0 ' + gripHeight + ') scale(1 ' + band + ')' : 'translate(' + x + ' 0)')
    const offset = clamp(-gripWidth / 2, -x, waveWidth - gripWidth - x)
    // Adjacent grips share the gap halfway. In a short trim this keeps
    // the end grip from intercepting a press on the start grip.
    const left = low > 0 ? Math.max(offset, (column(view, low) - x) / 2) : offset
    const right = !signed && high < view.duration
      ? Math.min(offset + gripWidth, (column(view, high) - x) / 2) : offset + gripWidth
    hit.setAttribute('x', left)
    hit.setAttribute('width', Math.max(1, right - left))
  }
  return { group, show }
}

export function waveView(wave) {
  const part = key => wave.querySelector('[data-backing=' + key + ']')
  const cursor = part('cursor'), marks = part('marks'), peaks = part('peaks')
  const role = wave.getAttribute('role'), tab = wave.getAttribute('tabindex')
  const transform = marks.getAttribute('transform'), visibility = peaks.getAttribute('visibility')
  const controls = wave.ownerDocument.createElement('div')
  controls.className = 'ms-backing-wave-tools'
  controls.innerHTML = `
    <button type="button" data-backing-wave="zoomOut" aria-label="파형 축소">−</button>
    <button type="button" data-backing-wave="zoomIn" aria-label="파형 확대">+</button>
    <button type="button" data-backing-wave="fit">전체</button>
    <output data-backing-wave="extent"></output>
    <input data-backing-wave="scroll" aria-label="파형에서 보이는 구간의 시작" type="range" min="0" step="any">
    <output data-backing-wave="readout" aria-live="polite"></output>
    <span>위쪽은 동기화점, 아래쪽은 반주 양 끝입니다. 화살표로 0.001초, Shift와 함께 0.1초씩 옮깁니다.
      Alt와 휠로 확대하고 빈 곳을 끌어 이동하세요.</span>`
  const ui = Object.fromEntries(Array.from(controls.querySelectorAll('[data-backing-wave]'),
    node => [node.dataset.backingWave, node]))
  wave.after(controls)
  wave.classList.add('ms-backing-wave')
  wave.setAttribute('role', 'group')
  const layer = make(wave, 'g', { 'data-backing-wave': 'envelope' })
  wave.insertBefore(layer, marks)
  const tiles = detailTiles(make(layer, 'g', { 'data-backing-wave': 'detail' }))
  const before = make(layer, 'rect', { x: 0, y: 0, height })
  const after = make(layer, 'rect', { y: 0, height })
  const edge = () => make(layer, 'line', { 'data-backing-wave': 'edge', y1: gripHeight, y2: height })
  const edges = { in: edge(), out: edge() }
  const overlay = make(wave, 'g', { 'data-backing-wave': 'handles' })
  const indicator = make(overlay, 'line', { 'data-backing-wave': 'caret', y1: 0, y2: height })
  const grips = new Map()
  let active

  function shade(view, { key, seconds }) {
    const x = clamp(column(view, seconds), 0, waveWidth)
    line(edges[key], view, seconds)
    if (key === 'in') before.setAttribute('width', x)
    else {
      after.setAttribute('x', x)
      after.setAttribute('width', waveWidth - x)
    }
  }

  function preview(view, point) {
    const { key, seconds } = point
    if (key === 'in' || key === 'out') shade(view, point)
    if (active !== grips.get(key)) active?.group.classList.remove('is-selected')
    active = grips.get(key)
    active?.show(view, point, true)
    line(indicator, view, Math.max(0, seconds))
    ui.readout.value = point.label + ' · ' + time(seconds)
  }

  function draw(clip, view, points, current) {
    active = null
    controls.hidden = !view
    wave.setAttribute('tabindex', view ? '0' : '-1')
    const zoomed = view && view.zoom > 1
    restore(peaks, 'visibility', zoomed ? 'hidden' : visibility)
    restore(marks, 'transform', zoomed ? 'translate(' + column(view, 0) + ' 0) scale(' + view.zoom + ' 1)' : transform)
    tiles(clip, view)
    for (const [key, grip] of grips) if (!points?.has(key)) {
      grip.group.remove()
      grips.delete(key)
    }
    layer.setAttribute('visibility', view ? 'visible' : 'hidden')
    line(indicator, view, null)
    ui.readout.value = ''
    if (!view) return
    ui.zoomOut.disabled = ui.fit.disabled = !zoomed
    ui.zoomIn.disabled = view.zoom >= view.maxZoom
    ui.scroll.hidden = !zoomed
    ui.scroll.max = String(view.duration - view.span)
    ui.scroll.value = String(view.left)
    const interval = time(view.left) + ' – ' + time(view.right)
    ui.extent.value = view.zoom + '× · ' + interval
    ui.scroll.setAttribute('aria-valuetext', interval)
    for (const [key, point] of points) {
      if (!grips.has(key)) grips.set(key, handle(overlay, point))
      grips.get(key).show(view, point, false)
    }
    shade(view, points.get('in'))
    shade(view, points.get('out'))
    if (current) preview(view, current)
  }

  function destroy() {
    draw(null, null)
    wave.classList.remove('ms-backing-wave')
    restore(wave, 'role', role)
    restore(wave, 'tabindex', tab)
    layer.remove()
    overlay.remove()
    controls.remove()
  }
  return { ui, draw, preview, position: (view, seconds) => line(cursor, view, seconds), destroy }
}
