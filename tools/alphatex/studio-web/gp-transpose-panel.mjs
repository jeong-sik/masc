import { tunings } from '../studio-sheet.mjs'
import { pitchOf, stringName } from './ascii-tab-values.mjs'
import { selectedBars } from './gp-selection.mjs'
import { integer } from './gp-tree.mjs'
import { planFingering, planTransposition, planTuning } from './gp-transpose.mjs'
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

function summary({ pitches, positions, sample }) {
  let text = '음높이 ' + pitches + '개 · 운지 ' + positions + '개 변경'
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
  const area = section(host, span + '마디 이조')
  const steps = number(area, 'semitones', '반음 수', 1, -127, 127)
  add(area, 'small', '내릴 때는 음수를 입력하세요. 한 옥타브는 12반음입니다.')
  const transpose = actions(area, 'transpose', '구간 이조', () =>
    planTransposition(tree, score, pos, steps.valueAsNumber), apply)
  add(area, 'small', '조표와 코드 이름, 다이어그램은 그대로 둡니다.')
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
