const barsPerSecond = 12
const bound = (n, count) => Math.min(count - 1, Math.max(0, n))

export function overviewGesture(scroll, grid, { state, ready, choose, returnToScore, clear, fail }, signal) {
  const view = scroll.ownerDocument.defaultView
  const options = { signal }
  let drag, frame, suppressClick = false
  function cell(target) {
    const node = target.closest?.('[data-overview=bar],[data-overview=cell]')
    return node && scroll.contains(node) ? node : null
  }
  function address(node, extend) {
    const { pos } = state()
    const bar = Number(node.dataset.bar)
    return { track: Number(node.dataset.track ?? pos.track), bar, anchor: extend && pos.selected !== false ? pos.anchor ?? pos.bar : bar }
  }
  const finalBar = () => state().current.score.masterBars.length - 1
  const all = track => ({ track, anchor: 0, bar: finalBar() })

  function cancel(blockClick = true) {
    if (!drag) return
    if (blockClick) suppressClick = true
    const { id, moved } = drag
    drag = undefined
    if (frame !== undefined) view.cancelAnimationFrame(frame)
    frame = undefined
    if (scroll.hasPointerCapture?.(id)) scroll.releasePointerCapture(id)
    if (moved) grid.preview(undefined)
  }
  function preview(bar) {
    drag.end = bar
    grid.preview({ track: drag.track, anchor: drag.anchor, bar })
  }
  function advance(now) {
    frame = undefined
    if (!drag?.direction) return
    if (!ready()) return cancel()
    const next = bound(drag.end + drag.direction, finalBar() + 1)
    if (next === drag.end) return
    if (now >= drag.next) {
      preview(next)
      drag.next = now + 1000 / barsPerSecond
    }
    frame = view.requestAnimationFrame(advance)
  }

  scroll.addEventListener('pointerdown', event => {
    if (drag || !event.isPrimary || event.button !== 0 || !ready()) return
    suppressClick = false
    const start = cell(event.target)
    // Leave the number row free for horizontal scrolling on a touch screen.
    if (!start || event.pointerType === 'touch' && start.dataset.overview === 'bar') return
    drag = { ...address(start, event.shiftKey), id: event.pointerId, moved: false, next: 0 }
  }, options)

  // Capture only after leaving the first cell. Native clicks, including
  // triple clicks, then keep the original cell and click count.
  function move(event) {
    if (!drag || event.pointerId !== drag.id) return
    if (!ready()) return cancel()
    // Touch pointers implicitly capture their original cell.
    const over = event.pointerType === 'touch' && scroll.clientWidth ? null : cell(event.target)
    const { bar, direction } = over ? { bar: Number(over.dataset.bar), direction: 0 } : grid.point(event.clientX)
    if (!drag.moved) {
      if (bar === drag.bar && !direction) return
      try { scroll.setPointerCapture?.(drag.id) }
      catch (error) {
        if (error.name !== 'NotFoundError') { cancel(); fail(error); return }
      }
      drag.moved = true
      suppressClick = true
    }
    if (bar !== drag.end) preview(bar)
    drag.direction = direction
    if (direction && frame === undefined && view.requestAnimationFrame) frame = view.requestAnimationFrame(advance)
  }
  view.addEventListener('pointermove', move, options)
  view.addEventListener('pointerup', event => {
    if (!drag || event.pointerId !== drag.id) return
    if (cell(event.target) || event.target === scroll && !drag.direction) move(event)
    if (!drag) return
    const { track, anchor, moved, end } = drag
    cancel(false)
    if (moved && ready()) choose({ track, anchor, bar: end })
  }, options)
  for (const type of ['pointercancel', 'lostpointercapture']) {
    view.addEventListener(type, event => {
      if (type === 'lostpointercapture' && event.target !== scroll) return
      if (drag?.id === event.pointerId) cancel()
    }, options)
  }
  view.addEventListener('blur', cancel, options)
  scroll.addEventListener('click', event => {
    const hit = cell(event.target)
    if (!ready() || suppressClick && event.detail) return
    if (!hit) {
      const background = event.target === scroll || event.target.dataset.overview === 'sheet'
      if (background && event.offsetX < event.target.clientWidth && event.offsetY < event.target.clientHeight) clear()
      return
    }
    const where = address(hit, event.shiftKey)
    choose(event.detail === 3 ? all(where.track) : where)
  }, options)

  // Some browsers keep focus on the score during a mouse drag. Cancel the
  // gesture before the parent dialog interprets Escape as a close request.
  view.addEventListener('keydown', event => {
    if (event.key !== 'Escape' || !drag) return
    event.preventDefault()
    event.stopPropagation()
    cancel()
  }, { signal, capture: true })
  scroll.addEventListener('keydown', event => {
    if (event.isComposing || event.altKey || !ready()) return
    const hit = cell(event.target)
    if (!hit) return
    const where = address(hit, event.shiftKey)
    const { pos } = state()
    if (event.key === 'Enter' && pos.selected !== false && where.track === pos.track && where.bar === pos.bar) {
      event.preventDefault()
      event.stopPropagation()
      returnToScore()
      return
    }
    const control = event.metaKey || event.ctrlKey
    const whole = control && event.key.toLowerCase() === 'a'
    const tracks = state().current.score.tracks.length
    let jump = false
    if (!whole) {
      switch (event.key) {
        case 'ArrowRight': where.bar++; break
        case 'ArrowLeft': where.bar--; break
        case 'ArrowDown': where.track++; break
        case 'ArrowUp': where.track--; break
        case 'PageUp': where.bar -= grid.page(); break
        case 'PageDown': where.bar += grid.page(); break
        case 'Home': where.bar = 0; if (control) where.track = 0; break
        case 'End': where.bar = finalBar(); if (control) where.track = tracks - 1; break
        case 'Enter': case ' ': jump = true; break
        default: return
      }
      where.bar = bound(where.bar, finalBar() + 1)
      where.track = bound(where.track, tracks)
      if (!event.shiftKey) where.anchor = where.bar
    }
    event.preventDefault()
    event.stopPropagation()
    if (choose(whole ? all(where.track) : where, !jump) && !jump) grid.focusCell()
  }, options)
  return cancel
}
