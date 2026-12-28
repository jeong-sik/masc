const knobs = [
  ['drive', '드라이브', '%'], ['compression', '압축', '%'], ['reverb', '잔향', '%'],
  ['bass', '저음 · 180 Hz', 'dB'], ['mid', '중음 · 1 kHz', 'dB'], ['treble', '고음 · 4.5 kHz', 'dB'],
  ['gain', '출력', 'dB'],
]
const storageKey = 'masc.music.gp.masterPresets'
export const dryMaster = () => ({ enabled: false, ...Object.fromEntries(knobs.map(([key]) => [key, 0])) })
const bounds = unit => unit === '%' ? [0, 100] : [-12, 12]
const presets = [
  ['연습 · 약한 압축', { compression: 24, gain: -1 }],
  ['잔향 · 밝게', { reverb: 32, treble: 2, bass: -1, gain: -2 }],
  ['드라이브 · 중음 강조', { drive: 18, compression: 16, mid: 2, treble: -1, gain: -4 }],
]

function readSettings(input) {
  const settings = dryMaster()
  if (typeof input?.enabled !== 'boolean') throw new Error('저장한 효과의 켜짐 상태를 확인하세요.')
  settings.enabled = input.enabled
  for (const [key, label, unit] of knobs) {
    const [min, max] = bounds(unit)
    const value = input[key]
    if (!Number.isFinite(value) || value < min || value > max)
      throw new Error('프리셋의 ' + label + ' 값을 확인하세요.')
    settings[key] = value
  }
  return settings
}
function savedPresets() {
  const raw = window.localStorage.getItem(storageKey)
  if (raw === null) return new Map()
  const data = JSON.parse(raw)
  if (!Array.isArray(data)) throw new Error('저장한 프리셋 목록을 확인하세요.')
  const saved = new Map()
  for (const item of data) {
    if (!Array.isArray(item) || item.length !== 2 || typeof item[0] !== 'string' || !item[0].trim() || saved.has(item[0]))
      throw new Error('저장한 프리셋 이름을 확인하세요.')
    saved.set(item[0], readSettings(item[1]))
  }
  return saved
}

export function masterPanel(host, initial, { change, fail }) {
  host.innerHTML = `
    <div class="ms-master-toolbar">
      <button data-master="enable"></button>
      <select data-master="preset" aria-label="마스터링 프리셋"></select>
      <button data-master="reset">기본값</button>
      <input data-master="name" aria-label="프리셋 이름" placeholder="내 프리셋 이름">
      <button data-master="store">브라우저에 저장</button>
      <button data-master="remove">프리셋 삭제</button>
    </div>
    <div class="ms-master-knobs"></div>
    <p>전체 믹스에 순서대로 적용합니다. MIDI와 GP 파일에는 넣지 않습니다.
    오디오를 내보낼 때 효과와 출력 음량을 고를 수 있습니다.</p>
    <output data-master="status" role="status"></output>`
  const pick = key => host.querySelector('[data-master=' + key + ']')
  const control = pick('enable'), preset = pick('preset'), name = pick('name'), status = pick('status')
  let value = { ...initial }, choices
  const sliders = new Map()
  const number = (v, unit) => (v > 0 && unit !== '%' ? '+' : '') + v + ' ' + unit
  function paint() {
    control.setAttribute('aria-pressed', String(value.enabled))
    control.textContent = value.enabled ? '전체 효과 켜짐' : '전체 효과 꺼짐'
    for (const [key, , unit] of knobs) {
      const { input, shown } = sliders.get(key)
      input.value = String(value[key])
      shown.textContent = number(value[key], unit)
      input.setAttribute('aria-valuetext', shown.textContent)
    }
  }
  function use(next, index = 0) {
    try {
      change(next)
      value = next
      preset.selectedIndex = index
      pick('remove').disabled = !choices[index]?.saved
      status.textContent = ''
    } catch (error) { fail(error) }
    paint()
  }
  for (const [key, title, unit] of knobs) {
    const [min, max] = bounds(unit)
    const label = document.createElement('label')
    const input = document.createElement('input')
    const shown = document.createElement('span')
    Object.assign(input, { type: 'range', min, max, step: unit === '%' ? 1 : 0.5 })
    input.dataset.master = key
    input.setAttribute('aria-label', title)
    label.append(title, shown, input)
    host.querySelector('.ms-master-knobs').append(label)
    sliders.set(key, { input, shown })
    input.oninput = () => use({ ...value, [key]: input.valueAsNumber, enabled: true })
  }
  control.onclick = () => use({ ...value, enabled: !value.enabled })
  pick('reset').onclick = () => use(dryMaster())

  function refresh(selectedName) {
    choices = [null, ...presets.map(([title, settings]) => ({ title, settings, saved: false }))]
    preset.replaceChildren(new Option('프리셋 선택', ''), ...presets.map(([title]) => new Option(title)))
    pick('remove').disabled = true
    try {
      for (const [title, settings] of savedPresets()) {
        choices.push({ title, settings, saved: true })
        preset.append(new Option('내 설정 · ' + title))
        if (title === selectedName) preset.selectedIndex = choices.length - 1
      }
      pick('remove').disabled = !choices[preset.selectedIndex]?.saved
    } catch (error) { status.textContent = error.message }
  }
  preset.onchange = () => {
    const index = preset.selectedIndex, choice = choices[index]
    pick('remove').disabled = true
    if (!choice) return
    try {
      if (choice.saved) {
        const key = choice.title
        const settings = savedPresets().get(key)
        if (!settings) throw new Error('프리셋 목록이 바뀌었습니다. 다시 선택하세요.')
        name.value = key
        use(settings, index)
      } else {
        name.value = ''
        use({ ...dryMaster(), ...choice.settings, enabled: true }, index)
      }
    } catch (error) { refresh(); status.textContent = error.message }
  }
  pick('store').onclick = () => {
    const key = name.value.trim()
    if (!key) { name.focus(); status.textContent = '프리셋 이름을 입력하세요.'; return }
    try {
      const saved = savedPresets()
      if (saved.has(key) && !window.confirm('같은 이름의 프리셋을 바꿀까요?')) return
      saved.set(key, value)
      window.localStorage.setItem(storageKey, JSON.stringify([...saved]))
      refresh(key)
      status.textContent = key + ' 프리셋을 저장했습니다.'
    } catch (error) { status.textContent = '저장하지 못했습니다. ' + error.message }
  }
  pick('remove').onclick = () => {
    const choice = choices[preset.selectedIndex]
    if (!choice?.saved) return
    const key = choice.title
    if (!window.confirm('이 브라우저에서 “' + key + '” 프리셋을 지울까요?')) return
    try {
      const saved = savedPresets()
      saved.delete(key)
      window.localStorage.setItem(storageKey, JSON.stringify([...saved]))
      refresh()
      status.textContent = key + ' 프리셋을 삭제했습니다.'
    } catch (error) { status.textContent = '삭제하지 못했습니다. ' + error.message }
  }
  refresh()
  paint()
}
