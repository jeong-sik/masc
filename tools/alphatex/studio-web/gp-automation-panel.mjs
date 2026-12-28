import { automationLane, laneNames, valueAt } from './gp-automation.mjs'
import { automationGraph } from './gp-automation-graph.mjs'
import { selectedBars } from './gp-selection.mjs'
import { instrumentOptions } from './instruments.mjs'
import { byTime } from '../score-mix.mjs'

export function pointEditor(host, engine, apply, report) {
  host.innerHTML = `
    <div class="ms-mix-toolbar">
      <strong data-curve="label"></strong>
      <select data-curve="kind" aria-label="변화 종류"></select>
      <select data-curve="span" aria-label="그래프 범위">
        <option value="range">선택 마디</option><option value="all">곡 전체</option>
      </select>
      <select data-curve="point" aria-label="기존 지점"></select>
      <button data-curve="here">선택한 박</button>
    </div>
    <svg class="ms-mix-graph" data-curve="graph" tabindex="0" role="img"
      aria-label="시간별 변화 그래프. 점을 끌어 옮기거나 아래 입력 칸으로 변경합니다."></svg>
    <form class="ms-mix-fields">
      <label>마디<input data-curve="bar" required type="number" min="1"></label>
      <label>위치 %<input data-curve="position" required type="number" min="0" max="99.99999999999999" step="any"></label>
      <label><span data-curve="unit"></span><input data-curve="value" type="number" required step="any"></label>
      <label hidden>음색<select data-curve="program"></select></label>
      <label>다음 점까지<select data-curve="linear">
        <option value="hold">유지</option><option value="ramp">점차 변경</option>
      </select></label>
      <button type="submit" data-curve="apply" class="ms-primary">지점 추가</button>
      <button type="button" data-curve="delete">삭제</button>
    </form>
    <p data-curve="notice"></p>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-curve]')].map(el => [el.dataset.curve, el]))
  const form = host.querySelector('form')
  const blank = '새 지점'
  for (const [kind, text] of Object.entries(laneNames)) ui.kind.add(new Option(text, kind))
  ui.program.append(...instrumentOptions(false))
  let current, pos, lane, selected, highlight, intended, shownPosition
  function read() {
    const typed = ui.position.value
    return { bar: ui.bar.valueAsNumber - 1,
      position: typed === String(shownPosition * 100) ? shownPosition : typed === '' ? NaN : Number(typed) / 100,
      value: lane.kind === 'sound' ? Number(ui.program.value) : ui.value.valueAsNumber,
      linear: lane.kind !== 'sound' && ui.linear.value === 'ramp' }
  }
  function preview() {
    const point = read()
    if (lane.bars[point.bar] && point.position >= 0 && point.position < 1 && Number.isFinite(point.value))
      highlight(point, selected)
  }
  function write(p, before) {
    selected = before
    const sound = lane.kind === 'sound'
    ui.bar.value = String(p.bar + 1)
    // Keep the exact ratio of a saved marker or the selected beat. Converting
    // a fraction such as 2/3 to a percentage and back can move the point.
    shownPosition = p.position
    ui.position.value = String(shownPosition * 100)
    if (sound) ui.program.value = String(p.value)
    else ui.value.value = String(p.value)
    ui.linear.value = p.linear ? 'ramp' : 'hold'
    ui.point.selectedIndex = before ? lane.points.indexOf(before) + 1 : 0
    ui.delete.disabled = !before
    ui.apply.textContent = before ? '지점 변경' : '지점 추가'
    preview()
  }
  function atCursor(forceNew) {
    const here = current.score.tracks[pos.track].staves[pos.staff].bars[pos.bar].voices[pos.voice]?.beats[pos.beat]
    const span = lane.bars[pos.bar]
    const position = Math.min(0.9999, Math.max(0, (here?.displayStart ?? 0) / (span.end - span.tick)))
    const target = { bar: pos.bar, position }
    const saved = !forceNew && lane.points.find(p => byTime(p, target) === 0)
    write(saved || { ...target, value: valueAt(lane, target), linear: false }, saved || null)
  }
  function commit(point) {
    const source = current
    if (point && (!Number.isInteger(point.bar) || !lane.bars[point.bar] ||
        !Number.isFinite(point.position) || point.position < 0 || point.position >= 1)) {
      report('마디와 그 안의 위치를 0% 이상 100% 미만으로 설정하세요.', true)
      return
    }
    if (point && selected && byTime(point, selected) === 0 && point.value === selected.value && point.linear === selected.linear) {
      highlight(selected, selected)
      return
    }
    intended = point
    // apply is synchronous and redraws the points on either success or failure.
    if (!apply(lane.edit(selected, point))) {
      intended = undefined
      if (source === current) atCursor(false)
    }
  }
  function draw() {
    const kind = ui.kind.value
    const track = current.score.tracks[pos.track]
    ui.label.textContent = kind === 'tempo' ? '전체 곡' : track.name
    try { lane = automationLane(current, engine, pos.track, kind) }
    catch (error) {
      lane = null
      ui.graph.hidden = form.hidden = ui.point.disabled = ui.here.disabled = true
      ui.graph.style.display = 'none'
      ui.notice.textContent = error.message
      return
    }
    ui.graph.style.display = ''
    ui.graph.hidden = form.hidden = ui.point.disabled = ui.here.disabled = false
    const sound = kind === 'sound', tempo = kind === 'tempo'
    ui.bar.max = String(lane.bars.length)
    ui.unit.textContent = tempo ? '♩ BPM' : kind === 'volume' ? '음량' : '좌우 · 중앙 64'
    ui.value.min = String(lane.min)
    ui.value.max = String(tempo ? 2997 : lane.max)
    ui.value.step = tempo ? 'any' : '1'
    ui.value.disabled = ui.value.parentElement.hidden = ui.linear.parentElement.hidden = sound
    ui.program.parentElement.hidden = !sound
    ui.notice.textContent = sound ? '첫 마디의 시작 악기는 트랙에서 바꿉니다. 중간 음색은 GP의 MIDI 악기로 저장합니다.'
      : tempo ? '4분음표 기준 빠르기입니다. 기존 표시의 기준 음표는 유지합니다.'
        : '0~127 사이에서 고릅니다. 점을 끌어 변경하고 빈 곳을 눌러 추가합니다. Studio 사본과 MIDI·오디오에 반영합니다.'
    ui.point.replaceChildren(new Option(blank, ''), ...lane.points.map((p, i) => new Option(
      (p.bar + 1) + '마디 · ' + Number((p.position * 100).toFixed(3)) + '% · ' + lane.describe(p.value), String(i))))
    const span = ui.span.value === 'all' ? { first: 0, last: lane.bars.length - 1 } : selectedBars(pos)
    highlight = automationGraph(ui.graph, lane, span, {
      pick: p => write(p, p),
      drag: (p, prior) => write({ ...p, linear: prior?.linear ?? false }, prior),
      commit: () => commit(read()),
      cancel: reset => {
        if (!reset) return preview()
        if (selected) write(selected, selected)
        else atCursor(false)
      },
    })
    const target = intended && lane.points.find(p => byTime(p, intended) === 0)
    intended = undefined
    if (target) write(target, target)
    else atCursor(false)
  }
  ui.kind.onchange = draw
  ui.span.onchange = () => { intended = selected; draw() }
  ui.here.onclick = () => atCursor(false)
  ui.point.onchange = () => {
    const p = lane.points[ui.point.selectedIndex - 1]
    if (!p) return atCursor(true)
    if (p.bar < selectedBars(pos).first || p.bar > selectedBars(pos).last) {
      intended = p
      ui.span.value = 'all'
      draw()
    } else write(p, p)
  }
  form.oninput = preview
  form.onsubmit = e => { e.preventDefault(); if (lane) commit(read()) }
  ui.delete.onclick = () => { if (selected && lane) commit(null) }
  return (snapshot, position) => {
    current = snapshot
    pos = position
    const drum = current.score.tracks[pos.track].staves.some(s => s.isPercussion)
    ui.kind.querySelector('[value="sound"]').disabled = drum
    if (drum && ui.kind.value === 'sound') ui.kind.value = 'volume'
    draw()
  }
}
