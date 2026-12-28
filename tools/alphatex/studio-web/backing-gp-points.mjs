import { gpifOffset } from '../score-mix.mjs'
import { alignmentOf } from './backing-track-grid.mjs'
import { compareMarkers, markerAddress } from './backing-markers.mjs'

// GPIF uses the 44.1 kHz clock even when the audio has another sample rate.
// alphaTab has already subtracted FramePadding from each millisecondOffset.
export const gpClock = 44100
// GpifWriter encodes the initial FramePadding as a signed 32-bit value.
const maxPadding = 2 ** 31 - 1

function visits(score, bars) {
  if (!Array.isArray(bars) || !bars.length) throw new Error('GP 악보의 연주 순서가 필요합니다.')
  const written = score.masterBars.map(() => [])
  const played = []
  for (const [i, item] of bars.entries()) {
    if (!item || !Number.isSafeInteger(item.index) || !written[item.index] ||
        !Number.isSafeInteger(item.tick) || !Number.isSafeInteger(item.end) ||
        item.tick !== (i ? bars[i - 1].end : 0) || item.end <= item.tick)
      throw new Error('GP 악보의 연주 순서와 마디 위치를 확인하세요.')
    const passes = written[item.index]
    // alphaTab spells this property barOccurence. GPIF uses BarOccurrence.
    played.push({ barIndex: item.index, barOccurence: passes.length })
    passes.push(i + 1)
  }
  return { written, played }
}

// The GPIF ratio uses a complete time signature. An opening grace can
// also move the first written downbeat later than playback tick zero.
// Keep the file origin at zero and translate interior points only.
function span(master, row) {
  const length = row.end - row.tick
  const lead = row.tick === 0 ? length - master.calculateDuration() : 0
  return { length, lead }
}

function playedPosition(master, row, ratio) {
  if (ratio === 0) return 0
  const { length, lead } = span(master, row)
  if (!Number.isFinite(ratio) || ratio <= 0 || ratio >= 1)
    throw new Error('GP의 마디 안 동기화 위치를 확인하세요.')
  return (lead + gpifOffset(master, ratio)) / length
}

function writtenPosition(master, row, position = 0) {
  if (position === 0) return 0
  const { length, lead } = span(master, row)
  const offset = length * position - lead
  const ratio = offset / master.calculateDuration(false)
  if (!(ratio > 0 && ratio < 1 && offset < master.calculateDuration()))
    throw new Error((master.index + 1) + '마디의 기보 구간 안에 동기화점을 놓으세요.')
  return ratio
}

function clockOf(bars) {
  return { timing: { bars }, maxTick: bars.at(-1).end }
}

export function readMarkers(score, bars) {
  const { written } = visits(score, bars)
  const markers = []
  for (const [index, master] of score.masterBars.entries()) {
    for (const point of master.syncPoints ?? []) {
      const value = point.syncPointValue
      if (!Number.isSafeInteger(value?.barOccurence) || !written[index][value.barOccurence])
        throw new Error((index + 1) + '마디에 연주 순서와 맞지 않는 반복 차수의 동기화점이 있습니다.')
      if (!Number.isFinite(value.millisecondOffset)) throw new Error('반주 동기화 시각을 읽을 수 없습니다.')
      const seconds = value.millisecondOffset / 1000
      // The decoder subtracts two millisecond offsets. Restore the exact
      // frame when that operation alone put a boundary past the last sample.
      // Preserve fractional frame offsets from other GP writers.
      const nearest = Math.round(seconds * gpClock) / gpClock
      const precision = 4 * Number.EPSILON * Math.max(1, Math.abs(seconds), Math.abs(markers[0]?.seconds ?? 0))
      const bar = written[index][value.barOccurence]
      const position = playedPosition(master, bars[bar - 1], point.ratioPosition)
      markers.push({ ...markerAddress({ bar, position }),
        seconds: Math.abs(nearest - seconds) <= precision ? nearest : seconds })
    }
  }
  markers.sort(compareMarkers)
  if (markers.length) alignmentOf(clockOf(bars), markers)
  return markers
}

export function writtenPoints(score, bars, markers, duration) {
  const { played } = visits(score, bars)
  if (!Number.isFinite(duration) || duration <= 0) throw new Error('반주 파일의 길이를 확인하세요.')
  const alignment = alignmentOf(clockOf(bars), markers, duration)
  let previous, start
  return markers.map(({ bar, position, seconds }, i) => {
    // Only the first point needs a playable frame. A later point in
    // the very same measure can coincide with the end of the audio.
    const outside = t => i === 0 ? t >= duration : t > duration
    const rounded = Math.round(seconds * gpClock)
    const frame = outside(rounded / gpClock) ? rounded - 1 : rounded
    if (i === 0) {
      start = frame
      if (start < -maxPadding || start > maxPadding + 1)
        throw new Error('첫 마디 시각이 GP의 시작 여백 범위를 넘습니다.')
    }
    if (!Number.isSafeInteger(frame) || !Number.isSafeInteger(frame - start) ||
        previous !== undefined && frame <= previous)
      throw new Error('GP의 오디오 프레임으로 구분할 수 없는 동기화점입니다. 시각을 조절하세요.')
    previous = frame
    const visit = played[bar - 1]
    const barPosition = writtenPosition(score.masterBars[visit.barIndex], bars[bar - 1], position)
    return { ...visit, barPosition, tick: alignment[i].tick, millisecondOffset: frame * 1000 / gpClock, frame }
  })
}
