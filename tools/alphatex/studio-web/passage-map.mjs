import { harmonyAt } from './harmony.mjs'
import { scoreBarIndex } from './score-bar-index.mjs'

// Compare the sound, but name the note the way it is spelled on arrival.
function sharedTones(from, to) {
  if (!from || !to) return null
  const heard = new Set(from.notes.map(tone => tone.pc))
  return to.notes.filter(tone => heard.has(tone.pc)).map(tone => tone.name)
}

const perPage = 4

// The GP window uses written bars. On the performance timeline a measure
// number alone is ambiguous, so navigate by the start of the actual visit.
export function passageMap(state) {
  const { song, range } = state
  const horizon = state.horizon ?? song.bars?.at(-1)?.end
  const index = scoreBarIndex(song, horizon)
  const start = index?.byTick(range.startTick), finish = index?.byTick(range.endTick - 1)
  if (!start || !finish || start.section !== finish.section || start.index > finish.index ||
      range.startTick < start.measure.startTick || range.endTick > finish.measure.endTick)
    throw new Error('선택 구간의 마디 경계를 확인할 수 없습니다.')
  const next = finish.index + 1
  const following = next < index.count && index.byIndex(next).startTick === finish.measure.endTick
  const stop = following ? next + 1 : next

  function read(at) {
    const measure = index.byIndex(at)
    const ahead = at === next
    const startTick = ahead ? measure.startTick : Math.max(range.startTick, measure.startTick)
    const endTick = ahead ? measure.endTick : Math.min(range.endTick, measure.endTick)
    const partial = startTick !== measure.startTick || endTick !== measure.endTick
    const harmony = harmonyAt(state, { startTick, endTick }, startTick)
    return { measure, harmony, partial, ahead, index: at }
  }

  const pages = Math.ceil((stop - start.index) / perPage)
  function page(number) {
    if (!Number.isInteger(number) || number < 0 || number >= pages)
      throw new Error('비교할 마디가 있는 쪽을 고르세요.')
    const first = start.index + number * perPage, end = Math.min(stop, first + perPage)
    // One lookahead keeps the last row's connection across a page turn.
    const rows = []
    for (let at = first; at < Math.min(end + 1, stop); at++) rows.push(read(at))
    return rows.slice(0, end - first).map((row, i) => {
      const after = rows[i + 1]?.harmony
      return { ...row, shared: sharedTones(row.harmony.chord, after?.chord) }
    })
  }
  return { pages, page }
}
