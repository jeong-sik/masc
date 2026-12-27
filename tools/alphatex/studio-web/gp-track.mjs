import { append, attr, child, children, field, gpPlace, integer, one, textOf, words } from './gp-tree.mjs'
import { notationFlags, writeNotation } from './gp-track-views.mjs'
import { writeTrackTranspose } from './gp-track-transpose.mjs'

export const playbackStates = { Default: '일반', Solo: '솔로', Mute: '음소거' }
export const stripSteps = 16
const panSlot = 11, levelSlot = 12
const midiTags = ['GeneralMidi', 'MidiConnection', 'MIDISettings']
export const midiConnections = part => midiTags.flatMap(tag => children(part, tag))
const hex = n => n.toString(16).padStart(2, '0')
const section = node => node.nodeType === node.CDATA_SECTION_NODE
function soundField(sound, tag) {
  const node = one(sound, tag)
  return node ? Array.from(node.childNodes).find(section)?.data ?? node.textContent.trim() : ''
}
export const soundId = sound => ['Path', 'Name', 'Role'].map(tag => soundField(sound, tag)).join(';')
export const soundChanges = part => children(one(part, 'Automations'), 'Automation')
  .filter(a => textOf(a, 'Type').trim() === 'Sound')

// alphaTab reads a Sound reference only from a CDATA section. Plain text
// with the same characters would silently drop the switch on the next load.
export function soundReference(change) {
  const values = children(change, 'Value')
  if (values.length !== 1) return null
  const nodes = Array.from(values[0].childNodes)
    .filter(node => node.nodeType !== node.TEXT_NODE || node.textContent.trim())
  return nodes.length === 1 && section(nodes[0]) ? nodes[0].data : null
}

export function trackFields({ part, staff }) {
  const { name, color, playbackInfo: info } = staff.track
  return {
    name, notation: notationFlags(staff), transpose: staff.displayTranspositionPitch,
    // A missing abbreviation is derived from the name by the reader.
    shortName: textOf(part, 'ShortName'),
    color: '#' + hex(color.r) + hex(color.g) + hex(color.b),
    state: info.isSolo ? 'Solo' : info.isMute ? 'Mute' : 'Default',
    volume: info.volume, balance: info.balance, program: info.program,
  }
}

export function trackName(value) {
  if (typeof value !== 'string' || !value.trim()) throw new Error('트랙 이름을 입력하세요.')
  return value.trim()
}

export function trackRgb(value) {
  if (typeof value !== 'string' || !/^#[0-9a-f]{6}$/iu.test(value)) throw new Error('트랙 색을 선택하세요.')
  return [1, 3, 5].map(i => Number.parseInt(value.slice(i, i + 2), 16))
}

function setStrip({ part, staff }, changes) {
  const info = staff.track.playbackInfo
  const rse = child(part, 'RSE')
  let strip = one(rse, 'ChannelStrip')
  if (!strip) {
    strip = append(rse, 'ChannelStrip')
    strip.setAttribute('version', 'E56')
  }
  const existing = one(strip, 'Parameters')
  // alphaTab reads channel-strip parameters in sixteenths. Keep the
  // remaining parameters, including the precision of the unedited control.
  const values = existing ? words(existing.textContent) : [
    0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 1, 0.5,
    info.balance / stripSteps, info.volume / stripSteps, 0.5, 0.5, 0.5,
  ]
  if (values.length <= levelSlot || existing?.children.length)
    throw new Error('이 트랙의 채널 설정을 읽을 수 없어 음량과 좌우 위치를 유지했습니다.')
  if ('volume' in changes) values[levelSlot] = integer(changes.volume, 0, stripSteps, '음량') / stripSteps
  if ('balance' in changes) values[panSlot] = integer(changes.balance, 0, stripSteps, '좌우 위치') / stripSteps
  field(strip, 'Parameters', values.join(' '))
}

export function cdata(parent, tag, value) {
  child(parent, tag).replaceChildren(parent.ownerDocument.createCDATASection(value))
}

export function newSound(part, program, { name = 'Track_' + attr(part, 'id') + '_Initial', role = 'Factory', bank = 0 } = {}) {
  const sounds = child(part, 'Sounds')
  const events = one(part, 'Automations')
  // Definitions must be available when the GP reader reaches Automations.
  if (events && !one(sounds, 'Sound')) part.insertBefore(sounds, events)
  const sound = append(sounds, 'Sound')
  cdata(sound, 'Name', name)
  cdata(sound, 'Label', name)
  cdata(sound, 'Path', 'Midi/' + program)
  cdata(sound, 'Role', role)
  const midi = append(sound, 'MIDI')
  field(midi, 'LSB', bank & 0x7f)
  field(midi, 'MSB', bank >> 7)
  field(midi, 'Program', program)
  return sound
}

export function programRestriction({ part, staff }) {
  if (staff.track.staves.some(s => s.isPercussion)) return '타악기는 음표마다 지정된 드럼 소리를 사용합니다.'
  const sounds = children(one(part, 'Sounds'), 'Sound')
  const ids = new Set(sounds.map(soundId))
  if (ids.size !== sounds.length) return '같은 식별자를 쓰는 음색이 있어 시작 악기를 바꿀 수 없습니다.'
  for (const change of soundChanges(part)) {
    const key = soundReference(change)
    if (!key || !ids.has(key)) return '연결된 음색을 찾을 수 없어 시작 악기를 바꿀 수 없습니다.'
    if (Number(textOf(change, 'Bar')) === 0 && Number(textOf(change, 'Position')) === 0
      && key !== soundId(sounds[0])) return '첫 박에 다른 음색이 지정돼 있어 시작 악기를 바꿀 수 없습니다.'
  }
  return ''
}

function setProgram(place, program) {
  integer(program, 0, 127, 'MIDI 악기 번호')
  const restriction = programRestriction(place)
  if (restriction) throw new Error(restriction)
  const { part } = place
  const connections = midiConnections(part)
  const sounds = children(one(part, 'Sounds'), 'Sound')
  for (const node of connections) {
    if (one(node, 'Program') || (!sounds.length && node.localName === 'GeneralMidi')) field(node, 'Program', program)
  }
  if (!sounds.length) {
    if (!connections.some(node => one(node, 'Program'))) newSound(part, program)
    return
  }
  // A sound has a track-local identity. Preserve factory RSE paths, other
  // sound definitions, bank selection and all automation timings.
  const first = sounds[0], key = soundId(first)
  const old = soundField(one(first, 'MIDI'), 'Program')
  field(child(first, 'MIDI'), 'Program', program)
  if (soundField(first, 'Path') === 'Midi/' + old) cdata(first, 'Path', 'Midi/' + program)
  const next = soundId(first)
  if (next === key) return
  if (sounds.some(sound => sound !== first && soundId(sound) === next))
    throw new Error('변경할 MIDI 악기의 음색 이름이 다른 자동화와 겹칩니다.')
  for (const change of soundChanges(part)) {
    if (soundReference(change) === key) cdata(change, 'Value', next)
  }
}

export function setTrack(pos, changes) {
  return (tree, score, views) => {
    const place = gpPlace(tree, score, pos), { part } = place
    const id = attr(part, 'id')
    if (!id || tree.order.length !== score.tracks.length || tree.order.indexOf(id) !== tree.order.lastIndexOf(id))
      throw new Error('선택한 트랙의 번호를 구별할 수 없습니다.')
    const expected = { ...changes }
    let checkNotation, checkPitch
    for (const [key, value] of Object.entries(changes)) {
      switch (key) {
        case 'transpose':
          checkPitch = writeTrackTranspose(tree, score, pos.track, value)
          break
        case 'notation':
          checkNotation = writeNotation(views, score, pos.track, value)
          break
        case 'name':
          expected.name = trackName(value)
          field(part, 'Name', expected.name)
          break
        case 'shortName':
          if (typeof value !== 'string') throw new Error('트랙 약칭을 확인하세요.')
          expected.shortName = value.trim()
          field(part, 'ShortName', expected.shortName)
          break
        case 'color':
          field(part, 'Color', trackRgb(value).join(' '))
          expected.color = value.toLowerCase()
          break
        case 'state':
          if (typeof value !== 'string' || !Object.hasOwn(playbackStates, value)) throw new Error('트랙 재생 방식을 선택하세요.')
          field(part, 'PlaybackState', value)
          break
        case 'program':
          setProgram(place, value)
          break
        case 'volume':
        case 'balance':
          break
        default:
          throw new Error('지원하지 않는 트랙 설정입니다.')
      }
    }
    if ('volume' in changes || 'balance' in changes) setStrip(place, changes)
    return next => {
      const { tree, score } = next
      checkPitch?.(next)
      checkNotation?.(score)
      const actual = trackFields(gpPlace(tree, score, pos))
      if (Object.entries(expected).some(([key, value]) => actual[key] !== value)
        || (expected.shortName && score.tracks[pos.track].shortName !== expected.shortName))
        throw new Error('다시 연 GP에서 트랙 설정이 달라져 변경을 취소했습니다.')
    }
  }
}
