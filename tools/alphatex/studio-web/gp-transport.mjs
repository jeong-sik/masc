import { fromPlayedBeats } from './gp-beat-selection.mjs'
import { playedSelection, selectedBars } from './gp-selection.mjs'
import { minutes, performanceTime, writtenTempo } from './gp-transport-time.mjs'

const buttons = {
  first: ['처음으로 이동해 재생', 'M2 3h2v14H2z M5 10l6-6v12z M11 10l6-6v12z'],
  previous: ['이전 연주 마디부터 재생', 'M3 3h2v14H3z M6 10l10-7v14z'],
  selection: ['선택한 위치부터 재생', 'M2 3h5v2H4v10h3v2H2z M8 4l10 6-10 6z'],
  pause: ['일시 정지', 'M4 3h4v14H4z M12 3h4v14h-4z'],
  stop: ['재생 정지', 'M4 4h12v12H4z'],
  next: ['다음 연주 마디부터 재생', 'M15 3h2v14h-2z M14 10L4 3v14z'],
}
const resume = ['이어서 재생', 'M4 3l12 7-12 7z']
const seekHint = '원곡 시간으로 이동 · 방향키로 1초, Shift와 함께 0.1초 이동'

function icon(button, [name, path]) {
  if (button.title === name) return
  button.title = name
  button.setAttribute('aria-label', name)
  button.innerHTML = '<svg aria-hidden="true" viewBox="0 0 20 20"><path d="' + path + '"/></svg>'
}

function controls(host) {
  host.setAttribute('role', 'group')
  host.setAttribute('aria-label', '악보 재생과 이동')
  host.innerHTML = Object.keys(buttons).map(key =>
    '<button type="button" data-transport="' + key + '"></button>').join('') + `
    <div class="ms-gp-clock">
      <div class="ms-gp-readout">
        <span data-transport="bar"></span>
        <span data-transport="time" role="timer" aria-live="off" aria-label="원곡 재생 시간"></span>
        <span data-transport="tempo"></span>
        <span data-transport="meter"></span>
      </div>
      <input type="range" min="0" step="1" value="0" data-transport="seek" aria-label="원곡 재생 위치">
    </div>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-transport]')].map(el => [el.dataset.transport, el]))
  for (const [key, image] of Object.entries(buttons)) icon(ui[key], image)
  return ui
}

function write(node, text) {
  if (node.textContent !== text) node.textContent = text
}

// A seek before playback uses a fraction of the unknown duration. As soon
// as a performance is requested, the same control works in milliseconds.
const initialScale = 1000
export function scoreTransport(host, { commit, playAt, pause, stop, prepare, fail }) {
  const ui = controls(host)
  let current, cursor, tempo, cached, active, drag
  let tick = 0, destroyed = false
  const blocked = () => !current || destroyed || host.inert || host.closest('[aria-busy=true]')

  function clock(performance) {
    if (performance.revision !== undefined && performance.revision !== current.id)
      throw new Error('악보가 바뀌었습니다. 재생 위치를 다시 선택하세요.')
    if (cached?.performance !== performance)
      cached = { performance, time: performanceTime(performance, current.score.masterBars.length) }
    return cached.time
  }

  function display() {
    if (!current || destroyed) return
    const state = active ? active.paused ? 'paused' : 'playing' : 'stopped'
    const time = active?.time ?? cached?.time
    const scrubbing = drag?.owner === current
    const max = time?.ms ?? initialScale
    const ms = scrubbing ? Math.round(drag.fraction * max) : active ? time.millis(tick) : 0
    const at = scrubbing && time ? time.seek(ms) : tick
    const visit = time && (active || scrubbing) ? time.visit(at) : null
    const bar = visit === null ? cursor.bar : time.bars[visit].index
    const bars = current.score.masterBars, meter = bars[bar]
    if (visit === null) tempo ??= writtenTempo(current.score)
    const bpm = visit === null ? tempo(cursor) : time.bpm(at)
    const reading = scrubbing && !time ? Math.round(drag.fraction * 100) + '%'
      : minutes(ms) + ' / ' + (time ? minutes(time.ms) : '--:--')
    const label = (bar + 1) + '/' + bars.length
    const occurrence = visit === null ? '편집 위치' : '연주 ' + (visit + 1) + '/' + time.bars.length
    const repeat = active?.range ? ' · 선택 구간 반복' : ''
    const caption = label + '마디 · ' + occurrence + repeat + ' · 원곡 ' + reading
    if (host.dataset.state !== state) {
      host.dataset.state = state
      icon(ui.pause, active?.paused ? resume : buttons.pause)
      ui.pause.disabled = ui.stop.disabled = !active
    }
    host.dataset.tick = String(tick)
    const nav = visit ?? time?.bars.findIndex(b => b.index === bar)
    const first = (nav ?? bar) === 0, last = !!time && nav === time.bars.length - 1
    if (ui.previous.disabled !== first) ui.previous.disabled = first
    if (ui.next.disabled !== last) ui.next.disabled = last
    write(ui.bar, label)
    write(ui.time, reading)
    write(ui.tempo, '♩' + Math.round(bpm * 10) / 10)
    write(ui.meter, meter.timeSignatureNumerator + '/' + meter.timeSignatureDenominator)
    const description = caption + ' · ' + ui.tempo.textContent + ' BPM · ' + ui.meter.textContent + '박자'
    if (ui.bar.title !== description) {
      ui.bar.title = description
      ui.seek.title = active?.range ? seekHint + ' · 이동하면 구간 반복이 해제됩니다.' : seekHint
      ui.seek.setAttribute('aria-valuetext', description)
    }
    if (ui.seek.max !== String(max)) ui.seek.max = String(max)
    if (!scrubbing) ui.seek.value = String(ms)
  }

  function reset() {
    active = null
    tick = 0
    if (drag) drag.owner = null
  }

  function act(action) {
    if (blocked()) return display()
    try {
      if (commit() !== false && !destroyed) action()
    } catch (error) { fail(error) }
    finally { display() }
  }

  function jump(direction) {
    const time = clock(prepare())
    const index = active ? time.visit(tick) : time.bars.findIndex(b => b.index === cursor.bar)
    if (index < 0) throw new Error('커서가 가리키는 마디가 연주 순서에 없습니다.')
    const next = time.bars[index + direction]
    if (next) playAt(next.tick, null)
  }
  ui.first.onclick = () => act(() => playAt(0, null))
  ui.previous.onclick = () => act(() => jump(-1))
  ui.next.onclick = () => act(() => jump(1))
  ui.selection.onclick = () => act(() => {
    const { bars } = clock(prepare())
    const whole = playedSelection(selectedBars(cursor), bars)
    playAt(fromPlayedBeats(current.score, cursor, bars, whole).startTick, null)
  })
  ui.pause.onclick = () => act(() => {
    if (!active || active.owner !== current) return
    if (active.paused) playAt(tick, active.range, true)
    else pause()
  })
  ui.stop.onclick = () => act(stop)

  const fraction = () => ui.seek.valueAsNumber / Number(ui.seek.max)
  ui.seek.oninput = () => {
    if (blocked()) return display()
    drag = { owner: current, fraction: fraction() }
    display()
  }
  ui.seek.onchange = () => {
    const target = drag ?? { owner: current, fraction: fraction() }
    drag = null
    if (target.owner !== current) return display()
    act(() => {
      if (target.owner !== current) return
      const time = clock(prepare())
      playAt(time.seek(target.fraction * time.ms), null)
    })
  }
  function cancelDrag() {
    if (!drag) return
    drag.owner = null
    display()
  }
  ui.seek.addEventListener('pointercancel', cancelDrag)
  ui.seek.onblur = cancelDrag
  ui.seek.onkeydown = event => {
    if (event.ctrlKey || event.altKey || event.metaKey || event.isComposing) return
    const delta = { ArrowRight: 1, ArrowUp: 1, ArrowLeft: -1, ArrowDown: -1 }[event.key]
    if (!delta && !(event.key === 'Escape' && drag?.owner === current)) return
    event.preventDefault()
    event.stopPropagation()
    if (!delta) return cancelDrag()
    drag = null
    act(() => {
      const time = clock(prepare())
      playAt(time.seek(time.millis(tick) + delta * (event.shiftKey ? 100 : 1000)), null)
    })
  }

  return {
    get tick() { return tick },
    update(next, pos) {
      if (destroyed) return
      if (current !== next) {
        // A live mix replaces the running timeline in start(). Paused
        // positions and unfinished seeks belong to the old revision.
        if (!active || active.paused || current.archiveId !== next.archiveId) reset()
        cached = tempo = null
        current = next
      }
      cursor = pos
      if (!active) display()
    },
    start(performance, range, from = range?.startTick ?? 0) {
      if (destroyed) return
      const time = clock(performance)
      if (!Number.isFinite(from) || range && (!Number.isSafeInteger(range.startTick) ||
          !Number.isSafeInteger(range.endTick) || range.startTick < 0 ||
          range.startTick >= range.endTick || range.endTick > time.ticks))
        throw new Error('시작 위치와 반복할 구간을 확인하세요.')
      tick = Math.max(0, Math.min(time.ticks, Math.round(from)))
      active = { owner: current, time, range, paused: false }
      if (drag) drag.owner = null
      display()
    },
    place(value) {
      if (destroyed || !active || active.paused || !Number.isFinite(value)) return
      tick = Math.max(0, Math.min(active.time.ticks, Math.round(value)))
      display()
    },
    pause() {
      if (destroyed || !active) return
      if (active.owner === current) active.paused = true
      else reset()
      display()
    },
    stop() { reset(); display() },
    destroy() {
      destroyed = true
      tick = 0
      current = cursor = active = cached = tempo = drag = null
      ui.seek.removeEventListener('pointercancel', cancelDrag)
      host.replaceChildren()
      delete host.dataset.state
      delete host.dataset.tick
    },
  }
}
