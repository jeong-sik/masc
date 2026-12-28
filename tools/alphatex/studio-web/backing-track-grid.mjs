import { barsSelection, selectionBar } from './proposal-audition.mjs'
import { firstPoint, markerAddress } from './backing-markers.mjs'

// Number the bars as heard. Two visits to the same printed bar may be
// different takes in the recording, and a pickup need not be a full measure.
export function playingBar({ timing, tick, maxTick }) {
  if (!timing.bars?.length) return selectionBar(timing, tick, maxTick)?.bar
  const at = Math.min(tick, maxTick - 1)
  const index = timing.bars.findLastIndex(bar => bar.tick <= at && at < bar.end)
  return index < 0 ? undefined : index + 1
}

function visit({ timing, maxTick }, bar) {
  if (!timing.bars?.length) return barsSelection(timing, bar, bar, maxTick)
  const row = timing.bars[bar - 1]
  return row && { startTick: row.tick, endTick: row.end }
}

export function cursorAddress(clock) {
  const tick = clock.cursorTick ?? clock.tick
  const bar = playingBar({ timing: clock.timing, maxTick: clock.maxTick, tick })
  const row = bar && visit(clock, bar)
  if (!row || !Number.isSafeInteger(tick) || tick < row.startTick || tick >= row.endTick)
    throw new Error('마디 안에서 맞출 박을 선택하세요.')
  return markerAddress({ bar, position: (tick - row.startTick) / (row.endTick - row.startTick) })
}

function markerTick(clock, point) {
  const { bar, position = 0 } = markerAddress(point)
  if (firstPoint(point)) {
    if (!(clock.maxTick > 0)) throw new Error('반주를 맞출 악보의 길이를 확인하세요.')
    return 0
  }
  const row = visit(clock, bar)
  if (!Number.isSafeInteger(row?.startTick) || row.startTick >= clock.maxTick)
    throw new Error(bar + '마디의 시작 위치를 찾을 수 없습니다.')
  if (!position) return row.startTick
  const tick = row.startTick + Math.round((row.endTick - row.startTick) * position)
  if (!Number.isSafeInteger(tick) || tick <= row.startTick || tick >= row.endTick || tick >= clock.maxTick)
    throw new Error(bar + '마디 경계와 구분할 수 없습니다. 마디 안의 위치를 조절하세요.')
  return tick
}

// Reading a GP precedes decoding its audio. Check the file duration as
// soon as the clip is available, and the musical positions on both paths.
export function alignmentOf(clock, markers, duration) {
  if (!Array.isArray(markers) || !markers[0] || !firstPoint(markers[0]))
    throw new Error('첫 마디의 시작점이 필요합니다.')
  let previous
  return markers.map(point => {
    const tick = markerTick(clock, point)
    const { seconds } = point
    if (!Number.isFinite(seconds) || previous && seconds < 0 ||
        duration !== undefined && (seconds > duration || !previous && seconds === duration))
      throw new Error('파일 안의 시각을 입력하세요. 음수는 첫 시작점에만 쓸 수 있습니다.')
    if (previous && (tick <= previous.tick || seconds <= previous.seconds))
      throw new Error('악보의 연주 위치와 반주 파일 시각이 모두 차례로 늘어나야 합니다.')
    previous = { tick, seconds }
    return previous
  })
}

const sampleRate = 48000
export const waveWidth = 640
const halfHeight = 32

// A detached, offline decoder needs no microphone or speaker permission.
export async function decodeBacking(bytes) {
  if (typeof OfflineAudioContext === 'undefined') throw new Error('이 브라우저에서는 반주 파일을 읽을 수 없습니다.')
  let audio
  try {
    audio = await new OfflineAudioContext(2, 1, sampleRate).decodeAudioData(bytes)
  } catch {
    throw new Error('반주를 열 수 없습니다. 브라우저에서 재생할 수 있는 파일을 고르세요.')
  }
  if (!audio.length || ![1, 2].includes(audio.numberOfChannels))
    throw new Error('소리가 담긴 모노 또는 스테레오 파일을 고르세요.')
  const channels = Array.from({ length: audio.numberOfChannels }, (_, i) => audio.getChannelData(i))
  return { channels, sampleRate: audio.sampleRate }
}

export function waveform({ channels }) {
  const size = channels[0].length / waveWidth
  const lines = []
  for (let x = 0; x < waveWidth; x++) {
    const start = Math.floor(x * size), end = Math.min(channels[0].length, Math.ceil((x + 1) * size))
    let peak = 0
    for (const channel of channels) {
      for (let i = start; i < end; i++) peak = Math.max(peak, Math.abs(channel[i]))
    }
    const height = Math.round(Math.min(1, peak) * halfHeight)
    lines.push('M' + x + ' ' + (halfHeight - height) + 'V' + (halfHeight + height))
  }
  return lines.join('')
}
