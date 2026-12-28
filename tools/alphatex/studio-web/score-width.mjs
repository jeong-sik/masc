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
