import { makeOption } from './gp-option.mjs'
import { drumChannel } from './harmony.mjs'
import { selectionSpan } from './proposal-audition.mjs'

// Each attack contributes its highest new pitch. A held note is not
// another attack. Simultaneous unisons use the one held longest.
function topLine(track, range, otherPpq) {
  if (track.channel === drumChannel) return []
  const tops = new Map()
  for (const note of track.notes) {
    if (note.channel === drumChannel || !note.duration) continue
    if (range && (note.tick < range.startTick || note.tick >= range.endTick)) continue
    const previous = tops.get(note.tick)
    if (!previous || note.pitch > previous.pitch || note.pitch === previous.pitch && note.duration > previous.duration)
      tops.set(note.tick, note)
  }
  const attacks = [...tops.values()].sort((a, b) => a.tick - b.tick)
  // Cross-multiply once. Distinct tick fractions stay distinct without rounding.
  const unit = BigInt(otherPpq)
  return attacks.map(({ tick, duration, pitch }, index) => ({
    tick, pitch, length: BigInt(duration) * unit,
    step: index ? pitch - attacks[index - 1].pitch : null,
    gap: index ? BigInt(tick - attacks[index - 1].tick) * unit : null,
  }))
}

// Compare consecutive groups of the same number of attacks, at any offset
// and in any key. Each directed interval, gap and duration is one observation.
function matching(source, target, from, best) {
  let intervals = 0, gaps = 0, lengths = 0
  for (const [index, note] of source.entries()) {
    const other = target[from + index]
    if (note.length === other.length) lengths++
    if (index && note.step === other.step) intervals++
    if (index && note.gap === other.gap) gaps++
    // The remaining attacks cannot improve on the earlier passage.
    const remaining = source.length - index - 1
    if (intervals + gaps + lengths + remaining * 3 <= best) return null
  }
  return { intervals, gaps, lengths, total: intervals + gaps + lengths }
}

const frameMs = 1000 / 60
const yieldToEditor = () => new Promise(resolve => setTimeout(resolve, 0))

export async function comparePassage({ song, track, range }, reference, signal) {
  signal?.throwIfAborted()
  if (song.id === reference.id) throw new Error('지금 편집 중인 곡과 다른 곡을 골라 주세요.')
  if (reference.kind === 'audio') throw new Error('비교하려면 음표가 있는 곡을 골라 주세요.')
  const source = topLine(track, range, reference.ppq)
  const count = source.length
  if (count < 2) return { kind: 'short-selection' }
  const possible = count + 2 * (count - 1)
  let best = null, matchedTrack, resume = performance.now() + frameMs
  for (const part of [...reference.tracks, ...reference.parts]) {
    const line = topLine(part, null, song.ppq)
    for (let from = 0; from <= line.length - count; from++) {
      if (performance.now() >= resume) {
        await yieldToEditor()
        signal?.throwIfAborted()
        resume = performance.now() + frameMs
      }
      const hits = matching(source, line, from, best?.hits.total ?? -1)
      if (!hits) continue
      const first = line[from], last = line[from + count - 1]
      matchedTrack = part
      best = { kind: 'match', track: part.name, trackId: part.id,
        firstTick: first.tick, lastTick: last.tick,
        count, hits, transposition: hits.intervals === count - 1 ? first.pitch - source[0].pitch : null }
      if (hits.total === possible) break
    }
    if (best?.hits.total === possible) break
  }
  if (!best) return { kind: 'short-reference', count }
  // Compare the top line, but let every voice struck in the passage ring
  // out. A bass note can easily outlast the final melody attack.
  let endTick = best.lastTick + 1
  for (const note of matchedTrack.notes) {
    if (note.tick >= best.firstTick && note.tick <= best.lastTick) endTick = Math.max(endTick, note.tick + note.duration)
  }
  const bars = selectionSpan(reference, best.firstTick, endTick - 1, endTick)
  return { ...best, bars, endTick }
}

const ratio = (same, total) => Math.round(100 * same / total) + '% (' + same + '/' + total + ')'

function description(result) {
  if (result.kind === 'short-selection') return '선택한 트랙에서 시작 시각이 다른 음을 둘 이상 골라 주세요.'
  if (result.kind === 'short-reference') return '비교할 곡에 ' + result.count + '번 이상 음을 내는 선율 트랙이 없어요.'
  const { bars, track, firstTick, lastTick, hits, count, transposition } = result
  const passage = bars ? bars.firstBar + '–' + bars.lastBar + '마디' : firstTick + '–' + lastTick + ' tick'
  const shift = transposition ? ' · ' + (transposition > 0 ? '+' : '') + transposition + '반음' : ''
  return track + ' ' + passage + ' · 음정 ' + ratio(hits.intervals, count - 1) +
    ' · 리듬 ' + ratio(hits.gaps + hits.lengths, count * 2 - 1) + shift
}

// Only the musician's explicit choice opens another project. Nothing from
// this panel, including the name of that project, goes to a Keeper.
export function comparisonPanel(host, actions) {
  host.innerHTML = `<button type="button" data-compare="list">다른 곡 고르기</button>
    <select aria-label="비교할 곡" data-compare="reference" hidden></select>
    <button type="button" data-compare="start" hidden>선택 구간과 비교</button>
    <output data-compare="result" role="status"></output>
    <button type="button" data-compare="here" hidden>A · 현재 구간 듣기</button>
    <button type="button" data-compare="there" hidden>B · 비교 구간 듣기</button>
    <details><summary>비교 기준</summary>
      <p>선택 트랙에서 동시에 시작한 음은 가장 높은 음만 셉니다. 드럼은 뺍니다.</p>
      <p>다른 곡에서 같은 개수의 음을 연달아 대조합니다. 반음 단위의 진행 방향과 거리, 박자 단위의 시작 간격과 길이가 가장 많이 일치하는 곳을 찾습니다.</p>
    </details>`
  const fields = Object.fromEntries([...host.querySelectorAll('[data-compare]')].map(el => [el.dataset.compare, el]))
  const { list, reference, start, result, here, there } = fields
  let state, listing, reading, match
  here.onclick = () => { if (match && !here.disabled) actions.compareHere() }
  there.onclick = () => { if (match && !there.disabled) actions.compareThere(match.song, match.passage) }
  function controls() {
    list.disabled = !state || state.busy || !!listing
    start.disabled = !state || state.busy || !!reading || !reference.value
    reference.disabled = !state || state.busy || !!listing
    here.hidden = there.hidden = !match
    here.disabled = there.disabled = !match || !state || state.busy
  }
  function invalidate() {
    reading?.abort()
    reading = null
    if (match) actions.stopSample()
    match = null
    result.textContent = ''
    controls()
  }
  reference.onchange = invalidate
  list.onclick = async () => {
    if (list.disabled) return
    invalidate()
    const request = listing = new AbortController()
    const id = state.song.id
    controls()
    reference.hidden = start.hidden = true
    result.textContent = '곡 목록을 읽고 있어요.'
    try {
      const { projects } = await actions.list(request.signal)
      if (request.signal.aborted) return
      const other = projects.filter(project => project.id !== id && project.kind !== 'audio')
      reference.replaceChildren(makeOption('비교할 곡 선택', ''),
        ...other.map(project => makeOption(project.title + ' · ' + project.kind, project.id)))
      reference.hidden = start.hidden = !other.length
      result.textContent = other.length ? '' : '비교할 다른 곡이 없어요.'
    } catch (error) {
      if (!request.signal.aborted) result.textContent = error.message
    } finally {
      if (listing === request) { listing = null; controls() }
    }
  }
  start.onclick = async () => {
    if (start.disabled) return
    invalidate()
    const request = reading = new AbortController()
    const id = reference.value
    controls()
    result.textContent = '가장 비슷한 구간을 찾고 있어요.'
    try {
      const source = actions.comparisonSource ? actions.comparisonSource(state) : state
      const target = await actions.open(id, request.signal)
      if (request.signal.aborted) return
      if (target.id !== id) throw new Error('고른 곡과 다른 곡이 열렸어요. 목록을 다시 불러오세요.')
      const comparison = await comparePassage(source, target, request.signal)
      if (!request.signal.aborted) {
        if (comparison.kind === 'match') match = { song: target, passage: comparison }
        result.textContent = description(comparison)
      }
    } catch (error) {
      if (!request.signal.aborted) result.textContent = error.message
    } finally {
      if (reading === request) { reading = null; controls() }
    }
  }
  return next => {
    const previous = state
    state = next
    if (!state || state.song.id !== previous?.song.id) {
      listing?.abort()
      listing = null
      reference.hidden = start.hidden = true
      reference.replaceChildren()
    }
    if (!state || state.song.id !== previous?.song.id || state.song.revision !== previous.song.revision ||
        state.track !== previous.track || state.selectionKey !== previous.selectionKey ||
        state.range.startTick !== previous.range.startTick ||
        state.range.endTick !== previous.range.endTick) invalidate()
    else controls()
  }
}
