import { selectedBars } from './gp-selection.mjs'
import { planFingering } from './gp-transpose.mjs'
import { intervalQualities } from './gp-transpose-keys.mjs'
import { planScoreShift } from './gp-transpose-score.mjs'
import { selectedStaff, writtenInstrument } from './gp-transpose-instrument.mjs'
import { actions, add, field, number, section } from './gp-transpose-fields.mjs'
import { tuningPanel } from './gp-tuning-panel.mjs'

const qualities = { perfect: '완전', major: '장', minor: '단', augmented: '증', diminished: '감' }

function transposeOptions(area, span) {
  const scope = field(area, 'transposeScope', '대상', [
    ['staff', '현재 보표'], ['track', '현재 트랙'], ['score', '전체 트랙 · 타악기 제외'],
  ])
  const range = field(area, 'transposeRange', '구간', [['selected', span + '마디'], ['all', '모든 마디']])
  const method = field(area, 'transposeMode', '방식', [
    ['semitones', '반음 수'], ['interval', '음정'], ['degrees', '조표 안에서 이동'],
  ])
  const steps = number(area, 'semitones', '반음 수', 1, -127, 127)
  const direction = field(area, 'transposeDirection', '방향', [['1', '위로'], ['-1', '아래로']])
  const size = field(area, 'transposeNumber', '음정', Array.from({ length: 15 }, (_, i) => [i + 1, i + 1 + '도']))
  size.value = '3'
  const quality = field(area, 'transposeQuality', '종류', [])
  const option = (key, title) => {
    const input = field(area, key, title)
    input.type = 'checkbox'
    return input
  }
  const chords = option('transposeChords', '코드와 운지표')
  const keys = option('transposeKeys', '조표')
  const harmony = option('transposeHarmony', '작곡 설정의 조와 코드')
  const hint = add(area, 'small')
  function visible(input, show) {
    input.disabled = input.parentElement.hidden = !show
    if (!show && input.type === 'checkbox') input.checked = false
  }
  function update() {
    const semitones = method.value === 'semitones'
    const degrees = method.value === 'degrees'
    visible(steps, semitones)
    visible(direction, !semitones)
    visible(size, !semitones)
    size.options[0].disabled = degrees
    if (degrees && size.value === '1') size.value = '2'
    visible(quality, method.value === 'interval')
    const choice = quality.value
    quality.replaceChildren()
    const allowed = intervalQualities(Number(size.value))
    for (const id of allowed) add(quality, 'option', qualities[id]).value = id
    quality.value = allowed.includes(choice) ? choice : allowed[0]
    visible(chords, !degrees)
    visible(keys, !degrees && scope.value === 'score')
    visible(harmony, !keys.disabled)
    const help = semitones ? '내릴 때는 음수를 입력하세요. ' : ''
    hint.textContent = degrees
      ? '마디마다 장조나 자연단음계를 따릅니다. 조표 밖의 음이 있으면 멈춥니다. 코드와 조표는 유지합니다.'
      : help + (keys.disabled ? '조표와 작곡 설정은 전체 트랙을 고르면 옮길 수 있습니다.' : '체크한 항목만 음표와 함께 옮깁니다.')
  }
  scope.onchange = method.onchange = size.onchange = update
  update()
  return () => {
    const interval = { kind: method.value }
    if (method.value === 'semitones') interval.value = steps.valueAsNumber
    else {
      interval.direction = Number(direction.value)
      interval.number = Number(size.value)
      if (method.value === 'interval') interval.quality = quality.value
    }
    return { scope: scope.value, range: range.value, interval,
      chords: chords.checked, keys: keys.checked, harmony: harmony.checked }
  }
}

export function transposeTools({ host, tree, score, pos, apply, previewString }) {
  let staff, instrument
  try {
    staff = selectedStaff(score, pos)
    instrument = writtenInstrument(tree, score, pos)
  } catch (error) {
    add(host, 'p', error.message)
    return
  }
  if (staff.isPercussion) {
    add(host, 'p', '이조하려면 타악기 외의 트랙을 선택하세요.')
    return
  }
  const { first, last } = selectedBars(pos)
  const span = first === last ? String(first + 1) : (first + 1) + '–' + (last + 1)
  add(host, 'p', staff.track.name + ' · ' + (pos.staff + 1) + '번 보표 · 모든 성부')
  const area = section(host, '이조')
  const options = transposeOptions(area, span)
  const transpose = actions(area, 'transpose', '구간 이조', () =>
    planScoreShift(tree, score, pos, options()), apply)
  if (!instrument) return

  const waiting = add(area, 'small', '먼저 조율을 적용하거나 원래대로 돌리세요.')
  const hand = section(host, span + '마디 자동 운지')
  const end = instrument.frets - instrument.capo
  if (!end) {
    hand.disabled = true
    add(hand, 'small', '카포가 마지막 프렛에 있어 개방현만 사용할 수 있습니다.')
  }
  const low = number(hand, 'firstFret', '시작 프렛', 1, 1, Math.max(1, end))
  const high = number(hand, 'lastFret', '마지막 프렛', Math.max(1, end), 1, Math.max(1, end))
  const open = field(hand, 'openStrings', '개방현', [['yes', '사용'], ['no', '제외']])
  add(hand, 'small', '실음을 유지하고 범위 안에서 낮은 프렛부터 찾습니다. 붙임줄이나 슬라이드는 함께 선택하세요.')
  const fingers = actions(hand, 'finger', '운지 적용', () =>
    planFingering(tree, score, pos, { low: low.valueAsNumber, high: high.valueAsNumber, open: open.value === 'yes' }), apply)
  tuningPanel({ host, tree, score, pos, apply, instrument, previewString, pending(value) {
    transpose.clear()
    transpose.block(value)
    fingers.clear()
    fingers.block(value)
    waiting.hidden = !value
  } })
}
