import { beatIn, beatSpan, isBeatRange } from './gp-beat-selection.mjs'
import { selectedBars } from './gp-selection.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { integer } from './gp-tree.mjs'

// Harmony and fingering follow the printed score. Swing and the time
// borrowed by a grace note belong to the separate performance clock.
export function writtenRange(score, bars, pos) {
  integer(pos.bar, 0, bars.length - 1, '마디')
  if (pos.anchor !== undefined) integer(pos.anchor, 0, bars.length - 1, '선택 시작 마디')
  const { first, last } = selectedBars(pos)
  const range = { firstBar: first + 1, lastBar: last + 1, startTick: bars[first].tick, endTick: bars[last].end }
  if (!isBeatRange(pos)) return range
  selectedStaff(score, pos)
  integer(pos.voice, 0, 3, '성부')
  if (pos.anchor === undefined) throw new Error('박 선택의 시작 마디를 확인하세요.')
  const { start, end } = beatSpan(pos)
  function boundary(where, tail) {
    if (!Number.isInteger(where.beat)) throw new Error('선택한 구간의 양 끝 박을 확인하세요.')
    const beat = beatIn(score, where)
    if (!beat) throw new Error('선택한 구간의 양 끝 박을 확인하세요.')
    const row = bars[where.bar]
    // A simile sign stands for all the music of its source measure.
    if (beat.voice.bar.simileMark) {
      if (where.voice || where.beat) throw new Error('앞 마디 반복 기호가 있는 마디 전체를 선택하세요.')
      return tail ? row.end : row.tick
    }
    const tick = row.tick + beat.displayStart
    if (!Number.isSafeInteger(tick) || tick < row.tick || tick >= row.end)
      throw new Error('선택한 박이 마디의 기보 범위를 벗어납니다. 음가를 확인하세요.')
    return tail ? Math.min(row.end, tick + beat.displayDuration) : tick
  }
  const startTick = boundary(start, false), endTick = boundary(end, true)
  if (endTick === startTick) throw new Error('꾸밈음만으로는 기보 길이가 없습니다. 본음도 함께 선택하세요.')
  if (!Number.isSafeInteger(endTick) || endTick < startTick) throw new Error('선택한 박의 음가를 확인하세요.')
  return { ...range, startTick, endTick }
}
