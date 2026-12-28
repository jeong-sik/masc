import { meter, checkTuning } from './ascii-tab-values.mjs'
import { durations } from './gp-rhythm.mjs'
import { integer, scoreText } from './gp-tree.mjs'
import { minStrings, maxStrings } from './gp-transpose-instrument.mjs'
import { slideNeedsTarget, writtenDuration } from './gp-beat-check.mjs'
import { checkArticulation } from './gp-voice-marks.mjs'
import { checkedBpm, tempoUnits } from './gp-measures.mjs'
import { offsetIn } from '../score-mix.mjs'

// This is an explicitly pasted text fragment. Bound the input before
// parsing it or expanding a beat into score objects and GPIF rows.
export const maxPassageText = 1024 * 1024
export const format = 'masc.gp.voice'
export const partsFormat = 'masc.gp.parts'
export const partsVersion = 3
export const version = 2
const lengths = new Set(Object.keys(durations).map(writtenDuration))
export const dynamics = ['PPP', 'PP', 'P', 'MP', 'MF', 'F', 'FF', 'FFF']

function fields(value, keys) {
  if (!value || typeof value !== 'object' || Array.isArray(value) || Object.keys(value).length !== keys.length ||
      !keys.every(key => Object.hasOwn(value, key)))
    throw new Error('복사한 악보의 항목이 빠졌거나 다른 내용이 섞였습니다.')
}

function list(value, min, max = maxPassageText) {
  if (!Array.isArray(value) || value.length < min || value.length > max)
    throw new Error('복사한 악보의 마디·박·음표 수를 확인하세요.')
}

function flags(value, names) {
  if (names.some(key => typeof value[key] !== 'boolean')) throw new Error('주법과 붙임줄 표시를 확인하세요.')
}

const noteFlags = ['from', 'to', 'staccato', 'palmMute', 'ghost']
function checkChord(beat, data, ties) {
  const { tuning, capo, drums } = data
  list(beat.notes, 0, tuning.length || 128)
  const occupied = new Set(), next = new Map()
  for (const note of beat.notes) {
    fields(note, ['pitch', 'string', 'fret', 'marks', ...noteFlags])
    flags(note, noteFlags)
    integer(note.pitch, 0, 127, '실음')
    if (tuning.length) {
      const string = integer(note.string, 1, tuning.length, '줄 번호')
      integer(note.fret, 0, 127 - capo, '프렛')
      if (tuning[string - 1] + capo + note.fret !== note.pitch)
        throw new Error('복사한 음표의 줄과 프렛이 실음과 다릅니다.')
    } else if (note.string !== 0 || note.fret !== 0 || note.palmMute)
      throw new Error('이 악기에는 줄이나 프렛을 지정할 수 없습니다.')
    if (drums && (note.from || note.to)) throw new Error('타악기의 붙임줄은 지원하지 않습니다.')
    const key = tuning.length ? note.string : note.pitch
    if (occupied.has(key)) throw new Error('한 박에 같은 줄이나 건반을 두 번 넣을 수 없습니다.')
    occupied.add(key)
    if (note.from) {
      if (ties.get(key) !== note.pitch) throw new Error('붙임줄이 앞 박의 같은 음으로 이어지지 않습니다.')
      ties.delete(key)
    }
    if (note.to) next.set(key, note.pitch)
  }
  if (ties.size) throw new Error('앞 박에서 이어진 붙임줄의 끝을 확인하세요.')
  return next
}

function voice(data) {
  fields(data, ['format', 'version', 'unit', 'tuning', 'capo', 'drums', 'bars'])
  if (data.format !== format || data.version !== version || !['beats', 'bars'].includes(data.unit))
    throw new Error('이 창에서 읽을 수 있는 Studio 악보 조각을 붙여넣으세요.')
  flags(data, ['drums'])
  list(data.tuning, 0, maxStrings)
  if (data.tuning.length && (data.drums || data.tuning.length < minStrings) ||
      !data.tuning.length && data.capo !== 0) throw new Error('줄 수와 카포를 확인하세요.')
  checkTuning(data.tuning.map(() => ''), data.tuning, data.capo)
  list(data.bars, 1)
  let ties = new Map()
  const linked = new Set()
  for (const bar of data.bars) {
    fields(bar, ['numerator', 'denominator', 'beats'])
    meter(bar.numerator, bar.denominator)
    list(bar.beats, 1)
    for (const beat of bar.beats) {
      fields(beat, ['duration', 'dots', 'num', 'den', 'dynamic', 'notes', 'marks'])
      if (!lengths.has(beat.duration) || !dynamics.includes(beat.dynamic))
        throw new Error('음표 길이와 셈여림을 확인하세요.')
      integer(beat.dots, 0, 3, '점 개수')
      integer(beat.num, 1, 64, '잇단음표 수')
      integer(beat.den, 1, 64, '기준 음표 수')
      if (beat.num === beat.den && beat.num !== 1) throw new Error('잇단음표 비율을 확인하세요.')
      ties = checkChord(beat, data, ties)
      checkArticulation(beat, data.tuning.length > 0, data.drums)
      // Unlike a tie, a connection can cross attacks on other strings.
      // It must reach another attack here, never one in the receiving song.
      for (const { string, marks } of beat.notes) {
        linked.delete(string)
        if (marks.HopoOrigin || slideNeedsTarget(marks.SlideOut)) linked.add(string)
      }
    }
  }
  if (ties.size) throw new Error('붙임줄의 마지막 음까지 함께 복사하세요.')
  if (linked.size) throw new Error('슬라이드와 해머온·풀오프의 끝 음까지 함께 복사하세요.')
  return data
}

function checkSections(sections, length) {
  if (sections === null) return
  list(sections, length, length)
  for (const section of sections) {
    if (section === null) continue
    fields(section, ['label', 'section'])
    if (scoreText(section.label) !== section.label || scoreText(section.section) !== section.section)
      throw new Error('구간 기호와 이름의 줄바꿈을 확인하세요.')
    if (!section.label && !section.section) throw new Error('빈 구간 표기를 확인하세요.')
  }
}

function checkTempos(tempo, length, meters) {
  if (tempo === null) return
  list(tempo, length, length)
  let last
  for (const [index, bar] of tempo.entries()) {
    fields(bar, ['numerator', 'denominator', 'duration', 'points'])
    meter(bar.numerator, bar.denominator)
    integer(bar.duration, 1, Number.MAX_SAFE_INTEGER, '빠르기를 옮길 마디 길이')
    const voice = meters.get(index)
    if (voice && (bar.numerator !== voice.numerator || bar.denominator !== voice.denominator))
      throw new Error('빠르기와 성부의 박자표가 다릅니다.')
    list(bar.points, index === 0 ? 1 : 0)
    let tick = -1
    for (const point of bar.points) {
      fields(point, ['position', 'bpm', 'unit', 'linear'])
      checkedBpm(point.bpm)
      if (!Number.isFinite(point.position) || point.position < 0 || point.position >= 1 ||
          typeof point.unit !== 'string' || !Object.hasOwn(tempoUnits, point.unit) || typeof point.linear !== 'boolean')
        throw new Error('복사한 빠르기의 값과 위치, 기준 음표를 확인하세요.')
      const at = offsetIn({ tick: 0, end: bar.duration }, point.position)
      if (at <= tick) throw new Error('빠르기 지점이 겹치거나 순서가 바뀌었습니다.')
      tick = at
      last = point
    }
  }
  if (tempo[0].points[0].position !== 0 || last.linear)
    throw new Error('빠르기 변화의 시작과 끝을 함께 복사하세요.')
}

function check(data) {
  if (data?.format !== partsFormat) return voice(data)
  if (data.version !== partsVersion) throw new Error('여러 트랙을 복사한 버전이 다릅니다. 보낼 창에서 다시 복사하세요.')
  fields(data, ['format', 'version', 'length', 'tracks', 'sections', 'tempo'])
  integer(data.length, 1, Number.MAX_SAFE_INTEGER, '마디 수')
  list(data.tracks, 1)
  let previous = 0
  const meters = new Map()
  for (const track of data.tracks) {
    fields(track, ['number', 'runs'])
    previous = integer(track.number, previous + 1, Number.MAX_SAFE_INTEGER, '보내는 트랙 번호')
    list(track.runs, 1)
    const ends = new Map()
    for (const run of track.runs) {
      fields(run, ['staff', 'voice', 'offset', 'passage'])
      integer(run.staff, 0, Number.MAX_SAFE_INTEGER, '보표')
      integer(run.voice, 0, 3, '성부')
      const key = run.staff + '/' + run.voice
      const passage = voice(run.passage)
      if (passage.unit !== 'bars') throw new Error('여러 트랙은 마디 단위로만 옮길 수 있습니다.')
      integer(run.offset, ends.get(key) ?? 0, data.length - passage.bars.length, '성부별 시작 마디')
      ends.set(key, run.offset + passage.bars.length)
      for (const [i, bar] of passage.bars.entries()) {
        const at = run.offset + i, other = meters.get(at)
        if (other && (bar.numerator !== other.numerator || bar.denominator !== other.denominator))
          throw new Error('복사한 성부 사이의 박자표가 다릅니다.')
        meters.set(at, bar)
      }
    }
  }
  checkSections(data.sections, data.length)
  checkTempos(data.tempo, data.length, meters)
  return data
}

function size(text) {
  if (typeof text !== 'string' || !text.trim()) throw new Error('복사한 악보를 붙여넣으세요.')
  if (text.length > maxPassageText) throw new Error('악보 조각이 너무 큽니다. 구간을 나눠 복사하세요.')
}

export function passageText(data) {
  const text = JSON.stringify(check(data))
  size(text)
  return text
}

export function passageData(text) {
  size(text)
  let data
  try { data = JSON.parse(text) }
  catch { throw new Error('Studio에서 복사한 악보 조각 전체를 붙여넣으세요.') }
  return check(data)
}
