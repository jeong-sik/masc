// Replacing the score can change its height and add or remove a scrollbar.
// Finish delivering size notifications before writing any new SVG. A theme
// change or an edit can already have painted the latest width in this frame.
export function watchScoreWidth(host, paintedWidth, repaint, onHeightChange) {
  let frame = null
  let height = host.clientHeight
  function changed() {
    const width = host.clientWidth
    return width > 0 && width !== paintedWidth()
  }
  const observer = new ResizeObserver(() => {
    if (frame !== null || (!changed() && (!onHeightChange || height === host.clientHeight))) return
    frame = requestAnimationFrame(() => {
      frame = null
      if (!host.isConnected || !host.clientWidth) return
      const previous = height
      height = host.clientHeight
      if (changed()) repaint()
      else if (previous !== height) onHeightChange?.()
    })
  })
  observer.observe(host)
  return () => {
    observer.disconnect()
    if (frame !== null) cancelAnimationFrame(frame)
  }
}

// The original keeps each engraved system when the editor covers it.
// Don't make the browser lay out the entire score again on every return.
export function originalViewport(host) {
  let away = []
  const resize = new ResizeObserver(reveal)
  function clear() {
    // A detached original can be shown again from the beginning.
    for (const { node } of away) node.removeAttribute('data-distant')
    away = []
    resize.disconnect()
    host.removeEventListener('scroll', reveal)
  }
  // Read the viewport once, before changing any of the SVGs. Leave a
  // screen of notation ready on either side, including horizontal TAB.
  function distant() {
    const { scrollLeft: x, scrollTop: y, clientWidth: w, clientHeight: h } = host
    return part => part.right < x - w || part.left > x + 2 * w || part.bottom < y - h || part.top > y + 2 * h
  }
  function reveal() {
    if (host.hidden || !away.length) return
    const outside = distant()
    away = away.filter(part => {
      if (part.node.parentNode !== host) return false
      if (outside(part)) return true
      part.node.removeAttribute('data-distant')
      return false
    })
    if (!away.length) clear()
  }
  function leave() {
    if (host.hidden) return
    const parts = Array.from(host.querySelectorAll(':scope > svg'), node => {
      const left = parseFloat(node.style.left), top = parseFloat(node.style.top)
      return { node, left, top, right: left + parseFloat(node.getAttribute('width')),
        bottom: top + parseFloat(node.getAttribute('height')) }
    })
    if (!parts.length) return
    // These absolutely positioned systems determine the scroll extent.
    // The widest and lowest are not necessarily the last in DOM order.
    const right = parts.reduce((a, b) => a.right >= b.right ? a : b)
    const bottom = parts.reduce((a, b) => a.bottom > b.bottom ? a : b)
    const outside = distant()
    away = parts.filter(part => {
      const hide = part !== right && part !== bottom && outside(part)
      part.node.toggleAttribute('data-distant', hide)
      return hide
    })
    if (!away.length) return clear()
    resize.observe(host)
    host.addEventListener('scroll', reveal, { passive: true })
  }
  return { leave, clear }
}
