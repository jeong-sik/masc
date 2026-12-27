import { playbackStates, programRestriction, setTrack, stripSteps, trackFields } from './gp-track.mjs'
import { copyTrack } from './gp-track-copy.mjs'
import { instrumentOptions } from './instruments.mjs'

function add(parent, tag, text) {
  const node = document.createElement(tag)
  if (text !== undefined) node.textContent = text
  parent.append(node)
  return node
}

function group(host, title) {
  const node = add(host, 'fieldset')
  add(node, 'legend', title)
  return node
}

function control(parent, key, title, type, value) {
  const row = add(parent, 'label', title)
  const input = add(row, type === 'select' ? 'select' : 'input')
  input.dataset.gpField = key
  if (type !== 'select') {
    input.type = type
    if (type === 'number') {
      input.min = '0'
      input.max = String(stripSteps)
    }
    input.value = String(value)
  }
  return input
}

function button(parent, id, title, run) {
  const node = add(parent, 'button', title)
  node.type = run ? 'button' : 'submit'
  node.dataset.gpAction = id
  if (run) node.onclick = run
  return node
}

export function trackTools({ host, place, score, pos, apply }) {
  const current = trackFields(place)
  const form = add(host, 'form')
  form.noValidate = true
  const label = group(form, '선택한 트랙')
  const name = control(label, 'trackName', '이름', 'text', current.name)
  const shortName = control(label, 'trackShortName', '약칭', 'text', current.shortName)
  shortName.placeholder = '이름에서 자동 생성'
  const color = control(label, 'trackColor', '트랙 색', 'color', current.color)

  const mix = group(form, '연주 설정')
  const state = control(mix, 'trackState', '재생', 'select')
  for (const [value, title] of Object.entries(playbackStates)) state.add(new Option(title, value))
  state.value = current.state
  const volume = control(mix, 'trackVolume', '음량 (0~16)', 'number', current.volume)
  const balance = control(mix, 'trackBalance', '좌우 (중앙 8)', 'number', current.balance)
  add(mix, 'small', '0은 왼쪽, 16은 오른쪽입니다. 솔로와 음소거는 미리듣기에 적용하며 MIDI에는 모든 음표를 남깁니다.')
  const controls = { name, shortName, color, state, volume, balance }
  const restriction = programRestriction(place)
  if (restriction) add(mix, 'small', restriction)
  else {
    const program = control(mix, 'trackProgram', 'MIDI 악기', 'select')
    program.append(...instrumentOptions(false))
    for (const option of program.options) option.textContent = option.value + ' · ' + option.textContent
    program.value = String(current.program)
    controls.program = program
    add(mix, 'small', '첫 음색을 쓰는 구간의 MIDI 악기를 바꿉니다. RSE 음색은 유지합니다.')
  }
  button(mix, 'setTrack', '트랙 설정 적용').className = 'ms-primary'

  function changes() {
    const patch = {}
    for (const [key, node] of Object.entries(controls)) {
      const value = typeof current[key] === 'number' ? (node.value === '' ? NaN : Number(node.value)) : node.value
      if (value !== current[key]) patch[key] = value
    }
    return patch
  }
  form.onsubmit = event => {
    event.preventDefault()
    const patch = changes()
    if (Object.keys(patch).length) apply(setTrack(pos, patch))
  }

  const area = group(host, '같은 악기로 트랙 추가')
  add(area, 'small', '연주 설정도 함께 복사합니다. 빈 트랙에는 음표와 가사를 넣지 않습니다.')
  const copyName = control(area, 'copyName', '새 이름', 'text', current.name + ' 사본')
  function append(empty) {
    if (pending()) return
    apply(copyTrack(pos, { name: copyName.value, empty }), {
      track: score.tracks.length, ...(empty ? { voice: 0, beat: 0, note: 0 } : {}),
    })
  }
  const duplicate = button(area, 'duplicateTrack', '트랙 복제', () => append(false))
  const empty = button(area, 'emptyTrack', '빈 트랙 추가', () => append(true))
  const hint = add(area, 'small', '변경한 트랙 설정을 먼저 적용하세요.')
  hint.hidden = true
  function pending() {
    const changed = Object.keys(changes()).length > 0
    duplicate.disabled = empty.disabled = changed
    hint.hidden = !changed
    return changed
  }
  form.oninput = form.onchange = pending
}
