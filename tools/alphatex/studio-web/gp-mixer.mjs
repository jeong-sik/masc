import { trackFields, stripSteps, setTrack } from './gp-track.mjs'
import { gpPlace } from './gp-tree.mjs'
import { pointEditor } from './gp-automation-panel.mjs'
import { masterPanel } from './gp-master-panel.mjs'
import { lineInput } from './line-input.mjs'

function strip({ tree, score }, track, { select, apply }) {
  const index = track.index, position = { track: index, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
  const values = trackFields(gpPlace(tree, score, position))
  const row = document.createElement('div')
  row.className = 'ms-gp-channel'
  row.dataset.strip = String(index)
  const name = document.createElement('button')
  name.dataset.stripField = 'select'
  name.title = track.name
  name.textContent = (index + 1) + ' · ' + track.name
  name.setAttribute('aria-pressed', 'false')
  name.style.borderInlineStartColor = values.color
  name.onclick = () => select({ track: index, staff: 0, voice: 0, beat: 0, note: 0 })
  row.append(name)
  for (const [state, title] of [['Mute', '음소거'], ['Solo', '솔로']]) {
    const button = document.createElement('button')
    button.dataset.stripField = state
    button.textContent = state[0]
    button.title = title
    button.setAttribute('aria-label', track.name + ' ' + title)
    button.setAttribute('aria-pressed', String(values.state === state))
    button.onclick = () => apply(setTrack(position, { state: values.state === state ? 'Default' : state }))
    row.append(button)
  }
  for (const [key, title] of [['volume', '음량'], ['balance', '좌우']]) {
    const label = document.createElement('label')
    const input = document.createElement('input')
    const level = document.createElement('output')
    Object.assign(input, { type: 'range', min: 0, max: stripSteps, value: values[key] })
    input.setAttribute('aria-label', track.name + ' 시작 ' + title)
    input.dataset.stripField = key
    input.oninput = () => {
      const offset = input.valueAsNumber - stripSteps / 2
      level.textContent = key === 'volume' ? input.value : offset === 0 ? 'C' : (offset < 0 ? 'L' : 'R') + Math.abs(offset)
    }
    input.onchange = () => {
      if (input.valueAsNumber !== values[key]) apply(setTrack(position, { [key]: input.valueAsNumber }))
    }
    input.oninput()
    label.append(title, input, level)
    row.append(label)
  }
  return row
}

export function mixer(host, actions) {
  host.innerHTML = `
    <div class="ms-mix-modes" aria-label="소리 도구" role="group">
      <button data-mix-mode="automation">트랙과 시간별 변화</button>
      <button data-mix-mode="master">마스터링</button>
      <button data-mix-mode="input">라인 입력</button>
    </div>
    <div data-mix="automation" class="ms-gp-mix-layout">
      <div data-mix="tracks" aria-label="트랙 시작 설정"></div>
      <p data-mix="hint" hidden>음량이나 악기를 바꿀 마디를 선택하세요.</p>
      <div data-mix="curve"></div>
    </div>
    <div data-mix="master" hidden></div>
    <div data-mix="input" hidden></div>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-mix]')].map(el => [el.dataset.mix, el]))
  const tabs = [...host.querySelectorAll('[data-mix-mode]')]
  const drawPoints = pointEditor(ui.curve, actions.engine, (...args) =>
    visible && mode === 'automation' && pos.selected !== false && actions.apply(...args), actions.report)
  masterPanel(ui.master, actions.settings(), { change: actions.master, fail: actions.fail })
  let line, mode = 'automation', snapshot, pos, visible = false
  let rendered, activeTrack, points
  function showTracks() {
    if (rendered !== snapshot) {
      const old = document.activeElement
      const slot = old?.closest('[data-strip]')?.dataset.strip, field = old?.dataset.stripField
      const scroll = ui.tracks.scrollTop
      rendered = snapshot
      activeTrack = undefined
      ui.tracks.replaceChildren(...snapshot.score.tracks.map(t => strip(snapshot, t, actions)))
      if (slot && field) ui.tracks.children[Number(slot)]?.querySelector('[data-strip-field="' + field + '"]')?.focus({ preventScroll: true })
      ui.tracks.scrollTop = scroll
    }
    const next = pos.selected === false ? undefined : pos.track
    if (activeTrack !== next) {
      const name = index => ui.tracks.children[index].querySelector('[data-strip-field=select]')
      if (activeTrack !== undefined) name(activeTrack).setAttribute('aria-pressed', 'false')
      if (next !== undefined) name(next).setAttribute('aria-pressed', 'true')
      activeTrack = next
    }
    ui.curve.hidden = ui.curve.inert = next === undefined
    ui.hint.hidden = next !== undefined
    if (next === undefined) {
      points = undefined
      return
    }
    // A chord can contain several notes with the same automation position.
    const at = [snapshot, pos.track, pos.staff, pos.voice, pos.bar, pos.beat, pos.anchor]
    if (!points || at.some((value, i) => value !== points[i])) {
      drawPoints(snapshot, pos)
      points = at
    }
  }
  function detach() {
    line?.destroy()
    line = undefined
    ui.input.replaceChildren()
    if (mode === 'input') mode = 'automation'
  }
  function display() {
    for (const button of tabs) {
      const key = button.dataset.mixMode
      ui[key].hidden = key !== mode
      button.setAttribute('aria-pressed', String(key === mode))
    }
    if (mode === 'input') {
      line ??= lineInput(ui.input, { signal: actions.signal, report: actions.report })
    } else if (mode === 'automation') showTracks()
  }
  for (const tab of tabs) tab.onclick = () => {
    const next = tab.dataset.mixMode
    if (next === mode) return
    detach()
    mode = next
    display()
    ui[mode].scrollTop = 0
  }
  return {
    update(current, position, shown) {
      snapshot = current
      pos = position
      if (!shown) {
        if (visible) detach()
        visible = false
        return
      }
      visible = true
      display()
    },
    detach() { if (line) { detach(); display() } },
    destroy: detach,
  }
}
