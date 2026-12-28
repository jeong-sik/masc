import { openGpArchive } from './gp-archive.mjs'
import { copyBeats, pasteBeats, pasteVoiceBars } from './gp-beat-clip.mjs'
import { spans, writtenRow } from './gp-beat-clip-links.mjs'
import { beatSpan, isBeatRange, passageName } from './gp-beat-selection.mjs'
import { selectedBars } from './gp-selection.mjs'
import { studioGp } from './gp-staff-input.mjs'
import { selectedStaff, writtenInstrument } from './gp-transpose-instrument.mjs'
import { problem } from './gp-transpose-fingering.mjs'
import { format, version, dynamics, passageData, passageText } from './gp-voice-data.mjs'

function address(current, pos, unit) {
  if (pos?.selected === false || !pos) throw new Error('보낼 박이나 마디를 먼저 선택하세요.')
  if (unit === 'beats') return beatSpan(pos)
  const staff = selectedStaff(current.score, pos)
  const { first, last } = selectedBars(pos)
  const length = staff.bars[last]?.voices[pos.voice]?.beats.length
  if (!length) throw new Error('선택한 마지막 마디의 성부에 박이 없습니다.')
  return { start: { ...pos, bar: first, beat: 0 }, end: { ...pos, bar: last, beat: length - 1 } }
}

function transferable({ beat, pos }, staff, tuning, model) {
  // Text, lyrics, mix events and attached files never enter the packet.
  // Do not turn attacks that depend on an effect into ordinary notes.
  if (beat.graceType || beat.isLegatoOrigin || beat.isLegatoDestination || beat.hasWhammyBar ||
      beat.deadSlapped || beat.tap || beat.slap || beat.pop || beat.brushType || beat.hasRasgueado ||
      beat.isTremolo || beat.vibrato || beat.fade || beat.wahPedal || beat.pickStroke)
    problem({ pos }, '이 박의 주법은 창 사이에서 옮길 수 없습니다.')
  const notes = beat.notes.map(note => {
    if (note.hasBend || note.harmonicType || note.isTrill || note.isDead || note.isLetRing ||
        note.slideInType || note.slideOutType || note.isHammerPullOrigin || note.isLeftHandTapped ||
        note.ornament || note.vibrato || note.accentuated || note.slurOrigin || note.slurDestination)
      problem({ pos }, '연결 주법이나 음높이·길이·강세가 변하는 음은 옮길 수 없습니다.')
    const pitch = staff.isPercussion
      ? staff.track.percussionArticulations[note.percussionArticulation]?.outputMidiNumber : note.realValue
    return { pitch, string: tuning.length ? tuning.length + 1 - note.string : 0, fret: tuning.length ? note.fret : 0,
      from: note.isTieDestination, to: note.isTieOrigin,
      staccato: note.isStaccato, palmMute: note.isPalmMute, ghost: note.isGhost }
  })
  return { duration: beat.duration, dots: beat.dots,
    num: beat.hasTuplet ? beat.tupletNumerator : 1, den: beat.hasTuplet ? beat.tupletDenominator : 1,
    dynamic: dynamics.find(name => model.DynamicValue[name] === beat.dynamics), notes }
}

function values(current, start, end, unit, model) {
  const { tree, score } = current
  const { staff, rows } = spans(tree, score, start, { end })
  const strings = writtenInstrument(tree, score, start)
  // Use sounding opens. The receiver's pitch planner applies its own
  // transposition when it converts the fragment to the destination staff.
  const tuning = strings ? strings.tuning.map(value => value - staff.transpositionPitch) : []
  const bars = rows.map(({ bar, selected }) => {
    const master = bar.masterBar
    if (master.isFreeTime || unit === 'bars' && master.isAnacrusis)
      throw new Error('자유 박자와 못갖춘마디 전체는 다른 창에 옮길 수 없습니다.')
    return { numerator: master.timeSignatureNumerator, denominator: master.timeSignatureDenominator,
      beats: selected.map(item => {
        writtenRow(tree, item)
        return transferable(item, staff, tuning, model)
      }) }
  })
  return { format, version, unit, tuning, capo: strings?.capo ?? 0, drums: staff.isPercussion, bars }
}

export function writePassage(current, pos, { engine }) {
  const unit = isBeatRange(pos) ? 'beats' : 'bars'
  const { start, end } = address(current, pos, unit)
  return passageText(values(current, start, end, unit, engine.model))
}

function drumKey(track, pitch) {
  const hits = track.percussionArticulations
  const at = hits.findIndex(hit => hit.outputMidiNumber === pitch)
  if (at < 0 || hits.some((hit, index) => index !== at && hit.outputMidiNumber === pitch))
    throw new Error('받는 키트에서 MIDI ' + pitch + '에 해당하는 타악기 하나를 찾을 수 없습니다.')
  return at
}

function localPart(model, score, data, target) {
  const track = new model.Track(), staff = new model.Staff()
  score.addTrack(track)
  track.addStaff(staff)
  staff.showStandardNotation = true
  track.playbackInfo.primaryChannel = data.drums ? 9 : 0
  track.playbackInfo.secondaryChannel = data.drums ? 9 : 1
  if (data.drums) {
    staff.isPercussion = true
    // Use definitions from the receiving kit only, never names or XML
    // supplied by the sender. Do not let the writer mutate the live kit.
    for (const hit of target.track.percussionArticulations)
      track.percussionArticulations.push(Object.assign(new model.InstrumentArticulation(), hit))
  } else if (data.tuning.length) {
    track.playbackInfo.program = 25
    staff.displayTranspositionPitch = -12
    staff.stringTuning = new model.Tuning('', data.tuning.slice(), false)
    staff.capo = data.capo
    staff.showTablature = true
  } else track.playbackInfo.program = 0
  return staff
}

function addBeat(model, voice, data, row, staff) {
  const beat = new model.Beat()
  voice.addBeat(beat)
  beat.duration = row.duration
  beat.dots = row.dots
  if (row.num !== row.den) {
    beat.tupletNumerator = row.num
    beat.tupletDenominator = row.den
  }
  beat.dynamics = model.DynamicValue[row.dynamic]
  for (const head of row.notes) {
    const note = new model.Note()
    if (data.drums) note.percussionArticulation = drumKey(staff.track, head.pitch)
    else if (data.tuning.length) {
      note.string = data.tuning.length + 1 - head.string
      note.fret = head.fret
    } else {
      note.octave = Math.floor(head.pitch / 12)
      note.tone = head.pitch % 12
    }
    note.isTieDestination = head.from
    note.isStaccato = head.staccato
    note.isPalmMute = head.palmMute
    note.isGhost = head.ghost
    beat.addNote(note)
  }
}

// Only locally constructed notes reach the GP writer. Reopen once and
// compare all supported values before using the ordinary clipboard.
function localCopy(data, target, { engine, zip }) {
  const { model } = engine, score = new model.Score()
  const staff = localPart(model, score, data, target)
  for (const measure of data.bars) {
    const master = new model.MasterBar()
    master.timeSignatureNumerator = measure.numerator
    master.timeSignatureDenominator = measure.denominator
    score.addMasterBar(master)
    const bar = new model.Bar(), voice = new model.Voice()
    if (data.drums) bar.clef = model.Clef.Neutral
    staff.addBar(bar)
    bar.addVoice(voice)
    for (const row of measure.beats) addBeat(model, voice, data, row, staff)
  }
  score.finish(new engine.Settings())
  const { current } = openGpArchive(studioGp(engine, zip, score), { engine, zip })
  const start = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
  const end = { ...start, bar: data.bars.length - 1, beat: data.bars.at(-1).beats.length - 1 }
  const reopened = values(current, start, end, data.unit, model)
  if (!sameValues(data, reopened)) throw new Error('다시 연 악보 조각의 음표나 박이 달라 옮기지 않았습니다.')
  return copyBeats(current, start, end)
}

function sameValues(a, b) {
  if (a === b) return true
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || Array.isArray(a) !== Array.isArray(b)) return false
  const keys = Object.keys(a)
  return keys.length === Object.keys(b).length && keys.every(key => sameValues(a[key], b[key]))
}

function replacements(staff, start, last, data) {
  let notes = 0, words = false, incoming = 0
  for (let bar = start.bar; bar <= last.bar; bar++) {
    const beats = staff.bars[bar].voices[start.voice]?.beats ?? []
    const first = bar === start.bar ? start.beat : 0
    const limit = bar === last.bar && last.beat !== undefined ? last.beat + 1 : beats.length
    for (const beat of beats.slice(first, limit)) {
      notes += beat.notes.length
      if (beat.text || beat.lyrics?.some(Boolean)) words = true
    }
  }
  for (const bar of data.bars) for (const beat of bar.beats) incoming += beat.notes.length
  return '음표 ' + notes + '개 → ' + incoming + '개' + (words ? ' · 이 구간의 가사와 지시문도 지워집니다.' : '')
}

export function readPassage(text, current, pos, deps) {
  if (!pos || pos.selected === false) throw new Error('받을 위치를 선택하세요.')
  const data = passageData(text)
  const staff = selectedStaff(current.score, pos)
  if (staff.isPercussion !== data.drums) throw new Error('같은 종류의 악기를 선택하세요. 드럼은 드럼으로만 옮길 수 있습니다.')
  const first = isBeatRange(pos) ? beatSpan(pos).start : { ...pos, bar: selectedBars(pos).first }
  const whole = data.unit === 'bars'
  const start = { ...first, beat: whole ? 0 : first.beat, note: 0 }
  const count = data.bars.reduce((sum, bar) => sum + bar.beats.length, 0)
  const last = whole ? { bar: start.bar + data.bars.length - 1 }
    : spans(current.tree, current.score, start, { count }).selected.at(-1).pos
  if (last.bar >= staff.bars.length) throw new Error('받을 마디가 부족합니다. 먼저 마디를 더 만드세요.')
  const clip = localCopy(data, staff, deps)
  const move = { unit: data.unit, bar: last.bar, anchor: start.bar, beat: last.beat ?? 0, note: 0,
    ...(!whole && { anchorBeat: start.beat }) }
  const paste = whole ? pasteVoiceBars(clip, start) : pasteBeats(clip, start, { mode: 'replace' })
  return { move, description: (pos.track + 1) + '번 트랙 · ' + (pos.staff + 1) + '번 보표 · ' +
    (pos.voice + 1) + '성부 · ' + passageName(move) + ' 교체 · ' + count + '개 박 · ' + replacements(staff, start, last, data),
    change(tree, score, ...rest) {
      if (score !== current.score) throw new Error('악보가 바뀌었습니다. 받을 위치를 다시 확인하세요.')
      return paste(tree, score, ...rest)
    } }
}
