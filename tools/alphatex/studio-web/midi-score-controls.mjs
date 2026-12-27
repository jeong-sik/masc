import { instrumentOptions } from './instruments.mjs'
import { tunings } from '../studio-sheet.mjs'
import { grids, linesOf, midiScorePlan, rhythmFields, switchLine } from './midi-score-plan.mjs'

export function choice(select, id, label) {
  const option = select.ownerDocument.createElement('option')
  option.value = String(id)
  option.textContent = label
  select.append(option)
}

export function scoreControls(ui, source, change) {
  const doc = ui.lines.ownerDocument
  const lines = linesOf(source)
  const flags = ['tempo', 'meter', 'key']
  let selected = lines.find(line => line.count) ?? lines[0]
  const rows = new Map()
  const target = () => lines.find(line => line.id === selected?.destination)
  const options = () => Object.fromEntries(flags.map(key => [key, ui[key].checked]))
  const plan = () => midiScorePlan(lines, options())

  function populate() {
    ui.lines.replaceChildren()
    for (const line of lines) {
      const row = doc.createElement('div')
      row.className = 'ms-midi-line'
      const enabled = doc.createElement('input')
      enabled.type = 'checkbox'
      enabled.dataset.midiSource = line.id
      enabled.setAttribute('aria-label', line.name + ' ' + line.label + ' 포함')
      const button = doc.createElement('button')
      button.type = 'button'
      button.dataset.midiChoose = line.id
      const title = doc.createElement('strong')
      const details = doc.createElement('small')
      title.textContent = line.name
      details.textContent = line.label + ' · 음 ' + line.count + '개 · ' + line.caption
      button.append(title, details)
      const select = doc.createElement('select')
      select.dataset.midiDestination = line.id
      select.setAttribute('aria-label', line.name + ' ' + line.label + ' 합칠 대상')
      enabled.onchange = () => {
        switchLine(lines, line, { enabled: enabled.checked })
        selected = enabled.checked ? line : lines.find(other => other.enabled)
        update()
      }
      button.onclick = () => { selected = line; update() }
      select.onchange = () => {
        switchLine(lines, line, { destination: select.value })
        selected = line
        update()
      }
      rows.set(line, { enabled, button, select })
      row.append(enabled, button, select)
      ui.lines.append(row)
    }
    if (!lines.length) ui.lines.textContent = '이 패턴에는 연주 트랙이 없습니다.'
  }

  function showOptions() {
    const line = target()
    ui.track.disabled = !line
    ui.trackTitle.textContent = line ? line.label + ' · 악보 트랙' : '트랙을 선택하세요'
    if (!line) return
    ui.program.replaceChildren(...instrumentOptions(line.drum, undefined, line.program))
    ui.program.value = String(line.program)
    ui.staff.disabled = line.drum
    ui.staff.value = line.staff
    ui.strings.hidden = line.staff !== 'tab'
    ui.tuning.replaceChildren()
    choice(ui.tuning, 'source', (line.written ? '곡의 조율' : '기본 조율') + ' · ' + line.instrument.tuning.join(' '))
    for (const name of Object.keys(tunings)) choice(ui.tuning, name, name)
    for (const key of ['name', 'grid', 'tuning', 'capo', 'frets']) ui[key].value = String(line[key])
    for (const key of rhythmFields) if (key !== 'grid') ui[key].checked = line[key]
    ui.profile.disabled = line.drum || ['treble', 'bass'].includes(line.staff)
  }

  function update() {
    const destinations = lines.filter(other => other.enabled && other.id === other.destination)
    for (const [line, { enabled, button, select }] of rows) {
      enabled.checked = line.enabled
      button.disabled = select.disabled = !line.enabled
      button.setAttribute('aria-pressed', String(line === selected))
      select.replaceChildren()
      choice(select, line.id, '따로 쓰기')
      for (const other of destinations) {
        if (other !== line && other.drum === line.drum)
          choice(select, other.id, other.order + ' · ' + other.name)
      }
      select.value = line.destination
    }
    ui.count.textContent = lines.filter(line => line.enabled).length + ' / ' + lines.length +
      '개 → 악보 ' + destinations.length + '트랙'
    showOptions()
    change()
  }

  populate()
  ui.grid.replaceChildren()
  for (const value of grids) choice(ui.grid, value, value ? '1/' + value : '원래 시각')
  for (const key of flags) {
    ui[key].checked = true
    ui[key].onchange = change
  }
  ui.all.onclick = () => {
    for (const line of lines) line.enabled = true
    selected ??= lines[0]
    update()
  }
  ui.none.onclick = () => {
    for (const line of lines) {
      line.enabled = false
      line.destination = line.id
    }
    selected = undefined
    update()
  }
  ui.same.onclick = () => {
    const line = target()
    if (!line) return
    for (const other of lines) {
      if (other.enabled && other.destination === other.id)
        for (const key of rhythmFields) other[key] = line[key]
    }
    change()
  }
  for (const key of ['name', 'capo', 'frets']) {
    ui[key].oninput = () => {
      const line = target()
      if (!line) return
      line[key] = key === 'name' ? ui[key].value : ui[key].valueAsNumber
      if (key === 'name') {
        for (const { select } of rows.values()) for (const item of select.options) {
          if (item.value === line.id && select.dataset.midiDestination !== line.id)
            item.textContent = line.order + ' · ' + line.name
        }
      }
      change()
    }
  }
  for (const key of ['program', 'staff', 'tuning', ...rhythmFields]) {
    ui[key].onchange = () => {
      const line = target(), input = ui[key]
      if (!line) return
      line[key] = input.type === 'checkbox' ? input.checked :
        key === 'program' || key === 'grid' ? Number(input.value) : input.value
      if (key === 'staff') {
        ui.strings.hidden = line.staff !== 'tab'
        ui.profile.disabled = line.drum || ['treble', 'bass'].includes(line.staff)
      }
      change()
    }
  }
  return { update, plan, target }
}
