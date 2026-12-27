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

function check(markers, count) {
  if (!Array.isArray(markers) || markers[0]?.bar !== 1)
    throw new Error('첫 마디의 반주 시작점이 필요합니다.')
  for (const [i, point] of markers.entries()) {
    if (!point || !Number.isSafeInteger(point.bar) || point.bar < 1 || point.bar > count)
      throw new Error('연주 순서에 없는 마디에 동기화점이 있습니다.')
    if (!Number.isFinite(point.seconds) || (i && point.seconds < 0))
      throw new Error('반주 시각을 확인하세요. 음수는 첫 시작점에만 쓸 수 있습니다.')
    if (i && (point.bar <= markers[i - 1].bar || point.seconds <= markers[i - 1].seconds))
      throw new Error('동기화점의 마디와 파일 시각이 차례로 늘어나야 합니다.')
  }
}

export function readMarkers(score, bars) {
  const { written } = visits(score, bars)
  const markers = []
  for (const [index, master] of score.masterBars.entries()) {
    for (const point of master.syncPoints ?? []) {
      if (point.ratioPosition !== 0)
        throw new Error((index + 1) + '마디의 첫 박 밖에 동기화점이 있습니다. 마디 시작점만 연결할 수 있습니다.')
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
      markers.push({ bar: written[index][value.barOccurence],
        seconds: Math.abs(nearest - seconds) <= precision ? nearest : seconds })
    }
  }
  markers.sort((a, b) => a.bar - b.bar)
  if (markers.length) check(markers, bars.length)
  return markers
}

export function writtenPoints(score, bars, markers, duration) {
  const { played } = visits(score, bars)
  check(markers, bars.length)
  if (!Number.isFinite(duration) || duration <= 0) throw new Error('반주 파일의 길이를 확인하세요.')
  let previous, start
  return markers.map(({ bar, seconds }) => {
    // The first bar needs a playable frame. A later bar can mark the
    // exclusive end. Choose the nearest frame inside that same interval.
    const outside = t => bar === 1 ? t >= duration : t > duration
    if (outside(seconds)) throw new Error('반주 파일 안의 시각을 입력하세요.')
    const rounded = Math.round(seconds * gpClock)
    const frame = outside(rounded / gpClock) ? rounded - 1 : rounded
    if (bar === 1) {
      start = frame
      if (start < -maxPadding || start > maxPadding + 1)
        throw new Error('첫 마디 시각이 GP의 시작 여백 범위를 넘습니다.')
    }
    if (!Number.isSafeInteger(frame) || !Number.isSafeInteger(frame - start) ||
        previous !== undefined && frame <= previous)
      throw new Error('GP의 오디오 프레임으로 구분할 수 없는 동기화점입니다. 시각을 조절하세요.')
    previous = frame
    return { ...played[bar - 1], barPosition: 0, millisecondOffset: frame * 1000 / gpClock, frame }
  })
}
