// Boundary numbers are the 1-based written bars before a line break.
// Users can keep the same list while printing different excerpts.
function boundaries(text, total) {
  const values = new Set()
  if (!text.trim()) return values
  for (const part of text.trim().split(/[\s,]+/u)) {
    const range = /^(\d+)(?:-(\d+))?$/u.exec(part)
    if (!range) throw new Error('줄바꿈 위치를 마디 번호로 입력하세요. 예시 2, 4-6')
    const start = Number(range[1]), end = Number(range[2] ?? range[1])
    if (start < 1 || end < start || end >= total)
      throw new Error('마지막 마디 앞의 마디 번호를 작은 수부터 입력하세요.')
    for (let i = start; i <= end; i++) values.add(i)
  }
  return values
}

// Prefer moving the last measure to the following system. If the whole
// line must stay together, extend it through the end of the protected group.
function moveEnd(start, end, last, keep) {
  let cut = end
  while (cut > start && keep.has(cut)) cut--
  if (cut === start) {
    cut = end
    while (cut < last && keep.has(cut)) cut++
  }
  return cut
}

function divide(first, stops, keep, count) {
  const ends = []
  let start = first - 1
  for (const stop of stops) {
    while (start < stop) {
      const nominal = Math.min(start + count, stop)
      start = moveEnd(start, nominal, stop, keep)
      ends.push(start)
    }
  }
  return ends
}

function adjust(first, last, original, forced, keep) {
  const stops = new Set([...original, ...forced])
  const ends = []
  let start = first - 1
  for (const end of [...stops].sort((a, b) => a - b)) {
    if (end <= start) continue
    start = moveEnd(start, end, last, keep)
    ends.push(start)
  }
  return ends
}

const endings = rows => rows.filter(r => r.firstMasterBarIndex !== -1).map(r => r.lastMasterBarIndex + 1)

export function renderWithBreaks(engine, copy, settings, options, render) {
  const { tracks, first, last, layout, breakAfter = '', keepAfter = '' } = options
  const total = copy.masterBars.length
  const requested = boundaries(breakAfter, total), keep = boundaries(keepAfter, total)
  const explicit = layout !== 'auto' && layout !== 'source'
  const active = [...requested, ...keep].some(i => i >= first && i < last)
  // A compressed run of empty measures would hide a requested boundary
  // or count as a single bar towards the specified bars per system.
  if (explicit || active) {
    copy.stylesheet.multiTrackMultiBarRest = false
    copy.stylesheet.perTrackMultiBarRest = new Set()
  }
  if (!active) return render()
  const parts = tracks.map(index => copy.tracks[index])
  const forced = new Set()
  for (const i of requested) {
    if (keep.has(i)) throw new Error(i + '마디 뒤에 줄바꿈과 줄바꿈 금지를 함께 지정할 수 없습니다.')
    if (i >= first && i < last) forced.add(i)
  }
  for (let i = first; i < last; i++) {
    const pair = parts.some(part => part.staves.some(s => s.bars[i].simileMark === engine.model.SimileMark.SecondOfDouble))
    if (pair && forced.has(i)) throw new Error(i + '마디에서 두 마디 반복 기호를 나눌 수 없습니다.')
    if (pair) keep.add(i)
    if (!keep.has(i) && parts.every(track => track.lineBreaks?.has(i))) forced.add(i)
  }
  keep.delete(last)
  let ends
  if (!explicit) {
    const rows = render()
    const original = endings(rows)
    ends = adjust(first, last, original, forced, keep)
    if (original.length === ends.length && original.every((v, i) => v === ends[i])) return rows
  } else {
    const fixed = [...forced, last].sort((a, b) => a - b)
    ends = divide(first, fixed, keep, settings.display.barsPerRow)
  }

  // Re-engrave the score in its final systems. Splicing SVG fragments
  // would lose clefs, accidental context and cross-system ties.
  if (layout === 'source') {
    const plan = parts.length === 1 ? parts[0] : copy
    plan.systemsLayout = ends.map((end, i) => end - (i ? ends[i - 1] : first - 1))
  } else settings.display.barsPerRow = last - first + 1
  for (const part of parts) part.lineBreaks = new Set(ends.slice(0, -1))
  const rows = render(), actual = endings(rows)
  if (actual.length !== ends.length || actual.some((value, i) => value !== ends[i]))
    throw new Error('보표를 나눌 수 없습니다. 줄바꿈을 지정한 마디를 확인하세요.')
  return rows
}
