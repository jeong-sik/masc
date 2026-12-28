import { checkedStyle, fields, notationStyle, setStyle } from './gp-stylesheet.mjs'
import { downloadBlob } from './score-download.mjs'
import { makeOption } from './gp-option.mjs'

// A complete preset is a short object of booleans and enum indices. Check
// the local file before allocating a string for a mistaken score or audio.
const maxPresetBytes = 64 * 1024
const equal = (left, right) => fields.every(({ key }) => left[key] === right[key])

function field({ key, label, choices }) {
  const row = document.createElement('label')
  const input = document.createElement(choices ? 'select' : 'input')
  input.dataset.gpStyle = key
  if (choices) {
    for (const [i, name] of choices.entries()) input.append(makeOption(name, i))
  } else input.type = 'checkbox'
  row.append(label, input)
  return { key, row, input, value: () => choices ? Number(input.value) : input.checked,
    display(value) {
      if (choices) input.value = String(value)
      else input.checked = value
    } }
}

// Keep the same disclosure and inputs when a track, zoom or panel changes.
// A file is a proposal until the musician explicitly applies the values.
export function stylesheetPanel({ current, commit, applyStyle }) {
  const panel = document.createElement('details')
  panel.className = 'ms-gp-stylesheet'
  panel.innerHTML = `
    <summary>악보 스타일</summary>
    <fieldset>
      <legend>GP 사본에 저장할 표시 기준</legend>
      <button type="button" data-gp-style="load">스타일 열기</button>
      <input data-gp-style="file" type="file" accept=".json,application/json" aria-label="악보 스타일 파일" hidden>
      <button type="button" data-gp-style="save">스타일 파일로 저장</button>
      <p>창에서 숨긴 마디 번호나 인쇄 설정은 따로 유지됩니다.</p>
      <button type="button" data-gp-style="apply">스타일 적용</button>
      <button type="button" data-gp-style="reset">악보 설정으로 복귀</button>
    </fieldset>
    <p role="status" data-gp-style="status"></p>`
  const at = key => panel.querySelector('[data-gp-style="' + key + '"]')
  const file = at('file'), apply = at('apply'), status = at('status'), reset = at('reset')
  const group = panel.querySelector('fieldset')
  const inputs = fields.map(field)
  const read = () => checkedStyle(Object.fromEntries(inputs.map(control => [control.key, control.value()])))
  let base, loading
  const hasChanges = () => !!base && inputs.some(control => control.value() !== base[control.key])
  function report(message, error = false) {
    status.textContent = message
    status.classList.toggle('is-error', error)
  }
  function show(values) {
    for (const control of inputs) control.display(values[control.key])
  }
  function update() {
    const proposal = read()
    const changed = inputs.filter(control => {
      const differs = proposal[control.key] !== base[control.key]
      control.row.classList.toggle('is-changed', differs)
      return differs
    })
    apply.disabled = reset.disabled = !changed.length
    report(changed.length ? changed.length + '개 항목이 달라집니다. 적용하면 악보에 반영됩니다.' : '')
  }
  function refresh(discard = false) {
    try {
      const saved = notationStyle(current().score)
      group.disabled = false
      if (discard || !hasChanges() || equal(saved, read())) {
        base = saved
        show(saved)
        update()
      } else if (!equal(saved, base)) {
        apply.disabled = true
        reset.disabled = false
        report('편집 중 악보 스타일이 바뀌었습니다. 작성한 값을 파일로 저장하거나 악보 설정으로 복귀하세요.', true)
      } else update()
    } catch (error) {
      group.disabled = true
      report(error.message, true)
    }
    return panel
  }
  for (const control of inputs) {
    apply.before(control.row)
    control.input.onchange = () => { loading = null; refresh() }
  }
  reset.onclick = () => { loading = null; refresh(true) }
  at('save').onclick = () => {
    try {
      const json = JSON.stringify(read(), null, 2) + '\n'
      downloadBlob(new Blob([json], { type: 'application/json' }), 'Music Studio.gp-style.json')
    } catch (error) { report(error.message, true) }
  }
  at('load').onclick = () => file.click()
  file.onchange = async () => {
    const selected = file.files[0]
    file.value = ''
    if (!selected) return
    const request = { snapshot: current() }
    loading = request
    try {
      if (selected.size > maxPresetBytes) throw new Error('64 KiB 이하의 악보 스타일 파일을 선택하세요.')
      const text = await selected.text()
      if (request !== loading) return
      if (current() !== request.snapshot) throw new Error('파일을 읽는 동안 악보가 바뀌었습니다. 스타일을 다시 열어 주세요.')
      const proposal = checkedStyle(JSON.parse(text))
      base = notationStyle(request.snapshot.score)
      show(proposal)
      update()
      if (apply.disabled) report('현재 악보와 같은 스타일입니다.')
    } catch (error) {
      if (request === loading) report(error instanceof SyntaxError ? '스타일 파일의 JSON을 읽을 수 없습니다.' : error.message, true)
    } finally {
      if (request === loading) loading = null
    }
  }
  apply.onclick = () => {
    loading = null
    if (!commit()) return
    refresh()
    if (apply.disabled || group.disabled) return
    if (applyStyle(setStyle(read()))) {
      refresh(true)
      report('악보 스타일을 적용했습니다.')
    }
  }
  return {
    draw: () => refresh(),
    pending: () => !!loading || hasChanges(),
    destroy() { loading = null },
  }
}
