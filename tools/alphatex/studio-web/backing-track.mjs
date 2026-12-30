import { alignmentOf, cursorAddress, decodeBacking, playingBar, waveform, waveWidth } from './backing-track-grid.mjs'
import { compareMarkers, firstPoint, markerAddress, markerKey, markerLabel, percentOf } from './backing-markers.mjs'
import { backingControls, initialVolume } from './backing-controls.mjs'
import { backingWave } from './backing-wave.mjs'
import { checkedSound, decodeAlignment, encodeAlignment, filteredClip,
  originalSound, playbackOptions, sameFilter } from './backing-sound.mjs'
import { embeddedAudio, embeddedBacking, embedBacking } from './backing-gp.mjs'
import { downloadBlob } from './score-download.mjs'

const origin = () => [{ bar: 1, seconds: 0 }]
const samePoints = (a, b) => a.length === b.length && a.every(({ tick, seconds }, i) =>
  tick === b[i].tick && seconds === b[i].seconds)
const sameSound = (a, b) => Object.keys(a).every(key => a[key] === b[key])

export function backingTrack(ui, { player, adjust, state, fail, archive, pane }) {
  const { panel, field, paint, read } = backingControls(ui, pane)
  const summary = panel.querySelector('summary'), error = panel.querySelector('[role=alert]')
  const bar = field('bar'), percent = field('percent'), seconds = field('seconds')
  const file = field('file'), volume = field('volume'), mute = field('mute')
  const back = [], ahead = []
  let projectId, projectSource, pending, recording, bound, muted = false, original
  const wave = backingWave(field('wave'), {
    select(at, address) {
      if (address) showAddress(address)
      seconds.value = String(at)
    },
    move: marker,
    trim: (inSeconds, outSeconds) => edit({ settings: { ...recording.settings, inSeconds, outSeconds } }),
    report,
  })

  function status() {
    field('remove').disabled = !recording && !pending
    panel.classList.toggle('is-on', !!recording || !!pending)
    field('undo').disabled = !back.length
    field('redo').disabled = !ahead.length
    field('embedded').hidden = field('extract').hidden = !original?.backingTrack
    field('gp').hidden = !original || !!original.backingTrack
    field('embed').disabled = field('saveSettings').disabled = !bound
    const section = panel.querySelector('section')
    section.hidden = !recording
    section.inert = !!pending
    summary.textContent = pending ? pending.label : !recording ? '반주' : !bound ? '반주 확인'
      : muted || Number(volume.value) === 0 ? '반주 꺼짐' : recording.settings.solo ? '반주만' : '반주 켜짐'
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

  let displayed
  function showAddress(point) {
    displayed = markerAddress(point)
    bar.value = point.bar
    percent.value = percentOf(point)
  }
  const atAddress = point => point.bar === bar.valueAsNumber && percentOf(point) === percent.valueAsNumber
  function select(point) {
    showAddress(point)
    seconds.value = point.seconds
    wave.reveal(point.seconds)
  }

  function drawMarkers() {
    const list = field('list')
    list.replaceChildren()
    const lines = []
    for (const point of recording.markers) {
      const { seconds } = point
      const row = document.createElement('div')
      const button = document.createElement('button')
      button.textContent = (firstPoint(point) ? '시작점' : markerLabel(point)) + ' · ' + seconds.toFixed(3) + '초'
      button.onclick = () => select(point)
      row.append(button)
      if (!firstPoint(point)) {
        const remove = document.createElement('button')
        remove.textContent = '삭제'
        remove.setAttribute('aria-label', markerLabel(point) + ' 동기화점 삭제')
        remove.onclick = () => edit({ markers: recording.markers.filter(item => item !== point) })
        row.append(remove)
      }
      list.append(row)
      if (seconds >= 0) lines.push('M' + seconds / recording.duration * waveWidth + ' 0V64')
    }
    field('marks').setAttribute('d', lines.join(''))
    wave.update(recording)
  }

  function source(take, points) {
    return { clip: take.processed, points, ...playbackOptions(take.settings, take.duration) }
  }
  function connect(next, clock) {
    const markers = clock.measures ? clock.measures(next.markers) : next.markers
    const points = alignmentOf(clock, markers, next.duration)
    const changed = !bound || next.processed !== recording.processed || !samePoints(points, bound)
      || !sameSound(recording.settings, next.settings)
    if (changed) player.setBacking(source(next, points))
    bound = points
    recording = { ...next, markers, timing: clock.timing, maxTick: clock.maxTick }
    if (changed) adjust()
    error.textContent = ''
    status()
  }

  // History stores positions and knobs. Neither samples nor audio buffers
  // are retained for undo. Re-render EQ from the unmodified clip as needed.
  function snapshot() {
    return { markers: recording.markers, settings: recording.settings, volume: Number(volume.value), muted }
  }

  function apply(next, processed, from, to) {
    const old = snapshot()
    connect({ ...recording, markers: next.markers, settings: next.settings, processed }, state())
    if (from) from.pop()
    else ahead.length = 0
    const previous = { markers: old.markers, settings: old.settings }
    // Moving a marker must not undo a later adjustment of the live fader.
    if (old.volume !== next.volume) previous.volume = old.volume
    if (old.muted !== next.muted) previous.muted = old.muted
    to.push(previous)
    muted = next.muted
    volume.value = String(next.volume)
    if (old.muted !== muted || old.volume !== next.volume) gain()
    drawMarkers()
    paint(next.settings)
    position()
    status()
    return true
  }

  function edit(patch, from, to = back) {
    if (!recording || pending) return false
    try {
      const next = { ...snapshot(), ...patch }
      next.settings = checkedSound(next.settings, recording.duration)
      if (next.settings.solo) next.muted = false
      if (!sameFilter(recording.settings, next.settings)) {
        return task('반주 필터 적용 중', async current => {
          const processed = await filteredClip(recording.clip, next.settings)
          if (current()) apply(next, processed, from, to)
        })
      }
      return apply(next, recording.processed, from, to)
    } catch (problem) {
      // After a structural score edit the user may need to remove
      // several invalid points before a complete map becomes possible.
      if (!bound && patch.markers?.length < recording.markers.length && !from) {
        recording = { ...recording, markers: patch.markers }
        drawMarkers()
      }
      report(problem)
      return false
    }
  }

  function marker(address, at) {
    const key = markerKey(address)
    const markers = recording.markers.filter(point => markerKey(point) !== key)
    const point = { ...address, seconds: at }
    const changed = edit({ markers: [...markers, point].sort(compareMarkers) })
    if (changed) select(point)
    return changed
  }

  function detach(resume) {
    if (!bound) return
    player.setBacking(null)
    bound = null
    if (resume && recording.settings.solo) adjust()
  }

  function position() {
    if (!recording) return
    let clock
    try {
      clock = state()
      if (clock.timing !== recording.timing || clock.maxTick !== recording.maxTick) {
        const selected = recording.markers.findIndex(p => atAddress(p) && p.seconds === seconds.valueAsNumber)
        connect(recording, clock)
        if (clock.measures) {
          drawMarkers()
          if (selected >= 0) showAddress(recording.markers[selected])
        }
      }
    } catch (problem) {
      recording = { ...recording, timing: clock?.timing, maxTick: clock?.maxTick }
      if (bound) {
        detach(true)
        status()
        report(new Error('반주를 멈췄습니다. ' + problem.message + ' 동기화점을 수정하거나 초기화하세요.'))
      }
    }
    wave.position(bound ? player.backingTime : null)
  }

  async function task(label, work) {
    const ticket = { label }
    pending = ticket
    status()
    error.textContent = ''
    try { await work(() => pending === ticket) }
    catch (problem) { if (pending === ticket) report(problem) }
    finally {
      if (pending === ticket) {
        pending = null
        status()
      }
    }
  }

  function load(get) {
    return task('반주 읽는 중', async current => {
      const { bytes, name, markers } = await get()
      if (!current()) return
      // decodeAudioData takes ownership of the passed ArrayBuffer.
      const clip = await decodeBacking(bytes.slice().buffer)
      if (!current()) return
      const duration = clip.channels[0].length / clip.sampleRate
      const peaks = waveform(clip)
      connect({ clip, bytes, processed: clip, name, duration, markers, settings: originalSound(duration) }, state())
      back.length = ahead.length = 0
      gain()
      paint(recording.settings)
      field('peaks').setAttribute('d', peaks)
      drawMarkers()
      select(recording.markers[0])
      position()
    })
  }
  file.onchange = () => {
    const selected = file.files[0]
    if (!selected) return
    file.value = ''
    return load(async () => {
      let bytes
      try { bytes = new Uint8Array(await selected.arrayBuffer()) }
      catch { throw new Error('기기에서 반주 파일을 읽지 못했습니다.') }
      return { bytes, name: selected.name, markers: origin() }
    })
  }
  field('embedded').onclick = () => load(() => embeddedBacking(original, state().song.bars))
  field('extract').onclick = () => {
    try {
      const { bytes, name } = embeddedAudio(original)
      downloadBlob(new Blob([bytes], { type: 'application/octet-stream' }), name)
    } catch (problem) { report(problem) }
  }
  field('embed').onclick = () => task('GP 사본 만드는 중', async current => {
    const { song } = state()
    const deps = await archive()
    if (!current() || song !== state().song) return
    const { bytes, markers, name, duration } = recording
    const copy = embedBacking(deps.source, {
      engine: deps.engine, zip: deps.zip, bars: song.bars, markers, bytes, name, duration,
    })
    downloadBlob(new Blob([copy], { type: 'application/octet-stream' }), song.title + '-반주.gp')
  })
  field('point').onsubmit = event => {
    event.preventDefault()
    try {
      // Keep the exact fraction for stored points and the selected beat.
      // A tuplet may have a repeating decimal in the percentage field.
      const place = recording.markers.find(atAddress) ?? (atAddress(displayed)
        ? displayed : { bar: bar.valueAsNumber, position: percent.valueAsNumber / 100 })
      marker(markerAddress(place), seconds.valueAsNumber)
    } catch (problem) { report(problem) }
  }
  field('current').onclick = () => {
    try {
      const index = playingBar(state())
      if (!index) throw new Error('현재 마디를 확인할 수 없습니다.')
      showAddress({ bar: index })
    } catch (problem) { report(problem) }
  }
  field('here').onclick = () => {
    try {
      showAddress(cursorAddress(state()))
      error.textContent = ''
    } catch (problem) { report(problem) }
  }
  field('sound').onsubmit = event => { event.preventDefault(); return edit({ settings: read(recording) }) }
  field('dry').onclick = () => edit({ settings: originalSound(recording.duration) })
  field('undo').onclick = () => edit(back.at(-1), back, ahead)
  field('redo').onclick = () => edit(ahead.at(-1), ahead, back)
  field('saveSettings').onclick = () => {
    try {
      const data = encodeAlignment(recording, state(), Number(volume.value), muted)
      downloadBlob(data, recording.name + '.settings.json')
    } catch (problem) { report(problem) }
  }
  field('openSettings').onclick = () => field('settingsFile').click()
  field('settingsFile').onchange = () => {
    const item = field('settingsFile').files[0]
    if (!item) return
    field('settingsFile').value = ''
    return task('설정 읽는 중', async current => {
      const text = await item.text()
      if (!current()) return
      const next = decodeAlignment(text, recording.clip, state())
      const processed = sameFilter(recording.settings, next.settings)
        ? recording.processed : await filteredClip(recording.clip, next.settings)
      if (current()) apply(next, processed, null, back)
    })
  }
  volume.oninput = gain
  mute.onclick = () => {
    if (recording.settings.solo) edit({ settings: { ...recording.settings, solo: false }, muted: true })
    else { muted = !muted; gain() }
  }
  field('solo').onclick = () => edit({ settings: { ...recording.settings, solo: !recording.settings.solo }, muted: false })
  field('reset').onclick = () => { if (edit({ markers: origin() })) select(recording.markers[0]) }
  panel.onkeydown = event => {
    if (event.key === 'Escape') {
      event.preventDefault()
      panel.open = false
      summary.focus()
    }
  }

  function clear(resume = false) {
    pending = null
    detach(resume)
    back.length = ahead.length = 0
    recording = null
    displayed = undefined
    muted = false
    volume.value = initialVolume
    error.textContent = ''
    field('list').replaceChildren()
    field('peaks').removeAttribute('d')
    field('marks').removeAttribute('d')
    wave.update(null)
    status()
  }
  field('remove').onclick = () => clear(true)
  return {
    position,
    project(id, source) {
      if (id === projectId && source === projectSource) return
      original = null
      clear()
      panel.open = false
      projectId = id
      projectSource = source
    },
    source(score) {
      if (pane && original !== score && pending) {
        pending = null
        report(new Error('악보가 바뀌어 진행 중인 반주 작업을 취소했습니다.'))
      }
      original = score
      status()
    },
    mix() {
      if (!bound || pending || muted || !volume.valueAsNumber) return null
      return { name: recording.name, source: source(recording, bound), volume: volume.valueAsNumber / 100 }
    },
    destroy() { original = projectSource = null; clear(); wave.destroy(); panel.remove() },
  }
}
