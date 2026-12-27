import { sameVoice } from './gp-gesture.mjs'

export const isBeatRange = pos => pos?.anchorBeat !== undefined
export const beatIn = (score, pos) =>
  score.tracks[pos.track].staves[pos.staff].bars[pos.bar].voices[pos.voice]?.beats[pos.beat]
export const beforeBeat = (a, b) => a.bar < b.bar || a.bar === b.bar && a.beat < b.beat

export function beatSpan(pos) {
  const head = { ...pos, bar: pos.anchor, beat: pos.anchorBeat }
  const [start, end] = beforeBeat(pos, head) ? [pos, head] : [head, pos]
  return { start, end }
}

export function withBeatAnchor(score, pos, previous, change, mode) {
  if (mode !== 'beats') return pos
  const reset = () => ({ ...pos, anchor: pos.bar, anchorBeat: pos.beat })
  if (change.anchorBeat !== undefined) {
    const origin = { ...pos, bar: pos.anchor, beat: change.anchorBeat }
    if (!beatIn(score, origin)) return reset()
    return { ...pos, anchorBeat: origin.beat }
  }
  if (!isBeatRange(previous) || change.bar !== undefined || change.beat !== undefined ||
      change.anchor !== undefined || !sameVoice(pos, previous)) return reset()
  return withBeatAnchor(score, pos, previous, { anchorBeat: previous.anchorBeat }, mode)
}

export function passageName(pos) {
  if (!isBeatRange(pos)) {
    const first = Math.min(pos.anchor, pos.bar), last = Math.max(pos.anchor, pos.bar)
    return (first === last ? String(first + 1) : (first + 1) + '–' + (last + 1)) + '마디'
  }
  const label = ({ bar, beat }) => (bar + 1) + '마디 ' + (beat + 1) + '번째 박'
  const { start, end } = beatSpan(pos)
  return beforeBeat(start, end) ? label(start) + ' – ' + label(end) : label(start)
}

export function fromPlayedBeats(score, pos, bars, whole) {
  if (!isBeatRange(pos)) return whole
  const { start, end } = beatSpan(pos)
  function boundary(where, tail) {
    const beat = beatIn(score, where)
    const bar = bars.find(b => b.index === where.bar && (tail ? b.end === whole.endTick : b.tick === whole.startTick))
    if (!beat || !bar) throw new Error('연주할 박을 다시 선택하세요.')
    const offset = bar.end - score.masterBars[where.bar].calculateDuration()
    const tick = offset + beat.playbackStart + (tail ? beat.playbackDuration : 0)
    return Math.min(bar.end, Math.max(bar.tick, tick))
  }
  const startTick = boundary(start, false), endTick = boundary(end, true)
  if (!(endTick > startTick)) throw new Error('선택한 박의 연주 길이를 확인하세요.')
  return { startTick, endTick }
}

export function adjacentBeat(score, pos, delta) {
  const staff = score.tracks[pos.track].staves[pos.staff]
  for (let bar = pos.bar; bar >= 0 && bar < staff.bars.length; bar += delta) {
    const beats = staff.bars[bar].voices[pos.voice]?.beats ?? []
    const beat = bar === pos.bar ? pos.beat + delta : delta > 0 ? 0 : beats.length - 1
    if (beats[beat]) return { bar, beat, note: 0, anchor: pos.anchor, anchorBeat: pos.anchorBeat }
  }
}
