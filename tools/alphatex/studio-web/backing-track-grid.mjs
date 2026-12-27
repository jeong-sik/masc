import { barsSelection, selectionBar } from './proposal-audition.mjs'

// Number the bars as heard. Two visits to the same printed bar may be
// different takes in the recording, and a pickup need not be a full measure.
export function playingBar({ timing, tick, maxTick }) {
  if (!timing.bars?.length) return selectionBar(timing, tick, maxTick)?.bar
  const at = Math.min(tick, maxTick - 1)
  const index = timing.bars.findLastIndex(bar => bar.tick <= at && at < bar.end)
  return index < 0 ? undefined : index + 1
}

export function alignmentOf({ timing, maxTick }, markers, duration) {
  let previous
  return markers.map(({ bar, seconds }) => {
    if (!Number.isSafeInteger(bar) || bar < 1) throw new Error('마디 번호는 1 이상의 정수로 입력하세요.')
    const tick = bar === 1 ? 0 : timing.bars?.length
      ? timing.bars[bar - 1]?.tick : barsSelection(timing, bar, bar, maxTick)?.startTick
    if (!Number.isSafeInteger(tick) || tick >= maxTick)
      throw new Error(bar + '마디의 시작 위치를 찾을 수 없습니다.')
    if (!Number.isFinite(seconds) || seconds > duration || (bar === 1 ? seconds === duration : seconds < 0))
      throw new Error('파일 안의 시각을 입력하세요. 음수는 첫 마디에만 쓸 수 있습니다.')
    if (previous && (tick <= previous.tick || seconds <= previous.seconds))
      throw new Error('뒤쪽 마디에는 더 늦은 파일 시각을 넣으세요.')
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
