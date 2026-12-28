import { practiceControls } from './practice.mjs'
import { writeLabel } from './studio-labels.mjs'

const presets = [100, 90, 80, 75, 70, 60, 50, 120, 150]
const fullVolume = 100
const counts = ['한', '두', '세', '네']
const pressed = button => button.getAttribute('aria-pressed') === 'true'

// Only the player knows which beat has reached the speakers. A pause keeps
// that beat visible. Cursor moves may reset the drill while the song plays.
function beatDisplay(ui) {
  const meter = ui.pulse
  let listening = false, current
  function clear() {
    current = null
    if (!meter.hidden) meter.hidden = true
  }
  function draw({ beat, beats, counting, bar, bars }, paused = false) {
    const phase = counting ? '준비 ' + bar + '/' + bars + '마디' : '연주'
    writeLabel(ui.phase, paused ? '일시 정지' : phase)
    writeLabel(ui.beat, beat + ' / ' + beats)
    meter.dataset.phase = paused ? 'paused' : counting ? 'counting' : 'playing'
    meter.setAttribute('aria-valuenow', String(beat))
    meter.setAttribute('aria-valuemax', String(beats))
    meter.setAttribute('aria-valuetext', (paused ? '일시 정지 · ' : '') + phase + ' · ' + beats + '박 중 ' + beat + '번째 박')
    meter.style.setProperty('--gp-pulse-beat', String(beat))
    meter.style.setProperty('--gp-pulse-beats', String(beats))
    meter.hidden = false
  }
  return {
    clear,
    listen() {
      if (!listening) clear()
      listening = true
    },
    pulse(value) {
      if (!listening || !pressed(ui.visualMetronome)) return
      if (!value) return clear()
      // In 1/4 or a single-beat loop, consecutive clicks can have the
      // same number. Move the marker on that pulse without a timed flash.
      const same = current?.beat === value.beat && current.beats === value.beats
      meter.toggleAttribute('data-alternate', same && !meter.hasAttribute('data-alternate'))
      current = value
      draw(current)
    },
    paused() {
      listening = false
      if (current) draw(current, true)
    },
    stopped() {
      listening = false
      clear()
    },
  }
}

// The player reports the pass being heard, starting at one. A zero is
// the uncounted tail after seeking into the middle of a loop. A short
// final jump to the target takes one complete step just like the rest.
function completion({ speed: from, practice }, { speed, pass }) {
  const { target, step, repetitions } = practice
  if (speed === target) return 1
  const stages = Math.ceil(Math.abs(target - from) / step)
  const done = Math.floor(Math.abs(speed - from) / step)
  return (done + Math.max(0, pass - 1) / repetitions) / stages
}

export function writtenPractice(host, { adjust, start, fail }) {
  const root = document.createElement('div')
  root.className = 'ms-gp-practice'
  root.innerHTML = `<div class="ms-gp-practice-bar">
    <label>재생 속도<select data-practice="speed">${presets.map(n => `<option value="${n / 100}">${n}%</option>`).join('')}</select></label>
    <button type="button" data-practice="metronome" aria-pressed="false" title="연주 중 매 박에 클릭 소리를 냅니다.">메트로놈</button>
    <button type="button" data-practice="countIn" aria-pressed="false"></button>
    <label data-practice="completion" hidden>연습 진행률
      <progress data-practice="progress" max="1" value="0"></progress><span data-practice="percent">0%</span>
    </label>
  </div>
  <div data-practice="pulse" role="meter" aria-label="현재 박" aria-live="off" aria-valuemin="0" hidden>
    <span data-practice="phase"></span>
    <span class="ms-gp-beat-rail" aria-hidden="true"></span>
    <strong data-practice="beat"></strong>
  </div>
  <details data-practice="settings">
    <summary>메트로놈 설정 <span data-practice="level"></span><span data-practice="visible" hidden> · 박 표시 켜짐</span></summary>
    <div class="ms-gp-click-settings">
      <label>클릭 음량<input type="range" data-practice="clickVolume" min="0" max="${fullVolume}" value="${fullVolume}" step="1">
        <span data-practice="volume" aria-hidden="true"></span></label>
      <label>준비 길이<select data-practice="countInBars">${counts.map((_, i) =>
        `<option value="${i + 1}">${i + 1}마디</option>`).join('')}</select></label>
      <button type="button" data-practice="visualMetronome" aria-pressed="false">박 표시</button>
      <p>클릭 음량은 준비 박과 연주에 함께 적용합니다. 0%에서도 준비 시간을 세고 화면에 박을 표시할 수 있습니다.</p>
    </div>
  </details>`
  host.append(root)
  const ui = { document: root, ...Object.fromEntries(
    [...root.querySelectorAll('[data-practice]')].map(el => [el.dataset.practice, el])) }
  const display = beatDisplay(ui)
  let training = null, disposed = false
  let clickVolume = fullVolume, countInBars = 1
  const blocked = () => disposed || root.closest('[aria-busy="true"]')

  function show(value) {
    if (ui.progress.value !== value) ui.progress.value = value
    writeLabel(ui.percent, Math.floor(value * 100) + '%')
    if (ui.completion.hidden !== !training) ui.completion.hidden = !training
  }
  function clear() {
    training = null
    show(0)
  }
  function change() {
    if (disposed) return
    try { adjust() } catch (error) { fail(error) }
  }
  const controls = practiceControls(ui, {
    embedded: true,
    adjustCount: change,
    adjust() { clear(); change() },
    start() {
      if (disposed) return
      clear()
      try { start() }
      catch (error) {
        clear()
        fail(error)
        throw error
      }
    },
    fail,
  })
  for (const button of [ui.metronome, ui.countIn, ui.visualMetronome]) {
    button.onclick = () => {
      if (blocked()) return
      button.setAttribute('aria-pressed', String(!pressed(button)))
      if (button === ui.visualMetronome) {
        ui.visible.hidden = !pressed(button)
        display.clear()
      }
      change()
    }
  }
  function volume(value) {
    const text = value + '%'
    writeLabel(ui.volume, text)
    ui.clickVolume.setAttribute('aria-valuetext', value ? text : text + ' · 음소거')
  }
  function paintClick() {
    ui.clickVolume.value = String(clickVolume)
    ui.countInBars.value = String(countInBars)
    writeLabel(ui.countIn, counts[countInBars - 1] + ' 마디 세기')
    writeLabel(ui.level, clickVolume ? clickVolume + '%' : '음소거 · 0%')
    ui.level.toggleAttribute('data-muted', clickVolume === 0)
    volume(clickVolume)
  }
  paintClick()
  // Preview the slider while dragging, then update the audio thread once.
  ui.clickVolume.oninput = () => blocked() ? paintClick() : volume(Number(ui.clickVolume.value))
  ui.clickVolume.onchange = ui.countInBars.onchange = () => {
    if (blocked()) return paintClick()
    const level = Number(ui.clickVolume.value), bars = Number(ui.countInBars.value)
    if (!Number.isInteger(level) || level < 0 || level > fullVolume ||
        !Number.isInteger(bars) || bars < 1 || bars > counts.length) {
      paintClick()
      return fail(new Error('클릭 음량과 준비 마디 수를 확인하세요.'))
    }
    if (level === clickVolume && bars === countInBars) return
    clickVolume = level
    countInBars = bars
    paintClick()
    change()
  }

  return {
    wish(range) {
      display.listen()
      const repeat = range && { startTick: range.startTick, endTick: range.endTick }
      controls.loop(repeat)
      const settings = controls.settings(repeat)
      // Changing the click or the mixer keeps the same plan and pass.
      if (training?.practice !== settings.practice) {
        training = settings.practice ? settings : null
        show(0)
      }
      const wish = { repeat, ...settings, metronome: pressed(ui.metronome), countIn: pressed(ui.countIn) }
      if (clickVolume !== fullVolume) wish.clickVolume = clickVolume
      if (countInBars !== 1) wish.countInBars = countInBars
      if (pressed(ui.visualMetronome)) wish.visualMetronome = true
      return wish
    },
    pulse: display.pulse,
    paused: display.paused,
    progress(value) {
      if (disposed || !training) return
      controls.report(value)
      show(completion(training, value))
    },
    stopped() {
      if (disposed) return
      display.stopped()
      clear()
      controls.stopped()
    },
    reset() {
      if (disposed) return
      display.clear()
      clear()
      controls.reset()
    },
    destroy() {
      disposed = true
      display.stopped()
      training = null
      root.remove()
    },
  }
}
