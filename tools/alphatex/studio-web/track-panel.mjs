// The same track list sits below a score and above the piano roll. Match
// the direction of the grip to its edge. The list scrolls independently.
export function trackPanel(ui, { list, repaint }) {
  const { tracks, toggleTracks: toggle, trackSize: grip, document: area } = ui
  tracks.id = 'ms-tracks-' + crypto.randomUUID()
  for (const control of [toggle, grip]) control.setAttribute('aria-controls', tracks.id)
  const direction = () => area.classList.contains('is-scoring') ? -1 : 1
  let drag, requested, offset = 0
  let gripWasVisible = false, restoring = false
  function sizes() {
    const row = tracks.querySelector('.ms-track-row')?.offsetHeight ?? 0
    return { row, limit: Math.max(row, Math.min(tracks.scrollHeight, Math.round(area.clientHeight / 2))) }
  }
  function layout() {
    if (tracks.hidden) return
    const { row, limit } = sizes()
    grip.hidden = !row || limit <= row
    if (grip.hidden) return
    const height = tracks.clientHeight
    grip.setAttribute('aria-valuemin', String(row))
    grip.setAttribute('aria-valuemax', String(limit))
    grip.setAttribute('aria-valuenow', String(Math.min(limit, height)))
    grip.setAttribute('aria-valuetext', '트랙 ' + Math.floor(height / row) + '개 표시')
  }
  function size(height) {
    requested = height
    // Let CSS cap the list before resize notifications. Changing its height
    // in the observer would resize the very box being reported.
    if (height === undefined) tracks.style.removeProperty('max-height')
    else tracks.style.maxHeight = 'min(' + Math.max(0, height) + 'px, 50cqh)'
    layout()
  }
  grip.onpointerdown = event => {
    if (event.button !== 0 || drag) return
    drag = { id: event.pointerId, from: event.clientY, height: tracks.clientHeight, requested }
    grip.setPointerCapture(event.pointerId)
  }
  grip.onpointermove = event => {
    if (drag?.id === event.pointerId) size(drag.height + direction() * (event.clientY - drag.from))
  }
  grip.onpointerup = grip.onlostpointercapture = event => {
    if (drag?.id === event.pointerId) drag = null
  }
  grip.onpointercancel = event => {
    if (drag?.id !== event.pointerId) return
    size(drag.requested)
    drag = null
  }
  grip.ondblclick = () => size(undefined)
  grip.onkeydown = event => {
    const { row, limit } = sizes()
    switch (event.key) {
      case 'ArrowUp': size(tracks.clientHeight - direction() * row); break
      case 'ArrowDown': size(tracks.clientHeight + direction() * row); break
      case 'Home': size(row); break
      case 'End': size(limit); break
      case 'Enter': size(undefined); break
      default: return
    }
    event.preventDefault()
  }
  function expand(open) {
    if (!open) {
      // A second collapse can precede the resize that restores the first.
      if (!restoring) offset = tracks.scrollTop
      gripWasVisible = !grip.hidden
      observer.unobserve(tracks)
    }
    restoring = open
    tracks.hidden = !open
    grip.hidden = !open || !gripWasVisible
    toggle.setAttribute('aria-expanded', String(open))
    toggle.title = open ? '트랙 목록 접기' : '트랙 목록 펼치기'
    // A close and reopen in one frame can end at the original dimensions.
    // A new observation still delivers the size for that open.
    if (open) observer.observe(tracks)
  }
  toggle.onclick = () => expand(tracks.hidden)
  function showAddedTrack() {
    // In score view the list itself can also be below the visible editor.
    tracks.querySelector('.ms-track-row.is-selected')?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }
  // The track list and grip both change the space left for the score.
  // Wait for layout before restoring scroll and drawing the canvases.
  let ticket=null
  function settle() {
    if(window.__studioResize!=='defer')return receive()
    if(ticket!==null)return
    ticket=requestAnimationFrame(()=>{ticket=null;receive()})
  }
  const observer=new ResizeObserver(settle)
  function receive() {
    layout()
    if (!restoring || !tracks.clientHeight) return
    restoring = false
    if (offset === null) showAddedTrack()
    else tracks.scrollTop = offset
    repaint()
  }
  observer.observe(area)
  observer.observe(tracks)
  // At the height cap, adding a row changes the grip's available range
  // without resizing the scrollport. Watch the content as well.
  observer.observe(list)
  return {
    reset() {
      offset = 0
      tracks.scrollTop = 0
    },
    revealLast() {
      if (tracks.hidden) expand(true)
      // A new part takes precedence over the saved offset. The list may
      // get shorter before the observer restores its scroll position.
      if (restoring) offset = null
      else showAddedTrack()
    },
    close() { observer.disconnect(); if(ticket!==null)cancelAnimationFrame(ticket) },
  }
}
