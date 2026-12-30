import { writeLabel } from './studio-labels.mjs'

// The score tempo stays in the song. These controls only change the way it plays.
const fullSpeed = 100
const maxSpeed = 300
const minBpm = 10, maxBpm = 300
const presets = { from: 60, target: fullSpeed, step: 5, times: 2 }

export function practiceControls(ui, { adjust, adjustCount = adjust, start, fail, embedded = false }) {
  const panel = document.createElement(embedded ? 'section' : 'details')
  panel.className = embedded ? 'ms-trainer' : 'ms-popover ms-trainer'
  const summary = document.createElement(embedded ? 'h3' : 'summary')
  // In the transport this stands next to the scales, which are practised too.
  const name = embedded ? '연습' : '속도 연습'
  summary.title = '느리게 시작해 조금씩 빠르게 되풀이합니다'
  summary.textContent = name
  panel.innerHTML = `
    <div>
      <form class="ms-trainer-rate" novalidate>
        <label>빠르기 (%)<input data-practice="rate" type="number" min="1" max="${maxSpeed}"></label>
        <button data-practice="apply" type="submit">적용</button>
      </form>
      <form class="ms-trainer-rate ms-trainer-bpm" novalidate>
        <label>고정 BPM<input data-practice="bpm" type="number" min="${minBpm}" max="${maxBpm}" placeholder="${minBpm}~${maxBpm}"></label>
        <button data-practice="fix" type="submit">BPM 고정</button>
        <p>BPM을 고정하면 곡의 템포 변화를 건너뜁니다. 100% 초과나 BPM 고정을 바꾸면 현재 위치부터 다시 재생합니다.</p>
      </form>
      <button type="button" data-practice="countBetween" aria-pressed="false"
        title="반복할 때마다 다음 속도로 준비 박을 셉니다">반복 사이에 세기</button>
      <form class="ms-trainer-steps" novalidate>
        <h4>단계별 반복 · 1~${fullSpeed}%</h4>
        <label>시작 (%)<input data-practice="from" type="number" min="1" max="${fullSpeed}" value="${presets.from}"></label>
        <label>목표 (%)<input data-practice="target" type="number" min="1" max="${fullSpeed}" value="${presets.target}"></label>
        <label>조절 폭 (%p)<input data-practice="step" type="number" min="1" max="${fullSpeed}" value="${presets.step}"></label>
        <label>속도별 반복 횟수<input data-practice="times" type="number" min="1" value="${presets.times}"></label>
        <p>${embedded ? '' : 'A–B가 꺼져 있으면 '}선택한 마디를 반복합니다. 목표에 도달하면 그 빠르기로 계속 연주합니다.</p>
        <button type="submit" data-practice="run" class="ms-primary">연습 시작</button>
        <button type="button" data-practice="cancel" disabled>연습 해제</button>
      </form>
      <output data-practice="status"></output>
      <div role="alert"></div>
    </div>`
  panel.prepend(summary)
  if (embedded) ui.document.append(panel)
  else {
    panel.dataset.el = 'practice'
    ui.metronome.before(panel)
  }
  const error = panel.querySelector('[role=alert]')
  const busy = () => embedded ? !!ui.document.closest('[aria-busy="true"]')
    : ui.document.getAttribute('aria-busy') === 'true'
  const field = name => panel.querySelector('[data-practice=' + name + ']')
  const between = field('countBetween')
  const countsBetween = () => between.getAttribute('aria-pressed') === 'true'
  if (embedded) ui.visualMetronome.before(between)
  between.onclick = () => {
    if (busy()) return
    between.setAttribute('aria-pressed', String(!countsBetween()))
    try { adjustCount() } catch (e) { fail(e) }
  }
  const speed = () => Math.round(Number(ui.speed.value) * fullSpeed)
  const options = new Map(Array.from(ui.speed.options, option => [Math.round(Number(option.value) * fullSpeed), option]))
  const custom = document.createElement('option')
  let manual = { speed: speed() }, active = null
  field('rate').value = manual.speed

  function select({ speed: percent, fixedBpm }) {
    const preset = fixedBpm === undefined && options.get(percent)
    if (preset) {
      custom.remove()
      ui.speed.value = preset.value
    } else {
      writeLabel(custom, fixedBpm === undefined ? percent + '%' : fixedBpm + ' BPM')
      custom.value = fixedBpm === undefined ? String(percent / fullSpeed) : 'fixed'
      if (!custom.parentElement) ui.speed.append(custom)
      ui.speed.value = custom.value
    }
  }

  function stopped() {
    if (!active) return
    select({ speed: active.from })
    writeLabel(summary, name + ' 대기')
    field('status').value = active.from + '% → ' + active.plan.target + '%'
  }
  function reset() {
    active = null
    panel.classList.remove('is-on')
    select(manual)
    field('rate').value = manual.speed
    if (field('status').value) field('status').value = ''
    writeLabel(field('run'), '연습 시작')
    if (!field('cancel').disabled) field('cancel').disabled = true
    writeLabel(summary, name)
    writeLabel(error, '')
  }
  function applyManual(value) {
    manual = value
    reset()
    adjust()
  }
  function number(name) {
    const input = field(name), value = Number(input.value)
    if (!Number.isSafeInteger(value) || value < Number(input.min) || (input.max && value > Number(input.max))) {
      input.focus()
      throw new Error(input.max ? input.min + '~' + input.max + ' 사이의 정수로 입력하세요.' : '반복 횟수는 1 이상의 정수로 입력하세요.')
    }
    return value
  }
  function submit(form, apply) {
    panel.querySelector(form).onsubmit = event => {
      event.preventDefault()
      error.textContent = ''
      try {
        if (busy()) throw new Error('프로젝트 작업을 마치면 다시 눌러 주세요.')
        apply()
        if (!embedded) {
          panel.open = false
          summary.focus()
        }
      } catch (e) {
        error.textContent = e.message
      }
    }
  }
  ui.speed.onchange = () => {
    if (custom.parentElement && ui.speed.value === custom.value) return
    try { applyManual({ speed: speed() }) } catch (e) { fail(e) }
  }
  submit('.ms-trainer-rate', () => applyManual({ speed: number('rate') }))
  submit('.ms-trainer-bpm', () => applyManual({ speed: fullSpeed, fixedBpm: number('bpm') }))
  submit('.ms-trainer-steps', () => {
    const from = number('from'), target = number('target')
    if (target === from) {
      field('target').focus()
      throw new Error('목표는 시작 빠르기보다 높거나 낮게 정하세요.')
    }
    const plan = { target, step: number('step'), repetitions: number('times') }
    active = { from, plan, range: null }
    panel.classList.add('is-on')
    field('cancel').disabled = false
    writeLabel(field('run'), '처음부터')
    stopped()
    try {
      start()
    } catch (e) {
      reset()
      throw e
    }
  })
  field('cancel').onclick = () => {
    try { applyManual(manual) } catch (e) { fail(e) }
  }
  if (!embedded) panel.onkeydown = event => {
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
      const tempo = active && range ? { speed: active.from, practice: active.plan } : manual
      return range && countsBetween() ? { ...tempo, countBetween: true } : tempo
    },
    report({ speed: percent, pass }) {
      if (!active || (!embedded && ui.play.dataset.mode !== 'playing')) return
      select({ speed: percent })
      const status = percent === active.plan.target ? '목표 도달'
        : pass === 0 ? '중간부터' : pass + '/' + active.plan.repetitions + '회'
      writeLabel(summary, name + ' · ' + status)
      field('status').value = percent + '% · ' + status + ' → ' + active.plan.target + '%'
    },
  }
}
