// The score tempo stays in the song. These controls only change the way it plays.
const fullSpeed = 100
const presets = { from: 60, target: fullSpeed, step: 5, times: 2 }

export function practiceControls(ui, { adjust, start, fail }) {
  const panel = document.createElement('details')
  panel.className = 'ms-popover ms-trainer'
  panel.dataset.el = 'practice'
  panel.innerHTML = `
    <summary title="정밀 속도와 단계별 연습">연습</summary>
    <div>
      <form class="ms-trainer-rate" novalidate>
        <label>빠르기 (%)<input data-practice="rate" type="number" min="1" max="${fullSpeed}"></label>
        <button data-practice="apply" type="submit">적용</button>
      </form>
      <form class="ms-trainer-steps" novalidate>
        <h4>단계별 반복</h4>
        <label>시작 (%)<input data-practice="from" type="number" min="1" max="${fullSpeed}" value="${presets.from}"></label>
        <label>목표 (%)<input data-practice="target" type="number" min="1" max="${fullSpeed}" value="${presets.target}"></label>
        <label>조절 폭 (%p)<input data-practice="step" type="number" min="1" max="${fullSpeed}" value="${presets.step}"></label>
        <label>속도별 반복 횟수<input data-practice="times" type="number" min="1" value="${presets.times}"></label>
        <p>A–B가 꺼져 있으면 선택한 마디를 반복합니다. 목표에 도달하면 그 빠르기로 계속 연주합니다.</p>
        <button type="submit" data-practice="run" class="ms-primary">연습 시작</button>
        <button type="button" data-practice="cancel" disabled>연습 해제</button>
      </form>
      <output data-practice="status"></output>
      <div role="alert"></div>
    </div>`
  ui.metronome.before(panel)
  const summary = panel.querySelector('summary')
  const error = panel.querySelector('[role=alert]')
  const field = name => panel.querySelector('[data-practice=' + name + ']')
  const speed = () => Math.round(Number(ui.speed.value) * fullSpeed)
  const options = new Map(Array.from(ui.speed.options, option => [Math.round(Number(option.value) * fullSpeed), option]))
  const custom = document.createElement('option')
  let active = null
  field('rate').value = speed()

  function select(percent) {
    const preset = options.get(percent)
    if (preset) {
      custom.remove()
      ui.speed.value = preset.value
    } else {
      custom.textContent = percent + '%'
      custom.value = String(percent / fullSpeed)
      if (!custom.parentElement) ui.speed.append(custom)
      ui.speed.value = custom.value
    }
  }

  function stopped() {
    if (!active) return
    select(active.from)
    summary.textContent = '연습 대기'
    field('status').value = active.from + '% → ' + active.plan.target + '%'
  }
  function reset(manual = active?.before ?? speed()) {
    active = null
    select(manual)
    field('rate').value = manual
    field('status').value = ''
    field('run').textContent = '연습 시작'
    field('cancel').disabled = true
    summary.textContent = '연습'
    error.textContent = ''
  }
  function manual(percent) {
    reset(percent)
    adjust()
  }
  function number(name) {
    const input = field(name), value = Number(input.value)
    const times = name === 'times'
    if (!Number.isSafeInteger(value) || value < 1 || (!times && value > fullSpeed)) {
      input.focus()
      throw new Error(times ? '반복 횟수는 1 이상의 정수로 입력하세요.' : '빠르기와 조절 폭은 1~100 사이의 정수로 입력하세요.')
    }
    return value
  }
  function submit(form, apply) {
    panel.querySelector(form).onsubmit = event => {
      event.preventDefault()
      error.textContent = ''
      try {
        if (ui.document.getAttribute('aria-busy') === 'true') throw new Error('프로젝트 작업을 마치면 다시 눌러 주세요.')
        apply()
        panel.open = false
        summary.focus()
      } catch (e) {
        error.textContent = e.message
      }
    }
  }
  ui.speed.onchange = () => {
    try { manual(speed()) } catch (e) { fail(e) }
  }
  submit('.ms-trainer-rate', () => manual(number('rate')))
  submit('.ms-trainer-steps', () => {
    const from = number('from'), target = number('target')
    if (target === from) {
      field('target').focus()
      throw new Error('목표는 시작 빠르기보다 높거나 낮게 정하세요.')
    }
    const plan = { target, step: number('step'), repetitions: number('times') }
    active = { from, plan, before: active?.before ?? speed(), range: null }
    field('cancel').disabled = false
    field('run').textContent = '처음부터'
    stopped()
    try {
      start()
    } catch (e) {
      reset()
      throw e
    }
  })
  field('cancel').onclick = () => {
    try { manual(active.before) } catch (e) { fail(e) }
  }
  panel.onkeydown = event => {
    if (event.key === 'Escape') {
      event.preventDefault()
      panel.open = false
      summary.focus()
    }
  }
  return {
    stopped,
    reset,
    loop(range) {
      if (!active) return
      const prior = active.range
      if (!range || (prior && (prior.startTick !== range.startTick || prior.endTick !== range.endTick))) reset()
      else active.range = range
    },
    settings(range) {
      // Live changes such as mute or metronome carry the same practice request.
      // The player remembers the current pass. Only a new play restarts it.
      return active && range ? { speed: active.from, practice: active.plan } : { speed: speed() }
    },
    report({ speed: percent, pass }) {
      if (!active || ui.play.dataset.mode !== 'playing') return
      select(percent)
      const status = percent === active.plan.target ? '목표 도달'
        : pass === 0 ? '중간부터' : pass + '/' + active.plan.repetitions + '회'
      summary.textContent = '연습 · ' + status
      field('status').value = percent + '% · ' + status + ' → ' + active.plan.target + '%'
    },
  }
}
