import { channelBytes, importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { sourceSecondsAtTick } from '../midi-source-playback.mjs'
import { auditionEvents } from '../studio-audition-midi.mjs'

const channelMask = 0x0f, typeMask = 0xf0, control = 0xb0, program = 0xc0, noteOn = 0x90
const banks = { msb: 0, lsb: 32 }
const settings = ['msb', 'lsb', 'program']
const routeId = (port, channel) => port + ':' + channel
const attack = bytes => (bytes[0] & typeMask) === noteOn && bytes[2] > 0

function settingOf([status, number]) {
  const type = status & typeMask
  if (type === program) return 'program'
  if (type !== control) return
  if (number === banks.msb) return 'msb'
  if (number === banks.lsb) return 'lsb'
}

// The score can contain silent tracks with setup messages. Show only
// routes which have a sounding key in this take, including pedal tails.
export async function readOutput(bytes, range = null) {
  const score = midiSourcePattern(importMidiSource(bytes))
  if (score.timing.kind !== 'ppq') throw new Error('박자 기준의 MIDI 연주가 필요합니다.')
  if (score.diagnostics.some(item => item.kind === 'unclosed-note' || item.kind === 'unmatched-note-off'))
    throw new Error('시작과 끝이 맞지 않는 MIDI 음이 있습니다.')
  let from = 0, to = score.seconds, timeline = score.events
  if (range !== null) {
    const { startTick, endTick } = range
    if (!Number.isSafeInteger(startTick) || !Number.isSafeInteger(endTick) || startTick < 0 ||
        endTick <= startTick || endTick > score.ticks) throw new Error('악보 안에서 MIDI 출력 구간을 선택하세요.')
    from = sourceSecondsAtTick(score, startTick)
    to = sourceSecondsAtTick(score, endTick)
    timeline = auditionEvents(score, { startTick, endTick }, { keepPedal: true })
  }
  const duration = (to - from) * 1000
  if (!Number.isFinite(duration) || duration <= 0) throw new Error('MIDI 연주 길이를 확인하세요.')
  const routes = new Map(), sounding = new Set(), events = []
  for (const event of timeline) {
    if (event.kind !== 'channel') continue
    const { port, bytes } = event, channel = bytes[0] & channelMask
    const id = routeId(port, channel)
    if (!routes.has(id)) routes.set(id, { id, port, channel })
    if (!sounding.has(id)) {
      const field = settingOf(bytes)
      if (field) routes.get(id)[field] = bytes.at(-1)
      if (attack(bytes)) sounding.add(id)
    }
    // The clipping step preserves the original timestamps. Replay entry
    // state at zero, and release notes crossing the far edge at that edge.
    const at = (Math.max(from, Math.min(to, event.seconds)) - from) * 1000
    events.push({ id, at, bytes })
  }
  if (!sounding.size) throw new Error('선택한 트랙과 구간에 출력할 음이 없습니다.')
  const audible = row => sounding.has(row.id)
  return { routes: [...routes.values()].filter(audible), events: events.filter(audible), duration }
}

function integer(value, low, high, name) {
  if (!Number.isInteger(value) || value < low || value > high)
    throw new Error(name + ' 값은 ' + low + '부터 ' + high + ' 사이의 정수여야 합니다.')
  return value
}

function destination(assignment) {
  const channel = integer(assignment?.channel, 0, channelMask, 'MIDI 채널')
  const fixed = new Map()
  for (const field of settings) {
    if (assignment[field] === undefined) continue
    const value = integer(assignment[field], 0, 127, '뱅크와 프로그램')
    fixed.set(field, field === 'program' ? [program | channel, value] : [control | channel, banks[field], value])
  }
  return { channel, fixed, next: 0 }
}

// Emit a fixed setting when it first occurs or just before it is needed.
// Bank select precedes program change, which precedes the first attack.
// No other controller or later change to an unpinned field is moved.
function send(events, output, at, bytes) {
  const field = settingOf(bytes)
  const through = attack(bytes) ? settings.length - 1 : settings.indexOf(field)
  while (output.next <= through) {
    const fixed = output.fixed.get(settings[output.next++])
    if (fixed) events.push({ at, bytes: fixed })
  }
  if (!output.fixed.has(field))
    events.push({ at, bytes: [(bytes[0] & typeMask) | output.channel, ...bytes.slice(1)] })
}

export function outputPlan(source, assignments, speed) {
  const scale = 100 / integer(speed, 25, 200, '재생 속도(%)')
  if (!(assignments instanceof Map) || !assignments.size) throw new Error('출력할 MIDI 채널을 선택하세요.')
  if (!Array.isArray(source?.routes) || !Array.isArray(source.events) ||
      !Number.isFinite(source.duration) || source.duration <= 0 || source.duration * scale > Number.MAX_SAFE_INTEGER)
    throw new Error('MIDI 연주를 다시 준비하세요.')
  const routes = new Map(), channels = new Set()
  for (const { id, port, channel } of source.routes) {
    integer(port, 0, 127, 'MIDI 포트')
    integer(channel, 0, channelMask, '원본 채널')
    if (routes.has(id) || id !== routeId(port, channel)) throw new Error('원본 MIDI 출력 경로를 확인하세요.')
    const output = assignments.has(id) ? destination(assignments.get(id)) : null
    if (output) {
      if (channels.has(output.channel)) throw new Error('같은 기기 채널을 두 번 지정했습니다. 채널을 나누세요.')
      channels.add(output.channel)
    }
    routes.set(id, { channel, output })
  }
  if (channels.size !== assignments.size) throw new Error('악보에 없는 MIDI 출력 경로가 있습니다.')
  const events = []
  let previous = 0
  for (const { id, at, bytes } of source.events) {
    const route = routes.get(id)
    if (!route || !Number.isFinite(at) || at < previous || at > source.duration)
      throw new Error('MIDI 출력 이벤트의 경로와 시각을 확인하세요.')
    previous = at
    if ((channelBytes(bytes)[0] & channelMask) !== route.channel) throw new Error('원본 MIDI 채널이 바뀌었습니다.')
    if (route.output) send(events, route.output, at * scale, bytes)
  }
  if (!events.some(event => attack(event.bytes))) throw new Error('선택한 경로에 출력할 음이 없습니다.')
  return { events, duration: source.duration * scale, channels: [...channels] }
}
