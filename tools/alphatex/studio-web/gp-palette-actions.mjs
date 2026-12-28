import { checkRhythm } from './gp-beat-check.mjs'
import { beatIn, isBeatRange, passageName } from './gp-beat-selection.mjs'
import { entryStep } from './gp-entry-edit.mjs'
import { insertActions, insertAtCursor } from './gp-insert-actions.mjs'
import { beatMarks, noteMarks, readMark, setMark, stringMark } from './gp-marks.mjs'
import { measureFields, setMeasure } from './gp-measures.mjs'
import { address, beatBatch } from './gp-notation-beats.mjs'
import { beamEdges, markNotation, notationBeats, notationFields } from './gp-notation.mjs'
import { tieForward, tieMatches } from './gp-pitches.mjs'
import { durations, editBeat, editMeasure, rhythmicValue } from './gp-rhythm.mjs'
import { gpPlace, property } from './gp-tree.mjs'
import { noteLinks } from './gp-transpose-fingering.mjs'
import { checkLinks, sameNote } from './gp-voice-assist-check.mjs'

const marks = new Map([...noteMarks, ...beatMarks].map(item => [item.key, item]))
const same = (a, patch) => Object.keys(patch).every(key => a[key] === patch[key])

function pressed(rows, predicate) {
  if (!rows.length || !rows.some(predicate)) return false
  return rows.every(predicate) ? true : 'mixed'
}

// A local duration change can affect the start of later beats. Compare
// written pitches and link endpoints, including ties across the selection.
function checkNotes(before, after) {
  const pairs = new Map()
  const position = ['realValue', 'string', 'fret', 'percussionArticulation']
  for (const track of before.tracks) for (const staff of track.staves)
    for (const bar of staff.bars) for (const voice of bar.voices) for (const beat of voice.beats) {
      if (beat.isEmpty) continue
      const notes = beatIn(after, address(beat))?.notes
      if (beat.notes.length !== notes?.length || beat.notes.some((note, i) => !sameNote(note, notes[i], position)))
        throw new Error('다시 연 악보에서 음표가 달라져 편집을 취소했습니다.')
      for (const [index, note] of beat.notes.entries()) pairs.set(note, notes[index])
    }
  checkLinks(pairs)
}

// Use a single draft and one set of GPIF link counts for the whole voice.
// Update only the chosen field, even when the passage has several rhythms.
function editSelection(rows, patch, dynamic) {
  return (tree, score) => {
    const batch = beatBatch(tree), checks = []
    for (const { pos, beat, value } of rows) {
      if (beatIn(score, pos) !== beat) throw new Error('악보가 바뀌었습니다. 구간을 다시 선택하세요.')
      if (dynamic) {
        if (beat.dynamics !== dynamic.level)
          checks.push(setMark(pos, 'Dynamic', dynamic.sign)(batch, score))
      } else if (!same(value, patch)) {
        const next = { ...value, ...patch }
        editBeat(pos, 'rhythm', next)(batch, score)
        checks.push(reopened => {
          const rhythm = gpPlace(reopened.tree, reopened.score, pos).rhythm
          if (!rhythm || !same(rhythmicValue(rhythm), next))
            throw new Error('다시 연 악보의 음가가 달라져 편집을 취소했습니다.')
          checkRhythm({ rhythm, beat: beatIn(reopened.score, pos), pos })
        })
      }
    }
    return reopened => {
      for (const check of checks) check(reopened)
      checkNotes(score, reopened.score)
    }
  }
}

function range(current, pos, here, engine) {
  const { score, tree } = current
  const multiple = (pos.anchor ?? pos.bar) !== pos.bar || isBeatRange(pos) && pos.anchorBeat !== pos.beat
  const label = multiple ? passageName(pos) + ' · ' + (pos.voice + 1) + '성부' : '현재 박'
  if (here.bar.simileMark) return { label, rows: [], reason: '앞 마디 반복 기호를 먼저 해제하세요.' }
  if (!here.pulse && !multiple) return { label: '빈 성부', rows: [], empty: true }
  try {
    const rows = notationBeats(score, pos, false).map(beat => {
      const point = address(beat)
      const { rhythm } = beat === beatIn(score, pos) ? here : gpPlace(tree, score, point)
      if (!rhythm) throw new Error('음가를 읽을 수 없는 박이 있습니다.')
      return { pos: point, beat, rhythm, value: rhythmicValue(rhythm), notation: notationFields(beat, engine) }
    })
    const scope = multiple ? '선택 ' + rows.length + '개 박' : '현재 박'
    try {
      for (const row of rows) checkRhythm(row)
      return { label, scope, rows, multiple }
    } catch (error) {
      return { label, scope, rows, multiple, rhythmError: error.message }
    }
  } catch (error) {
    return { label, rows: [], reason: error.message }
  }
}

export function paletteActions(current, pos, { engine, select, apply: write, openPanel, string }) {
  const { tree, score } = current
  const here = gpPlace(tree, score, pos)
  const beat = beatIn(score, pos), note = beat?.notes[pos.note]
  const selection = range(current, pos, here, engine)
  const { rows } = selection
  const blocked = here.bar.simileMark && '앞 마디 반복 기호를 먼저 해제하세요.'
  const needBeat = blocked || (!here.pulse || !beat) && '박을 먼저 입력하세요.'
  const needNote = needBeat || (!here.head || !note) && '음표를 먼저 선택하세요.'
  const needRange = selection.reason || !rows.length && '박을 먼저 입력하세요.'
  const groups = []
  function group(label, scope = '', multiple = false) {
    groups.push({ label, scope, multiple, items: [] })
  }
  const rangeGroup = label => group(label, selection.scope ?? selection.label, selection.multiple)
  function add(id, label, run, on, reason, panel = false) {
    groups.at(-1).items.push({ id, label, run, on, reason, panel })
  }
  function panel(key, label) {
    const id = 'panel' + key[0].toUpperCase() + key.slice(1)
    add(id, label + ' 도구 열기', () => openPanel(key), undefined, '', true)
  }
  function line() {
    if (string) return string()
    return note?.isStringed ? here.staff.tuning.length + 1 - note.string : null
  }
  function apply(change, move) {
    return write(change, { inputString: line(), ...move })
  }
  function step(key) {
    const plan = entryStep(current, pos, line(), key, false)
    if (plan) apply(plan.change, plan.move)
  }
  function mark(key, option, id = key) {
    const item = marks.get(key), value = readMark(here, item)
    const on = option === undefined ? value : value === option
    const label = option === undefined ? item.label : item.label + ' · ' + item.options[option]
    let reason = noteMarks.includes(item) ? needNote : needBeat
    if (!reason && !on) {
      if (stringMark(key) && (!note?.isStringed || !property(here.head, 'String'))) reason = '줄이 있는 음표를 고르세요.'
      else if (key === 'SlideOut' && !engine.model.Note.nextNoteOnSameLine(note)) reason = '같은 줄의 다음 음이 필요합니다.'
      else if (key === 'HopoOrigin' && !engine.model.Note.findHammerPullDestination(note)) reason = '연결할 다음 음이 필요합니다.'
      else if (['Brush', 'Arpeggio'].includes(key) && beat.notes.length < 2) reason = '화음을 고르세요.'
      else if (['Slapped', 'Popped', 'PickStroke'].includes(key) && !beat.notes.length) reason = '음표가 있는 박을 고르세요.'
    }
    const scope = noteMarks.includes(item) ? '현재 음' : '현재 박'
    add(id, label + ' · ' + scope, () => apply(setMark(pos, key, option === undefined ? !value : on ? '' : option)), on, reason)
  }

  group('성부')
  for (let voice = 0; voice < 4; voice++) {
    const empty = !here.voices.includes(voice)
    add('voice' + (voice + 1), (voice + 1) + '성부' + (empty ? ' · 빈 성부' : ''),
      () => { if (pos.voice !== voice) select({ voice, beat: 0, note: 0, inputString: line() }) }, pos.voice === voice)
  }
  panel('text', '가사와 템포')
  panel('chord', '코드')
  panel('scale', '음계도')
  panel('compose', '작곡')

  rangeGroup('음가')
  function rhythm(id, label, patch, clear) {
    const on = pressed(rows, row => same(row.value, patch))
    add(id, label + ' · ' + selection.label, () => {
      if (selection.empty)
        return apply(editBeat(pos, 'insert', { ...rhythmicValue(null), ...patch }), { beat: 0, note: 0 })
      if (on !== true || clear) apply(editSelection(rows, on === true ? clear : patch))
    }, on, selection.reason || selection.rhythmError)
  }
  for (const [duration, name] of Object.entries(durations))
    rhythm('duration' + duration, duration === 'Whole' ? name : name + '음표', { duration })
  rhythm('dot', '점음표', { dots: 1 }, { dots: 0 })
  rhythm('doubleDot', '겹점음표', { dots: 2 }, { dots: 0 })
  rhythm('tripleDot', '세 점 음표', { dots: 3 }, { dots: 0 })
  for (const [id, label, numerator, denominator] of [
    ['triplet', '셋잇단음', 3, 2], ['quintuplet', '다섯잇단음', 5, 4], ['septuplet', '일곱잇단음', 7, 4],
  ]) rhythm(id, label, { numerator, denominator }, { numerator: 1, denominator: 1 })
  panel('notes', '음표와 잇단음')

  group('현재 박과 음표')
  const link = n => noteLinks.some(key => n[key])
  const connected = '붙임줄이나 연결 주법을 먼저 해제하세요.'
  const linked = beat && (beat.graceType || beat.previousBeat?.graceType || beat.isLegatoOrigin ||
    beat.isLegatoDestination || beat.notes.some(link)) && connected
  const tie = !!note?.isTieOrigin
  const target = note && beat.nextBeat?.notes.some(n => tieMatches(n, note) && !n.isTieDestination)
  add('rest', '현재 박을 쉼표로 바꾸기', () => step('r'), !!here.pulse && !!beat?.isRest, blocked || linked)
  add('tie', '붙임줄', () => apply(tieForward(pos)), tie, needNote || !tie && !target && '다음 박에 같은 음이 필요합니다.')
  add('deleteNote', '선택한 음표 삭제', () => step('Delete'), undefined,
    needNote || (link(note) || beat.notes.length === 1 && linked) && connected)
  panel('performance', '음표 발음과 트랙 연주')
  add('addBeat', '현재 박 다음에 쉼표 추가', () => step('Insert'), undefined, blocked ||
    (beat?.graceType || beat?.isLegatoOrigin || beat?.notes.some(n => n.isTieOrigin)) && connected)
  add('copyBeat', '현재 박 복제', () => apply(editBeat(pos, 'duplicate'), { beat: pos.beat + 1, note: pos.note }),
    undefined, needBeat || linked)
  add('deleteBeat', '현재 박 삭제', () => step('removeBeat'), undefined,
    needBeat || linked || here.beats.length < 2 && '마지막 박은 쉼표로 바꾸세요.')
  panel('passage', '박과 성부')

  rangeGroup('셈여림')
  for (const [sign, text] of Object.entries(marks.get('Dynamic').options)) {
    const level = engine.model.DynamicValue[sign]
    const on = pressed(rows, row => row.beat.dynamics === level)
    add('dynamic' + sign, '셈여림 ' + text + ' · ' + selection.label, () => {
      if (on !== true) apply(editSelection(rows, null, { sign, level }))
    }, on, needRange)
  }

  group('주법', '현재 위치')
  mark('AntiAccent')
  mark('Accent', '8')
  mark('Staccato')
  mark('Muted')
  mark('PalmMuted')
  mark('LetRing')
  mark('HopoOrigin')
  mark('Vibrato', 'Slight')
  mark('SlideOut', '1', 'shiftSlide')
  mark('SlideOut', '2', 'legatoSlide')
  mark('HarmonicType', 'Natural')
  mark('Accent', '4', 'heavyAccent')
  mark('Tapped')
  mark('Slapped')
  mark('Popped')
  panel('effects', '벤드와 주법')

  group('연주', '현재 박')
  mark('Hairpin', 'Crescendo', 'crescendo')
  mark('Hairpin', 'Decrescendo', 'decrescendo')
  for (const key of ['PickStroke', 'Brush', 'Arpeggio'])
    for (const side of ['Down', 'Up']) mark(key, side, key + side)

  group('현재 마디')
  const measure = measureFields(here)
  for (const action of insertActions)
    add(action.id, action.label + ' · 모든 트랙', () => insertAtCursor(action, pos.bar, apply))
  for (const [id, title, op] of [['copyBar', '현재 마디 복제', 'duplicate'], ['deleteBar', '현재 마디 삭제', 'remove']]) {
    const count = score.masterBars.length
    const move = op === 'remove' ? Math.min(count - 2, pos.bar) : pos.bar + 1
    add(id, title + ' · 모든 트랙', () => apply(editMeasure(pos.bar, op), { bar: move, beat: 0, note: 0 }),
      undefined, op === 'remove' && count === 1 && '마지막 마디는 남겨 두세요.')
  }
  panel('measures', '조표와 박자')
  add('repeatStart', '도돌이표 시작', () => apply(setMeasure(pos, { start: !measure.start })), measure.start)
  add('repeatEnd', '도돌이표 끝 · 총 ' + (measure.times || 2) + '회',
    () => apply(setMeasure(pos, { times: measure.times ? 0 : 2 })), !!measure.times)
  add('doubleBar', '겹세로줄', () => apply(setMeasure(pos, { double: !measure.double })), measure.double)
  panel('range', '마디 구간')

  rangeGroup('기보')
  const notes = rows.filter(row => row.beat.notes.length || row.beat.slashed)
  const slashed = pressed(notes, row => row.beat.slashed)
  add('slash', '리듬 슬래시 · ' + selection.label, () => apply(markNotation(pos, 'slash', slashed !== true)),
    slashed, needRange || !notes.length && '음표가 있는 박을 고르세요.')
  for (const [id, label, value] of [['stemUp', '기둥 위로', 'Upward'], ['stemDown', '기둥 아래로', 'Downward'],
    ['stemInvert', '기둥 방향 반전', 'invert']]) {
    const on = pressed(rows, row => row.notation.stem === value)
    add(id, label + ' · ' + selection.label, () => apply(markNotation(pos, 'stem', on === true ? 'auto' : value)), on, needRange)
  }
  const beats = rows.map(row => row.beat), edges = beamEdges(beats, 'auto', engine)
  const byBeat = new Map(rows.map(row => [row.beat, row.notation.beam]))
  for (const [id, label, value] of [['beamJoin', '빔 묶기', 'join'], ['beamSplit', '빔 나누기', 'split'],
    ['beamSecondary', '보조 빔 나누기', 'secondary']]) {
    const on = pressed(edges, beat => byBeat.get(beat) === value)
    let reason = needRange || !edges.length && '같은 마디에 연속된 박이 필요합니다.'
    if (!reason && on !== true) {
      try { beamEdges(beats, value, engine) }
      catch (error) { reason = error.message }
    }
    add(id, label + ' · ' + selection.label, () => apply(markNotation(pos, 'beam', on === true ? 'auto' : value)), on, reason)
  }
  panel('notation', '기보')
  return groups
}
