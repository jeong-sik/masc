import { alignmentOf } from './backing-track-grid.mjs'
import { markerAddress } from './backing-markers.mjs'

const octave = 1200
const format = 'masc-studio-backing'
const filterSets = {
  dry: ['원음', []],
  bass: ['저음만', [['lowpass', 220]]],
  cutBass: ['저음 줄이기', [['highpass', 220]]],
  body: ['중음만', [['highpass', 220], ['lowpass', 3200]]],
  cutBody: ['중음 줄이기', [['peaking', 900, -16, 0.38]]],
  treble: ['고음만', [['highpass', 3200]]],
  cutTreble: ['고음 줄이기', [['lowpass', 3200]]],
}
export const filters = Object.entries(filterSets).map(([value, [label]]) => ({ value, label }))
const number = (n, min, max, label) => {
  if (!Number.isFinite(n) || n < min || n > max) throw new Error(label + ' 값을 ' + min + '부터 ' + max + '까지 입력하세요.')
  return n
}

export function originalSound(duration) {
  return { mode: 'tape', cents: 0, pan: 0, inSeconds: 0, outSeconds: duration,
    solo: false, filter: 'dry', bass: 0, mid: 0, treble: 0 }
}

export function checkedSound(value, duration) {
  if (!value || !['tape', 'elastic'].includes(value.mode) || typeof value.solo !== 'boolean')
    throw new Error('반주의 재생 방식과 독주 설정을 확인하세요.')
  const { mode, cents, pan, solo, inSeconds, outSeconds, filter, bass, mid, treble } = value
  if (typeof filter !== 'string' || !Object.hasOwn(filterSets, filter)) throw new Error('반주 필터를 선택하세요.')
  number(inSeconds, 0, duration, '반주 시작')
  number(outSeconds, 0, duration, '반주 끝')
  if (outSeconds <= inSeconds) throw new Error('반주 끝을 시작보다 나중으로 정하세요.')
  number(pan, -1, 1, '좌우')
  number(cents, -octave, octave, '조율')
  if (mode === 'tape' && cents !== 0) throw new Error('조율하려면 음높이 유지를 선택하세요.')
  for (const gain of [bass, mid, treble]) number(gain, -12, 12, '이퀄라이저')
  return { mode, cents, pan, inSeconds, outSeconds, solo, filter, bass, mid, treble }
}

export function playbackOptions({ mode, cents, pan, inSeconds, outSeconds, solo }, duration) {
  const elastic = mode === 'elastic' || inSeconds !== 0 || outSeconds !== duration || pan !== 0
  return { ...(solo && { solo }), ...(elastic && { settings: { mode, cents, pan, inSeconds, outSeconds } }) }
}

export const sameFilter = (a, b) => ['filter', 'bass', 'mid', 'treble'].every(k => a[k] === b[k])

// Always render from the local original. The player only transfers a new
// buffer when a filter changes, never for a seek or a pan adjustment.
export async function filteredClip(clip, settings) {
  const { channels, sampleRate } = clip
  const { filter, bass, mid, treble } = settings
  const stages = filterSets[filter][1].slice()
  if (bass) stages.push(['lowshelf', 160, bass])
  if (mid) stages.push(['peaking', 1000, mid, 0.8])
  if (treble) stages.push(['highshelf', 6000, treble])
  if (!stages.length) return clip
  const processed = new OfflineAudioContext(channels.length, channels[0].length, sampleRate)
  const source = processed.createBufferSource()
  const input = processed.createBuffer(channels.length, channels[0].length, sampleRate)
  channels.forEach((row, i) => input.copyToChannel(row, i))
  source.buffer = input
  let output = source
  for (const [type, hz, gain = 0, q = 0] of stages) {
    const node = processed.createBiquadFilter()
    node.type = type
    node.frequency.value = hz
    node.gain.value = gain
    node.Q.value = q
    output.connect(node)
    output = node
  }
  output.connect(processed.destination)
  source.start()
  const audio = await processed.startRendering()
  return { sampleRate, channels: channels.map((_, i) => audio.getChannelData(i)) }
}

function settingsOf(data, clip, clock) {
  const duration = clip.channels[0].length / clip.sampleRate
  if (data?.format !== format || data.frames !== clip.channels[0].length || data.rate !== clip.sampleRate ||
      data.channels !== clip.channels.length) throw new Error('이 녹음의 길이와 채널에 맞는 반주 설정 파일을 고르세요.')
  if (!Array.isArray(data.markers) || data.markers[0]?.bar !== 1 || data.markers.some(item => !item))
    throw new Error('첫 마디부터 동기화점을 확인하세요.')
  const markers = data.markers.map(item => ({ ...markerAddress(item), seconds: item.seconds }))
  alignmentOf(clock, markers, duration)
  const settings = checkedSound(data.settings, duration)
  const volume = number(data.volume, 0, 100, '음량')
  if (!Number.isInteger(volume) || typeof data.muted !== 'boolean' || data.muted && settings.solo)
    throw new Error('반주 음량과 음소거를 확인하세요.')
  return { markers, settings, volume, muted: data.muted }
}

export function decodeAlignment(text, clip, clock) {
  let data
  try { data = JSON.parse(text) }
  catch { throw new Error('반주 설정 JSON을 읽을 수 없습니다.') }
  return settingsOf(data, clip, clock)
}

export function encodeAlignment({ clip, markers, settings }, clock, volume, muted) {
  const meta = { format, frames: clip.channels[0].length, rate: clip.sampleRate, channels: clip.channels.length }
  const checked = settingsOf({ ...meta, markers, settings, volume, muted }, clip, clock)
  return new Blob([JSON.stringify({ ...meta, ...checked }, null, 2)], { type: 'application/json' })
}
