import { passageName } from './gp-beat-selection.mjs'
import { makeOption } from './gp-option.mjs'

const title = track => (track.index + 1) + ' · ' + track.name

// The names are local to this editor. Only the numeric origin is sent.
export function trackChoices(box, tracks, pos, invalidate) {
  const picker = box.querySelector('[data-send-parts]')
  const send = picker.querySelector('button')
  const all = picker.querySelector('input')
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
  send.before(...checks)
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
  update()
  return { selected, send, busy(value) {
    all.disabled = value
    for (const input of boxes) input.disabled = value
    if (value) send.disabled = true
    else update()
  } }
}

export function destinationChoices(host, tracks, first, invalidate) {
  let selects = [], text
  function clear() {
    text = undefined
    selects = []
    host.replaceChildren()
    host.hidden = true
  }
  function read() {
    if (selects.some(select => !select.value)) throw new Error('파트마다 받을 트랙을 고르세요.')
    return selects.map(select => Number(select.value))
  }
  function show(raw, numbers) {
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
    host.hidden = false
    return read()
  }
  return { show, clear, matches: targets => !targets || targets.every((target, i) => selects[i]?.value === String(target)) }
}
