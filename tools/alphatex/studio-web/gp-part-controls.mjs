import { passageName } from './gp-beat-selection.mjs'
import { makeOption } from './gp-option.mjs'
import { maxCopies } from './gp-paste-options.mjs'

const title = track => (track.index + 1) + ' · ' + track.name

// The names are local to this editor. Only the numeric origin is sent.
export function trackChoices(box, tracks, pos, invalidate) {
  const picker = box.querySelector('[data-send-parts]')
  const send = picker.querySelector('button')
  const all = picker.querySelector('[data-copy-all]')
  const extras = picker.querySelector('[data-copy-master]')
  const sections = extras.querySelector('[data-copy-sections]')
  const tempo = extras.querySelector('[data-copy-tempo]')
  const summary = picker.querySelector('summary')
  const label = passageName({ bar: pos.bar, anchor: pos.anchor })
  const checks = tracks.map(track => {
    const row = document.createElement('label')
    const input = document.createElement('input')
    input.type = 'checkbox'
    input.dataset.copyTrack = track.index
    input.onchange = changed
    row.append(input, title(track))
    return row
  })
  extras.before(...checks)
  const boxes = checks.map(row => row.firstElementChild)
  const selected = () => boxes.flatMap((input, i) => input.checked ? [i] : [])
  function update() {
    const count = selected().length
    all.checked = count === boxes.length
    all.indeterminate = count > 0 && count < boxes.length
    summary.textContent = '여러 트랙과 성부 · ' + label + (count ? ' · ' + count + '개 선택' : '')
    send.textContent = count ? count + '개 트랙 복사' : '보낼 트랙을 고르세요'
    send.disabled = !count
  }
  function changed() {
    update()
    invalidate()
  }
  all.onchange = () => {
    for (const box of boxes) box.checked = all.checked
    changed()
  }
  sections.onchange = tempo.onchange = invalidate
  update()
  return { selected, send, master: () => ({ sections: sections.checked, tempo: tempo.checked }), busy(value) {
    for (const input of [all, sections, tempo, ...boxes]) input.disabled = value
    if (value) send.disabled = true
    else update()
  } }
}

export function destinationChoices(host, tracks, first, invalidate) {
  let selects = [], text, copies, sections, tempo
  function clear() {
    text = copies = sections = tempo = undefined
    selects = []
    host.replaceChildren()
    host.hidden = true
  }
  function read() {
    if (selects.some(select => !select.value)) throw new Error('파트마다 받을 트랙을 고르세요.')
    return { targets: selects.map(select => Number(select.value)), times: copies.valueAsNumber,
      sections: !!sections?.checked, tempo: !!tempo?.checked }
  }
  function checkbox(key, title) {
    const label = document.createElement('label')
    const input = document.createElement('input')
    input.type = 'checkbox'
    input.dataset[key] = ''
    input.onchange = invalidate
    label.append(input, title)
    host.append(label)
    return input
  }
  function show(raw, numbers, offered) {
    if (raw === text) return read()
    clear()
    if (numbers.length > tracks.length) throw new Error('받을 트랙이 부족합니다. 악기를 먼저 추가하세요.')
    const rows = numbers.map((number, i) => {
      const row = document.createElement('label')
      const select = document.createElement('select')
      select.dataset.receiveTrack = number
      select.append(makeOption('받을 트랙 선택', ''), ...tracks.map(track => makeOption(title(track), track.index)))
      select.value = first + i < tracks.length ? String(first + i) : ''
      select.onchange = invalidate
      selects.push(select)
      row.append(number + '번 트랙을 받을 곳', select)
      return row
    })
    text = raw
    host.append(...rows)
    const repeat = document.createElement('label')
    copies = document.createElement('input')
    copies.dataset.receiveTimes = ''
    Object.assign(copies, { type: 'number', value: '1', min: '1', max: String(maxCopies), step: '1' })
    copies.oninput = invalidate
    repeat.append('붙이는 횟수', copies)
    host.append(repeat)
    if (offered.sections) sections = checkbox('receiveSections', '구간 기호와 이름 교체 · 빈 곳은 지우기')
    if (offered.tempo) tempo = checkbox('receiveTempo', '모든 트랙에 적용되는 빠르기 교체')
    host.hidden = false
    return read()
  }
  function matches(selection) {
    if (!selection) return true
    return selection.targets.every((target, i) => selects[i]?.value === String(target)) &&
      selection.times === copies?.valueAsNumber && selection.sections === !!sections?.checked &&
      selection.tempo === !!tempo?.checked
  }
  return { show, clear, matches }
}
