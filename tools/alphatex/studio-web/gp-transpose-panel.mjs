import { tunings } from '../studio-sheet.mjs'
import { pitchOf, stringName } from './ascii-tab-values.mjs'
import { selectedBars } from './gp-selection.mjs'
import { integer } from './gp-tree.mjs'
import { planFingering, planTuning } from './gp-transpose.mjs'
import { intervalQualities } from './gp-transpose-keys.mjs'
import { planScoreShift } from './gp-transpose-score.mjs'
import { selectedStaff, writtenInstrument } from './gp-transpose-instrument.mjs'

const name = midi => stringName(midi, true)
function add(parent, tag, text) {
  const el = parent.ownerDocument.createElement(tag)
  if (text !== undefined) el.textContent = text
  parent.append(el)
  return el
}

function section(host, title) {
  const form = add(host, 'form')
  form.noValidate = true
  const area = add(form, 'fieldset')
  add(area, 'legend', title)
  return area
}

function field(area, key, title, options) {
  const row = add(area, 'label', title)
  const input = add(row, options ? 'select' : 'input')
  input.dataset.gpField = key
  if (options) for (const [value, text] of options) add(input, 'option', text).value = value
  return input
}

function number(area, key, title, value, min, max) {
  const input = field(area, key, title)
  Object.assign(input, { type: 'number', value, min, max, required: true })
  return input
}

function button(area, key, title, action) {
  const node = add(area, 'button', title)
  node.dataset.gpAction = key
  node.type = action ? 'button' : 'submit'
  if (action) node.onclick = action
  return node
}

function summary({ pitches, positions, sample, staves, first, last, chords, keys, harmony }) {
  let text = '음높이 ' + pitches + '개 · 운지 ' + positions + '개 변경'
  if (staves) {
    const span = first === last ? String(first + 1) : (first + 1) + '–' + (last + 1)
    text = span + '마디 · 보표 ' + staves + '개 · ' + text
    if (chords) text += ' · 코드 ' + chords + '곳'
    if (keys) text += ' · 조표 ' + keys + '마디'
    if (harmony) text += ' · 작곡 설정 ' + harmony + '마디'
  }
  if (sample) {
    text += ' · ' + (sample.bar + 1) + '마디 ' + name(sample.before) + ' → ' + name(sample.after)
    if (sample.string) text += ' (' + sample.string + '번 줄 ' + sample.fret + '프렛)'
  }
  return text
}

function actions(area, key, title, prepare, apply) {
  function run(save) {
    let plan
    try { plan = prepare() }
    catch (error) {
      output.textContent = error.message
      output.classList.add('is-error')
      output.hidden = false
      return
    }
    if (save) return apply(plan.change)
    output.textContent = summary(plan)
    output.classList.remove('is-error')
    output.hidden = false
  }
  const show = button(area, key + 'Preview', '미리 보기', () => run(false))
  show.setAttribute('aria-label', title + ' 미리 보기')
  const submit = button(area, key, title)
  submit.className = 'ms-primary'
  const output = add(area, 'output')
  output.hidden = true
  output.setAttribute('aria-live', 'polite')
  area.form.onsubmit = event => {
    event.preventDefault()
    if (!submit.disabled) run(true)
  }
  area.oninput = area.onchange = () => { output.hidden = true }
  return {
    clear() { output.hidden = true },
    block(pending) { show.disabled = submit.disabled = pending },
  }
}

function readString(input, index) {
  const value = input.value.trim()
  if (/^\d+$/u.test(value)) return integer(Number(value), 0, 127, (index + 1) + '번 줄 MIDI 음높이')
  const pitch = pitchOf(value).midi
  if (pitch === null) throw new Error((index + 1) + '번 줄에 옥타브를 포함해 E4처럼 입력하세요.')
  return pitch
}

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

export function transposeTools({ host, tree, score, pos, apply }) {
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
  const low = number(hand, 'firstFret', '시작 프렛', 1, 1, end)
  const high = number(hand, 'lastFret', '마지막 프렛', end, 1, end)
  const open = field(hand, 'openStrings', '개방현', [['yes', '사용'], ['no', '제외']])
  add(hand, 'small', '실음을 유지하고 범위 안에서 낮은 프렛부터 찾습니다. 붙임줄이나 슬라이드는 함께 선택하세요.')
  const fingers = actions(hand, 'finger', '운지 적용', () =>
    planFingering(tree, score, pos, { low: low.valueAsNumber, high: high.valueAsNumber, open: open.value === 'yes' }), apply)
  const tuning = section(host, '조율과 카포 · 이 보표의 모든 마디')
  const presets = Object.entries(tunings).filter(([, strings]) => strings.length === instrument.tuning.length)
  const preset = field(tuning, 'tuningPreset', '조율', [['', '직접 입력'], ...presets.map(([key]) => [key, key])])
  add(tuning, 'small', '카포를 뺀 개방현을 음이름(E4, Bb3)이나 MIDI 번호(64)로 입력하세요.')
  const strings = instrument.tuning.map((_, i) => {
    const input = field(tuning, 'tuning-' + (i + 1), (i + 1) + '번 줄')
    input.spellcheck = false
    return input
  })
  const capo = number(tuning, 'capo', '카포 프렛', instrument.capo, 0, instrument.frets)
  const setup = add(tuning, 'small')
  const keep = field(tuning, 'keep', '바꿀 때', [['pitch', '실음 유지 · 운지 변경'], ['frets', '운지 유지 · 실음 변경']])
  const read = () => ({ tuning: strings.map(readString), capo: capo.valueAsNumber, keep: keep.value })
  const retune = actions(tuning, 'retune', '조율 적용', () => planTuning(tree, score, pos, read()), apply)
  const setStrings = pitches => { for (const [i, input] of strings.entries()) input.value = name(pitches[i]) }
  function refresh() {
    let pending = true
    retune.clear()
    try {
      const { tuning, capo } = read()
      integer(capo, 0, instrument.frets, '카포')
      const same = pitches => pitches.every((n, i) => n === tuning[i])
      preset.value = presets.find(([, pitches]) => same(pitches))?.[0] ?? ''
      pending = capo !== instrument.capo || !same(instrument.tuning)
      const open = tuning.map(n => name(integer(n + capo, 0, 127, '카포를 댄 개방현')))
      setup.textContent = open.join(' · ') + ' / 카포 기준 0~' + (instrument.frets - capo) + '프렛'
    } catch (error) {
      setup.textContent = error.message
      preset.value = ''
    }
    transpose.clear()
    transpose.block(pending)
    fingers.clear()
    fingers.block(pending)
    waiting.hidden = !pending
  }
  function reset() {
    setStrings(instrument.tuning)
    capo.value = String(instrument.capo)
    keep.value = 'pitch'
    refresh()
  }
  button(tuning, 'resetTuning', '입력 되돌리기', reset)
  preset.onchange = () => {
    if (!preset.value) return strings[0].focus()
    setStrings(tunings[preset.value])
    refresh()
  }
  for (const input of [...strings, capo]) input.oninput = input.onchange = refresh
  reset()
}
