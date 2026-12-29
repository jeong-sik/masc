import { selectionBar } from './proposal-audition.mjs'
import { scoreFretboard } from './score-fingering.mjs'
import { opening, scorePage, staffSpace, xAt } from './score-layout.mjs'

// Dimensions are in mm. The score renderer measures a staff in four spaces.
export const printPapers = new Map([['A4', [210, 297]], ['Letter', [215.9, 279.4]], ['A3', [297, 420]]])
const headerHeight = 76, footerHeight = 34, trackHeading = 18, systemGap = 16

function measures(song, horizon, selection) {
  const start = selection?.startTick ?? 0, end = selection?.endTick ?? horizon
  const bars = []
  if (!Number.isSafeInteger(start) || start < 0 || !Number.isSafeInteger(end) || start >= end)
    throw new Error('출력할 마디를 선택하세요.')
  for (let tick = start; tick < end;) {
    const bar = selectionBar(song, tick, end)
    if (!bar || bar.startTick !== tick || !Number.isSafeInteger(bar.endTick) || bar.endTick <= tick || bar.endTick > end)
      throw new Error('마디선을 확인한 뒤 출력할 구간을 다시 선택하세요.')
    bars.push(bar)
    tick = bar.endTick
  }
  return bars
}

function partFor(song, bars, track, profile) {
  const fretboard = scoreFretboard(song.sheet, track)
  const state = {
    song, bars, track, profile, fretboard, instrument: fretboard.instrument,
    sections: song.sheet?.sections ?? [], picked: new Set(), scale: 1,
  }
  // No available width gives one natural, unstretched measure per row.
  // Only the shared layout below decides where a system wraps.
  return { state, layout: scorePage(state, 0) }
}

// Allocate the largest required distance between each pair of consecutive
// onsets. A dense run on one part must not compress accidentals on another.
function align(parts, index) {
  const bars = parts.map(part => part.layout.rows[index].bars[0])
  const times = [...new Set(bars.flatMap(bar => bar.anchors.map(point => point.tick)))].sort((a, b) => a - b)
  const anchors = [{ tick: times[0], x: 0 }]
  let width = 0
  for (const tick of times.slice(1)) {
    const previous = anchors.at(-1).tick
    width += Math.max(...bars.map(bar => xAt(bar, tick) - xAt(bar, previous)))
    anchors.push({ tick, x: width })
  }
  // Drums and TAB have no key signature. They leave room for that of the other staves.
  const { meter } = bars[0], fifths = bars.find(bar => bar.fifths)?.fifths ?? 0
  const lastFifths = bars.find(bar => bar.lastFifths)?.lastFifths ?? 0
  return { index, meter, fifths, lastFifths, anchors, lead: Math.max(...bars.map(bar => bar.lead)), width }
}

function combine(part, positions, width) {
  const { state, layout } = part
  const rows = positions.map(p => layout.rows[p.index])
  const top = layout.rows[0].top, left = rows[0].left
  const depth = (from, to) => Math.max(...rows.map(row => row[to] - row[from]))
  const bottomLine = top + depth('top', 'bottomLine')
  const tabTop = layout.staff || layout.compact ? bottomLine + depth('bottomLine', 'tabTop') : top + depth('top', 'tabTop')
  const tabBottom = tabTop + depth('tabTop', 'tabBottom')
  const bottom = tabBottom + depth('tabBottom', 'bottom')
  const bars = rows.map((row, i) => ({ ...row.bars[0], ...positions[i] }))
  const row = { top, left, bottomLine, tabTop, tabBottom, bottom, bars }
  return { state, page: { ...layout, width, height: bottom + top, rows: [row] } }
}

function* systems(parts, width, perLine) {
  const { rows } = parts[0].layout
  const start = rows[0].bars[0].left
  const room = width - start - rows[0].left
  let group = [], used = 0
  function finish() {
    const extra = Math.max(0, room - used) / group.length
    let left = start
    const positions = group.map(bar => {
      const { lead, signature } = bar
      const anchors = bar.anchors.map(({ tick, x }) => ({
        tick, x: left + signature + lead + x * (bar.width + extra) / bar.width,
      }))
      const right = anchors.at(-1).x
      const placed = { ...bar, left, right, anchors }
      left = right
      return placed
    })
    // A single unusually dense bar may be wider than the paper. Shrink
    // all its staves together, without cutting the notes off at the edge.
    const natural = Math.max(width, left + rows[0].left)
    return parts.map(part => ({ ...combine(part, positions, natural), scale: width / natural }))
  }
  for (let i = 0; i < rows.length; i++) {
    const bar = align(parts, i)
    if (group.length && (group.length === perLine || used + bar.width + bar.lead + opening(bar, group.at(-1)).signature > room)) {
      yield finish()
      group = []
      used = 0
    }
    Object.assign(bar, opening(bar, group.at(-1)))
    used += bar.width + bar.lead + bar.signature
    group.push(bar)
  }
  if (group.length) yield finish()
}

export function printLayout({ song, tracks, horizon, range }, { paper, orientation, margin, staff, perLine, profile, scope }) {
  const size = printPapers.get(paper)
  if (!size || !['portrait', 'landscape'].includes(orientation)) throw new Error('용지와 방향을 선택하세요.')
  if (!Number.isFinite(staff) || staff <= 0 || !Number.isSafeInteger(perLine) || perLine < 1)
    throw new Error('오선 높이와 한 단의 마디 수를 확인하세요.')
  if (!['score', 'tab', 'score-tab', 'slash', 'numbered'].includes(profile)) throw new Error('악보 형식을 선택하세요.')
  if (!['all', 'selected'].includes(scope) || scope === 'selected' && !range) throw new Error('마디를 선택하세요.')
  if (!tracks.length) throw new Error('출력할 트랙을 하나 이상 고르세요.')
  const [widthMm, heightMm] = orientation === 'landscape' ? [size[1], size[0]] : size
  const units = 4 * staffSpace / staff
  const width = widthMm * units, height = heightMm * units, inset = margin * units
  const lineWidth = width - 2 * inset
  const start = inset + headerHeight, end = height - inset - footerHeight
  if (!Number.isFinite(margin) || margin < 0 || lineWidth <= 0 || end <= start)
    throw new Error('쪽 여백을 줄이거나 더 큰 용지를 고르세요.')
  const bars = measures(song, horizon, scope === 'selected' ? range : null)
  const parts = tracks.map(track => partFor(song, bars, track, profile))
  const pages = [[]]
  let y = start
  const next = () => {
    pages.push([])
    y = start
  }
  const partHeight = ({ page, scale }) => trackHeading + page.height * scale
  for (const system of systems(parts, lineWidth, perLine)) {
    const total = system.reduce((sum, row) => sum + partHeight(row), 0)
    // Move the whole ensemble to the next page where possible. Only an
    // ensemble taller than a page can split, and then only between parts.
    if (total <= end - start && y + total > end && pages.at(-1).length) next()
    for (const row of system) {
      const extent = partHeight(row)
      if (extent > end - start) throw new Error('트랙이 한 쪽보다 높습니다. 오선 높이나 여백을 줄이세요.')
      if (y + extent > end && pages.at(-1).length) next()
      pages.at(-1).push({ ...row, x: inset, y: y + trackHeading })
      y += extent
    }
    y += systemGap
  }
  return { pages, width, height, inset, widthMm, heightMm, paper, orientation }
}
