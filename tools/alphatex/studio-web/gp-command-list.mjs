import { gpPlace, property } from './gp-tree.mjs'
import { durations, editBeat, rhythmicValue } from './gp-rhythm.mjs'
import { insertActions, insertAtCursor } from './gp-insert-actions.mjs'
import { tieForward } from './gp-pitches.mjs'
import { repeatBeat, tieBefore } from './gp-repeat-beat.mjs'
import { beatMarks, noteMarks, readMark, setMark, stringMark } from './gp-marks.mjs'

const actions = [
  ['undo', '실행 취소', 'undo'], ['redo', '다시 실행', 'redo'],
  ['play', '처음부터 재생 · 정지', 'play stop'], ['repeat', '선택 마디 반복 · 정지', 'repeat loop'],
  ['save', 'GP 사본 저장', 'save copy'], ['download', '선택한 형식으로 내려받기', 'export download'],
  ['print', '기보 인쇄 · PDF', 'print'], ['before', '앞 마디', 'previous bar'], ['after', '다음 마디', 'next bar'],
]
const rangeActions = [
  ['copyBars', '구간 복사'], ['cutBars', '구간 잘라내기'], ['pasteBars', '선택한 마디 뒤에 붙여넣기'],
  ['doubleBars', '구간 복제'], ['fillBars', '선택한 성부의 빈 박을 쉼표로 채우기'],
]
const shortcuts = { PalmMuted: 'pm palm mute', Muted: 'dead note', AntiAccent: 'ghost note',
  HopoOrigin: 'hammer on pull off', Staccato: 'staccato', LetRing: 'let ring' }

export function writtenCommands({ current, pos, ui, tabs, select, apply, selection, passage }) {
  const { score, tree } = current
  const here = gpPlace(tree, score, pos)
  const commands = []
  const add = (id, label, keys, action, reason = '') => commands.push({ id, label, keys, action, reason })
  const atSelection = (id, label, keys, action, reason) =>
    add(id, label, keys, action, pos.selected === false ? '악보에서 편집할 위치를 먼저 선택하세요.' : reason)
  for (const [id, label, keys] of actions)
    add(id, label, keys, () => ui[id].click(), ui[id].disabled ? '현재 사용할 수 없음' : '')
  for (const [name, tab] of tabs)
    add('panel.' + name, tab.textContent + ' 도구 열기', name, () => tab.click())
  for (const [id, label] of rangeActions) atSelection(id, label, id, () => selection.command(id),
    id === 'pasteBars' && !selection.hasCopy() ? '마디 복사 필요' : '')
  for (const [id, label] of [['copyBeats', '선택한 박 복사'], ['cutBeats', '선택한 박 잘라내기'],
    ['pasteBeats', '복사한 박 끼우기'], ['doubleBeats', '선택한 박 앞에 복제'], ['rebar', '마디에 맞춰 박 정리']])
    atSelection(id, label, id, () => passage.command(id), id === 'pasteBeats' && !passage.hasCopy() ? '박 복사 필요' : '')
  for (const [id, label, keys, plan] of [
    ['repeatBeat', '이 박을 다음 자리에 되풀이', 'repeat copy last beat', repeatBeat],
    ['tieBefore', '앞 음에서 이어 붙이기 · 떼기', 'tie hold', tieBefore]])
    atSelection(id, label, keys, () => {
      const { change, move } = plan(current, pos)
      apply(change, move)
    })
  add('first', '첫 마디로 이동', 'start home', () => select({ bar: 0, beat: 0, note: 0 }))
  add('last', '끝 마디로 이동', 'end', () => select({ bar: score.masterBars.length - 1, beat: 0, note: 0 }))
  for (const action of insertActions)
    atSelection(action.id, action.label, action.keys, () => insertAtCursor(action, pos.bar, apply))
  atSelection('tie', '붙임줄 연결 · 해제', 'tie', () => apply(tieForward(pos)), here.head ? '' : '음표 선택 필요')
  for (const option of ui.profile.options) {
    add('view.' + option.value, option.textContent + ' 보기', 'view ' + option.value, () => {
      ui.profile.value = option.value
      ui.profile.onchange()
    }, option.disabled ? '트랙에서 꺼진 표기' : '')
  }
  const rhythm = rhythmicValue(here.rhythm)
  for (const [duration, label] of Object.entries(durations))
    atSelection('duration.' + duration, '음가 · ' + label, 'duration ' + duration,
      () => apply(editBeat(pos, 'rhythm', { ...rhythm, duration })), here.rhythm ? '' : '박 선택 필요')
  for (const item of [...noteMarks, ...beatMarks]) {
    const note = noteMarks.includes(item), value = readMark(here, item)
    const reason = note && !here.head ? '음표 선택 필요' : !here.pulse ? '박 선택 필요'
      : stringMark(item.key) && !property(here.head, 'String') && !value ? '줄이 있는 음표 필요' : ''
    const keys = item.key + ' ' + (shortcuts[item.key] ?? '')
    if (!item.options) atSelection('mark.' + item.key, item.label + (value ? ' 해제' : ''), keys,
      () => apply(setMark(pos, item.key, !value)), reason)
    else {
      for (const [option, label] of Object.entries(item.options)) {
        const on = value === option
        atSelection('mark.' + item.key + '.' + option, item.label + ' · ' + label + (on ? ' 해제' : ''), keys + ' ' + option,
          () => apply(setMark(pos, item.key, on ? '' : option)), reason)
      }
      atSelection('clear.' + item.key, item.label + ' 해제', keys + ' clear',
        () => apply(setMark(pos, item.key, '')), value ? '' : '적용된 기호 없음')
    }
  }
  return commands
}
