import { makeOption } from './gp-option.mjs'
import { drumChannel, scaleNames, scaleOf, tonics } from './harmony.mjs'
import { kindLabel, neck } from './fretboard-neck.mjs'
import { exerciseMidi, plainly } from './note-midi.mjs'
import { selectScale } from './scale-finder-panel.mjs'
import { scaleGroups, scaleLabel } from './scale-names.mjs'
import { keyPlaces, neckPlaces, oneOctave, patterns, practiceOrder } from './scale-path.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'

const written = tonic => tonic.replace('b', '♭').replace('#', '♯')
const minBpm = 30, maxBpm = 300
const presets = { tonic: 'A', scale: 'minor pentatonic', bpm: 80 }

// A scale to play along with: where to put the fingers, and in time what comes next.
export function scalePractice(panel, { createPlayer, sound, quiet, began, preview, fail }) {
  panel.innerHTML = `<summary>스케일 연습</summary>
    <section class="ms-scale-practice">
      <form novalidate>
        <label>으뜸음<select data-scale="tonic"></select></label>
        <label>음계<select data-scale="scale"></select></label>
        <label data-scale="placeRow">자리<select data-scale="place"></select></label>
        <label>범위<select data-scale="extent"><option value="octave">한 옥타브</option><option value="all">자리 전체</option></select></label>
        <label>순서<select data-scale="pattern"></select></label>
        <label>한 박에<select data-scale="notes"><option value="1">1개</option><option value="2" selected>2개</option><option value="3">3개</option><option value="4">4개</option></select></label>
        <label>BPM<input data-scale="bpm" type="number" min="${minBpm}" max="${maxBpm}" value="${presets.bpm}"></label>
        <div class="ms-group"><button type="button" data-scale="slower" aria-label="BPM 5 내리기">−5</button><button type="button" data-scale="faster" aria-label="BPM 5 올리기">＋5</button></div>
        <button type="button" data-scale="click" aria-pressed="true">메트로놈</button>
        <button type="submit" class="ms-primary" data-scale="run">따라 치기</button>
      </form>
      <p><output data-scale="tones"></output> <span role="status" data-scale="notice"></span></p>
      <div class="ms-neck-scroll"><div class="ms-fretboard" role="group" aria-label="지판"></div></div>
    </section>`
  const ui = Object.fromEntries([...panel.querySelectorAll('[data-scale]')].map(el => [el.dataset.scale, el]))
  ui.tonic.append(...tonics.map(name => makeOption(written(name), name)))
  const grouped = new Set(scaleGroups.flatMap(([, names]) => names))
  for (const [label, names] of [...scaleGroups, ['더 많은 음계', scaleNames.filter(name => !grouped.has(name))]]) {
    const group = document.createElement('optgroup')
    group.label = label
    group.append(...names.map(name => makeOption(scaleLabel(name), name)))
    ui.scale.append(group)
  }
  ui.pattern.append(...Array.from(patterns, ([value, { name }]) => makeOption(name, value)))
  const board = neck(panel.querySelector('.ms-fretboard'), (pitch, string) => preview({ pitch, string }),
    { ...kindLabel, chord: '으뜸음' })
  // `heard` says that the count is over and the exercise itself sounds.
  let state, scale, places = [], steps = [], exercise, player, playing = false, heard = false, chosen = false

  const place = () => places[Number(ui.place.value)]
  function choosePlaces() {
    scale = scaleOf({ tonic: ui.tonic.value, scale: ui.scale.value })
    const { fretboard: { stringed, instrument } } = state
    places = stringed ? neckPlaces(scale, instrument) : keyPlaces(scale, instrument)
    ui.place.replaceChildren(...places.map(({ from, to, home }, index) =>
      makeOption(from + '–' + to + '프렛' + (home ? ' · 으뜸음부터' : ''), index)))
    ui.place.value = String(Math.max(0, places.findIndex(place => place.home)))
    updateControl(ui.placeRow, { hidden: !stringed })
  }
  function drawPath() {
    const all = place()?.steps ?? []
    steps = ui.extent.value === 'octave' ? oneOctave(all, scale) : all
    board(state.fretboard.instrument, { scale, chord: { notes: [scale.notes[0]] }, tensions: [] }, new Set(),
      new Map(steps.map(step => [step.pitch, step.string])))
    board.reveal(steps.reduce((lowest, step) => step.fret < (lowest?.fret ?? Infinity) ? step : lowest, undefined))
    writeLabel(ui.tones, scale.notes.map(note => note.name.replaceAll('b', '♭').replaceAll('#', '♯')).join(' '))
  }
  const bpm = () => Math.min(maxBpm, Math.max(minBpm, ui.bpm.valueAsNumber || presets.bpm))
  function compose() {
    const order = practiceOrder(steps.length, ui.pattern.value).map(index => steps[index])
    exercise = { order, notesPerBeat: Number(ui.notes.value), ...exerciseMidi({ bpm: bpm(), pitches: order.map(step => step.pitch),
      notesPerBeat: Number(ui.notes.value), channel: state.track.channel }, sound()) }
  }
  const wish = () => ({ ...plainly, countIn: true, metronome: ui.click.getAttribute('aria-pressed') === 'true',
    repeat: { startTick: 0, endTick: exercise.endTick } })
  function idle() {
    playing = false
    exercise = undefined
    board.sound(null)
    controls()
  }
  function stop() {
    if (!playing) return
    player.stop()
    idle()
  }
  function start() {
    quiet()
    compose()
    player ??= createPlayer({
      began, loading() {}, ended: idle,
      place(tick) {
        heard = true
        if (playing) board.sound(exercise.order[Math.min(exercise.order.length - 1, Math.floor(Math.max(0, tick) / exercise.stepTicks))])
      },
      // After a change that failed the player goes on as it was before. What sounds
      // would no longer be what the form says, so the exercise stops.
      failed(error) { player.stop(); idle(); fail(error) },
    })
    playing = true
    heard = false
    const { midi } = exercise
    player.play(() => midi, wish(), 0)
    controls()
  }
  function controls() {
    const drums = state?.track.channel === drumChannel
    writeLabel(ui.notice, drums ? '드럼 말고 음이 있는 트랙을 고르세요.' : !steps.length ? '이 악기에서는 이 음계를 이어서 칠 수 없습니다.'
      : playing ? '한 마디를 센 뒤 시작합니다. 불이 켜지는 자리를 따라 치세요.' : '테두리가 있는 자리를 차례로 칩니다.')
    writeLabel(ui.run, playing ? '멈추기' : '따라 치기')
    updateControl(ui.run, { disabled: !playing && (drums || !steps.length || !!state?.busy) })
  }
  // The place in the exercise stays when only its speed or its click changes.
  function adjust() {
    if (!playing) return
    compose()
    const { midi } = exercise
    player.change(() => midi, wish())
  }
  // A new speed during the count begins the count again, so that a whole bar is heard at it.
  function respeed() {
    if (playing && !heard) start()
    else adjust()
  }
  function again() {
    if (playing) start()
    else controls()
  }
  function redraw() {
    drawPath()
    if (playing && !steps.length) stop()
    again()
  }
  ui.tonic.onchange = ui.scale.onchange = () => { chosen = true; choosePlaces(); redraw() }
  ui.place.onchange = ui.extent.onchange = redraw
  ui.pattern.onchange = ui.notes.onchange = again
  ui.bpm.onchange = () => { ui.bpm.value = String(bpm()); respeed() }
  ui.slower.onclick = () => { ui.bpm.value = String(Math.max(minBpm, bpm() - 5)); respeed() }
  ui.faster.onclick = () => { ui.bpm.value = String(Math.min(maxBpm, bpm() + 5)); respeed() }
  ui.click.onclick = () => {
    ui.click.setAttribute('aria-pressed', String(ui.click.getAttribute('aria-pressed') !== 'true'))
    adjust()
  }
  panel.querySelector('form').onsubmit = event => {
    event.preventDefault()
    if (playing) stop()
    else if (!ui.run.disabled) try { start() } catch (error) { idle(); fail(error) }
  }
  let shown
  function refresh() {
    if (!panel.open || !state) return
    const { fretboard: { instrument, stringed }, key } = state
    // Until a scale is chosen here, it is that of the song.
    const named = chosen ? null : key ?? presets
    const shape = JSON.stringify([instrument.tuning, instrument.capo, instrument.frets, stringed, named])
    if (shape !== shown) {
      shown = shape
      stop()
      if (named) {
        ui.tonic.value = named.tonic
        selectScale(ui.scale, named.scale)
      }
      choosePlaces()
      drawPath()
    }
    controls()
  }
  // The neck is the last row of the panel, and the panel is under the score.
  const show = () => panel.scrollIntoView({ block: 'nearest' })
  panel.ontoggle = () => {
    if (!panel.open) return stop()
    refresh()
    show()
  }
  return {
    update(next) {
      state = next ?? undefined
      if (!state) stop()
      updateControl(panel, { hidden: !state })
      refresh()
    },
    open() {
      if (panel.open) show()
      panel.open = true
      panel.querySelector('summary').focus({ preventScroll: true })
    },
    stop,
    close() { stop(); player?.close() },
  }
}
