import { playbackStates, programRestriction, setTrack, stripSteps, trackFields } from './gp-track.mjs'
import { copyTrack } from './gp-track-copy.mjs'
import { addTrack, trackKinds, trackNotations } from './gp-track-add.mjs'
import { moveTrack, removeTrack } from './gp-track-order.mjs'
import { allowedNotation, notationBits } from './gp-track-views.mjs'
import { instrumentOptions } from './instruments.mjs'
import { pitchControls } from './gp-pitch-panel.mjs'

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

function programPicker(parent, key, selected) {
  const program = control(parent, key, 'MIDI 악기', 'select')
  program.append(...instrumentOptions(false))
  for (const option of program.options) option.textContent = option.value + ' · ' + option.textContent
  program.value = String(selected)
  return program
}

const firstVoice = track => ({ track, staff: 0, voice: 0, beat: 0, note: 0 })

function instrumentTools({ host, score, apply, engine, zip }, color, pending) {
  const area = group(host, '다른 악기로 트랙 추가')
  const kind = control(area, 'newTrackKind', '악기', 'select')
  for (const [key, preset] of Object.entries(trackKinds))
    kind.add(new Option(preset.title + (preset.clefs.length > 1 ? ' · 두 보표' : ''), key))
  const name = control(area, 'newTrackName', '이름', 'text', '')
  const tint = control(area, 'newTrackColor', '트랙 색', 'color', color)
  const strings = control(area, 'newTrackStrings', '줄 수', 'select')
  const notation = control(area, 'newTrackNotation', '표기', 'select')
  const program = programPicker(area, 'newTrackProgram', trackKinds[kind.value].program)
  let prior
  function choose() {
    const preset = trackKinds[kind.value]
    if (!name.value.trim() || name.value === prior) name.value = preset.title
    prior = preset.title
    strings.parentElement.hidden = !preset.strings
    strings.replaceChildren(...(preset.strings ?? []).map(n => new Option(n + '현', String(n))))
    program.parentElement.hidden = !!preset.drums
    program.value = String(preset.program)
    notation.replaceChildren(...preset.notations.map(key => new Option(trackNotations[key], key)))
  }
  kind.onchange = choose
  choose()
  const create = button(area, 'addTrack', '새 트랙 추가', () => {
    if (pending()) return
    const options = {
      kind: kind.value, name: name.value, color: tint.value, notation: notation.value,
      strings: strings.parentElement.hidden ? undefined : Number(strings.value),
      program: program.value ? Number(program.value) : NaN,
    }
    apply(addTrack(options, { engine, zip }), firstVoice(score.tracks.length))
  })
  create.className = 'ms-primary'
  if (!engine || !zip) add(area, 'small', '새 악기를 추가하려면 GP 기보 엔진이 필요합니다.')
  return changed => { create.disabled = changed || !engine || !zip }
}

function arrangementTools({ host, score, pos, apply }, pending) {
  const area = group(host, '트랙 순서와 삭제')
  const count = score.tracks.length
  const target = control(area, 'moveTrackTo', '옮길 자리', 'select')
  for (const [i, track] of score.tracks.entries()) {
    const option = new Option((i + 1) + ' · ' + track.name, String(i + 1))
    option.disabled = i === pos.track
    target.add(option)
  }
  target.value = String(pos.track + 1 < count ? pos.track + 2 : Math.max(1, pos.track))
  const move = button(area, 'moveTrack', '트랙 이동', () => {
    if (pending()) return
    const destination = Number(target.value) - 1
    apply(moveTrack(pos, destination), { track: destination })
  })
  const remove = button(area, 'removeTrack', '트랙 삭제', () => {
    if (pending()) return
    askRemoval(true)
    cancel.focus()
  })
  const prompt = add(area, 'p', '‘' + score.tracks[pos.track].name + '’의 모든 마디와 연주 설정을 삭제할까요?')
  prompt.setAttribute('role', 'alert')
  const cancel = button(area, 'cancelRemoveTrack', '취소', () => {
    askRemoval(false)
    remove.focus()
  })
  const commit = button(area, 'confirmRemoveTrack', '이 트랙 삭제', () => {
    if (commit.hidden || pending()) return
    apply(removeTrack(pos), firstVoice(Math.min(pos.track, count - 2)))
  })
  function askRemoval(asking) {
    remove.hidden = asking
    prompt.hidden = cancel.hidden = commit.hidden = !asking
    target.disabled = move.disabled = asking || count < 2
  }
  askRemoval(false)
  if (count < 2) add(area, 'small', '마지막 트랙은 남겨 둡니다.')
  return changed => {
    if (changed) askRemoval(false)
    remove.disabled = changed || count < 2
    target.disabled = move.disabled = changed || remove.hidden || count < 2
  }
}

function notationControls(form, track, current) {
  const area = group(form, 'GP에 저장할 표기')
  const allowed = allowedNotation(track)
  const initial = current & allowed
  add(area, 'small', track.staves.length > 1
    ? '선택한 트랙의 모든 보표에 같은 조합을 적용합니다.'
    : '한 트랙에 여러 표기를 함께 표시할 수 있습니다.')
  const boxes = [
    ['trackStandard', '오선보', notationBits.standard],
    ['trackTab', 'TAB', notationBits.tab],
    ['trackSlash', '리듬 슬래시', notationBits.slash],
    ['trackNumbered', '숫자보 (Jianpu)', notationBits.numbered],
  ].map(([key, title, bit]) => {
    const box = control(area, key, title, 'checkbox', bit)
    box.disabled = !(allowed & bit)
    box.checked = Boolean(initial & bit)
    return { box, bit }
  })
  const warning = add(area, 'small', '표기를 하나 이상 선택하세요.')
  warning.className = 'is-error'
  warning.setAttribute('role', 'alert')
  return () => {
    let flags = 0
    for (const { box, bit } of boxes) if (box.checked && !box.disabled) flags |= bit
    warning.hidden = flags !== 0
    return flags !== 0 && flags === initial ? undefined : flags
  }
}

export function trackTools(context) {
  const { host, place, score, pos, apply } = context
  const current = trackFields(place)
  const form = add(host, 'form')
  form.noValidate = true
  const label = group(form, '선택한 트랙')
  const name = control(label, 'trackName', '이름', 'text', current.name)
  const shortName = control(label, 'trackShortName', '약칭', 'text', current.shortName)
  shortName.placeholder = '이름에서 자동 생성'
  const color = control(label, 'trackColor', '트랙 색', 'color', current.color)
  const notation = notationControls(form, place.staff.track, current.notation)
  const pitch = pitchControls(form, context)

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
    const program = programPicker(mix, 'trackProgram', current.program)
    controls.program = program
    add(mix, 'small', '첫 음색을 쓰는 구간의 MIDI 악기를 바꿉니다. RSE 음색은 유지합니다.')
  }
  const submit = button(mix, 'setTrack', '트랙 설정 적용')
  submit.className = 'ms-primary'

  function changes() {
    const patch = {}
    const flags = notation()
    if (flags !== undefined) patch.notation = flags
    const transpose = pitch()
    if (transpose !== undefined) patch.transpose = transpose
    for (const [key, node] of Object.entries(controls)) {
      const value = typeof current[key] === 'number' ? (node.value === '' ? NaN : Number(node.value)) : node.value
      if (value !== current[key]) patch[key] = value
    }
    return patch
  }
  form.onsubmit = event => {
    event.preventDefault()
    const patch = changes()
    if (patch.notation !== 0 && Object.keys(patch).length) apply(setTrack(pos, patch))
  }

  const hint = add(mix, 'small', '트랙 구성을 바꾸려면 변경한 설정을 먼저 적용하세요.')
  const order = arrangementTools(context, pending)
  const create = instrumentTools(context, current.color, pending)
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
  function pending() {
    const patch = changes()
    const changed = Object.keys(patch).length > 0
    submit.disabled = patch.notation === 0
    duplicate.disabled = empty.disabled = changed
    order(changed)
    create(changed)
    hint.hidden = !changed
    return changed
  }
  form.oninput = form.onchange = pending
  pending()
}
