// These are monitor settings for the current window. They do not belong
// to the project or to the playback and export effect chain.
const startingDb = -24
const floorDb = -60
const toneControls = [
  ['drive', '드라이브', 0, 30],
  ['low', '저음', -12, 12],
  ['mid', '중음', -12, 12],
  ['high', '고음', -12, 12],
]
const slider = (id, title, min, max, value = 0) => `<label class="ms-line-slider">
  ${title}<input type="range" data-line="${id}" min="${min}" max="${max}" value="${value}">
  <span data-db="${id}"></span></label>`

function option(value, text) {
  const item = document.createElement('option')
  item.value = value
  item.textContent = text
  return item
}

export function linePanel(host) {
  host.innerHTML = `<section class="ms-line" aria-label="라인 입력">
    <div class="ms-line-row">
      <label class="ms-line-device">입력 장치<select data-line="device"></select></label>
      <button type="button" data-line="refresh">장치 찾기</button>
      <button type="button" data-line="connect" class="ms-primary">입력 연결</button>
    </div>
    <p>연결할 때 마이크 권한을 요청합니다. 입력은 이 기기에서만 듣고 녹음하거나 전송하지 않습니다.</p>
    <span data-line="status" role="status">권한을 허용하기 전에는 기본 장치만 보일 수 있습니다.</span>
    <div data-line="controls" hidden>
      <div class="ms-line-row">
        <label>입력 채널<select data-line="channel"></select></label>
        <button type="button" data-line="resume" hidden>오디오 재개</button>
        <button type="button" data-line="freeze" aria-pressed="false">미터 정지</button>
      </div>
      <div class="ms-line-meter" aria-live="off">
        <meter data-line="level" min="${floorDb}" max="0" low="-36" high="-6" optimum="-18"
          value="${floorDb}" aria-label="입력 피크 dBFS"></meter>
        <span>피크 <b data-line="peak"></b></span>
        <span>RMS <b data-line="rms"></b></span>
        <strong data-line="clip" hidden>입력 과다</strong>
      </div>
      <p>소리는 시스템 기본 출력으로 나갑니다. 큰 되울림을 피하려면 헤드폰을 먼저 연결하세요.</p>
      <button type="button" data-line="monitor" aria-pressed="false">모니터링 켜기</button>
      ${slider('volume', '음량', floorDb, 0, startingDb)}
      <div class="ms-line-row">
        <label><input type="checkbox" data-line="limiter" checked>리미터</label>
        <label><input type="checkbox" data-line="bypass" checked>드라이브·EQ 우회</label>
      </div>
      <div class="ms-line-eq">${toneControls.map(values => slider(...values)).join('')}</div>
    </div>
  </section>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-line]')].map(el => [el.dataset.line, el]))
  const values = [...host.querySelectorAll('[data-db]')]
  function levels() {
    for (const label of values) {
      const knob = ui[label.dataset.db]
      const db = knob.value + ' dB'
      label.textContent = db
      knob.setAttribute('aria-valuetext', db)
    }
    for (const [id] of toneControls) ui[id].disabled = ui.bypass.checked
  }
  function effects() {
    levels()
    return { bypass: ui.bypass.checked, limiter: ui.limiter.checked,
      ...Object.fromEntries(toneControls.map(([id]) => [id, Number(ui[id].value)])) }
  }
  function devices(list) {
    const selected = ui.device.value
    const inputs = list.filter(item => item.kind === 'audioinput' && item.deviceId)
    const names = new Map([['', '시스템 기본 입력']])
    for (const { deviceId, label } of inputs) {
      if (deviceId === 'default') {
        if (label) names.set('', label)
      } else names.set(deviceId, label || '입력 장치 ' + names.size)
    }
    ui.device.replaceChildren(...[...names].map(([id, name]) => option(id, name)))
    ui.device.value = names.has(selected) ? selected : ''
    return !selected || names.has(selected)
  }
  function channels(count) {
    const options = count === undefined ? [option(0, '장치 기본 믹스')] :
      Array.from({ length: count }, (_, i) => option(i, i + 1 + '번'))
    ui.channel.replaceChildren(...options)
    ui.channel.value = '0'
    ui.channel.disabled = options.length === 1
  }
  function meter(reading) {
    const text = db => db === -Infinity ? '−∞' : db.toFixed(1)
    ui.level.value = reading ? Math.max(floorDb, Math.min(0, reading.peak)) : floorDb
    ui.peak.textContent = reading ? text(reading.peak) + ' dBFS' : '—'
    ui.rms.textContent = reading ? text(reading.rms) + ' dBFS' : '—'
    ui.clip.hidden = !reading || reading.peak < 0
  }
  function display({ pending = false, connected = false, paused = false, muted = false,
    frozen = false, listening = false } = {}) {
    ui.connect.textContent = pending ? '연결 취소' : connected ? '입력 끄기' : '입력 연결'
    ui.controls.hidden = !connected
    ui.resume.hidden = !paused
    ui.monitor.disabled = ui.freeze.disabled = !connected || paused || muted
    ui.monitor.textContent = listening ? '모니터링 끄기' : '모니터링 켜기'
    ui.freeze.textContent = frozen ? '미터 재개' : '미터 정지'
    ui.monitor.setAttribute('aria-pressed', String(listening))
    ui.freeze.setAttribute('aria-pressed', String(frozen))
    ui.volume.disabled = !listening
    if (!listening) ui.volume.value = String(Math.min(startingDb, Number(ui.volume.value)))
    if (!connected) {
      ui.limiter.checked = true
      ui.bypass.checked = true
      ui.channel.replaceChildren()
    }
    if (!connected || muted || paused) meter(null)
    levels()
  }
  devices([])
  display()
  return { ui, devices, channels, meter, display, effects, levels }
}
