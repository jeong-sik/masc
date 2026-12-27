// Write a new score from the editable performance. GP source bytes and
// the original MIDI events stay in Studio, including controller automation.
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { studioGp } from './studio-web/gp-staff-input.mjs'
import { midiSourcePattern, tempoEvent } from './midi-source.mjs'
import { playScore } from './score-midi.mjs'
import { attackDynamic } from './studio-dynamics.mjs'
import { beatStream, gpDurations, gpTimeline, voicesFor } from './studio-gp-rhythm.mjs'
import { instrumentFor, staffFor, stringsFor } from './studio-sheet.mjs'
import { drumChannel } from './studio-web/harmony.mjs'
import { degreeOf, fingersFor } from './studio-web/score-layout.mjs'

const { model, Settings } = engine
const melodicChannels = 15, octave = 12
const clefs = {
  treble: [model.Clef.G2, 0], treble8: [model.Clef.G2, -octave],
  bass: [model.Clef.F4, 0], bass8: [model.Clef.F4, -octave],
}
const microseconds = bpm => Math.round(60_000_000 / bpm)
const byTime = (a, b) => a.tick - b.tick || a.pitch - b.pitch || a.duration - b.duration
const fail = where => { throw new Error('다시 읽은 GP에서 ' + where + ' 정보가 달라졌습니다. MIDI로 내보내세요.') }

function masterOf({ numerator, denominator, pickup, tempos, tick, end, section }) {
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
function percussionNotes(track) {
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

function playableStaff(score, sheet, source) {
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
    return { staff, clef: model.Clef.Neutral, noteOf: percussionNotes(track) }
  }

  const instrument = instrumentFor(sheet, source)
  const [clef, transpose] = clefs[instrument.clef]
  staff.displayTranspositionPitch = transpose
  const stringed = !!staffFor(sheet, source) || transpose !== 0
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

function writeTrack(score, sheet, source, bars, durations) {
  const part = playableStaff(score, sheet, source)
  const { staff, clef, noteOf } = part
  const streams = voicesFor(source, staff.isPercussion).map(notes => ({ beats: beatStream(notes, durations), dynamic: null }))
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
        }
      }
    }
  }
  return part
}

function checkStaff({ staff, fingers, noteOf }, read, source, bars) {
  if (!read || read.isPercussion !== staff.isPercussion || !staff.isPercussion && read.isStringed !== staff.isStringed ||
      read.showTablature !== staff.showTablature) fail(source.name + ' 트랙')
  for (const [i, expected] of staff.bars.entries()) {
    const bar = read.bars[i]
    if (!bar || bar.keySignature !== expected.keySignature || bar.keySignatureType !== expected.keySignatureType)
      fail(source.name + ' 트랙 ' + (i + 1) + '마디의 조표')
  }
  if (!fingers) return
  if (read.capo !== staff.capo || read.tuning.length !== staff.tuning.length ||
    read.tuning.some((pitch, i) => pitch !== staff.tuning[i])) fail(source.name + ' 튜닝')
  const actual = new Map()
  for (const [index, bar] of read.bars.entries()) for (const voice of bar.voices) for (const beat of voice.beats) {
    const tick = bars[index].tick + beat.playbackStart
    for (const note of beat.notes) if (!note.isTieDestination) {
      if (!actual.has(tick)) actual.set(tick, new Map())
      actual.get(tick).set(note.string, note.fret)
    }
  }
  for (const note of source.notes) {
    const { string, fret } = noteOf(note)
    if (actual.get(note.tick)?.get(string) !== fret) fail(source.name + ' 운지')
  }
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
    const expected = source.notes.toSorted(byTime), received = actual[i].sort(byTime)
    if (received.length !== expected.length) fail(source.name + ' 트랙의 음표')
    for (const [index, note] of expected.entries()) {
      if (byTime(note, received[index]) !== 0) fail(source.name + ' 트랙 ' + (index + 1) + '번째 음의 높이·시작·길이')
    }
  }
}

export function guitarProBytes(song) {
  if (!['phrase', 'midi', 'dawproject'].includes(song.kind)) throw new Error('편집용 MIDI 사본에서 GP 악보를 만드세요.')
  const timeline = gpTimeline(song), score = new model.Score()
  score.title = song.title
  for (const bar of timeline.bars) score.addMasterBar(masterOf(bar))
  const durations = gpDurations()
  const parts = timeline.tracks.map(track => writeTrack(score, song.sheet, track, timeline.bars, durations))
  let bytes, decoded
  try {
    score.finish(new Settings())
    bytes = studioGp(engine, zip, score)
    decoded = playScore(bytes)
  } catch (cause) {
    throw new Error('GP 악보를 쓰고 다시 읽지 못했습니다. ' + cause.message, { cause })
  }
  verify(decoded, timeline, parts)
  return bytes
}
