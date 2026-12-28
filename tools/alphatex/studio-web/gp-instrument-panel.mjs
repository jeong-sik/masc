import { compositionAudition } from './composition-audition.mjs'
import { beatIn } from './gp-beat-selection.mjs'
import { writtenMusic } from './gp-composition.mjs'
import { writtenChord } from './gp-composition-audition.mjs'
import { putInstrumentChord } from './gp-instrument-edit.mjs'
import { instrumentInput } from './instrument-input.mjs'
import { drumNames, pitchName } from './piano-roll.mjs'

function pads(track) {
  const keys = new Map()
  for (const item of track.percussionArticulations) {
    const pitch = item?.outputMidiNumber
    if (Number.isInteger(pitch) && pitch >= 0 && pitch <= 127 && !keys.has(pitch))
      keys.set(pitch, drumNames.get(pitch) ?? (item.elementType || '타악기'))
  }
  return new Map([...keys].sort(([a], [b]) => a - b))
}

// A tie destination and its original attack can occupy different bars.
// For input use the written heads of this voice only, including the
// strings already occupied, without moving to the original attack.
function writtenHeads(staff, beat, selected, tick, duration) {
  const notes = [], fingers = new Map(), picked = new Set()
  for (const [index, note] of (beat?.notes ?? []).entries()) {
    if (note.isDead) continue
    const pitch = staff.isPercussion
      ? staff.track.percussionArticulations[note.percussionArticulation]?.outputMidiNumber : note.realValue
    if (!Number.isInteger(pitch) || pitch < 0 || pitch > 127) continue
    const id = String(index)
    notes.push({ id, pitch, tick, duration })
    if (note.isStringed) fingers.set(id, { string: staff.tuning.length + 1 - note.string, fret: note.fret })
    picked.add(id)
  }
  if (picked.delete(String(selected))) picked.add(String(selected))
  return { notes, fingers, picked }
}

function inputState(current, pos, id, inputCursor, busy, playing) {
  const staff = current.score.tracks[pos.track].staves[pos.staff]
  const beat = beatIn(current.score, pos)
  const base = writtenMusic(current).state(pos)
  const { tick, entry, range } = base
  const { notes, fingers, picked } = writtenHeads(staff, base.repeatedHere ? null : beat, pos.note, tick, entry.duration)
  const drumPads = staff.isPercussion ? pads(staff.track) : undefined
  const track = { ...base.track, notes, drumPads }
  const fretboard = { ...base.fretboard, positions: () => fingers }
  const chosen = current.tree.harmony.get(current.tree.masters[pos.bar])
  const mark = base.writtenHarmony(range, tick, chosen)
  const section = { ...range, ...(chosen ?? mark?.key), chord: chosen?.chord ?? mark?.chord?.symbol }
  const song = { ...base.song, id, sheet: { sections: [section] } }
  const reason = base.repeatedHere ? '앞 마디 반복 기호를 해제한 뒤 입력하세요.'
    : beat?.graceType ? '꾸밈음 대신 본음을 선택하세요.'
      : drumPads?.size === 0 ? '이 트랙에는 입력할 수 있는 드럼 소리가 없습니다.'
        : playing ? '재생을 멈추고 입력하세요.' : ''
  return { ...base, inputCursor, song, track, step: entry.duration, picked, fretboard,
    playing, busy: busy || playing, writable: !reason, reason }
}

const cursorKey = (current, pos, busy, playing) => JSON.stringify([current.id, pos.track, pos.staff, pos.voice,
  pos.bar, pos.beat, pos.note, pos.anchor, pos.anchorBeat, busy, playing])

export function instrumentTools(host, { bridge, archive, active, apply, pause, report, fail }) {
  const heading = document.createElement('p')
  heading.dataset.gpInstrument = 'point'
  const controls = document.createElement('details')
  controls.dataset.gpInstrument = 'controls'
  host.append(heading, controls)
  const id = crypto.randomUUID()
  let cursor, preview, disposed = false, writing = false, pausing = false
  const samples = compositionAudition(bridge, {
    pause() {
      // The transport stops other auditions before yielding the player.
      // Its stop callback must not discard the chord we are still building.
      pausing = true
      try { pause() } finally { pausing = false }
    },
    status(text, before) { report(text, false, before) },
    failed: fail,
  })
  const panel = instrumentInput(controls, {
    preview: note => listen({ tick: note.tick, notes: [note] }),
    previewChord: listen, insertChord: insert,
  })
  const diagram = controls.querySelector('[data-input="diagram"]')

  function ready() {
    return !disposed && active() && controls.isConnected && controls.open && !document.hidden &&
      !controls.closest('[hidden]') && cursor && cursor.current === archive.current && !cursor.state.busy
  }
  function listen({ tick, notes }) {
    if (!ready() || tick !== cursor.state.tick) throw new Error('현재 박을 다시 선택하세요.')
    const { current, pos, state } = cursor
    const pads = state.track.drumPads
    const missing = pads && notes.find(note => !pads.has(note.pitch))
    // Keep a bad external hit in its pending chord. The write must reject
    // the entire group, including the other notes on the same MIDI device.
    if (missing) {
      silence()
      return report('이 트랙에는 MIDI ' + missing.pitch + '에 해당하는 타악기가 없습니다.', true)
    }
    const names = notes.map(({ pitch }) => pads?.get(pitch) ?? pitchName(pitch))
    const bytes = writtenChord(current, pos, { tick, notes }, state, archive)
    const request = preview = {}
    samples.listen(async () => {
      if (request !== preview || !ready()) throw new Error('미리 듣던 위치가 바뀌었습니다.')
      return bytes
    }, names.join(' · ') + ' 미리 듣는 중')
  }
  function insert({ tick, duration, notes }) {
    if (!ready() || !cursor.state.writable || tick !== cursor.state.tick || duration !== cursor.state.step) return false
    try {
      const plan = putInstrumentChord(cursor.current, cursor.pos, notes)
      writing = true
      const accepted = apply(plan.change, plan.move)
      if (accepted && plan.atEnd) report('마지막 박에 입력했습니다. 이어 쓰려면 박이나 마디를 추가하세요.')
      return accepted
    } catch (error) {
      report(error.message, true)
      throw error
    } finally { writing = false }
  }

  function silence() {
    preview = null
    samples.stop()
  }
  function stop() {
    if (disposed || !cursor || writing || pausing) return
    silence()
    panel.cancel()
  }
  function hide() {
    silence()
    cursor = null
    panel.update(null)
    heading.textContent = ''
  }
  function update({ position, visible, busy = false, playing = false }) {
    if (disposed) return
    if (!visible || !active()) {
      if (cursor) hide()
      return
    }
    const current = archive.current
    const key = cursorKey(current, position, busy, playing)
    if (cursor?.current === current && cursor.key === key) return
    // A successful edit advances synchronously. Let its prepared sample
    // play, but never move a staged input or MIDI timer to the new beat.
    if (!writing) silence()
    const pos = { ...position, anchor: position.bar, anchorBeat: undefined }
    try {
      const state = inputState(current, pos, id, key, busy, playing)
      if (!cursor) controls.open = true
      if (!cursor || cursor.pos.track !== pos.track || cursor.pos.staff !== pos.staff)
        diagram.open = state.fretboard.stringed
      cursor = { key, current, pos, state }
      panel.update(state)
      heading.classList.remove('is-error')
      heading.textContent = (pos.bar + 1) + '마디 · ' + (pos.voice + 1) + '성부 · ' + (pos.beat + 1) + '번째 박 · ' +
        (state.reason || '기보한 음가와 셈여림으로 입력합니다. 세기는 미리 듣기에만 적용합니다.')
    } catch (error) {
      hide()
      heading.classList.add('is-error')
      heading.textContent = error.message
    }
  }

  const toggle = () => { if (!controls.open) silence() }
  const visibility = () => { if (document.hidden) silence() }
  controls.addEventListener('toggle', toggle)
  document.addEventListener('visibilitychange', visibility)
  window.addEventListener('pagehide', silence)
  bridge.signal.addEventListener('abort', destroy, { once: true })
  function destroy() {
    if (disposed) return
    disposed = true
    cursor = preview = null
    bridge.signal.removeEventListener('abort', destroy)
    window.removeEventListener('pagehide', silence)
    document.removeEventListener('visibilitychange', visibility)
    controls.removeEventListener('toggle', toggle)
    panel.destroy()
    samples.close()
    heading.remove()
    controls.remove()
  }
  return { update, stop, destroy }
}
