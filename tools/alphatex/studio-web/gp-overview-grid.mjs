import { isBeatRange } from './gp-beat-selection.mjs'
import { selectedBars } from './gp-selection.mjs'

// One source for the CSS dimensions, pointer coordinates and scroll window.
const desktopStep = 32
const bound = (n, length) => Math.max(0, Math.min(n, length - 1))
const sourceDistance = { 1: 1, 2: 2, 3: 2 } // alphaTab SimileMark

// A single repeat echoes one bar back. Both halves of a double repeat
// echo two bars back. Follow chains without recursing on a long score.
function playedBar(staff, index) {
  let bar = staff.bars[index]
  while (bar?.simileMark) {
    const back = sourceDistance[bar.simileMark]
    if (!back || index < back) break
    index -= back
    bar = staff.bars[index]
  }
  return bar
}

function cell(document, score, track, index) {
  const node = document.createElement('div')
  node.tabIndex = -1
  node.style.setProperty('--column', index)
  node.dataset.bar = index
  node.setAttribute('aria-colindex', index + 2)
  const number = index + 1
  if (track) {
    const filled = track.staves.some(staff => playedBar(staff, index)?.isRestOnly === false)
    node.setAttribute('role', 'gridcell')
    node.dataset.overview = 'cell'
    node.dataset.track = track.index
    node.dataset.filled = filled
    node.title = (track.index + 1) + ' · ' + track.name + ' · ' + number + '마디 · ' + (filled ? '연주' : '쉼')
  } else {
    const section = score.masterBars[index].section
    node.setAttribute('role', 'columnheader')
    node.dataset.overview = 'bar'
    node.textContent = number
    node.title = [number + '마디', section?.marker, section?.text].filter(Boolean).join(' · ')
    if (section) node.dataset.section = 'true'
  }
  node.setAttribute('aria-label', node.title)
  return node
}

function row(label, index) {
  const node = label.ownerDocument.createElement('div')
  node.dataset.overview = index < 0 ? 'head' : 'row'
  node.setAttribute('role', 'row')
  node.setAttribute('aria-rowindex', index + 2)
  label.setAttribute('aria-colindex', '1')
  node.append(label)
  return { node, cells: new Map(), index, name: label.querySelector('[data-overview=name]') }
}

function paint(node, cursor, current, selected, playing) {
  const tabIndex = cursor && node.dataset.overview === 'cell' ? 0 : -1
  if (node.tabIndex !== tabIndex) node.tabIndex = tabIndex
  if (node.getAttribute('aria-selected') !== String(selected)) node.setAttribute('aria-selected', selected)
  if (node.hasAttribute('aria-current') !== current) {
    if (current) node.setAttribute('aria-current', 'true')
    else node.removeAttribute('aria-current')
  }
  if (node.hasAttribute('data-playing') !== playing) {
    if (playing) node.dataset.playing = 'true'
    else delete node.dataset.playing
  }
}

function reveal(offset, index, space, step) {
  const start = index * step
  if (start < offset) return start
  return Math.max(offset, start + step - Math.max(step, space))
}

// Keep each mixer available to Tab. Render only the visible rectangle of
// bars plus the keyboard focus and edit point, in order for screen readers.
export function overviewGrid(scroll, corner, strip, signal, follow) {
  const doc = scroll.ownerDocument, view = doc.defaultView
  const sheet = doc.createElement('div'), head = row(corner, -1)
  sheet.dataset.overview = 'sheet'
  let step = desktopStep
  scroll.style.setProperty('--step', step + 'px')
  sheet.setAttribute('role', 'grid')
  sheet.setAttribute('aria-multiselectable', 'true')
  sheet.setAttribute('aria-label', '트랙과 마디')
  sheet.setAttribute('aria-description', '방향키로 이동, Shift로 구간 선택, Enter로 악보에 돌아갑니다.')
  sheet.append(head.node)
  scroll.append(sheet)
  let current, pos, rows = [], preview, playing, rebuild = false
  let browsing = false, following = follow(), horizontal = 0, vertical = 0, painted
  function remember() {
    horizontal = scroll.scrollLeft
    vertical = scroll.scrollTop
  }
  function automatic() {
    if (scroll.scrollLeft !== horizontal || scroll.scrollTop !== vertical) browsing = true
    const enabled = follow()
    if (following !== enabled) {
      following = enabled
      browsing = false
      remember()
    }
    return enabled && !browsing
  }
  const width = () => (scroll.clientWidth || view.innerWidth) - corner.offsetWidth
  const height = () => (scroll.clientHeight || view.innerHeight) - step
  const visible = () => !signal.aborted && current && !scroll.parentElement.hidden
  // Take one reading before updating the score, toolbar and mixer. A cell
  // already in view needs neither a scroll write nor another layout.
  function viewport() {
    if (!visible() || rebuild) return
    return { x: scroll.scrollLeft, y: scroll.scrollTop, width: width(), height: height() }
  }
  function show(track, bar, area = viewport()) {
    if (!area) return
    const x = bar === undefined ? area.x : reveal(area.x, bar, area.width, step)
    const y = track === undefined ? area.y : reveal(area.y, track, area.height, step)
    if (x === area.x && y === area.y) {
      horizontal = x
      vertical = y
      return area
    }
    if (x !== area.x) scroll.scrollLeft = x
    if (y !== area.y) scroll.scrollTop = y
    // The browser can clamp either axis after a resize.
    remember()
    return { ...area, x: horizontal, y: vertical }
  }
  function draw(area = viewport()) {
    if (!visible()) return
    if (rebuild) return update(current, pos)
    const { score } = current
    const cursor = preview ?? pos
    const selected = cursor.selected !== false
    const { first, last } = selectedBars(cursor)
    const shared = first !== last && !isBeatRange(cursor)
    const left = Math.max(0, Math.floor(area.x / step) - 1)
    const right = Math.min(score.masterBars.length, Math.ceil((area.x + area.width) / step) + 1)
    const top = Math.floor(area.y / step) - 1
    const bottom = Math.ceil((area.y + area.height) / step) + 1
    const focused = doc.activeElement
    // Scroll events also arrive after our own reveals. Reuse the cells
    // while the viewport, focus and selection still describe the same grid.
    const frame = [score, cursor.track, selected, first, last, shared, pos.track, pos.bar,
      pos.selected !== false, playing, left, right, top, bottom, focused]
    if (painted && frame.every((value, i) => value === painted[i])) return
    painted = frame
    for (const { node, cells, index, name } of [head, ...rows]) {
      const header = index < 0, active = selected && index === cursor.track
      const shown = header || index >= top && index < bottom
      if (!header && node.dataset.current !== String(active)) {
        node.dataset.current = active
        name.setAttribute('aria-pressed', active)
      }
      if (!shown && !cells.size && index !== pos.track) continue
      const keep = new Set()
      if (shown) for (let col = left; col < right; col++) keep.add(col)
      if (header || index === pos.track) keep.add(pos.bar)
      if (node.contains(focused) && focused.hasAttribute('data-bar')) keep.add(Number(focused.dataset.bar))
      for (const [col, item] of cells) if (!keep.has(col)) {
        item.remove()
        cells.delete(col)
      }
      let next = null
      for (const col of [...keep].sort((a, b) => b - a)) {
        if (!cells.has(col)) {
          const item = cell(doc, score, score.tracks[index], col)
          node.insertBefore(item, next)
          cells.set(col, item)
        }
        const item = cells.get(col)
        const inside = selected && (header || active || shared) && first <= col && col <= last
        const at = (header || index === pos.track) && col === pos.bar
        paint(item, at, pos.selected !== false && at, inside, playing === col)
        next = item
      }
    }
  }
  function update(snapshot, position, area) {
    const before = pos
    pos = position
    rebuild ||= current?.score !== snapshot.score
    current = snapshot
    if (!visible()) return
    let refocus
    if (rebuild) {
      rebuild = false
      area = undefined
      painted = undefined
      const { score } = snapshot
      const old = doc.activeElement
      if (sheet.contains(old) && old.dataset.overview) {
        const index = Number(old.closest('[data-track]')?.dataset.track)
        const field = old.dataset.overview
        if (field === 'cell') refocus = () => focusCell()
        else if (Number.isInteger(index))
          refocus = () => rows[index]?.node.querySelector('[data-overview="' + field + '"]')?.focus({ preventScroll: true })
      }
      const x = scroll.scrollLeft, y = scroll.scrollTop
      sheet.style.setProperty('--bars', score.masterBars.length)
      sheet.setAttribute('aria-rowcount', score.tracks.length + 1)
      sheet.setAttribute('aria-colcount', score.masterBars.length + 1)
      for (const item of head.cells.values()) item.remove()
      head.cells.clear()
      for (const item of rows) item.node.remove()
      rows = score.tracks.map(track => {
        const label = strip(snapshot, track.index)
        const entry = row(label, track.index)
        entry.node.style.setProperty('--track-tint', label.style.getPropertyValue('--track-tint'))
        return entry
      })
      sheet.append(...rows.map(entry => entry.node))
      scroll.scrollLeft = x
      scroll.scrollTop = y
      remember()
    }
    if (pos.selected !== false && (before?.selected === false || before?.track !== pos.track || before?.bar !== pos.bar)) {
      browsing = false
      area = show(pos.track, pos.bar, area)
    }
    draw(area)
    refocus?.()
  }
  function play(bar) {
    if (!current || signal.aborted || playing === bar) return
    if (playing === undefined) {
      browsing = false
      remember()
    }
    playing = bar
    if (!preview && automatic()) show(undefined, playing ?? (pos.selected !== false ? pos.bar : undefined))
    draw()
  }
  function focusCell() {
    rows[pos.track]?.cells.get(pos.bar)?.focus({ preventScroll: true })
  }
  function point(clientX) {
    const start = scroll.getBoundingClientRect().left + scroll.clientLeft + corner.offsetWidth
    const x = clientX - start, span = width()
    // Dragging over the pinned mixer starts panning from the visible edge.
    const bar = bound(Math.floor((scroll.scrollLeft + bound(x, span)) / step), current.score.masterBars.length)
    return { bar, direction: x < 0 ? -1 : x >= span ? 1 : 0 }
  }
  function resize() {
    if (!visible()) return
    const touch = parseFloat(view.getComputedStyle(scroll).getPropertyValue('--gp-touch'))
    const unit = touch > desktopStep ? touch : desktopStep
    if (step !== unit) {
      step = unit
      scroll.style.setProperty('--step', step + 'px')
    }
    if (rebuild) update(current, pos)
    if (automatic() && pos.selected !== false) show(pos.track, playing ?? pos.bar)
    draw()
  }
  scroll.addEventListener('scroll', () => {
    if (!visible()) return
    automatic()
    remember()
    draw()
  }, { signal })
  signal.addEventListener('abort', () => {
    current = pos = preview = painted = undefined
    head.cells.clear()
    rows = []
    sheet.replaceChildren()
  }, { once: true })
  return {
    update, play, focusCell, resize, point, viewport,
    page: () => Math.max(1, Math.floor(width() / step)),
    preview(next) {
      preview = next
      if (preview) show(undefined, preview.bar)
      draw()
    },
  }
}
