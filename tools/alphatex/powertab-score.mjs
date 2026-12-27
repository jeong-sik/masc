import { powerTabTiming } from './powertab-score-timing.mjs'
import { powerTabParts } from './powertab-score-parts.mjs'
import { checkPowerTabCopy } from './powertab-score-check.mjs'
import { integer } from './studio-web/gp-tree.mjs'

// Use independent channel pairs for melodic parts, skipping the drum channel.
const channels = [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14]
const pairs = channels.length / 2
// Mandatory fields in the GPIF writer, excluding names, IDs, values and
// optional techniques. The reader checks the final uncompressed size.
const minMaster = '<MasterBar><Key><AccidentalCount/><Mode/><Sharps/></Key><Time/><Bars/></MasterBar>'.length
const minBar = '<Bar><Voices></Voices><Clef></Clef></Bar><Voice><Beats></Beats></Voice>'.length
const minBeat = '<Beat><Dynamic/><Rhythm/><ConcertPitchStemOrientation>Undefined</ConcertPitchStemOrientation></Beat>'.length
const minNote = '<Note><Properties/><InstrumentArticulation>0</InstrumentArticulation></Note>'.length +
  2 * '<Property name=""><Pitch><Step/><Accidental/><Octave/></Pitch></Property>'.length +
  3 * '<Property name=""></Property>'.length // string, fret and MIDI
const unusableXml = /[^\u0009\u000a\u000d\u0020-\ud7ff\ue000-\ufffd\u{10000}-\u{10ffff}]|\]\]>/u
function text(value = '') {
  if (typeof value !== 'string' || unusableXml.test(value)) throw new Error('PowerTab에 GP 파일로 옮길 수 없는 문자가 있습니다.')
  return value
}

function headings(doc, warn) {
  const transcribers = [...new Set([doc.guitarTranscriber, doc.bassTranscriber].filter(Boolean))]
  const notes = [...new Set([doc.notes, doc.guitarNotes, doc.bassNotes].filter(Boolean))]
  if (doc.lyrics) {
    notes.push(doc.lyrics)
    warn('lyrics', '박에 배정되지 않은 원문 가사는 악보 메모에 넣었습니다.')
  }
  return {
    title: text(doc.title), subTitle: text(doc.subtitle), artist: text(doc.artist),
    music: text(doc.composer || doc.author), words: text(doc.lyricist), copyright: text(doc.copyright),
    tab: text(transcribers.join(' / ')), notices: text(notes.join('\n')),
    instructions: doc.arranger ? '편곡 · ' + text(doc.arranger) : '',
  }
}

function addMaster(model, score, row) {
  const master = new model.MasterBar()
  master.timeSignatureNumerator = row.numerator
  master.timeSignatureDenominator = row.denominator
  master.isAnacrusis = row.length < row.capacity
  master.isRepeatStart = row.repeatStart
  master.repeatCount = row.repeatCount
  if (row.section) {
    master.section = new model.Section()
    master.section.marker = text(row.section.letter)
    master.section.text = text(row.section.description)
  }
  for (const [tick, { bpm, description }] of [...row.tempos].sort(([a], [b]) => a - b)) {
    // Even in a pickup GPIF positions are relative to the full meter.
    const position = tick / row.capacity
    const change = model.Automation.buildTempoAutomation(false, position, bpm, 2)
    change.text = text(description)
    master.tempoAutomations.push(change)
  }
  score.addMasterBar(master)
}

function addNote(model, staff, beat, pulse, item, warn) {
  const { where } = pulse
  const note = new model.Note()
  note.string = staff.tuning.length - item.string
  note.fret = item.fret
  note.isTieDestination = !!item.tie
  note.isHammerPullOrigin = !!(item.hammer || item.pullOff)
  note.isDead = !!item.dead
  note.isGhost = !!item.ghost
  note.isPalmMute = !!pulse.palmMute
  note.isLetRing = !!pulse.letRing
  note.isStaccato = !!pulse.staccato
  if (item.harmonic) {
    note.harmonicType = model.HarmonicType.Natural
    note.harmonicValue = item.fret
    if (!note.harmonicPitch) throw new Error(where + '의 하모닉스 위치를 GP 음높이로 바꿀 수 없습니다.')
  }
  if (item.slide) {
    const { into, out, steps } = item.slide
    integer(into, 0, 6, where + ' 슬라이드 시작')
    integer(out, 0, 4, where + ' 슬라이드 끝')
    const enter = model.SlideInType, leave = model.SlideOutType
    note.slideInType = [enter.None, enter.IntoFromBelow, enter.IntoFromAbove][into] ?? enter.None
    note.slideOutType = [leave.None, leave.Shift, leave.Legato, leave.OutDown, leave.OutUp][out]
    if (steps) warn('slide', where + ' 등 슬라이드의 방향과 연결은 유지하고 이동 폭은 GP 기본값을 씁니다.')
  }
  if (item.bend) warn('bend', where + ' 등 음표의 벤드 곡선은 GP 사본에 옮기지 못했습니다.')
  beat.addNote(note)
}

function addTrack(model, score, track, masters, warn) {
  const part = new model.Track(), staff = new model.Staff()
  part.name = text(track.name)
  part.systemsLayout = track.layout.slice()
  score.addTrack(part)
  part.addStaff(staff)
  const channel = 2 * (part.index % pairs)
  Object.assign(part.playbackInfo, {
    program: track.program, volume: track.volume, balance: track.balance, port: 1 + Math.floor(part.index / pairs),
    primaryChannel: channels[channel], secondaryChannel: channels[channel + 1],
  })
  staff.capo = track.capo
  staff.stringTuning = new model.Tuning(text(track.tuningName), track.tuning.slice(), false)
  staff.displayTranspositionPitch = -track.notationOffset
  staff.showStandardNotation = staff.showTablature = true
  for (const [index, lines] of track.bars.entries()) {
    const bar = new model.Bar()
    bar.clef = track.clefs[index] === 'bass' ? model.Clef.F4 : model.Clef.G2
    bar.keySignature = masters[index].keySignature
    bar.keySignatureType = masters[index].minor ? model.KeySignatureType.Minor : model.KeySignatureType.Major
    staff.addBar(bar)
    for (const line of lines) {
      const voice = new model.Voice()
      bar.addVoice(voice)
      if (!line.length) {
        const empty = new model.Beat()
        empty.isEmpty = true
        voice.addBeat(empty)
      }
      for (const pulse of line) {
        if (!pulse.notes.length && (pulse.palmMute || pulse.letRing || pulse.staccato))
          warn('rest', pulse.where + ' 등 쉼표에 붙은 주법은 옮기지 않았습니다.')
        const beat = new model.Beat()
        beat.duration = pulse.duration
        beat.dots = pulse.dots
        if (pulse.tuplet) {
          beat.tupletNumerator = pulse.tuplet.actual
          beat.tupletDenominator = pulse.tuplet.normal
        }
        for (const note of pulse.notes) addNote(model, staff, beat, pulse, note, warn)
        voice.addBeat(beat)
      }
    }
  }
}

function budget(settings) {
  let room = settings.importer.maxDecodingBufferSize
  return ({ masters = 0, bars = 0, beats = 0, notes = 0 }) => {
    room -= masters * minMaster + bars * minBar + beats * minBeat + notes * minNote
    if (room < 0) throw new Error('GP 사본의 악보 크기가 기보 엔진의 읽기 한도를 넘습니다.')
  }
}

// The browser needs the same meter decision as the installed command.
// Check timing without building, exporting or reopening a second GP score.
export function powerTabFirstBar(engine, document) {
  try {
    powerTabTiming(document, undefined, () => {}, budget(new engine.Settings()))
    return null
  } catch (error) {
    if (error.code !== 'PTB_FIRST_BAR') throw error
    const { code, message, usedTicks, fullTicks } = error
    return { code, message, usedTicks, fullTicks }
  }
}

// Keep the PowerTab bytes and the decoded document entirely outside the
// GP editor. Only hand out the bytes that passed the second reader.
export function powerTabScore(engine, document, { firstBar } = {}) {
  const warnings = new Map()
  const warn = (key, value) => { if (!warnings.has(key)) warnings.set(key, value) }
  const settings = new engine.Settings()
  const reserve = budget(settings)
  const timing = powerTabTiming(document, firstBar, warn, reserve)
  const tracks = powerTabParts(timing, reserve, warn)
  const info = headings(document, warn)
  const { model } = engine, score = Object.assign(new model.Score(), info)
  score.systemsLayout = timing.parts[0].layout.slice()
  for (const bar of timing.masters) addMaster(model, score, bar)
  for (const track of tracks) addTrack(model, score, track, timing.masters, warn)
  let bytes, reopened
  try {
    score.finish(settings)
    bytes = new engine.exporter.Gp7Exporter().export(score)
    reopened = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  } catch (cause) {
    throw new Error('PowerTab의 GP 사본을 쓰고 다시 열지 못했습니다. ' + cause.message, { cause })
  }
  checkPowerTabCopy(model, reopened, info, timing, tracks)
  return { score: reopened, bytes, warnings: [...new Set([...document.warnings, ...warnings.values()])] }
}
