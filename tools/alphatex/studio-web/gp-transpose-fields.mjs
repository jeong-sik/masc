import { stringName } from './ascii-tab-values.mjs'

const name = midi => stringName(midi, true)
export function add(parent, tag, text) {
  const el = parent.ownerDocument.createElement(tag)
  if (text !== undefined) el.textContent = text
  parent.append(el)
  return el
}

export function section(host, title) {
  const form = add(host, 'form')
  form.noValidate = true
  const area = add(form, 'fieldset')
  add(area, 'legend', title)
  return area
}

export function field(area, key, title, options) {
  const row = add(area, 'label', title)
  const input = add(row, options ? 'select' : 'input')
  input.dataset.gpField = key
  if (options) for (const [value, text] of options) add(input, 'option', text).value = value
  return input
}

export function number(area, key, title, value, min, max) {
  const input = field(area, key, title)
  Object.assign(input, { type: 'number', value, min, max, required: true })
  return input
}

export function button(area, key, title, action) {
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

export function actions(area, key, title, prepare, apply, afterWrite) {
  function rejected(error) {
    output.textContent = error.message
    output.classList.add('is-error')
    output.hidden = false
  }
  function run(save) {
    try {
      const plan = prepare()
      if (save) return apply(plan.change, {}, afterWrite, rejected)
      output.textContent = summary(plan)
      output.classList.remove('is-error')
      output.hidden = false
    } catch (error) { rejected(error) }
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
