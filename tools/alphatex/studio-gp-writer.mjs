// Write a new score from the editable performance. GP source bytes and
// the original MIDI events stay in Studio, including controller automation.
import { midiSourcePattern, tempoEvent } from './midi-source.mjs'
import { scorePerformance, ticksPerQuarter } from './score-performance.mjs'
import { attackDynamic } from './studio-dynamics.mjs'
import { linksOf, strokesOf } from './studio-joins.mjs'
import { beatStream, gpDurations, gpTimeline, voicesFor } from './studio-gp-rhythm.mjs'
import { instrumentFor, joinsFor, staffFor, stringsFor } from './studio-sheet.mjs'
import { readStudioScore, studioGp } from './studio-web/gp-staff-input.mjs'
import { notationFlags } from './studio-web/gp-track-views.mjs'
import { drumChannel } from './studio-web/harmony.mjs'
import { degreeOf, fingersFor } from './studio-web/score-layout.mjs'

const melodicChannels = 15, octave = 12
const clefs = {
  treble: ['G2', 0], treble8: ['G2', -octave],
  bass: ['F4', 0], bass8: ['F4', -octave],
}
const microseconds = bpm => Math.round(60_000_000 / bpm)
const byTime = (a, b) => a.tick - b.tick || a.pitch - b.pitch || a.duration - b.duration
const fail = where => { throw new Error('다시 읽은 GP에서 ' + where + ' 정보가 달라졌습니다. MIDI로 내보내세요.') }

function masterOf(model, { numerator, denominator, pickup, tempos, tick, end, section }) {
  const master = new model.MasterBar()
  master.timeSignatureNumerator = numerator
  master.timeSignatureDenominator = denominator
  master.isAnacrusis = pickup
  for (const tempo of tempos) {
    const ratio = (tempo.tick - tick) / (end - tick)
    // GPIF tempo reference 2 is a quarter note.
    master.tempoAutomations.push(model.Automation.buildTempoAutomation(false, ratio, tempo.bpm, 2))
  }
  if (section) {
    master.section = new model.Section()
    master.section.text = [section.label, section.chord, section.tonic + ' ' + section.scale].filter(Boolean).join(' · ')
  }
  return master
}

// InstrumentArticulation is indexed by its position in this track's kit.
// Its outputMidiNumber, not that index, is the key Studio must hear.
const drums = new Map([
  [35, 'Acoustic Kick Drum'], [36, 'Kick Drum'], [37, 'Snare'], [38, 'Snare'],
  [42, 'Charley'], [44, 'Charley'], [46, 'Charley'], [49, 'Crash'], [51, 'Ride'],
])
const cymbals = new Set([42, 44, 46, 49, 51, 52, 53, 55, 57, 59])
function percussionNotes(model, track) {
  const indices = new Map(), symbols = model.MusicFontSymbol
  return ({ pitch }) => {
    if (!indices.has(pitch)) {
      const line = 8 - degreeOf({ drum: true }, pitch)
      const heads = cymbals.has(pitch) ? [symbols.NoteheadXBlack, symbols.NoteheadXBlack, symbols.NoteheadXBlack]
        : [symbols.NoteheadBlack, symbols.NoteheadHalf, symbols.NoteheadWhole]
      const articulation = new model.InstrumentArticulation(drums.get(pitch) ?? 'unpitched', line, pitch, ...heads)
      articulation.id = pitch
      indices.set(pitch, track.percussionArticulations.length)
      track.percussionArticulations.push(articulation)
    }
    return { percussionArticulation: indices.get(pitch) }
  }
}

function playableStaff(model, score, sheet, source) {
  const track = new model.Track()
  track.name = source.name
  score.addTrack(track)
  const staff = new model.Staff()
  track.addStaff(staff)
  const sound = source.sound ?? source
  const channel = track.index % melodicChannels
  const drum = source.channel === drumChannel
  const playback = track.playbackInfo
  playback.program = sound.program ?? source.program ?? 0
  playback.primaryChannel = drum ? drumChannel : channel >= drumChannel ? channel + 1 : channel
  playback.secondaryChannel = playback.primaryChannel
  playback.port = 1 + Math.floor(track.index / melodicChannels)
  playback.isMute = !!source.muted
  playback.isSolo = !!source.solo
  // GP's channel strip expresses both controls in sixteenths.
  if (sound.level !== undefined) playback.volume = Math.round(sound.level * 16 / 127)
  if (sound.pan !== undefined) playback.balance = Math.round(sound.pan * 16 / 127)
  staff.isPercussion = drum
  if (drum) {
    staff.showTablature = false
    return { staff, clef: model.Clef.Neutral, noteOf: percussionNotes(model, track) }
  }

  const choice = source.transcription?.staff ?? 'auto'
  const instrument = instrumentFor(sheet, source)
  const pitched = choice === 'treble' || choice === 'bass'
  const [name, transpose] = clefs[pitched ? choice : instrument.clef]
  const clef = model.Clef[name]
  staff.displayTranspositionPitch = transpose
  const stringed = choice === 'tab' || !pitched && (!!staffFor(sheet, source) || transpose !== 0)
  staff.showTablature = stringed
  if (!stringed) return { staff, clef, noteOf: ({ pitch }) => ({ octave: Math.floor(pitch / octave), tone: pitch % octave }) }

  staff.capo = instrument.capo
  staff.stringTuning = new model.Tuning('', [...instrument.tuning], false)
  const fingers = fingersFor(source.notes, instrument, stringsFor(sheet, source))
  const noteOf = note => {
    const finger = fingers.get(note.id)
    if (!finger) throw new Error(source.name + ' 트랙의 MIDI ' + note.pitch + ' 음을 놓을 줄이 없습니다. 튜닝과 겹친 음을 확인하세요.',
      { cause: { kind: 'fingering', track: source.id, pitch: note.pitch } })
    // alphaTab numbers strings from the lowest line, Studio from the top.
    return { string: instrument.tuning.length + 1 - finger.string, fret: finger.fret }
  }
  return { staff, clef, noteOf, fingers }
}

function writeTrack(model, score, sheet, source, bars) {
  const part = playableStaff(model, score, sheet, source)
  const { staff, clef, noteOf, fingers } = part
  const durations = gpDurations(source.transcription)
  const joins = joinsFor(sheet, source), links = fingers ? linksOf(source.notes, fingers, joins, ticksPerQuarter) : new Map()
  const streams = voicesFor(source, staff.isPercussion, staff.isStringed, links).map(notes => {
    // GP looks for the next note of a string in the same voice.
    const own = links.size ? linksOf(notes, fingers, joins, ticksPerQuarter) : links
    for (const { id, tick } of notes) if (links.has(id) && own.get(id)?.note !== links.get(id).note)
      throw new Error(source.name + ' 트랙 ' + (bars.findIndex(({ end }) => tick < end) + 1) + '마디에서 이어지는 두 음이 다른 성부로 나뉘어 슬라이드나 해머온을 GP에 쓸 수 없습니다. 성부 나누기를 끄거나 함께 치는 음의 길이를 맞추세요.',
        { cause: { kind: 'voices', track: source.id, tick } })
    return { beats: beatStream(notes, durations), dynamic: null, last: new Map() }
  })
  for (const [index, timing] of bars.entries()) {
    const bar = new model.Bar()
    bar.clef = clef
    bar.keySignature = timing.key.fifths
    bar.keySignatureType = timing.key.minor
    staff.addBar(bar)
    for (const stream of streams) {
      const voice = new model.Voice()
      bar.addVoice(voice)
      for (const { tick, value, notes } of stream.beats(timing, source.name + ' 트랙 ' + (index + 1) + '마디')) {
        const beat = Object.assign(new model.Beat(), value)
        voice.addBeat(beat)
        stream.dynamic = attackDynamic(notes, tick) ?? stream.dynamic
        if (stream.dynamic) beat.dynamics = stream.dynamic.index
        for (const note of notes) {
          const head = Object.assign(new model.Note(), noteOf(note))
          // Score.finish joins adjacent beats using string or pitch.
          head.isTieDestination = tick > note.tick
          beat.addNote(head)
          stream.last.set(note.id, head)
        }
      }
    }
  }
  // A held note goes on from the last of its tied heads.
  for (const { last } of streams) for (const [id, head] of last) {
    const kind = links.get(id)?.kind
    if (kind === 'slide') head.slideOutType = model.SlideOutType.Legato
    if (kind === 'hammer') head.isHammerPullOrigin = true
  }
  return { ...part, struck: strokesOf(source.notes, links, ticksPerQuarter),
    hammers: [...links.values()].filter(({ kind }) => kind === 'hammer').length }
}

function sameVoice(voice, read) {
  return voice.beats.length === read.beats.length && voice.beats.every((beat, index) => {
    const other = read.beats[index]
    return beat.duration === other.duration && beat.dots === other.dots &&
      beat.tupletNumerator === other.tupletNumerator && beat.tupletDenominator === other.tupletDenominator &&
      beat.notes.length === other.notes.length
  })
}

function checkStaff({ staff, fingers, noteOf, hammers }, read, source, bars) {
  // GP7 also stores strings and frets for piano notes. PartConfiguration
  // records which notation was selected. Check explicit fingerings below.
  if (!read || read.isPercussion !== staff.isPercussion || notationFlags(read) !== notationFlags(staff) ||
      !staff.isPercussion && read.isStringed !== staff.isStringed ||
      read.displayTranspositionPitch !== staff.displayTranspositionPitch ||
      read.track.playbackInfo.program !== staff.track.playbackInfo.program) fail(source.name + ' 트랙')
  for (const [i, expected] of staff.bars.entries()) {
    const bar = read.bars[i]
    if (!bar || bar.keySignature !== expected.keySignature || bar.keySignatureType !== expected.keySignatureType)
      fail(source.name + ' 트랙 ' + (i + 1) + '마디의 조표')
    if (bar.clef !== expected.clef || bar.voices.length !== expected.voices.length ||
        !expected.voices.every((voice, v) => sameVoice(voice, bar.voices[v])))
      fail(source.name + ' 트랙 ' + (i + 1) + '마디의 음자리표·성부·리듬')
  }
  if (!fingers) return
  if (read.capo !== staff.capo || read.tuning.length !== staff.tuning.length ||
    read.tuning.some((pitch, i) => pitch !== staff.tuning[i])) fail(source.name + ' 튜닝')
  const actual = new Map()
  let hammered = 0
  for (const [index, bar] of read.bars.entries()) for (const voice of bar.voices) for (const beat of voice.beats) {
    const tick = bars[index].tick + beat.playbackStart
    for (const note of beat.notes) if (note.isHammerPullOrigin) hammered++
    for (const note of beat.notes) if (!note.isTieDestination) {
      if (!actual.has(tick)) actual.set(tick, new Map())
      actual.get(tick).set(note.string, note.fret)
    }
  }
  for (const note of source.notes) {
    const { string, fret } = noteOf(note)
    if (actual.get(note.tick)?.get(string) !== fret) fail(source.name + ' 운지')
  }
  if (hammered !== hammers) fail(source.name + ' 해머온')
}

// Reopen through the same GP reader and MIDI generator used for imports.
// Checking just the in-memory score would miss a dropped tie or a drum hit
// that comes back as a different kit key.
function verify({ score, bars, midi }, timeline, parts) {
  if (bars.length !== timeline.bars.length || score.tracks.length !== parts.length) fail('마디 또는 트랙')
  const performance = midiSourcePattern(midi)
  const tempos = new Map()
  for (const event of performance.events) {
    const tempo = tempoEvent(event)
    if (tempo) tempos.set(event.tick, tempo.micros)
  }
  for (const [i, expected] of timeline.bars.entries()) {
    const bar = score.masterBars[i]
    if (bars[i].tick !== expected.tick || bars[i].end !== expected.end ||
      bar.timeSignatureNumerator !== expected.numerator || bar.timeSignatureDenominator !== expected.denominator)
      fail((i + 1) + '마디의 박자')
    for (const { tick, bpm } of expected.tempos) if (tempos.get(tick) !== microseconds(bpm)) fail((i + 1) + '마디의 빠르기')
  }
  const actual = parts.map(() => [])
  for (const { track, start, duration, pitch } of performance.notes) actual[track].push({ tick: start, duration, pitch })
  for (const [i, source] of timeline.tracks.entries()) {
    checkStaff(parts[i], score.tracks[i].staves[0], source, bars)
    // A slide is one note as long as all that it goes through.
    const expected = parts[i].struck.toSorted(byTime), received = actual[i].sort(byTime)
    if (received.length !== expected.length) fail(source.name + ' 트랙의 음표')
    for (const [index, note] of expected.entries()) {
      if (byTime(note, received[index]) !== 0) fail(source.name + ' 트랙 ' + (index + 1) + '번째 음의 높이·시작·길이')
    }
  }
}

function reopen(engine, zip, bytes, maxLength) {
  const settings = new engine.Settings()
  settings.importer.maxDecodingBufferSize = Math.min(maxLength, settings.importer.maxDecodingBufferSize)
  const score = readStudioScore(engine, zip, bytes, settings)
  return scorePerformance(engine, { score, settings })
}

export function writeGpScore({ engine, zip }, song, {
  maxLength = new engine.Settings().importer.maxDecodingBufferSize,
  read = bytes => reopen(engine, zip, bytes, maxLength),
} = {}) {
  if (!['phrase', 'midi', 'dawproject'].includes(song.kind)) throw new Error('편집용 MIDI 사본에서 GP 악보를 만드세요.')
  const { model } = engine
  const timeline = gpTimeline(song, maxLength), score = new model.Score()
  score.title = song.title
  for (const bar of timeline.bars) score.addMasterBar(masterOf(model, bar))
  const parts = timeline.tracks.map(track => writeTrack(model, score, song.sheet, track, timeline.bars))
  let bytes, decoded
  try {
    score.finish(new engine.Settings())
    bytes = studioGp(engine, zip, score)
    decoded = read(bytes)
  } catch (cause) {
    throw new Error('GP 악보를 쓰고 다시 읽지 못했습니다. ' + cause.message, { cause })
  }
  verify(decoded, timeline, parts)
  return { bytes, score: decoded.score }
}
