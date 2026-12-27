import { alignmentOf, decodeBacking, playingBar, waveform, waveWidth } from './backing-track-grid.mjs'

const initialVolume = 65
const origin = () => [{ bar: 1, seconds: 0 }]

export function backingTrack(ui, { player, adjust, state, fail }) {
  const panel = document.createElement('details')
  panel.className = 'ms-popover ms-backing'
  panel.dataset.el = 'backing'
  panel.innerHTML = `
    <summary>반주</summary>
    <div>
      <h4>내 기기에서 반주 맞추기</h4>
      <p>이 창에서만 연습합니다. 파일과 동기화점은 전송하거나 저장하지 않습니다. 다른 프로젝트를 열면 지워집니다.</p>
      <div class="ms-backing-row">
        <input type="file" accept="audio/*" aria-label="반주 파일" data-backing="file">
        <button type="button" data-backing="remove" disabled>분리</button>
      </div>
      <output data-backing="name"></output>
      <div role="alert"></div>
      <section hidden>
        <div class="ms-backing-row">
          <label>음량<input type="range" min="0" max="100" value="${initialVolume}" data-backing="volume"></label>
          <output data-backing="level"></output>
          <button type="button" data-backing="mute" aria-pressed="false">음소거</button>
        </div>
        <svg viewBox="0 0 ${waveWidth} 64" preserveAspectRatio="none" data-backing="wave"
             role="img" aria-label="반주 파형과 동기화점">
          <path data-backing="peaks" />
          <path data-backing="marks" />
          <line data-backing="cursor" y1="0" y2="64" visibility="hidden" />
        </svg>
        <p>파형을 누르거나 시각을 입력하세요. 1마디의 시각이 시작점입니다. 음수면 그만큼 늦게 시작합니다.</p>
        <form novalidate>
          <label>마디 (연주 순서)<input type="number" min="1" value="1" data-backing="bar"></label>
          <label>파일 시각 (초)<input type="number" step="0.001" value="0" data-backing="seconds"></label>
          <button type="button" data-backing="current">현재 마디</button>
          <button type="submit" class="ms-primary" data-backing="apply">동기화점 적용</button>
        </form>
        <div data-backing="list"></div>
        <button type="button" data-backing="reset">시작점과 동기화점 초기화</button>
        <p>반복한 마디도 차례대로 셉니다. 반주가 빨라지면 음이 높아지고 느려지면 낮아집니다.</p>
      </section>
    </div>`
  ui.loop.closest('.ms-loop').after(panel)
  const field = key => panel.querySelector('[data-backing=' + key + ']')
  const summary = panel.querySelector('summary'), error = panel.querySelector('[role=alert]')
  const bar = field('bar'), seconds = field('seconds'), cursor = field('cursor')
  const file = field('file'), volume = field('volume'), mute = field('mute')
  let projectId, pending, recording, bound
  let muted = false

  function status() {
    field('remove').disabled = !recording && !pending
    panel.querySelector('section').hidden = !recording
    summary.textContent = pending ? '반주 읽는 중' : !recording ? '반주' : !bound ? '반주 확인'
      : muted || Number(volume.value) === 0 ? '반주 꺼짐' : '반주 켜짐'
    field('name').textContent = recording ? recording.name + ' · ' + recording.duration.toFixed(3) + '초' : ''
  }

  function report(problem) {
    error.textContent = problem.message
    if (!panel.open) fail(problem)
  }

  function gain() {
    player.setBackingVolume(muted ? 0 : Number(volume.value) / 100)
    mute.setAttribute('aria-pressed', String(muted))
    field('level').value = volume.value + '%'
    status()
  }

  function select(point) {
    bar.value = point.bar
    seconds.value = point.seconds
  }

  function drawMarkers() {
    const list = field('list')
    list.replaceChildren()
    const lines = []
    for (const point of recording.markers) {
      const { bar, seconds } = point
      const row = document.createElement('div')
      const edit = document.createElement('button')
      edit.textContent = (bar === 1 ? '시작점' : bar + '마디') + ' · ' + seconds + '초'
      edit.onclick = () => select(point)
      row.append(edit)
      if (bar !== 1) {
        const remove = document.createElement('button')
        remove.textContent = '삭제'
        remove.setAttribute('aria-label', bar + '마디 동기화점 삭제')
        remove.onclick = () => apply(recording.markers.filter(item => item !== point))
        row.append(remove)
      }
      list.append(row)
      if (seconds >= 0) lines.push('M' + seconds / recording.duration * waveWidth + ' 0V64')
    }
    field('marks').setAttribute('d', lines.join(''))
  }

  function connect(next, clock) {
    const points = alignmentOf(clock, next.markers, next.duration)
    const changed = !bound || next.clip !== recording.clip || points.length !== bound.length
      || points.some(({ tick, seconds }, i) => tick !== bound[i].tick || seconds !== bound[i].seconds)
    if (changed) player.setBacking({ clip: next.clip, points })
    bound = points
    recording = { ...next, timing: clock.timing, maxTick: clock.maxTick }
    if (changed) adjust()
    error.textContent = ''
    status()
  }

  function apply(markers) {
    try {
      connect({ ...recording, markers }, state())
      drawMarkers()
    } catch (problem) {
      // Several bars may have been cut together. Allow removal one at a time.
      if (!bound && markers.length < recording.markers.length) {
        recording = { ...recording, markers }
        drawMarkers()
      }
      report(problem)
    }
  }

  // Meter edits may move a marker or remove its bar entirely. Keep the file
  // editable but suspend its sound until every marker has a position again.
  function position() {
    if (!recording) return
    const clock = state()
    if (clock.timing !== recording.timing || clock.maxTick !== recording.maxTick) {
      try {
        connect(recording, clock)
      } catch (problem) {
        recording = { ...recording, timing: clock.timing, maxTick: clock.maxTick }
        if (bound) {
          player.setBacking(null)
          bound = null
          status()
          report(new Error('반주를 멈췄습니다. ' + problem.message + ' 동기화점을 수정하세요.'))
        }
      }
    }
    const time = player.backingTime
    const visible = bound && time !== null && time >= 0 && time <= recording.duration
    cursor.setAttribute('visibility', visible ? 'visible' : 'hidden')
    if (visible) {
      const x = String(time / recording.duration * waveWidth)
      cursor.setAttribute('x1', x)
      cursor.setAttribute('x2', x)
    }
  }

  file.onchange = async () => {
    const selected = file.files[0]
    if (!selected) return
    file.value = ''
    const ticket = {}
    pending = ticket
    status()
    error.textContent = ''
    try {
      let bytes
      try { bytes = await selected.arrayBuffer() }
      catch { throw new Error('기기에서 반주 파일을 읽지 못했습니다.') }
      if (pending !== ticket) return
      const clip = await decodeBacking(bytes)
      if (pending !== ticket) return
      const duration = clip.channels[0].length / clip.sampleRate
      const peaks = waveform(clip)
      gain()
      connect({ clip, name: selected.name, duration, markers: origin() }, state())
      field('peaks').setAttribute('d', peaks)
      select(recording.markers[0])
      drawMarkers()
      position()
    } catch (problem) {
      if (pending === ticket) report(problem)
    } finally {
      if (pending === ticket) {
        pending = null
        status()
      }
    }
  }

  panel.querySelector('form').onsubmit = event => {
    event.preventDefault()
    const point = { bar: bar.valueAsNumber, seconds: seconds.valueAsNumber }
    const markers = recording.markers.filter(item => item.bar !== point.bar)
    apply([...markers, point].sort((a, b) => a.bar - b.bar))
  }
  field('current').onclick = () => {
    const current = playingBar(state())
    if (!current) return report(new Error('현재 마디를 확인할 수 없습니다.'))
    bar.value = current
  }
  field('wave').onclick = event => {
    const { left, width } = field('wave').getBoundingClientRect()
    if (width > 0) seconds.value = (recording.duration * (event.clientX - left) / width).toFixed(3)
  }
  volume.oninput = gain
  mute.onclick = () => { muted = !muted; gain() }
  field('reset').onclick = () => { apply(origin()); select(recording.markers[0]) }
  panel.onkeydown = event => {
    if (event.key === 'Escape') {
      event.preventDefault()
      panel.open = false
      summary.focus()
    }
  }

  function clear() {
    pending = null
    if (bound) player.setBacking(null)
    bound = recording = null
    muted = false
    volume.value = initialVolume
    error.textContent = ''
    field('list').replaceChildren()
    field('peaks').removeAttribute('d')
    field('marks').removeAttribute('d')
    cursor.setAttribute('visibility', 'hidden')
    status()
  }
  field('remove').onclick = clear
  return {
    position,
    project(id) {
      if (id === projectId) return
      clear()
      panel.open = false
      projectId = id
    },
    destroy() { clear(); panel.remove() },
  }
}
