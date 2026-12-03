const clock = (seconds) => {
  const ms = Math.round(seconds * 1000)
  return Math.floor(ms / 60000) + ':' + String(Math.floor(ms / 1000) % 60).padStart(2, '0')
    + '.' + String(ms % 1000).padStart(3, '0')
}

export function audioEditor(host, palette, actions) {
  host.innerHTML = `
    <div class="ms-audio-heading"><div><h3>Sample Editor</h3><span data-a="format"></span></div>
      <div class="ms-group"><button data-a="undo" aria-label="오디오 실행 취소" title="실행 취소">↶</button><button data-a="redo" aria-label="오디오 다시 실행" title="다시 실행">↷</button></div></div>
    <div class="ms-wave-toolbar"><div class="ms-group">
      <button data-a="play">▶ 편집본 재생</button><button data-a="stop" disabled>정지</button></div>
      <output class="ms-wave-clock" data-a="position" aria-label="원본 재생 위치" aria-live="off"></output>
      <div class="ms-wave-zoom"><button data-a="zoom">선택 확대</button><button data-a="fit">전체 보기</button></div></div>
    <div class="ms-wave-area"><div class="ms-wave-ruler" data-a="ruler" aria-hidden="true"></div>
      <div class="ms-wave-plot" data-a="plot"><canvas data-a="canvas" aria-label="원본 파형. 드래그하거나 아래 시작과 끝 프레임을 입력해 구간을 선택하세요."></canvas>
      <span class="ms-wave-status" data-a="waveStatus" role="status" hidden></span><div class="ms-wave-head" data-a="head" hidden></div></div>
      <div class="ms-wave-caption"><span class="ms-wave-legend"><i></i>원본 <i></i>편집본</span><span data-a="extent"></span></div></div>
    <div class="ms-audio-panels">
      <section class="ms-wave-selection"><header><h4>선택 구간</h4><output data-a="length"></output></header>
        <div class="ms-wave-fields"><label>시작 프레임<input data-a="from" type="number" step="1"></label>
          <label>끝 프레임<input data-a="to" type="number" step="1"></label></div>
        <div class="ms-wave-actions"><button class="ms-primary" data-a="trim">선택 구간으로 자르기</button><button data-a="audition">선택 미리듣기</button><button data-a="all">전체 선택</button></div></section>
      <section><header><h4>편집본</h4><output data-a="clip"></output></header>
        <div class="ms-wave-fields"><label>게인 (dB)<input data-a="gain" type="number" step="any"></label>
          <label>페이드 인 (ms)<input data-a="fadeIn" type="number" min="0" step="any"></label>
          <label>페이드 아웃 (ms)<input data-a="fadeOut" type="number" min="0" step="any"></label></div>
        <button data-a="reset">원본 길이로 복원</button></section>
    </div>`
  const el = Object.fromEntries([...host.querySelectorAll('[data-a]')].map((node) => [node.dataset.a, node]))
  let audio, edit, selection, visible, drag = null, playing = null, busy = false
  let peaks = null, zoomRequest = null
  let animation = 0
  const span = () => visible.endFrame - visible.startFrame
  const fraction = (frame) => (frame - visible.startFrame) / span()
  const clamp = (v, a, b) => Math.max(a, Math.min(v, b))
  const time = (frame) => clock(frame / audio.sampleRate)
  const equalRange = (a, b) => a.startFrame === b.startFrame && a.endFrame === b.endFrame

  function setPosition(frame, showHead) {
    el.position.textContent = time(frame)
    const x = fraction(frame)
    el.head.hidden = !showHead || x < 0 || x > 1
    if (!el.head.hidden) el.head.style.left = x * 100 + '%'
  }

  function draw() {
    if (!audio || host.hidden) return
    const w = el.plot.clientWidth, h = el.plot.clientHeight
    if (!w || !h) return
    const dpr = window.devicePixelRatio || 1
    const canvas = el.canvas
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
      canvas.width = Math.round(w * dpr)
      canvas.height = Math.round(h * dpr)
    }
    const ctx = canvas.getContext('2d')
    ctx.setTransform(canvas.width / w, 0, 0, canvas.height / h, 0, 0)
    ctx.clearRect(0, 0, w, h)
    const x = (frame) => fraction(frame) * w
    const center = h / 2
    const framesPerLabel = span() / Math.max(1, w / 96)
    const showFrames = framesPerLabel / audio.sampleRate < .001
    const unitsPerLabel = showFrames ? Math.max(1, framesPerLabel) : framesPerLabel / audio.sampleRate
    const magnitude = 10 ** Math.floor(Math.log10(unitsPerLabel))
    const step = magnitude * ([1, 2, 5].find(v => v >= unitsPerLabel / magnitude) ?? 10)
    const gridFrames = step * (showFrames ? 1 : audio.sampleRate)
    const labels = []
    const colors = palette()
    ctx.fillStyle = colors.grid
    for (let mark = Math.ceil(visible.startFrame / gridFrames) * gridFrames; mark <= visible.endFrame; mark += gridFrames) {
      const at = x(mark)
      ctx.fillRect(Math.round(at), 0, 1, h)
      if (at > w - 60) continue
      const label = document.createElement('span')
      label.textContent = showFrames ? Math.round(mark) + ' fr' : time(mark)
      label.style.left = (at / w) * 100 + '%'
      labels.push(label)
    }
    el.ruler.replaceChildren(...labels)
    ctx.fillStyle = colors.beat
    ctx.fillRect(0, center, w, 1)
    ctx.fillStyle = colors.selection
    ctx.fillRect(x(selection.startFrame), 0, x(selection.endFrame) - x(selection.startFrame), h)
    // The companion reports the extrema of equal source-time bins. Reduce all
    // bins covered by each pixel so narrow transients survive a zoomed-out view.
    const gain = 10 ** (edit.gainDb / 20)
    const fade = (position, frames) => position >= frames ? 1 : frames === 1 ? 0 : position / (frames - 1)
    for (let px = 0; peaks && px < w; px++) {
      const frame = visible.startFrame + (px / w) * span()
      const a = Math.floor(px / w * peaks.length)
      const b = Math.min(peaks.length, Math.max(a + 1, Math.ceil((px + 1) / w * peaks.length)))
      let lo = 1, hi = -1
      for (let j = a; j < b; j++) {
        lo = Math.min(lo, peaks[j][0])
        hi = Math.max(hi, peaks[j][1])
      }
      const y = amplitude => center - clamp(amplitude, -1, 1) * center * .91
      ctx.fillStyle = colors.muted
      ctx.fillRect(px, y(hi), 1, Math.max(1, y(lo) - y(hi)))
      if (frame >= edit.startFrame && frame < edit.endFrame) {
        const level = gain * fade(frame - edit.startFrame, edit.fadeInFrames)
          * fade(edit.endFrame - 1 - Math.floor(frame), edit.fadeOutFrames)
        const top = y(hi * level), bottom = y(lo * level)
        ctx.fillStyle = colors.accent
        ctx.fillRect(px, top, 1, Math.max(1, bottom - top))
        // Separate overlapping envelopes even when the host accent and source have similar luminance.
        ctx.fillStyle = colors.surface
        if (Math.abs(top - y(hi)) >= 2) ctx.fillRect(px, Math.max(top, y(hi)) - 1, 1, 1)
        if (Math.abs(bottom - y(lo)) >= 2) ctx.fillRect(px, Math.min(bottom, y(lo)), 1, 1)
      }
    }
    ctx.fillStyle = colors.accent
    for (const f of [selection.startFrame, selection.endFrame]) {
      const at = x(f)
      if (at < 0 || at > w) continue
      ctx.fillRect(clamp(at - 1, 0, w - 2), 0, 2, h)
      ctx.fillRect(clamp(at - 3, 0, w - 6), 0, 6, 10)
    }
  }

  function fields() {
    el.from.value = selection.startFrame
    el.to.value = selection.endFrame
    el.from.min = '0'
    el.from.max = selection.endFrame - 1
    el.to.min = selection.startFrame + 1
    el.to.max = audio.frames
    const selectedFrames = selection.endFrame - selection.startFrame
    el.length.textContent = time(selectedFrames) + ' · ' + selectedFrames.toLocaleString() + ' fr'
    el.clip.textContent = time(edit.startFrame) + ' – ' + time(edit.endFrame)
    el.extent.textContent = audio.frames.toLocaleString() + ' frames · ' + time(audio.frames)
    el.gain.value = edit.gainDb
    el.fadeIn.value = +(edit.fadeInFrames * 1000 / audio.sampleRate).toFixed(5)
    el.fadeOut.value = +(edit.fadeOutFrames * 1000 / audio.sampleRate).toFixed(5)
    el.trim.disabled = busy || equalRange(selection, edit)
    el.audition.disabled = busy || selection.startFrame >= edit.endFrame || selection.endFrame <= edit.startFrame
    el.reset.disabled = busy || (edit.startFrame === 0 && edit.endFrame === audio.frames)
    el.zoom.disabled = equalRange(selection, visible) && (peaks !== null || zoomRequest !== null)
    el.fit.disabled = visible.startFrame === 0 && visible.endFrame === audio.frames
    if (playing?.showPosition) playing.showPosition()
    else setPosition(selection.startFrame, false)
    draw()
  }

  function setRange(startFrame, endFrame) {
    if (!Number.isSafeInteger(startFrame) || !Number.isSafeInteger(endFrame)
        || startFrame < 0 || endFrame > audio.frames || startFrame >= endFrame) {
      actions.error(new Error('원본 범위 안에서 끝 프레임을 시작 프레임보다 크게 입력하세요.'))
      fields()
      return
    }
    if (playing?.selected && (startFrame !== selection.startFrame || endFrame !== selection.endFrame)) stop()
    selection = { startFrame, endFrame }
    fields()
  }
  const frameAt = (event) => {
    const box = el.canvas.getBoundingClientRect()
    return clamp(visible.startFrame + Math.round((event.clientX - box.left) / box.width * span()),
      visible.startFrame, visible.endFrame)
  }
  el.canvas.onpointerdown = (event) => {
    if (busy || drag || event.button !== 0) return
    el.canvas.setPointerCapture(event.pointerId)
    const frame = frameAt(event)
    const hit = span() * 7 / el.plot.clientWidth
    const anchor = Math.abs(frame - selection.startFrame) <= hit ? selection.endFrame
      : Math.abs(frame - selection.endFrame) <= hit ? selection.startFrame : frame
    drag = { id: event.pointerId, anchor, original: selection }
  }
  function move(event) {
    if (drag?.id !== event.pointerId) return
    const frame = frameAt(event)
    const lo = clamp(Math.min(drag.anchor, frame), 0, audio.frames - 1)
    setRange(lo, Math.max(lo + 1, drag.anchor, frame))
  }
  el.canvas.onpointermove = move
  el.canvas.onpointerup = (event) => {
    if (drag?.id !== event.pointerId) return
    move(event)
    drag = null
  }
  el.canvas.onpointercancel = () => {
    if (drag) { selection = drag.original; drag = null; fields() }
  }
  el.from.onchange = () => setRange(el.from.valueAsNumber, selection.endFrame)
  el.to.onchange = () => setRange(selection.startFrame, el.to.valueAsNumber)
  el.all.onclick = () => setRange(0, audio.frames)
  async function showRange(range) {
    zoomRequest?.abort()
    zoomRequest = null
    visible = { startFrame: range.startFrame, endFrame: range.endFrame }
    if (range.startFrame === 0 && range.endFrame === audio.frames) {
      peaks = audio.peaks
      el.waveStatus.hidden = true
      fields()
      return
    }
    const controller = new AbortController()
    zoomRequest = controller
    peaks = null
    el.waveStatus.textContent = '확대 파형을 읽는 중…'
    el.waveStatus.hidden = false
    fields()
    try {
      const result = await actions.waveform(visible, controller.signal)
      if (controller.signal.aborted) return
      if (!equalRange(visible, result) || !Array.isArray(result.peaks) || !result.peaks.length)
        throw new Error('선택한 범위의 파형을 읽지 못했습니다.')
      peaks = result.peaks
      el.waveStatus.hidden = true
    } catch (error) {
      if (controller.signal.aborted) return
      el.waveStatus.textContent = '확대 파형을 읽지 못했습니다.'
      actions.error(error)
    } finally {
      if (zoomRequest === controller) { zoomRequest = null; fields() }
    }
  }
  el.zoom.onclick = () => { void showRange(selection) }
  el.fit.onclick = () => { void showRange({ startFrame: 0, endFrame: audio.frames }) }

  function inside(range) {
    const frames = range.endFrame - range.startFrame
    return { ...edit, startFrame: range.startFrame, endFrame: range.endFrame,
      fadeInFrames: Math.min(edit.fadeInFrames, frames), fadeOutFrames: Math.min(edit.fadeOutFrames, frames) }
  }
  el.trim.onclick = () => actions.change(inside(selection))
  el.reset.onclick = () => { setRange(0, audio.frames); actions.change(inside(selection)) }
  el.undo.onclick = actions.undo
  el.redo.onclick = actions.redo
  el.gain.onchange = () => {
    if (!el.gain.value || !el.gain.validity.valid || !Number.isFinite(10 ** (el.gain.valueAsNumber / 20))) {
      actions.error(new Error('게인 범위를 확인하세요.')); fields(); return
    }
    actions.change({ ...edit, gainDb: el.gain.valueAsNumber })
  }
  for (const [input, property] of [[el.fadeIn, 'fadeInFrames'], [el.fadeOut, 'fadeOutFrames']]) {
    input.onchange = () => {
      const frames = Math.round(input.valueAsNumber * audio.sampleRate / 1000)
      if (!Number.isSafeInteger(frames) || frames < 0 || frames > edit.endFrame - edit.startFrame) {
        actions.error(new Error('페이드는 편집본 길이 안에서 입력하세요.')); fields(); return
      }
      actions.change({ ...edit, [property]: frames })
    }
  }

  function stop() {
    const state = playing
    playing = null
    cancelAnimationFrame(animation)
    if (state) {
      state.controller.abort()
      if (state.source) { state.source.onended = null; state.source.stop(); state.source.disconnect() }
      if (state.context.state !== 'closed') void state.context.close().catch(() => {})
    }
    el.stop.disabled = true
    el.play.removeAttribute('aria-pressed')
    el.audition.removeAttribute('aria-pressed')
    el.play.textContent = '▶ 편집본 재생'
    el.audition.textContent = '선택 미리듣기'
    if (audio) setPosition(selection.startFrame, false)
  }
  async function play(selected = false) {
    const previous = playing
    const button = selected ? el.audition : el.play
    if (previous && previous.selected === selected) {
      if (!previous.source || previous.pending) return
      previous.pending = true
      try {
        if (previous.context.state === 'running') {
          await previous.context.suspend()
          if (playing !== previous) return
          cancelAnimationFrame(animation)
          previous.showPosition()
          button.textContent = '계속 재생'
        } else {
          await previous.context.resume()
          if (playing !== previous) return
          button.textContent = '일시정지'
          previous.update()
        }
      } catch (error) {
        if (playing === previous) { stop(); actions.error(error) }
      } finally { previous.pending = false }
      return
    }
    stop()
    if (busy || !audio) return
    const region = selected ? {
      startFrame: Math.max(selection.startFrame, edit.startFrame),
      endFrame: Math.min(selection.endFrame, edit.endFrame),
    } : edit
    if (region.startFrame >= region.endFrame) return
    let state
    try {
      state = { context: new AudioContext(), controller: new AbortController(), selected, source: null, pending: false }
      playing = state
      el.stop.disabled = false
      button.setAttribute('aria-pressed', 'true')
      button.textContent = '준비 중…'
      // Preview a slice of the rendered edit. Making the selection a new edit
      // here would move the fades to its edges before the user chose Trim.
      const [file] = await Promise.all([actions.exportWave(edit, state.controller.signal), state.context.resume()])
      if (state !== playing) return
      const buffer = await state.context.decodeAudioData(Uint8Array.from(atob(file.data), c => c.charCodeAt(0)).buffer)
      if (state !== playing) return
      const source = state.context.createBufferSource()
      source.buffer = buffer
      source.connect(state.context.destination)
      state.source = source
      source.onended = () => { if (state === playing) stop() }
      const started = state.context.currentTime
      source.start(0, (region.startFrame - edit.startFrame) / audio.sampleRate,
        (region.endFrame - region.startFrame) / audio.sampleRate)
      button.textContent = '일시정지'
      state.showPosition = () => {
        const frame = region.startFrame + Math.floor((state.context.currentTime - started) * audio.sampleRate)
        setPosition(Math.min(frame, region.endFrame), true)
      }
      function update() {
        if (state !== playing) return
        state.showPosition()
        animation = requestAnimationFrame(update)
      }
      state.update = update
      update()
    } catch (error) {
      if (state === playing || !state) { stop(); actions.error(error) }
    }
  }
  el.play.onclick = () => play()
  el.audition.onclick = () => play(true)
  el.stop.onclick = stop
  const observer = new ResizeObserver(draw)
  observer.observe(el.plot)
  function deactivate() {
    stop()
    if (zoomRequest) void showRange({ startFrame: 0, endFrame: audio.frames })
  }
  return {
    repaint: draw,
    open(metadata) {
      stop()
      audio = metadata
      edit = metadata.edit
      visible = { startFrame: 0, endFrame: audio.frames }
      peaks = audio.peaks
      el.waveStatus.hidden = true
      selection = { startFrame: edit.startFrame, endFrame: edit.endFrame }
      drag = null
      el.format.textContent = 'WAV  /  ' + audio.sampleRate / 1000 + ' kHz  /  '
        + (audio.channels === 1 ? 'Mono' : audio.channels === 2 ? 'Stereo' : audio.channels + ' ch')
    },
    render(current, locked, canUndo, canRedo) {
      if (edit !== current || locked) stop()
      edit = current
      busy = locked
      host.inert = locked
      el.undo.disabled = locked || !canUndo
      el.redo.disabled = locked || !canRedo
      fields()
    },
    viewport: () => ({ selection, visible }),
    restore(state) {
      if (state?.selection) selection = state.selection
      if (state?.visible) void showRange(state.visible)
      else fields()
    },
    toggle() { void play(playing?.selected ?? false) },
    deactivate,
    close() { deactivate(); observer.disconnect() },
  }
}
