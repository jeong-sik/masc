import { attr, child, children, field, integer, one, sameGpXml } from './gp-tree.mjs'
import { cdata, newSound, soundChanges, soundId, soundReference } from './gp-track.mjs'
import { byTime, fromGpifPoints, stepped, writtenBars } from '../score-mix.mjs'

const startsTrack = p => p.bar === 0 && p.position === 0
const at = (a, b) => byTime(a, b) === 0
const sameValue = (a, b) => a.value === b.value && a.bank === b.bank
const unknown = () => new Error('이 트랙의 악기 전환과 음색 정의를 연결할 수 없습니다.')
const collision = () => new Error('같은 위치에 악기 전환점이 있습니다. 그 지점을 선택해 변경하세요.')

// The GP reader defaults an omitted bank byte and an omitted Position to
// zero. A present but unreadable number must never become the first beat.
function number(node, tag, optional = false) {
  const fields = children(node, tag)
  if (!fields.length && optional) return 0
  if (fields.length !== 1 || fields[0].children.length) throw unknown()
  const raw = fields[0].textContent.trim()
  const value = tag === 'Position' ? Number.parseFloat(raw) : Number.parseInt(raw, 10)
  if (!Number.isFinite(value) || value !== Number(raw)) throw unknown()
  return value
}

function midi(sound) {
  const midiNodes = children(sound, 'MIDI')
  if (midiNodes.length !== 1) throw unknown()
  const [node] = midiNodes
  const value = integer(number(node, 'Program'), 0, 127, 'MIDI 악기 번호')
  const msb = integer(number(node, 'MSB', true), 0, 127, 'MIDI 뱅크 MSB')
  const lsb = integer(number(node, 'LSB', true), 0, 127, 'MIDI 뱅크 LSB')
  return { value, bank: (msb << 7) | lsb }
}

function validate(p, count) {
  if (!p || p.linear) throw new Error('악기 전환점과 악기 번호를 확인하세요.')
  integer(p.bar, 0, count - 1, '마디 번호')
  integer(p.value, 0, 127, 'MIDI 악기 번호')
  if (!Number.isFinite(p.position) || p.position < 0 || p.position >= 1)
    throw new Error('마디 안의 전환 위치는 0% 이상 100% 미만으로 입력하세요.')
}

function read(tree, score, index) {
  integer(index, 0, score.tracks.length - 1, '트랙 번호')
  const id = tree.order[index], track = score.tracks[index], part = tree.row('Tracks', id)
  if (!part || tree.order.indexOf(id) !== tree.order.lastIndexOf(id)
    || children(part, 'Sounds').length > 1 || children(part, 'Automations').length > 1) throw unknown()
  const definitions = new Map()
  for (const node of children(one(part, 'Sounds'), 'Sound')) {
    const key = soundId(node)
    if (key === ';;' || definitions.has(key)) throw new Error('이 트랙의 음색 식별자를 구별할 수 없습니다.')
    definitions.set(key, node)
  }
  const changes = soundChanges(part)
  const tags = Array.from(part.children)
  if (changes.length && tags.indexOf(one(part, 'Automations')) < tags.indexOf(one(part, 'Sounds'))) throw unknown()
  const rows = changes.map(node => {
    const key = soundReference(node), sound = definitions.get(key)
    if (!sound || children(node, 'Type').length !== 1) throw unknown()
    const row = { node, key, bar: number(node, 'Bar'), position: number(node, 'Position', true), ...midi(sound) }
    validate(row, score.masterBars.length)
    return row
  }).sort(byTime)
  if (rows.some((row, i) => i > 0 && at(row, rows[i - 1]))) throw collision()
  const base = { value: track.playbackInfo.program, bank: track.playbackInfo.bank }
  const first = rows.find(startsTrack) ?? base
  return { part, track, definitions, defaultSound: definitions.values().next().value, rows, base, first }
}

export function initialSound(tree, score, trackIndex) {
  const { value, bank } = read(tree, score, trackIndex).first
  return { value, bank }
}

export function soundPoints(tree, score, trackIndex) {
  return read(tree, score, trackIndex).rows.filter(p => !startsTrack(p))
    .map(({ bar, position, value, bank }) => ({ bar, position, value, bank, linear: false }))
}

// Keep a dedicated MIDI definition even for a return to the initial
// program. A later change of the track default must leave this cue intact.
function independentSound({ part, definitions, defaultSound }, value, bank) {
  const name = 'Track_' + attr(part, 'id') + '_Studio_' + bank + '_' + value
  const created = newSound(part, value, { name, role: 'User', bank })
  const key = soundId(created), existing = definitions.get(key)
  if (existing) {
    created.remove()
    if (existing === defaultSound || !sameGpXml(existing, created))
      throw new Error('새 MIDI 음색의 식별자가 기존 음색과 겹칩니다.')
  }
  return key
}

function write(part, p, node) {
  const adding = !node
  if (!node) {
    node = part.ownerDocument.createElement('Automation')
    field(node, 'Type', 'Sound')
    field(node, 'Linear', 'false')
    child(part, 'Automations').appendChild(node)
  }
  field(node, 'Bar', p.bar)
  field(node, 'Position', p.position)
  if (adding) field(node, 'Visible', String(!startsTrack(p)))
  if (soundReference(node) !== p.key) cdata(node, 'Value', p.key)
  return { ...p, node }
}

function ensureStart(lane, rows) {
  if (lane.rows.some(startsTrack)) return
  const sound = lane.defaultSound ?? newSound(lane.part, lane.base.value, { bank: lane.base.bank })
  if (!sameValue(midi(sound), lane.base)) throw unknown()
  // When the first bar has any instrument event, alphaTab skips the
  // implicit initial attack, even if that event is halfway into the bar.
  rows.unshift(write(lane.part, { bar: 0, position: 0, ...lane.base, key: soundId(sound) }))
}

function arrange(part, rows) {
  rows.sort(byTime)
  const previous = soundChanges(part)
  if (rows.every((row, index) => previous[index] === row.node)) return
  // Reorder only the Sound slots. Pedal and other automation nodes keep
  // their original order and all their own children.
  const slots = previous.map(node => {
    const slot = part.ownerDocument.createTextNode('')
    node.replaceWith(slot)
    return slot
  })
  rows.forEach((row, index) => slots[index].replaceWith(row.node))
}

// GPIF attaches every switch to the first beat of its written measure.
// The ratio on each instrument and bank event carries its actual position.
function verifyModel(lane, types) {
  const bars = lane.track.staves[0].bars
  const groups = new Map()
  for (const p of lane.rows) {
    if (!bars[p.bar]) throw unknown()
    if (!groups.has(p.bar)) groups.set(p.bar, [])
    groups.get(p.bar).push(p)
  }
  for (const [index, bar] of bars.entries()) {
    const rows = groups.get(index) ?? []
    const beat = bar.voices[0]?.beats[0]
    if (!rows.length && !beat?.automations.length) continue
    const matches = (type, points, key) => {
      const events = (beat?.automations ?? []).filter(a => a.type === type)
        .sort((a, b) => a.ratioPosition - b.ratioPosition)
      return events.length === points.length && events.every((e, i) =>
        e.ratioPosition === points[i].position && e.value === points[i][key])
    }
    // The reader adds a default program in the absence of any first-bar
    // switch and omits bank zero throughout that bar.
    const programs = index === 0 && !rows.length ? [{ position: 0, value: lane.base.value }] : rows
    const banks = rows.filter(p => index !== 0 || p.bank !== 0)
    if (!matches(types.Instrument, programs, 'value') || !matches(types.Bank, banks, 'bank'))
      throw new Error((index + 1) + '마디의 악기나 전환 위치를 다시 읽지 못했습니다.')
  }
}

export function editSound(trackIndex, prior, next) {
  return (tree, score, _views, _archiveId, engine) => {
    const lane = read(tree, score, trackIndex)
    if (lane.track.staves.some(staff => staff.isPercussion))
      throw new Error('타악기는 음표마다 지정한 드럼 소리를 사용합니다.')
    if (prior === null && next === null) throw new Error('편집할 악기 전환점을 선택하세요.')
    for (const p of [prior, next]) {
      if (p === null) continue
      validate(p, score.masterBars.length)
      if (startsTrack(p)) throw new Error('첫 마디 시작 음색은 트랙 설정에서 바꾸세요.')
    }
    const old = prior && lane.rows.find(p => at(p, prior))
    if (prior && (!old || old.value !== prior.value || prior.bank !== undefined && prior.bank !== old.bank))
      throw new Error('선택한 악기 전환점이 바뀌었습니다. 다시 선택하세요.')
    const rows = lane.rows.filter(row => row !== old)
    if (next && rows.some(row => at(row, next))) throw collision()
    const types = engine.model.AutomationType
    verifyModel(lane, types)
    if (next || rows.some(p => p.bar === 0)) ensureStart(lane, rows)
    if (next) {
      const { value, position, bar } = next
      const { bank } = old ?? rows.findLast(row => byTime(row, next) < 0) ?? lane.first
      if (next.bank !== undefined && next.bank !== bank) throw new Error('이 전환점의 MIDI 뱅크는 유지해야 합니다.')
      const key = old?.value === value ? old.key : independentSound(lane, value, bank)
      rows.push(write(lane.part, { value, position, bar, bank, key }, old?.node))
    } else old.node.remove()
    arrange(lane.part, rows)
    // Different fractions can round to the same playback tick.
    stepped(fromGpifPoints(score, rows), writtenBars(score))
    return reopened => {
      const actual = read(reopened.tree, reopened.score, trackIndex)
      if (!sameValue(actual.base, lane.base) || !sameValue(actual.first, lane.first)
        || rows.length !== actual.rows.length || rows.some((p, i) =>
          !at(p, actual.rows[i]) || !sameValue(p, actual.rows[i]) || p.key !== actual.rows[i].key))
        throw new Error('다시 연 악보의 시작 악기나 전환점이 달라져 편집을 취소했습니다.')
      verifyModel(actual, types)
    }
  }
}
