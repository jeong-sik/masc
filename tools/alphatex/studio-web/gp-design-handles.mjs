const minimumSpace = 24
const alignment = 5
const largeStep = 10
const smallStep = 1
const labelClearance = 52
const px = value => value + 'px'
const clamp = (value, min, max) => Math.max(min, Math.min(max, value))
const positive = value => Number.isFinite(value) && value > 0

// The renderer distributes only the space between the fixed glyphs at
// either end of each bar. Several voices share one interval. The staff
// requiring the most fixed space determines the width of the column.
function measure(bars, beats, weights) {
  const columns = new Map()
  for (const [bar, box] of bars) {
    const weight = weights[bar]
    if (!positive(weight) || !positive(box.w) || !positive(box.h) ||
        !Number.isFinite(box.x) || !Number.isFinite(box.y)) continue
    columns.set(bar, { bar, box, weight, spans: new Map() })
  }
  for (const { beat, barBounds, realBounds } of beats) {
    const master = barBounds?.masterBarBounds
    const column = columns.get(master?.index ?? barBounds?.bar?.index ?? beat?.voice?.bar?.index)
    if (!column) continue
    column.system ??= master?.staffSystemBounds
    column.first ??= master?.isFirstOfLine
    if (!positive(realBounds?.w) || !Number.isFinite(realBounds.x)) continue
    const x = Math.max(column.box.x, realBounds.x)
    const end = Math.min(column.box.x + column.box.w, realBounds.x + realBounds.w)
    if (end <= x) continue
    const span = column.spans.get(barBounds)
    if (!span) column.spans.set(barBounds, { x, end })
    else {
      span.x = Math.min(span.x, x)
      span.end = Math.max(span.end, end)
    }
  }
  for (const column of columns.values()) {
    for (const { x, end } of column.spans.values())
      column.space = Math.min(column.space ?? Infinity, end - x)
  }
  return [...columns.values()].sort((a, b) => a.bar - b.bar)
}

function sameLine(a, b) {
  if (!a || b.first || a.bar + 1 !== b.bar) return false
  if (a.system && b.system) {
    if (a.system === b.system) return true
    if (!Number.isInteger(a.system.index) || a.system.index !== b.system.index) return false
  }
  return Math.abs(a.box.y - b.box.y) < 1 && Math.abs(a.box.h - b.box.h) < 1
}

function boundary(a, b) {
  const total = a.weight + b.weight
  const measured = (a.space ? a.weight : 0) + (b.space ? b.weight : 0)
  // A blank measure may have no beat bounds. The other measure still
  // gives the same number of pixels per unit of displayScale.
  const perUnit = measured ? ((a.space ?? 0) + (b.space ?? 0)) / measured : (a.box.w + b.box.w) / total
  const scale = Math.min(perUnit, a.box.w / a.weight, b.box.w / b.weight)
  if (!positive(scale) || !positive(total)) return
  const min = Math.min(minimumSpace, scale * total / 3)
  return {
    bar: a.bar, x: b.box.x, y: a.box.y, h: a.box.h, left: a.box.w, right: b.box.w,
    weight: a.weight, scale, total,
    low: Math.min(0, min - scale * a.weight), high: Math.max(0, scale * b.weight - min),
  }
}

function position({ node, x, left, right, bar }, delta) {
  const width = Math.round(left + delta)
  const label = (bar + 1) + '마디 ' + width + 'px · ' + (bar + 2) + '마디 ' + Math.round(right - delta) + 'px'
  node.style.left = px(x + delta)
  node.setAttribute('aria-valuenow', String(width))
  node.setAttribute('aria-valuetext', label)
  return label
}

// Touch selection on the score is decided at pointerup. If Escape, loss of
// capture or a redraw returns the finger to the score, consume that release.
function trackTouch(host, node, id, cancel) {
  const events = new host.ownerDocument.defaultView.AbortController()
  const options = { signal: events.signal, capture: true }
  host.addEventListener('pointerdown', event => {
    if (event.isPrimary) events.abort()
  }, options)
  for (const type of ['pointerup', 'pointercancel']) host.addEventListener(type, event => {
    if (event.pointerId !== id) return
    events.abort()
    if (node.contains(event.target)) return
    event.stopImmediatePropagation()
    cancel()
  }, options)
}

export function designHandles(host, bars, beats, weights, save) {
  host.querySelector(':scope > .ms-gp-boundaries')?.remove()
  const document = host.ownerDocument
  const layer = document.createElement('div')
  layer.className = 'ms-gp-boundaries'
  const handles = new Map(), lines = []
  let previous, line
  for (const column of measure(bars, beats, weights)) {
    if (!sameLine(previous, column)) {
      line = []
      lines.push(line)
    } else {
      const pair = boundary(previous, column)
      if (pair) {
        const node = document.createElement('span')
        node.dataset.gpBoundary = String(pair.bar)
        node.setAttribute('role', 'slider')
        node.setAttribute('aria-orientation', 'horizontal')
        node.setAttribute('aria-label', (pair.bar + 1) + '마디와 ' + (pair.bar + 2) + '마디 사이의 경계')
        node.setAttribute('aria-valuemin', String(Math.round(pair.left + pair.low)))
        node.setAttribute('aria-valuemax', String(Math.round(pair.left + pair.high)))
        node.title = '끌거나 좌우 키로 마디 폭 조절 · Shift로 크게 이동 · Alt로 정렬 해제'
        node.tabIndex = 0
        node.style.top = px(pair.y)
        node.style.setProperty('--gp-bar-height', px(pair.h))
        const handle = { ...pair, node, row: lines.length - 1 }
        position(handle, 0)
        line.push(handle)
        handles.set(node, handle)
        layer.append(node)
      }
    }
    previous = column
  }
  if (!handles.size) return
  const guide = document.createElement('span'), label = document.createElement('span')
  guide.dataset.gpWidthGuide = ''
  label.dataset.gpWidthLabel = ''
  guide.hidden = label.hidden = true
  guide.setAttribute('aria-hidden', 'true')
  label.setAttribute('aria-hidden', 'true')
  layer.append(guide, label)
  host.append(layer)

  let drag
  function commit(handle, delta) {
    if (!delta || layer.parentNode !== host) return
    const { bar, total, weight, scale, node } = handle
    const left = weight + delta / scale, right = total - left
    if (left === weight || !positive(left) || !positive(right)) return
    const focused = document.activeElement === node
    const { scrollLeft, scrollTop } = host
    save([{ bar, weight: left }, { bar: bar + 1, weight: right }])
    // A saved GP is immediately reopened. Its markers belong to a new
    // surface, but the musician can continue adjusting the same boundary.
    if (focused) {
      const next = host.querySelector('[data-gp-boundary="' + bar + '"]')
      if (!next) return
      host.scrollLeft = scrollLeft
      host.scrollTop = scrollTop
      next.focus({ preventScroll: true })
    }
  }
  function preview(event) {
    const { handle, start, nearby } = drag
    let delta = clamp(event.clientX + host.scrollLeft - start, handle.low, handle.high)
    let aligned
    if (delta && !event.altKey) {
      let distance = alignment
      for (const other of nearby) {
        const offset = other.x - handle.x, gap = Math.abs(offset - delta)
        if (offset < handle.low || offset > handle.high || offset * delta < 0 || gap > distance) continue
        aligned = other
        distance = gap
      }
      if (aligned) delta = aligned.x - handle.x
    }
    drag.delta = delta
    const x = handle.x + delta
    guide.dataset.gpWidthGuide = aligned ? 'aligned' : 'free'
    guide.style.left = px(x)
    label.textContent = position(handle, delta)
    guide.hidden = label.hidden = false
    const edge = Math.min(label.offsetWidth, host.clientWidth) / 2
    label.style.left = px(clamp(x, host.scrollLeft + edge, host.scrollLeft + host.clientWidth - edge))
    label.style.top = px(handle.y)
    label.toggleAttribute('data-below', handle.y - host.scrollTop < labelClearance)
  }
  function finish(write) {
    if (!drag) return
    const { handle, id, delta } = drag
    drag = null
    const { node } = handle
    if (node.hasPointerCapture?.(id)) node.releasePointerCapture(id)
    delete node.dataset.dragging
    guide.hidden = label.hidden = true
    position(handle, 0)
    if (write) commit(handle, delta)
  }
  layer.addEventListener('pointerdown', event => {
    event.stopPropagation()
    const handle = handles.get(event.target)
    if (!handle || drag || event.button !== 0 || event.isPrimary === false) return
    event.preventDefault()
    const { node, row } = handle
    node.focus({ preventScroll: true })
    if (event.pointerType === 'touch') trackTouch(host, node, event.pointerId, () => finish(false))
    try { node.setPointerCapture?.(event.pointerId) }
    catch (error) {
      if (error.name === 'NotFoundError') return
      throw error
    }
    const nearby = [...(lines[row - 1] ?? []), ...(lines[row + 1] ?? [])]
    const top = Math.min(handle.y, ...nearby.map(other => other.y))
    const bottom = Math.max(handle.y + handle.h, ...nearby.map(other => other.y + other.h))
    guide.style.top = px(top)
    guide.style.height = px(bottom - top)
    drag = { handle, id: event.pointerId, start: event.clientX + host.scrollLeft, nearby }
    node.dataset.dragging = 'true'
    preview(event)
  })
  layer.addEventListener('pointermove', event => {
    event.stopPropagation()
    if (drag?.id === event.pointerId) preview(event)
  })
  layer.addEventListener('pointerup', event => {
    event.stopPropagation()
    if (drag?.id !== event.pointerId) return
    event.preventDefault()
    preview(event)
    finish(true)
  })
  for (const type of ['pointercancel', 'lostpointercapture']) layer.addEventListener(type, event => {
    event.stopPropagation()
    if (drag?.id === event.pointerId) finish(false)
  })
  layer.addEventListener('focusout', () => finish(false))
  layer.onclick = layer.ondblclick = event => event.stopPropagation()
  layer.onkeydown = event => {
    const handle = handles.get(event.target)
    if (drag && event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      finish(false)
      return
    }
    if (!handle || event.isComposing || event.altKey || event.metaKey || event.ctrlKey) return
    const step = event.shiftKey ? largeStep : smallStep
    let delta
    switch (event.key) {
      case 'ArrowLeft': delta = -step; break
      case 'ArrowRight': delta = step; break
      case 'Home': delta = handle.low; break
      case 'End': delta = handle.high; break
      default: return
    }
    event.preventDefault()
    event.stopPropagation()
    if (!drag) commit(handle, clamp(delta, handle.low, handle.high))
  }
}
