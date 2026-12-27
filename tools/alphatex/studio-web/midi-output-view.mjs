const settings = { msb: '뱅크 MSB', lsb: '뱅크 LSB', program: '프로그램' }
const channelCount = 16
const maxDataByte = 127

function option(value, text) {
  const item = document.createElement('option')
  item.value = String(value)
  item.textContent = text
  return item
}

function channelRow(route, choice) {
  const row = document.createElement('div')
  row.dataset.route = route.id
  const label = '포트 ' + (route.port + 1) + ' · 채널 ' + (route.channel + 1)
  const title = document.createElement('strong')
  title.textContent = label
  row.append(title)
  function field(tag, name, title) {
    const control = document.createElement(tag)
    const entry = document.createElement('label')
    control.dataset.midiField = name
    control.setAttribute('aria-label', label + ' ' + title)
    entry.append(title, control)
    row.append(entry)
    return control
  }
  const channel = field('select', 'channel', '기기 채널')
  channel.append(option('', '보내지 않기'))
  for (let i = 0; i < channelCount; i++) channel.append(option(i, i + 1))
  channel.value = choice?.channel ?? String(route.channel)
  const fields = Object.entries(settings).map(([key, name]) => {
    const input = field('input', key, name)
    input.type = 'number'
    input.min = '0'
    input.max = String(maxDataByte)
    input.inputMode = 'numeric'
    input.placeholder = route[key] === undefined ? '기본' : String(route[key])
    input.value = choice?.[key] ?? ''
    return input
  })
  const enable = () => {
    for (const input of fields) input.disabled = !channel.value
  }
  channel.onchange = enable
  enable()
  return row
}

export function midiOutputView(tracks, selection) {
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-midi-output'
  dialog.setAttribute('aria-label', '외부 MIDI 연주')
  dialog.innerHTML = `
    <header><h2>외부 MIDI 연주</h2><button data-output="close">닫기</button></header>
    <section>
      <fieldset data-output="controls">
        <div class="ms-midi-device">
          <label>출력 기기<select data-output="port" disabled></select></label>
          <button data-output="find">기기 찾기</button>
        </div>
        <p role="status" data-output="connection">기기 찾기를 누르면 브라우저에 MIDI 접근 권한을 요청합니다.</p>
        <small>이 창에서만 쓸 출력을 고르세요. 정지하면 이 기기의 예약과 사용한 채널의 소리를 끕니다.</small>
        <div class="ms-midi-take">
          <label>트랙<select data-output="part"><option value="">현재 믹스</option></select></label>
          <label>연주 구간<select data-output="scope"><option value="all">전곡</option></select></label>
          <label>속도 (%)<input data-output="speed" type="number" value="100" min="25" max="200"></label>
          <label><input data-output="loop" type="checkbox"> 반복</label>
        </div>
        <h3>채널과 음색</h3>
        <p>음색을 고정하려면 0~127을 입력하세요. 빈칸은 악보의 변화를 따릅니다.</p>
        <div data-output="routes"></div>
      </fieldset>
    </section>
    <footer>
      <div><progress data-output="progress" max="1" value="0" aria-label="외부 연주 위치"></progress>
        <span data-output="clock"></span></div>
      <span role="status" data-output="status"></span>
      <button class="ms-primary" data-output="play" disabled>연주</button>
      <button data-output="stop" hidden>정지</button>
    </footer>`
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-output]')].map(el => [el.dataset.output, el]))
  ui.port.append(option('', '기기를 연결하세요'))
  if (selection) ui.scope.append(option('selection', selection + ' · 첫 연주'))
  for (const [i, track] of tracks.entries()) ui.part.append(option(i, (i + 1) + '. ' + (track.name || '트랙')))

  // Two interfaces of the same model can have the same browser label.
  // Keep the visible number stable when a different port is unplugged.
  const numbers = new WeakMap()
  let serial = 0
  function list(outputs, selected) {
    ui.port.replaceChildren(option('', '기기를 고르세요'))
    for (const output of outputs) {
      if (!numbers.has(output)) numbers.set(output, ++serial)
      const label = output.name || output.manufacturer || 'MIDI 출력'
      ui.port.append(option(output.id, numbers.get(output) + ' · ' + label))
    }
    ui.port.disabled = !outputs.length
    ui.port.value = selected?.id ?? ''
  }
  const choices = new Map()
  function routes(source, part) {
    const available = source?.routes ?? []
    ui.routes.replaceChildren(...available.map(route => channelRow(route, choices.get(part + '/' + route.id))))
    ui.routes.onchange = ui.routes.oninput = event => {
      const row = event.target.closest('[data-route]')
      if (!row) return
      const key = part + '/' + row.dataset.route
      const choice = choices.get(key) ?? {}
      choice[event.target.dataset.midiField] = event.target.value
      choices.set(key, choice)
    }
  }
  function assignments() {
    const map = new Map()
    for (const row of ui.routes.children) {
      const [to, ...fields] = row.querySelectorAll('[data-midi-field]')
      if (!to.value) continue
      const values = { channel: Number(to.value) }
      for (const input of fields) {
        if (!input.validity.valid) throw new Error(input.getAttribute('aria-label') + ' 값을 확인하세요.')
        if (input.value !== '') values[input.dataset.midiField] = input.valueAsNumber
      }
      map.set(row.dataset.route, values)
    }
    return map
  }
  return { dialog, ui, list, routes, assignments }
}
