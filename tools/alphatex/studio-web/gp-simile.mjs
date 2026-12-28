import { writtenCapacity } from './gp-capacity.mjs'
import { noteLinks } from './gp-transpose-fingering.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { attr, children, field, gpPlace, integer, one, refs, textOf } from './gp-tree.mjs'
import { barName, measureRepeats } from './musicxml-repeat.mjs'

function problem(bar, reason) {
  throw new Error(barName(bar.staff, bar.index) + ' · ' + reason)
}

// The GP writer always supplies a dynamic and may emit empty property
// containers. Other beat data, including GP fields unknown to the reader,
// cannot be dropped when changing a rest into a repeat sign.
function plainField(node) {
  switch (node.localName) {
    case 'Rhythm': return true
    case 'Dynamic': return node.textContent === 'F' || node.textContent === 'MF'
    case 'ConcertPitchStemOrientation':
    case 'TransposedPitchStemOrientation':
    case 'UserTransposedPitchStemOrientation': return node.textContent === 'Undefined'
    case 'Properties':
    case 'XProperties': return !node.children.length && !node.textContent.trim()
    default: return false
  }
}

function requireBlank(tree, bar, ids) {
  // GP can serialize four slots while the reader materializes only as
  // many voices as this staff uses. A hole never shifts a later voice.
  const count = Math.max(ids.length, bar.voices.length)
  if (!ids.length || count > 4) problem(bar, '성부 위치를 확인하세요.')
  for (let index = 0; index < count; index++) {
    const id = ids[index] ?? '-1'
    const line = bar.voices[index]
    if (!line) {
      if (id === '-1') continue
      problem(bar, '성부 위치를 확인하세요.')
    }
    const { beats } = line
    if (beats.some(b => b.text || b.lyrics?.length || b.hasChord || b.fermata))
      problem(bar, '가사·코드·주석이나 기호가 있습니다. 빈 마디를 선택하세요.')
    if (id === '-1') {
      if (!line.isEmpty || beats.some(b => !b.isEmpty || b.notes.length)) problem(bar, '성부 위치를 확인하세요.')
      continue
    }
    if (line.isEmpty) problem(bar, '성부 위치를 확인하세요.')
    const voice = tree.row('Voices', id)
    const beat = beats[0], pulse = tree.at(voice, 'Beats', 0)
    if (beats.some(b => b.notes.length || b.deadSlapped)) problem(bar, '음표가 있습니다. 빈 마디를 선택하세요.')
    if (beats.length !== 1 || !beat.isFullBarRest || beat.graceType || beat.dots || beat.hasTuplet)
      problem(bar, '나눈 쉼표는 유지합니다. 빈 마디나 온마디 쉼표를 선택하세요.')
    if (!pulse || Array.from(voice.children).some(node => node.localName !== 'Beats') ||
        !Array.from(pulse.children).every(plainField))
      problem(bar, '쉼표에 다른 기호가 있습니다. 빈 마디를 선택하세요.')
  }
}

function plan(staff, index, action, repeats, marks) {
  const { None, Simple, FirstOfDouble, SecondOfDouble } = marks
  const bars = staff.bars
  const cursor = bars[integer(index, 0, bars.length - 1, '마디')]
  if (action === 'clear' || action === 'expand') {
    const match = repeats.get(cursor)
    if (!match) problem(cursor, '앞 마디 반복 기호를 선택하세요.')
    const first = match.start ? index : index - 1
    return bars.slice(first, first + match.size).map(bar => ({ bar, mark: None, source: repeats.get(bar).source }))
  }
  if (action !== 'single' && action !== 'double') throw new Error('앞 마디 반복 방법을 선택하세요.')
  const signs = action === 'single' ? [Simple] : [FirstOfDouble, SecondOfDouble]
  if (index < signs.length) problem(cursor, '반복할 앞 마디가 부족합니다.')
  if (index + signs.length > bars.length) problem(cursor, '두 마디 반복에는 다음 마디도 필요합니다.')
  const rows = signs.map((mark, i) => {
    const bar = bars[index + i], prior = bars[bar.index - signs.length]
    if (bar.simileMark !== None) problem(bar, '기존 반복 기호를 먼저 해제하세요.')
    return { bar, mark, source: repeats.get(prior)?.source ?? prior }
  })
  if (!rows.some(({ source }) => source.voices.some(v => v.beats.some(b => !b.isRest))))
    problem(cursor, '앞 마디에 반복할 음표가 없습니다.')
  return rows
}

function checkReferences(staff, rows, repeats, action, model) {
  const first = rows[0].bar.index, last = rows.at(-1).bar.index
  const side = i => i < first ? -1 : i > last ? 1 : 0
  // Clearing an intermediate sign would silently give the next sign a
  // different source. Expansion preserves that performance in place.
  if (action !== 'expand') for (const [bar, repeat] of repeats) {
    if (bar.staff === staff && side(bar.index) === 1 && side(bar.index - repeat.size) === 0)
      problem(bar, '이 기호가 편집할 마디를 가리킵니다. 뒤 기호를 먼저 펼치거나 해제하세요.')
  }
  if (action === 'clear') return
  function link(from, to) {
    if (!to || from === to) return
    const error = () => problem(from, '반복 범위를 가로지르는 붙임줄이나 연결 주법을 확인하세요.')
    if (side(from.index) !== side(to.index)) error()
    // A beat can expose only one end, e.g. the origin of a legato.
    // Whichever end is copied, its partner must keep the same distance.
    for (const { source, bar } of rows) {
      if (source !== from && source !== to) continue
      const partner = source === from ? to : from
      if (!rows.some(other => other.source === partner &&
          other.bar.index - bar.index === partner.index - source.index)) error()
    }
  }
  for (const bar of staff.bars) for (const voice of bar.voices) for (const beat of voice.beats) {
    if (beat.isLegatoOrigin || beat.graceType) link(bar, beat.nextBeat?.voice.bar)
    if (beat.isContinuedWhammy || beat.graceType === model.GraceType.BeforeBeat)
      link(bar, beat.previousBeat?.voice.bar)
    for (const note of beat.notes) for (const name of noteLinks) link(bar, note[name]?.beat.voice.bar)
  }
}

// The generator plays sound changes attached to the *source* beats.
// An expanded bar uses the track's original changes at the destination.
// A repeated initial program is harmless if that control never changes.
function checkSound(staff, rows, { AutomationType }) {
  const info = staff.track.playbackInfo
  const initial = new Map([[AutomationType.Instrument, info.program], [AutomationType.Bank, info.bank],
    [AutomationType.Volume, info.volume], [AutomationType.Balance, info.balance]])
  const varied = new Set()
  for (const bar of staff.bars) for (const voice of bar.voices) for (const beat of voice.beats)
    for (const event of beat.automations)
      if (initial.has(event.type) && event.value !== initial.get(event.type)) varied.add(event.type)
  if (!varied.size) return
  const changes = bar => bar.voices.flatMap(voice => voice.beats.flatMap(beat => beat.automations
    .filter(event => varied.has(event.type))
    .map(({ type, value }) => ({ tick: beat.playbackStart, type, value }))))
  for (const { source, bar } of rows) {
    const a = changes(source), b = changes(bar)
    if (a.length !== b.length || a.some((event, i) => !same(event, b[i], ['tick', 'type', 'value'])))
      problem(bar, '원래 마디와 악기나 믹스가 바뀌는 지점이 다릅니다. 트랙의 변화를 확인하세요.')
  }
}

const rhythm = ['duration', 'dots', 'tupletNumerator', 'tupletDenominator', 'graceType', 'playbackStart',
  'playbackDuration', 'dynamics', 'text', 'chordId', 'pickStroke', 'brushType', 'brushDuration', 'deadSlapped',
  'isLegatoOrigin', 'isLegatoDestination', 'isContinuedWhammy', 'whammyBarType', 'slap', 'pop', 'tap', 'rasgueado']
const tone = ['realValue', 'string', 'fret', 'percussionArticulation', 'isDead', 'isTieOrigin', 'isTieDestination',
  'harmonicType', 'harmonicValue', 'isHammerPullOrigin', 'slideInType', 'slideOutType', 'isPalmMute',
  'isLetRing', 'isStaccato', 'accentuated', 'vibrato', 'bendType', 'trillValue', 'isGhost', 'ornament',
  'leftHandFinger', 'rightHandFinger']
// An absent percussion articulation on a guitar or a missing fret on a
// drum is NaN. It must match only the same absence on the reopened note.
const same = (a, b, fields) => fields.every(key => Object.is(a[key], b[key]))
const written = voice => !voice || voice.isEmpty ? [] : voice.beats
const sameCurve = (a, b) => a?.length === b?.length && (!a || a.every((p, i) =>
  p.offset === b[i].offset && p.value === b[i].value))

// A repeat plays the source beat with its original neighbours. A written
// copy has new neighbours, which can extend a ringing note past the sign.
function sustain(note) {
  if (!note.isLetRing || note.isDead || note.isPalmMute || note.isStaccato) return 0
  const { beat } = note, limit = beat.voice.bar.masterBar.calculateDuration()
  let duration = beat.playbackDuration
  for (let next = beat.nextBeat; next; next = next.nextBeat) {
    if (next.isRest || note.isStringed && next.hasNoteOnString(note.string)) break
    duration = next.absolutePlaybackStart + next.playbackDuration - beat.absolutePlaybackStart
    if (duration > limit) return limit
  }
  return duration
}

// For a copied link, compare positions relative to the new bar. Even an
// untouched tie can acquire a different origin when a note is inserted
// between the original endpoints.
function sameLink(note, copy, offset) {
  if (!note || !copy) return !note && !copy
  const before = note.beat.voice, after = copy.beat.voice
  return before.bar.index + offset === after.bar.index && before.index === after.index &&
    note.beat.index === copy.beat.index && note.index === copy.index
}

function verifyVoices(source, bar) {
  const offset = bar.index - source.index
  for (let i = 0; i < Math.max(source.voices.length, bar.voices.length); i++) {
    const before = written(source.voices[i]), after = written(bar.voices[i])
    if (before.length !== after.length) problem(bar, '다시 연 성부의 박 수가 달라져 편집을 취소했습니다.')
    for (const [j, beat] of before.entries()) {
      const next = after[j], words = beat.lyrics ?? [], lyrics = next.lyrics ?? []
      if (!same(beat, next, rhythm) || !sameCurve(beat.whammyBarPoints, next.whammyBarPoints) ||
          beat.notes.length !== next.notes.length || beat.tremoloPicking?.marks !== next.tremoloPicking?.marks ||
          words.length !== lyrics.length || words.some((word, k) => word !== lyrics[k]))
        problem(bar, '다시 연 박의 음가나 가사·기호가 달라져 편집을 취소했습니다.')
      for (const [k, note] of beat.notes.entries()) {
        const copy = next.notes[k]
        if (!same(note, copy, tone) || !sameCurve(note.bendPoints, copy.bendPoints) ||
            noteLinks.some(key => !sameLink(note[key], copy[key], offset)))
          problem(bar, '다시 연 음표의 실음·운지나 연결 주법이 달라져 편집을 취소했습니다.')
        if (sustain(note) !== sustain(copy)) problem(bar, '렛 링으로 울리는 길이가 달라져 편집을 취소했습니다.')
      }
    }
  }
}

export function editSimile({ track, staff, bar }, action, model) {
  const at = index => ({ track, staff, bar: index })
  return (tree, score) => {
    const stave = selectedStaff(score, at(bar))
    const repeats = measureRepeats(score, model)
    const rows = plan(stave, bar, action, repeats, model.SimileMark)
    checkReferences(stave, rows, repeats, action, model)
    if (action !== 'clear') checkSound(stave, rows, model)
    for (const row of rows) {
      const { bar: target, source } = row
      const { measure } = gpPlace(tree, score, at(target.index))
      if (!measure || children(measure, 'SimileMark').length > 1 ||
          one(measure, 'SimileMark') && textOf(measure, 'SimileMark') !== model.SimileMark[target.simileMark])
        problem(target, '원래 반복 기호를 확인할 수 없습니다.')
      if (action === 'clear') continue
      const slots = refs(measure, 'Voices')
      requireBlank(tree, target, slots)
      for (const voice of source.voices) {
        const meter = writtenCapacity(score, { ...at(source.index), voice: voice.index })
        if (meter.status === 'invalid' || meter.status === 'over') problem(source, meter.reason)
      }
      if (action === 'expand') {
        if (source.masterBar.tripletFeel !== target.masterBar.tripletFeel)
          problem(target, '스윙 설정이 달라 같은 리듬으로 펼칠 수 없습니다.')
        const original = gpPlace(tree, score, at(source.index)).measure
        row.ids = refs(original, 'Voices')
        if (row.ids.slice(slots.length).some(id => id !== '-1')) problem(target, '원래 마디의 성부 칸 수를 확인하세요.')
        row.ids = row.ids.slice(0, slots.length)
        while (row.ids.length < slots.length) row.ids.push('-1')
      } else row.ids = slots.map(() => '-1')
    }
    for (const { bar: target, mark, ids } of rows) {
      const { measure } = gpPlace(tree, score, at(target.index), 'bar')
      field(measure, 'SimileMark', mark === model.SimileMark.None ? null : model.SimileMark[mark])
      // The reader needs an independent Voice per occurrence, including
      // holes for inactive voices. Beats and notes detach on first edit.
      if (ids) tree.setLinks(measure, 'Voices', ids.map(id =>
        id === '-1' ? id : attr(tree.create('Voices', tree.row('Voices', id)), 'id')))
    }
    return ({ score: next }) => {
      const resolved = measureRepeats(next, model)
      const saved = selectedStaff(next, at(bar))
      if (saved.bars.length !== stave.bars.length) throw new Error('다시 연 보표의 마디 수가 달라졌습니다.')
      for (const original of stave.bars) {
        const actual = saved.bars[original.index], row = rows.find(item => item.bar === original)
        if (actual.simileMark !== (row?.mark ?? original.simileMark))
          problem(actual, '반복 기호나 성부를 다시 읽지 못했습니다.')
        if (row && row.mark !== model.SimileMark.None) {
          if (!actual.isEmpty || resolved.get(actual)?.source.index !== row.source.index)
            problem(actual, '다시 연 반복 기호의 원래 마디가 달라졌습니다.')
        } else verifyVoices(row && action === 'expand' ? row.source : original, actual)
      }
    }
  }
}
