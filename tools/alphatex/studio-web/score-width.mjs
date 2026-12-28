// Replacing the score can change its height and add or remove a scrollbar.
// Finish delivering size notifications before writing any new SVG. A theme
// change or an edit can already have painted the latest width in this frame.
export function watchScoreWidth(host, paintedWidth, repaint) {
  let frame = null
  function changed() {
    const width = host.clientWidth
    return width > 0 && width !== paintedWidth()
  }
  const observer = new ResizeObserver(() => {
    if (frame !== null || !changed()) return
    frame = requestAnimationFrame(() => {
      frame = null
      if (host.isConnected && changed()) repaint()
    })
  })
  observer.observe(host)
  return () => {
    observer.disconnect()
    if (frame !== null) cancelAnimationFrame(frame)
  }
}
