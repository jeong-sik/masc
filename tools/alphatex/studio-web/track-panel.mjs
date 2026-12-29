import { updateControl, writeLabel } from './studio-labels.mjs'

// Keep a native track selector in the editing toolbar even when the list
// is collapsed. Pitch or volume changes should leave its menu intact.
export function trackChoice({ trackChoice: menu, trackName }, choose) {
  let options = [], current
  menu.onchange = () => {
    const id = menu.value
    if (id !== current && !menu.disabled && options.some(t => t.id === id)) choose(id)
    if (menu.value !== current) menu.value = current
  }
  return (tracks, selected, busy) => {
    const several = tracks.length > 1
    updateControl(menu, { hidden: !several, disabled: busy })
    updateControl(trackName, { hidden: several })
    writeLabel(trackName, selected?.name ?? '')
    current = selected?.id ?? ''
    if (options.length !== tracks.length || tracks.some(({ id, name }, i) => options[i].id !== id || options[i].name !== name)) {
      options = tracks.map(({ id, name }) => ({ id, name }))
      menu.replaceChildren(...options.map(({ name, id }, i) => new Option(name + ' · ' + String(i + 1).padStart(2, '0'), id)))
    }
    if (menu.value !== current) menu.value = current
  }
}

// The same track list sits below a score and above the piano roll. Match
// the direction of the grip to its edge. The list scrolls independently.
export function trackPanel(ui, { list, repaint }) {
  const { tracks, toggleTracks: toggle, trackSize: grip, document: area } = ui
  tracks.id = 'ms-tracks-' + crypto.randomUUID()
  for (const control of [toggle, grip]) control.setAttribute('aria-controls', tracks.id)
  const direction = () => area.classList.contains('is-scoring') ? -1 : 1
  let drag, requested, offset = 0
  let multiple = false, gripWasVisible = false, restoring = false
  function sizes() {
    const row = tracks.querySelector('.ms-track-row')?.offsetHeight ?? 0
    return { row, limit: Math.max(row, Math.min(tracks.scrollHeight, Math.round(area.clientHeight / 2))) }
  }
  function layout() {
    if (tracks.hidden || !multiple) return
    const { row, limit } = sizes()
    if (!row) return
    if (limit <= row) {
      grip.hidden = true
      return
    }
    const height = tracks.clientHeight
    grip.hidden = false
    grip.setAttribute('aria-valuemin', String(row))
    grip.setAttribute('aria-valuemax', String(limit))
    grip.setAttribute('aria-valuenow', String(Math.min(limit, height)))
    grip.setAttribute('aria-valuetext', '트랙 ' + Math.floor(height / row) + '개 표시')
  }
  function size(height) {
    requested = height
    area.classList.toggle('has-track-height', height !== undefined)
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
  // A choice in the toolbar must not scroll the editor away, especially
  // with the list at the other end of the page below a score.
  function scrollToChoice() {
    const row = tracks.querySelector('.ms-track-row.is-selected')
    if (!row) return
    const top = row.getBoundingClientRect().top - tracks.getBoundingClientRect().top
    const bottom = top + row.offsetHeight - tracks.clientHeight
    if (top < 0) tracks.scrollTop += top
    else if (bottom > 0) tracks.scrollTop += bottom
  }
  // A grip appearing or disappearing changes the score's height. The
  // score and the track list can have observers at the same depth.
  // Finish resize delivery before changing the space left to the score.
  let frame = null
  const observer = new ResizeObserver(() => {
    if (frame === null && multiple && !tracks.hidden) {
      frame = requestAnimationFrame(() => {
        frame = null
        layout()
      })
    }
    // Restore the list before its first visible paint, including a
    // rapid collapse and reopen when the final size hasn't changed.
    if (!restoring || !tracks.clientHeight) return
    restoring = false
    if (typeof offset === 'function') offset()
    else tracks.scrollTop = offset
    repaint()
  })
  observer.observe(area)
  observer.observe(tracks)
  // At the height cap, adding a row changes the grip's available range
  // without resizing the scrollport. Watch the content as well.
  observer.observe(list)
  return {
    // The first paint of a new project should already have the right
    // row for the grip. Counting tracks doesn't require a layout read.
    setTrackCount(count) {
      const several = count > 1
      if (several === multiple) return
      multiple = several
      gripWasVisible = multiple
      grip.hidden = tracks.hidden || !multiple
    },
    reset() {
      offset = 0
      tracks.scrollTop = 0
    },
    followChoice() {
      if (tracks.hidden || restoring) offset = scrollToChoice
      else scrollToChoice()
    },
    revealLast() {
      if (tracks.hidden) expand(true)
      // A new part takes precedence over the saved offset. The list may
      // get shorter before the observer restores its scroll position.
      if (restoring) offset = showAddedTrack
      else showAddedTrack()
    },
    close() {
      observer.disconnect()
      if (frame !== null) cancelAnimationFrame(frame)
    },
  }
}
