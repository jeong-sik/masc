import { updateControl, writeLabel } from './studio-labels.mjs'

function position(state, tick) {
  const pos = state.meter(tick)
  const offset = tick - pos.barStart - (pos.beat - 1) * pos.beatTicks
  return pos.bar + '마디 ' + pos.beat + '박' + (offset ? ' +' + offset + '틱' : '')
}

// A bar's beats use its time signature, while the numeric beat field has
// always counted quarter notes from zero. Ticks are absolute in both views.
export function noteTime(ui, clock) {
  let unit = 'beat'
  ui.notePosition.id = 'ms-note-position-' + crypto.randomUUID()
  ui.tick.setAttribute('aria-describedby', ui.notePosition.id)
  function ticks(value) {
    return unit === 'tick' ? value : Math.round(value * clock.ppq)
  }
  const read = box => ticks(box.valueAsNumber)
  const format = value => String(unit === 'tick' ? value : value / clock.ppq)
  function set(next) {
    unit = next === 'tick' ? 'tick' : 'beat'
    ui.timeUnit.value = unit
    const name = unit === 'tick' ? '틱' : '박'
    for (const [field, label] of [[ui.tick, '시작'], [ui.duration, '길이']]) {
      field.step = unit === 'tick' ? '1' : 'any'
      field.setAttribute('aria-label', label + '(' + name + ')')
    }
  }
  function describe(pending, selected) {
    const at = read(ui.tick)
    const label = pending ? '입력 중 · ' : ''
    const where = Number.isSafeInteger(at) && at >= 0 ? position(clock, at) : null
    const summary = where
      ? label + where + ' · 시작 ' + at + '틱 · 4분음표 ' + clock.ppq + '틱'
      : '시작 위치를 확인하세요. 곡 처음은 0입니다.'
    writeLabel(ui.notePosition, summary)
    if (selected) {
      // Keep the anchor of a group at its original position while typing a move.
      const current = selected.tick === at ? where : position(clock, selected.tick)
      writeLabel(ui.pickedTime, (selected.count > 1 ? '기준 ' : '') + current)
    }
  }
  function switchUnit(drawn, mixed) {
    const next = ui.timeUnit.value
    const converted = []
    for (const key of ['tick', 'duration']) {
      const box = ui[key]
      const blank = key === 'duration' && mixed.includes(key) && !box.value && !box.validity.badInput
      const value = blank ? null : read(box)
      if (value !== null && (!Number.isSafeInteger(value) || value < 0)) {
        ui.timeUnit.value = unit
        box.focus()
        return false
      }
      converted.push({ key, value, before: drawn[key] === '' ? null : ticks(Number(drawn[key])) })
    }
    // Convert the draft and the values the editor originally displayed
    // together. A display preference must not create an undo or save entry.
    set(next)
    for (const { key, value, before } of converted) {
      ui[key].value = value === null ? '' : format(value)
      drawn[key] = before === null ? '' : format(before)
    }
    return true
  }
  return { read, format, set, describe, switchUnit, unit: () => unit }
}

// The transport follows playback. This line follows the notes being edited.
// Never write a drag preview into the numeric inputs or the saved draft.
export function rollReadout(container, pitchName, drumNames, inspect) {
  const strip = document.createElement('div')
  strip.className = 'ms-roll-readout'
  strip.setAttribute('role', 'group')
  strip.setAttribute('aria-label', '피아노 롤 위치와 음표 속성')
  const row = document.createElement('div')
  const properties = document.createElement('button')
  properties.type = 'button'
  properties.className = 'ms-roll-properties'
  properties.hidden = true
  properties.title = '음표 속성 편집 (I)'
  properties.setAttribute('aria-keyshortcuts', 'I')
  properties.onclick = inspect
  row.append(properties)
  const [mode, key, when, length, strength, hint] = ['mode', 'pitch', 'time', 'length', 'velocity', 'hint'].map(field => {
    const cell = document.createElement('span')
    cell.className = 'ms-roll-' + field
    row.append(cell)
    return cell
  })
  strip.append(row)
  container.after(strip)

  function label(action, edit = false, bounds = false) {
    row.classList.toggle('is-loop', bounds)
    updateControl(properties, { hidden: !edit })
    updateControl(mode, { hidden: edit })
    writeLabel(edit ? properties : mode, action)
  }
  function show(state, action, note, help, edit) {
    label(action, edit)
    writeLabel(hint, help)
    if (!note) {
      for (const field of [key, when, length, strength]) writeLabel(field, '')
      return
    }
    const { tick, pitch, duration, velocity } = note
    const name = state.drum ? drumNames.get(pitch) : pitchName(pitch)
    writeLabel(key, name ? name + ' (' + pitch + ')' : 'MIDI ' + pitch)
    writeLabel(when, position(state, tick))
    writeLabel(length, '길이 ' + duration + '틱')
    writeLabel(strength, '세기 ' + velocity)
  }

  const labels = { note: '이동', length: '길이 조절', velocity: '세기 조절' }
  const original = '원본 트랙 · 새 파트에서 편집할 수 있습니다'
  const count = state => state.picked.size > 1 ? ' · ' + state.picked.size + '개' : ''
  function loop(state, range, moving) {
    if (!range) return show(state, '눈금자', null, moving
      ? '곡 안에서 한 칸 이상 끌어 주세요' : '클릭해 이동 · 끌어서 A–B 반복')
    label(moving ? '반복 설정' : '반복 구간', false, true)
    writeLabel(key, 'A ' + position(state, range.startTick))
    writeLabel(when, 'B ' + position(state, range.endTick))
    writeLabel(length, '')
    writeLabel(strength, '')
    writeLabel(hint, moving ? '놓아서 설정 · Esc 취소' : '끌어서 변경 · L 해제')
  }
  function selection(state) {
    const at = state.lead ?? (state.entry && { ...state.entry, duration: state.step })
    if (!at && state.loop) return loop(state, state.loop, false)
    const name = !state.writable ? '읽기 전용' : state.lead ? '속성 I' + count(state) : at ? '입력' : '피아노 롤'
    const help = !state.writable ? original
      : at ? '시작 ' + at.tick + '틱 · 4분음표 ' + state.ppq + '틱 · 곡 처음은 0' : '빈 곳을 누르면 입력 · 끌면 여러 음 선택'
    show(state, name, at, help, state.writable && !!state.lead)
  }
  return {
    selection,
    reveal: () => strip.scrollIntoView({ block: 'nearest', inline: 'nearest' }),
    loop,
    point(state, note, input) {
      if (note) show(state, state.writable ? '음표' : '읽기 전용', note,
        state.writable ? '끌어서 이동 · 끝을 끌어 길이 조절' : '원본 트랙')
      else if (state.writable) show(state, '입력 위치', input, '빈 곳을 누르면 입력 · 끌면 여러 음 선택')
      else show(state, '읽기 전용', null, original)
    },
    preview(state, kind, note) {
      show(state, labels[kind] + count(state), note, '놓을 때 겹침 확인 · Esc 취소')
    },
    close: () => strip.remove(),
  }
}
