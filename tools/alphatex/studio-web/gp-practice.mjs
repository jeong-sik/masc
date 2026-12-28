import { practiceControls } from './practice.mjs'

const presets = [100, 90, 80, 75, 70, 60, 50, 120, 150]
const pressed = button => button.getAttribute('aria-pressed') === 'true'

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
    <button type="button" data-practice="metronome" aria-pressed="false">메트로놈</button>
    <button type="button" data-practice="countIn" aria-pressed="false">한 마디 세기</button>
    <label data-practice="completion" hidden>연습 진행률
      <progress data-practice="progress" max="1" value="0"></progress><span data-practice="percent"></span>
    </label>
  </div>`
  host.append(root)
  const ui = { document: root, ...Object.fromEntries(
    [...root.querySelectorAll('[data-practice]')].map(el => [el.dataset.practice, el])) }
  let training = null, disposed = false

  function show(value) {
    ui.progress.value = value
    ui.percent.textContent = Math.floor(value * 100) + '%'
    ui.completion.hidden = !training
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
  for (const button of [ui.metronome, ui.countIn]) {
    button.onclick = () => {
      if (disposed || root.closest('[aria-busy="true"]')) return
      button.setAttribute('aria-pressed', String(!pressed(button)))
      change()
    }
  }

  return {
    wish(range) {
      const repeat = range && { startTick: range.startTick, endTick: range.endTick }
      controls.loop(repeat)
      const settings = controls.settings(repeat)
      // Changing the click or the mixer keeps the same plan and pass.
      if (training?.practice !== settings.practice) {
        training = settings.practice ? settings : null
        show(0)
      }
      return { repeat, ...settings, metronome: pressed(ui.metronome), countIn: pressed(ui.countIn) }
    },
    progress(value) {
      if (disposed || !training) return
      controls.report(value)
      show(completion(training, value))
    },
    stopped() {
      if (disposed) return
      clear()
      controls.stopped()
    },
    reset() {
      if (disposed) return
      clear()
      controls.reset()
    },
    destroy() {
      disposed = true
      training = null
      root.remove()
    },
  }
}
