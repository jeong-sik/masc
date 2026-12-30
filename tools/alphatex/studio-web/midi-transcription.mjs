import { ticksPerQuarter as ppq } from '../score-performance.mjs'
import { scoreTick } from '../studio-clock.mjs'
import { checkedInstrument, instrumentFor, joinsFor, keepStaves, staffFor, stringsFor } from '../studio-sheet.mjs'
import { integer } from './gp-tree.mjs'
import { drumChannel } from './harmony.mjs'
import { noteTiming, scoreKeys, timingChanged, transcriptionClock } from './midi-transcription-time.mjs'

const staffTypes = ['auto', 'treble', 'bass', 'tab']
const named = value => typeof value === 'string' && !!value.trim()
const flags = (...values) => values.every(value => typeof value === 'boolean')
const percussion = track => track.channel === drumChannel

function destinations(source, plan) {
  if (!Array.isArray(plan?.tracks) || !plan.tracks.length) throw new Error('악보로 옮길 트랙을 선택하세요.')
  if (!flags(plan.tempo, plan.meter, plan.key)) throw new Error('빠르기와 박자표, 조표를 가져올지 선택하세요.')
  const tracks = new Map(), groups = new Map(), selected = new Set()
  for (const track of [...source.tracks, ...(source.parts ?? [])]) {
    if (!named(track.id) || tracks.has(track.id)) throw new Error('원본 MIDI 트랙을 구분할 수 없습니다.')
    tracks.set(track.id, track)
  }
  for (const row of plan.tracks) {
    if (!tracks.has(row?.id) || selected.has(row.id)) throw new Error('가져올 MIDI 트랙이 없거나 중복됐습니다.')
    selected.add(row.id)
    if (row.destination !== row.id) continue
    const { id, staff, name, program, dotted, triplets, voices, extend } = row
    if (!named(name)) throw new Error('악보의 트랙 이름을 입력하세요.')
    if (!staffTypes.includes(staff) || !flags(dotted, triplets, voices, extend))
      throw new Error(name + ' 트랙의 보표와 리듬 설정을 확인하세요.')
    integer(program, 0, 127, 'MIDI 악기 번호')
    const target = tracks.get(id)
    if (percussion(target) && staff === 'tab') throw new Error('타악기는 TAB으로 쓸 수 없습니다.')
    groups.set(id, { row, target, inputs: [] })
  }
  for (const { id, destination } of plan.tracks) {
    const group = groups.get(destination), track = tracks.get(id)
    if (!group) throw new Error('합칠 대상 트랙을 선택하고 그 트랙도 가져오기에 포함하세요.')
    integer(track.channel, 0, 15, 'MIDI 채널')
    if (percussion(group.target) !== percussion(track))
      throw new Error('타악기 트랙과 다른 악기 트랙은 따로 가져오세요.')
    group.inputs.push(track)
  }
  return groups.values()
}

// IDs belong to one source track. Preserve unique ones and reserve them
// first, including names that already look like a qualified ID.
function noteIds(inputs) {
  const reserved = new Set(), repeated = new Set()
  for (const track of inputs) for (const note of track.notes) {
    if (note.id === undefined) continue
    if (!named(note.id)) throw new Error(track.name + ' 트랙의 음표 번호를 확인하세요.')
    if (reserved.has(note.id)) repeated.add(note.id)
    reserved.add(note.id)
  }
  return (track, note, index) => {
    if (note.id !== undefined && !repeated.has(note.id)) return note.id
    const base = track.id + ':' + (note.id ?? index)
    let id = base, suffix = 0
    while (reserved.has(id)) id = base + ':' + ++suffix
    reserved.add(id)
    return id
  }
}

function copyNotes({ row, inputs }, source, meters, changes) {
  const copyId = noteIds(inputs)
  const place = noteTiming(row, source.ppq, meters)
  const entries = [], positions = []
  for (const track of inputs) {
    const strings = stringsFor(source.sheet, track), joins = joinsFor(source.sheet, track)
    for (const [index, original] of track.notes.entries()) {
      const id = copyId(track, original, index)
      const pitch = integer(original.pitch, 0, 127, 'MIDI 음높이')
      const velocity = integer(original.velocity, 1, 127, 'MIDI 세기')
      const start = scoreTick(original.tick), finish = scoreTick(start + scoreTick(original.duration))
      const tick = place(start), end = place(finish, tick)
      if (end <= tick) throw new Error(row.name + ' 트랙 ' + start + '틱의 음 길이가 0입니다. 격자를 선택하세요.')
      entries.push({ original, note: { id, pitch, velocity, tick, duration: end - tick } })
      if (strings.has(original.id)) positions.push({ id, string: strings.get(original.id), join: joins.get(original.id) })
    }
  }
  entries.sort((a, b) => a.note.tick - b.note.tick || a.original.tick - b.original.tick || a.note.pitch - b.note.pitch)

  // Extend the whole chord to the next distinct attack. A longer note
  // keeps its release, and there is no implicit attack at the song end.
  const held = new Map()
  let next, onset
  for (let i = entries.length - 1; i >= 0; i--) {
    const { note, original } = entries[i]
    if (note.tick !== onset) {
      next = onset
      onset = note.tick
    }
    if (row.extend && next !== undefined) note.duration = Math.max(note.duration, next - note.tick)
    const following = held.get(note.pitch)
    if (following !== undefined && note.tick + note.duration > following)
      throw new Error(row.name + ' 트랙 ' + original.tick + '틱의 MIDI ' + note.pitch +
        ' 음이 다음 음과 겹칩니다. 더 작은 음가를 선택하거나 트랙을 분리하세요.')
    held.set(note.pitch, note.tick)
  }
  const notes = entries.map(({ original, note }) => {
    if (timingChanged(original, note, source.ppq)) changes.push({
      track: row.id, id: note.id, from: original.tick, duration: original.duration, to: note.tick, length: note.duration,
    })
    return note
  })
  return { notes, positions }
}

function tablature(sheet, row, output, positions) {
  if (percussion(output) || row.staff === 'treble' || row.staff === 'bass') return
  const chosen = row.instrument ?? staffFor(sheet, output)?.instrument
  const instrument = checkedInstrument(chosen ?? instrumentFor(sheet, output))
  // Pins on an incoming guitar must not turn an automatic piano target
  // into tablature. Keep them only if its target really has strings.
  const fretted = instrument.clef === 'treble8' || instrument.clef === 'bass8'
  if (!chosen && row.staff === 'auto' && (!positions.length || !fretted)) return
  return { id: row.id, instrument: { ...instrument, tuning: [...instrument.tuning] }, positions }
}

export function transcribeMidi(source, plan) {
  if (source?.kind !== 'midi') throw new Error('MIDI 파일이나 편집 중인 MIDI 프로젝트를 선택하세요.')
  integer(source.ppq, 1, 0x7fff, 'MIDI의 4분음표당 틱 수')
  const groups = destinations(source, plan)
  const { meters, tempos, tempoChanges, sections, events, ticks } = transcriptionClock(source, plan)
  const changes = [], tracks = [], staves = []
  let endTick = ticks
  for (const group of groups) {
    const { row, target } = group
    const { id, name, program, staff, dotted, triplets, voices } = row
    const { notes, positions } = copyNotes(group, source, meters, changes)
    const track = { id, name: name.trim(), program, channel: target.channel, notes,
      transcription: { dotted, triplets, voices, staff } }
    const tab = tablature(source.sheet, row, track, positions)
    if (tab) staves.push(tab)
    tracks.push(track)
    for (const note of notes) endTick = Math.max(endTick, note.tick + note.duration)
  }
  const sheet = keepStaves({ endTick, sections, staves, clock: null }, tracks)
  const song = { kind: 'midi', title: source.title, ppq, tracks, parts: [], ticks: endTick, meters, tempos, sheet }
  return { song: { ...song, midi: scoreKeys(events, song) }, changes, tempoChanges }
}
