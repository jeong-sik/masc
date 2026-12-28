import { noteById, notesFor } from './note-index.mjs'
import { scoreFretboard } from './score-fingering.mjs'
import { drumChannel } from './harmony.mjs'
import { blackKey, drumNames, pitchName } from './piano-roll.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'
import { midiDevice } from './instrument-input-midi.mjs'
import { microphoneTuner } from './instrument-input-tuner.mjs'
import { chordPanel } from './chord-panel.mjs'

const octave = 12, highest = 127, middleC = 60
const modes = ['listen', 'step', 'stack']
const beats = new Intl.NumberFormat('ko-KR', { maximumFractionDigits: 3 })
const samePads = (a = drumNames, b = drumNames) => a === b ||
  a.size === b.size && [...a].every(([pitch, name]) => b.get(pitch) === name)
const samePoint = (a, b) => a.draft === b.draft && a.track === b.track && a.view === b.view &&
  a.tick === b.tick && a.step === b.step && a.entry === b.entry && a.picked.size === b.picked.size &&
  a.song.revision === b.song.revision && [...a.picked].at(-1) === [...b.picked].at(-1) &&
  [...a.picked].every(id => b.picked.has(id)) &&
  a.range?.startTick === b.range?.startTick && a.range?.endTick === b.range?.endTick

function keys(host, play) {
  let focused
  const make = (pitch, label) => {
    const key = document.createElement('button')
    key.type = 'button'
    key.dataset.keyPitch = pitch
    key.textContent = label
    key.tabIndex = focused ? -1 : 0
    focused ??= key
    key.onfocus = () => {
      focused.tabIndex = -1
      focused = key
      key.tabIndex = 0
    }
    key.onclick = () => play(pitch)
    return key
  }
  function drums(names = drumNames) {
    focused = null
    const pads = [...names].map(([pitch, name]) => {
      const pad = make(pitch, name), number = document.createElement('small')
      number.textContent = pitch
      pad.prepend(number)
      return pad
    })
    host.className = 'ms-in-pads'
    host.replaceChildren(...pads)
  }
  function piano(base) {
    focused = null
    const groups = []
    for (const start of [base, base + octave]) {
      if (start > highest) break
      const row = document.createElement('div')
      let column = 1
      for (let pitch = start; pitch < start + octave && pitch <= highest; pitch++) {
        const key = make(pitch, pitchName(pitch))
        const black = blackKey(pitch)
        key.className = black ? 'ms-in-black' : 'ms-in-white'
        key.style.gridColumn = (black ? column - 1 : column) + ' / span 2'
        if (!black) column += 2
        row.append(key)
      }
      groups.push(row)
    }
    host.className = 'ms-in-keys'
    host.replaceChildren(...groups)
  }
  host.onkeydown = event => {
    const direction = { ArrowLeft: -1, ArrowRight: 1, ArrowDown: -octave, ArrowUp: octave }[event.key]
    if (!direction) return
    const pitch = Number(event.target.dataset.keyPitch)
    // A kit may have gaps between its MIDI keys. Every available pad
    // still needs a horizontal route from the single tab stop.
    const key = host.classList.contains('ms-in-pads') && Math.abs(direction) === 1
      ? direction > 0 ? event.target.nextElementSibling : event.target.previousElementSibling
      : host.querySelector('[data-key-pitch="' + (pitch + direction) + '"]')
    if (key) { event.preventDefault(); key.focus() }
  }
  return { drums, piano }
}

// The editor owns the note transaction and the new cursor position.
// This panel owns only provisional presses and device lifetimes.
export function instrumentInput(host, { preview, previewChord, insertChord }) {
  host.hidden = true
  host.classList.add('ms-instrument')
  host.innerHTML = `<summary>건반 · 코드 · MIDI · 튜너</summary>
    <div class="ms-in-row">
      <div role="group" aria-label="악기 입력 방식">
        <button type="button" data-input="listen">미리 듣기</button>
        <button type="button" data-input="step">한 박씩 입력</button>
        <button type="button" data-input="stack">화음 쌓기</button>
      </div>
      <label>건반 범위<select data-input="octave"></select></label>
      <label>세기<input type="number" data-input="velocity" min="1" max="127" value="96"></label>
      <span data-input="point"></span>
      <button type="button" data-input="audition" hidden>쌓은 화음 듣기</button>
      <button type="button" data-input="commit" hidden>화음 넣기</button>
      <button type="button" data-input="clear" hidden>비우기</button>
      <span data-input="result" role="status"></span>
    </div>
    <div data-input="keys" role="group"></div>
    <details data-input="diagram" hidden></details>
    <div class="ms-in-row" data-input="midi"></div>
    <div class="ms-in-tuner" data-input="tuner"></div>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-input]')].map(el => [el.dataset.input, el]))
  for (let base = 0; base < highest; base += octave) {
    const option = document.createElement('option')
    option.value = base
    option.textContent = pitchName(base) + '–' + pitchName(Math.min(highest, base + 2 * octave - 1))
    ui.octave.append(option)
  }
  const chord = new Map()
  let state, point, dead = false, mode = 'listen'
  const active = () => !dead && !!state && host.isConnected && host.open && !host.closest('[hidden]') && !document.hidden
  const editable = () => state?.writable && !state.busy && !state.playing && state.view !== 'source'
  const report = text => { if (!dead) writeLabel(ui.result, text) }
  const name = pitch => state.track.channel === drumChannel
    ? (state.track.drumPads ?? drumNames).get(pitch) ?? 'MIDI ' + pitch : pitchName(pitch)

  function redraw() {
    for (const button of [ui.commit, ui.clear, ui.audition])
      updateControl(button, { hidden: mode !== 'stack' || button === ui.audition && !previewChord, disabled: !chord.size })
    for (const id of modes) {
      updateControl(ui[id], { pressed: id === mode, disabled: id !== 'listen' && !editable() })
    }
    if (!host.open) return
    const picked = new Set(state ? notesFor(state.track.notes, state.picked).map(n => n.pitch) : [])
    for (const key of ui.keys.querySelectorAll('button')) {
      const pitch = Number(key.dataset.keyPitch)
      updateControl(key, { disabled: !!state?.busy, pressed: mode === 'stack' ? chord.has(pitch) : undefined })
      key.classList.toggle('ms-in-picked', picked.has(pitch))
      if (mode !== 'stack') key.removeAttribute('aria-pressed')
    }
  }
  function resetChord() {
    chord.clear()
    report('')
  }
  function clear() {
    resetChord()
    redraw()
  }
  function insert(notes) {
    if (!active() || !editable() || mode === 'listen' || !notes.length) return
    try {
      const tick = point.tick, duration = state.step
      if (insertChord({ tick, duration, notes }) === false) return report('입력 위치를 확인하고 재생을 멈춘 뒤 다시 시도하세요.')
      chord.clear()
      redraw()
      report(notes.map(n => name(n.pitch)).join(' · ') + ' 입력')
    } catch (error) { report(error.message) }
  }
  function strike(note) {
    if (!active() || state.busy) return false
    try { preview({ ...note, tick: state.playing ? undefined : point.tick }) }
    catch (error) { report(error.message); return false }
    if (mode === 'stack' && editable()) {
      if (chord.has(note.pitch)) chord.delete(note.pitch)
      else chord.set(note.pitch, note)
      redraw()
      report([...chord.keys()].map(name).join(' · '))
      return false
    }
    report(name(note.pitch))
    return mode === 'step' && editable()
  }
  function velocity() {
    if (!ui.velocity.value || !ui.velocity.checkValidity()) throw new Error('세기를 1–127 사이로 정하세요.')
    return Number(ui.velocity.value)
  }
  const board = keys(ui.keys, pitch => {
    try {
      const note = { pitch, velocity: velocity() }
      if (strike(note)) insert([note])
    } catch (error) { report(error.message) }
  })
  const diagram = chordPanel(ui.diagram, { active, preview, insertChord, previewChord, velocity })
  const midi = midiDevice(ui.midi, { active, strike, insert, clear, report })
  const tuner = microphoneTuner(ui.tuner, active)
  function cancel() {
    midi.cancel()
    clear()
  }
  function selectMode(id) {
    mode = id
    cancel()
  }
  for (const id of modes) ui[id].onclick = () => selectMode(id)
  ui.clear.onclick = clear
  ui.audition.onclick = () => {
    if (!active() || state.busy || !chord.size || !previewChord) return
    try { previewChord({ tick: point.tick, duration: state.step, notes: [...chord.values()] }) }
    catch (error) { report(error.message) }
  }
  ui.commit.onclick = () => insert([...chord.values()])
  ui.octave.onchange = () => {
    board.piano(Number(ui.octave.value))
    redraw()
  }
  function stop() {
    mode = 'listen'
    ui.diagram.open = false
    midi.stop()
    tuner.stop()
  }
  function update(next) {
    if (dead) return
    const previous = state
    state = next?.track ? next : null
    updateControl(host, { hidden: !state })
    if (!state || previous && previous.song.id !== state.song.id) {
      host.open = false
      stop()
    }
    if (!state) return diagram(null)
    const changed = !previous || previous.song.id !== state.song.id || previous.track.id !== state.track.id
    if (changed || !editable()) mode = 'listen'
    if (changed || !editable() || !samePoint(previous, state)) {
      midi.cancel()
      resetChord()
    }
    const { track, song } = state
    const lead = [...state.picked].at(-1)
    const before = point
    point = (lead && noteById(track.notes, lead)) ?? state.entry ?? { tick: state.tick }
    writeLabel(ui.point, '시작 ' + beats.format(point.tick / song.ppq) + '박 · 길이 ' + beats.format(state.step / song.ppq) + '박')
    const drums = track.channel === drumChannel
    const base = Number(ui.octave.value)
    const outside = point.pitch < base || point.pitch >= base + 2 * octave
    if (changed || drums !== (previous.track.channel === drumChannel) ||
        drums && !samePads(track.drumPads, previous.track.drumPads) ||
        (!drums && point.pitch !== before?.pitch && outside)) {
      ui.octave.parentElement.hidden = drums
      ui.keys.setAttribute('aria-label', drums ? '드럼 패드' : '피아노 건반')
      if (drums) board.drums(track.drumPads)
      else {
        const pitch = point.pitch ?? middleC
        const start = Math.floor(pitch / octave) * octave
        ui.octave.value = String(start)
        board.piano(start)
      }
    }
    const fretboard = state.fretboard ?? scoreFretboard(song.sheet, track)
    const { instrument, stringed } = fretboard
    const fretted = !drums && stringed
    diagram(fretted ? state : null, fretboard, point.tick)
    midi.configure(fretted && !song.id.startsWith('native-') ? instrument : null)
    tuner.configure(fretted ? instrument : null)
    redraw()
  }
  const visibility = () => { if (document.hidden) stop() }
  const toggle = () => {
    if (!host.open) stop()
    else if (state) redraw()
  }
  host.addEventListener('toggle', toggle)
  document.addEventListener('visibilitychange', visibility)
  window.addEventListener('pagehide', stop)
  return {
    update, cancel,
    destroy() {
      if (dead) return
      dead = true
      stop()
      diagram(null)
      host.removeEventListener('toggle', toggle)
      document.removeEventListener('visibilitychange', visibility)
      window.removeEventListener('pagehide', stop)
      host.replaceChildren()
    },
  }
}
