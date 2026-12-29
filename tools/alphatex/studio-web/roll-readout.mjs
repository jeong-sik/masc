import { writeLabel } from './studio-labels.mjs'

// The transport follows playback. This line follows the notes being edited.
// Never write a drag preview into the numeric inputs or the saved draft.
export function rollReadout(container, pitchName, drumNames) {
  const strip = document.createElement('div')
  strip.className = 'ms-roll-readout'
  strip.setAttribute('role', 'group')
  strip.setAttribute('aria-label', '피아노 롤 위치와 음표 속성')
  const row = document.createElement('div')
  const [mode, key, when, length, strength, hint] = ['mode', 'pitch', 'time', 'length', 'velocity', 'hint'].map(field => {
    const cell = document.createElement('span')
    cell.className = 'ms-roll-' + field
    row.append(cell)
    return cell
  })
  strip.append(row)
  container.after(strip)

  function position(state, tick) {
    const pos = state.meter(tick)
    const offset = tick - pos.barStart - (pos.beat - 1) * pos.beatTicks
    return pos.bar + '마디 ' + pos.beat + '박' + (offset ? ' +' + offset + '틱' : '')
  }
  function show(state, action, note, help) {
    writeLabel(mode, action)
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
  const count = state => state.picked.size > 1 ? ' · ' + state.picked.size + '개' : ''
  function selection(state) {
    const at = state.lead ?? (state.entry && { ...state.entry, duration: state.step })
    const name = !state.writable ? '읽기 전용' : state.lead ? '선택' + count(state) : at ? '입력' : '피아노 롤'
    show(state, name, at, !state.writable ? '원본 트랙 · 새 파트에서 편집할 수 있습니다'
      : at ? '4분음표 = ' + state.ppq + '틱' : '빈 곳을 누르면 입력 · 끌면 여러 음 선택')
  }
  return {
    selection,
    reveal: () => strip.scrollIntoView({ block: 'nearest', inline: 'nearest' }),
    loop(state, range, moving) {
      if (!range) return show(state, '눈금자', null, moving
        ? '곡 안에서 한 칸 이상 끌어 주세요' : '클릭해 이동 · 끌어서 A–B 반복')
      writeLabel(mode, moving ? '반복 설정' : '반복 구간')
      writeLabel(key, 'A ' + position(state, range.startTick))
      writeLabel(when, 'B ' + position(state, range.endTick))
      writeLabel(length, '')
      writeLabel(strength, '')
      writeLabel(hint, moving ? '놓아서 설정 · Esc 취소' : '끌어서 변경 · L 해제')
    },
    point(state, note, input) {
      if (note) show(state, state.writable ? '음표' : '읽기 전용', note,
        state.writable ? '끌어서 이동 · 끝을 끌어 길이 조절' : '원본 트랙')
      else if (state.writable) show(state, '입력 위치', input, '빈 곳을 누르면 입력 · 끌면 여러 음 선택')
      else selection(state)
    },
    preview(state, kind, note) {
      show(state, labels[kind] + count(state), note, '놓아서 적용 · Esc 취소')
    },
    close: () => strip.remove(),
  }
}
