import { openGpArchive } from './gp-archive.mjs'
import { copyBeats } from './gp-beat-clip.mjs'
import { spans, writtenRow } from './gp-beat-clip-links.mjs'
import { studioGp } from './gp-staff-input.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'
import { problem } from './gp-transpose-fingering.mjs'
import { format, version, dynamics } from './gp-voice-data.mjs'
import { beatArticulation, markLabels, noteArticulation, restoreArticulation } from './gp-voice-marks.mjs'

function transferable({ beat, pos }, { pulse, heads }, staff, tuning, model) {
  // Text, lyrics, mix events and attached files never enter the packet.
  // Do not turn attacks that depend on an effect into ordinary notes.
  if (beat.graceType || beat.isLegatoOrigin || beat.isLegatoDestination ||
      beat.deadSlapped || beat.tap || beat.brushType || beat.hasRasgueado || beat.isTremolo || beat.golpe)
    problem({ pos }, '이 박의 주법은 창 사이에서 옮길 수 없습니다.')
  const notes = beat.notes.map((note, index) => {
    if (note.isTrill || note.isDead || note.isLetRing || note.isLeftHandTapped ||
        note.slurOrigin || note.slurDestination)
      problem({ pos }, '연결 주법이나 음높이·길이가 변하는 음은 옮길 수 없습니다.')
    if ([note.slideTarget, note.hammerPullDestination].some(next => next && next.string !== note.string))
      problem({ pos }, '다른 줄의 음으로 이어지는 주법은 옮길 수 없습니다.')
    // The string and fret describe the base note. Check the sounding
    // pitch separately when the local GP reader applies the harmonic.
    const pitch = staff.isPercussion
      ? staff.track.percussionArticulations[note.percussionArticulation]?.outputMidiNumber : note.realValueWithoutHarmonic
    return { pitch, string: tuning.length ? tuning.length + 1 - note.string : 0, fret: tuning.length ? note.fret : 0,
      from: note.isTieDestination, to: note.isTieOrigin, marks: noteArticulation(heads[index], note, model),
      staccato: note.isStaccato, palmMute: note.isPalmMute, ghost: note.isGhost }
  })
  return { duration: beat.duration, dots: beat.dots, marks: beatArticulation(pulse, beat),
    num: beat.hasTuplet ? beat.tupletNumerator : 1, den: beat.hasTuplet ? beat.tupletDenominator : 1,
    dynamic: dynamics.find(name => model.DynamicValue[name] === beat.dynamics), notes }
}

export function values(current, start, end, unit, model) {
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
      beats: selected.map(item => transferable(item, writtenRow(tree, item), staff, tuning, model)) }
  })
  return { format, version, unit, tuning, capo: strings?.capo ?? 0, drums: staff.isPercussion, bars }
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
export function localCopy(data, target, { engine, zip }) {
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
  const archive = openGpArchive(studioGp(engine, zip, score), { engine, zip })
  restoreArticulation(archive, data, target)
  const { current } = archive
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

export function replacements(staff, start, last, data) {
  let notes = 0, words = false, incoming = 0, rests = 0
  for (let bar = start.bar; bar <= last.bar; bar++) {
    const beats = staff.bars[bar].voices[start.voice]?.beats ?? []
    const first = bar === start.bar ? start.beat : 0
    const limit = bar === last.bar && last.beat !== undefined ? last.beat + 1 : beats.length
    for (const beat of beats.slice(first, limit)) {
      notes += beat.notes.length
      if (beat.text || beat.lyrics?.some(Boolean)) words = true
    }
  }
  for (const bar of data.bars) for (const beat of bar.beats) {
    incoming += beat.notes.length
    if (!beat.notes.length) rests++
  }
  const marks = markLabels(data)
  return '음표 ' + notes + '개 → ' + incoming + '개' + (rests ? ' · 쉼표 ' + rests + '개' : '') +
    (marks ? ' · 주법 ' + marks : '') +
    (words ? ' · 이 구간의 가사와 지시문도 지워집니다.' : '')
}
