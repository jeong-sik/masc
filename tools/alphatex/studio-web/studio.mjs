import { pianoRoll } from './piano-roll.mjs'

const decode = (data) => Uint8Array.from(atob(data), (c) => c.charCodeAt(0))
const clamp = (n, low, high) => Math.min(high, Math.max(low, n))
const fields = ['tick', 'duration', 'pitch', 'velocity']
function noteValues(note) {
  return Object.fromEntries(fields.map((k) => [k, note[k]]))
}
function editList(source, edited) {
  if (source.kind !== 'midi') return []
  const result = []
  for (let i = 0; i < source.tracks.length; ++i) {
    const before = source.tracks[i],
      after = edited[i]
    const old = new Map(before.notes.map((n) => [n.id, n]))
    for (const n of after.notes) {
      const prev = old.get(n.id)
      if (prev) {
        old.delete(n.id)
        if (fields.some((f) => n[f] !== prev[f])) result.push({ kind: 'change', id: n.id, ...noteValues(n) })
      } else
        result.push({
          kind: 'insert',
          track: before.index,
          channel: n.channel ?? before.channel,
          ...noteValues(n),
        })
    }
    for (const id of old.keys()) result.push({ kind: 'remove', id })
  }
  return result
}
function download(file, type) {
  const url = URL.createObjectURL(new Blob([decode(file.data)], { type }))
  const a = document.createElement('a')
  a.href = url
  a.download = file.name
  a.click()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}
function labelButton(name, handler) {
  const b = document.createElement('button')
  b.type = 'button'
  b.textContent = name
  b.onclick = handler
  return b
}
function meterAt(song, tick) {
  let start = 0,
    bar = 1,
    n = 4,
    d = 4
  for (const meter of song.meters) {
    if (meter.tick > tick) break
    bar += Math.ceil((meter.tick - start) / ((song.ppq * 4 * n) / d))
    start = meter.tick
    n = meter.numerator
    d = meter.denominator
  }
  const beats = Math.floor((tick - start) / ((song.ppq * 4) / d))
  bar += Math.floor(beats / n)
  const beat = 1 + (beats % n)
  return { bar, beat, label: bar + '.' + beat }
}

export function mountStudio(host, bridge) {
  host.innerHTML = `
  <section class="music-studio" aria-label="Music Studio">
    <header><h2>Music Studio</h2><select data-el="library" aria-label="프로젝트"></select>
      <input data-el="title" aria-label="새 프로젝트 제목" placeholder="새 프로젝트 제목">
      <button data-el="create">새 곡</button><button data-el="import">GP · MIDI 열기</button>
      <input data-el="file" type="file" accept=".gp,.gpx,.gp3,.gp4,.gp5,.mid,.midi,.rmi" hidden>
    </header>
    <p class="ms-message" data-el="message" role="status"></p>
    <section class="ms-document" data-el="document" hidden>
      <div class="ms-bar ms-project"><h3 data-el="name"></h3><span data-el="saved"></span>
        <button data-el="save">저장</button><button data-el="copy">다른 이름으로 저장</button><button data-el="reload">다시 열기</button>
        <button data-el="export">MIDI 내보내기</button><button data-el="original">원본 다운로드</button>
      </div>
      <div class="ms-bar ms-transport"><button data-el="play">재생</button><button data-el="stop">정지</button>
        <output class="ms-position" data-el="time"></output>
        <span data-el="meter"></span><input data-el="seek" type="range" aria-label="재생 위치" min="0">
        <div class="ms-loop"><button data-el="loop" aria-pressed="false">구간 반복</button><label>A <input data-el="loopA" type="number" min="0" step=".25" value="0" aria-label="반복 시작 (4분음표)"></label>
        <label>B <input data-el="loopB" type="number" min=".25" step=".25" value="4" aria-label="반복 끝 (4분음표)"></label><span>박</span></div>
      </div>
      <div class="ms-layout"><aside class="ms-tracks"><div class="ms-bar"><h3>트랙</h3><select data-el="instrument" aria-label="새 파트 악기"><option value="bass">Bass</option><option value="drums">Drums</option><option value="piano">Piano</option><option value="guitar">Guitar</option></select><button data-el="addTrack">파트 추가</button></div><div data-el="tracks"></div></aside>
        <div class="ms-main"><div class="ms-bar ms-view"><button data-el="rollView">피아노롤</button><button data-el="scoreView">악보 · TAB</button>
          <select data-el="profile" aria-label="악보 형식"><option value="score-tab">악보 + TAB</option><option value="tab">TAB</option><option value="score">오선보</option></select></div>
          <div data-el="score" class="ms-score" title="마디 클릭으로 이동, Shift+클릭으로 구간 반복" aria-label="악보 · TAB"></div>
          <div data-el="editor"><div class="ms-bar ms-tools"><label>스냅 <select data-el="snap"><option value="1">1/4</option><option value="2">1/8</option><option value="4" selected>1/16</option></select></label>
            <button data-el="prev" aria-label="이전 16박">← 16박</button><button data-el="next" aria-label="다음 16박">16박 →</button>
            <button data-el="down" aria-label="낮은 옥타브">−8va</button><button data-el="up" aria-label="높은 옥타브">+8va</button>
            <button data-el="undo">실행 취소</button><button data-el="redo">다시 실행</button></div>
            <div class="ms-roll" data-el="roll"></div>
            <div class="ms-inspector">
              <label>음높이 <input data-el="pitch" type="number" min="0" max="127"></label>
              <label>시작 박 <input data-el="tick" type="number" min="0" step="any"></label>
              <label>길이(박) <input data-el="duration" type="number" min="0" step="any"></label>
              <label>세기 <input data-el="velocity" type="number" min="1" max="127"></label>
              <button data-el="insert">음표 입력</button><button data-el="apply">음표 변경</button><button data-el="delete">삭제</button>
            </div></div>
        </div></div>
    </section>
  </section>`
  const ui = Object.fromEntries(Array.from(host.querySelectorAll('[data-el]'), (el) => [el.dataset.el, el]))
  let song,
    draft,
    baseline,
    selectedTrack,
    selected = -1,
    past = [],
    future = [],
    score,
    view = 'roll'
  let first = 0,
    high = 78,
    tick = 0,
    maxTick = 0,
    solo = new Set(),
    mute = new Set()
  let barBoxes = new Map(),
    scoreCursor = null,
    lastBar = null,
    anchor = null
  let preview = null,
    previewOwner = 0,
    editVersion = 0,
    pendingMidi = null,
    preparing = null,
    switching = false
  let owner = 0,
    busy = false,
    transport = null,
    audioOwner = 0,
    loop = false,
    mode = 'idle'
  const active = () => !bridge.signal.aborted
  const all = () => [...draft.tracks, ...draft.parts]
  const track = () => all().find((t) => t.id === selectedTrack)
  const writable = () => draft.parts.includes(track()) || song.kind === 'midi'
  const dirty = () => draft !== baseline
  const step = () => Math.max(1, Math.round(song.ppq / Number(ui.snap.value)))
  const message = (text) => {
    if (active()) ui.message.textContent = text
  }
  function fail(error) {
    message(error?.message ?? String(error))
  }
  function listen(el, fn) {
    el.onclick = async () => {
      try {
        await fn()
      } catch (e) {
        fail(e)
      }
    }
  }
  function beforeUnload(e) {
    if (song && dirty()) {
      e.preventDefault()
      e.returnValue = ''
    }
  }
  window.addEventListener('beforeunload', beforeUnload)
  function updateTime(value, follow = false) {
    tick = Math.max(0, Math.round(value))
    const beat = meterAt(song, tick)
    const gp = song.bars?.findLast((b) => b.tick <= tick)
    const tempo = song.tempos.findLast((t) => t.tick <= tick)
    const meter = song.meters.findLast((m) => m.tick <= tick)
    ui.time.textContent = gp ? gp.index + 1 + '.' + beat.beat : beat.label
    ui.meter.textContent = Math.round(tempo.bpm) + ' BPM · ' + meter.numerator + '/' + meter.denominator
    if (view === 'score' && gp && lastBar !== gp.index && scoreCursor) {
      lastBar = gp.index
      const box = barBoxes.get(gp.index)
      scoreCursor.hidden = !box
      if (box) {
        Object.assign(scoreCursor.style, {
          left: box.x + 'px',
          top: box.y + 'px',
          width: box.w + 'px',
          height: box.h + 'px',
        })
        if (
          follow &&
          (box.y < ui.score.scrollTop || box.y + box.h > ui.score.scrollTop + ui.score.clientHeight)
        )
          ui.score.scrollTop = box.y
      }
    }
    ui.seek.value = String(tick)
    if (follow && (tick < first || tick >= first + song.ppq * 16)) {
      first = Math.floor(tick / (song.ppq * 16)) * song.ppq * 16
      drawRoll()
    } else roll.position(tick)
  }
  function endPreview() {
    ++previewOwner
    const previous = preview
    preview = null
    if (previous) previous.destroy()
  }
  async function previewNote(n) {
    endPreview()
    if (!n || mute.has(selectedTrack) || (solo.size && !solo.has(selectedTrack))) return
    const token = previewOwner,
      t = track()
    try {
      const synth = bridge.createSynth()
      preview = synth
      const font = await bridge.loadSoundFont()
      if (token !== previewOwner || !active()) return
      synth.finished.on(() => {
        if (token === previewOwner) endPreview()
      })
      synth.loadSoundFont(font, false)
      synth.loadMidiFile(bridge.previewMidi(n.channel ?? t.channel, t.program ?? 0, n.pitch, n.velocity))
      if (!synth.play()) throw new Error('음표를 미리 들을 수 없습니다.')
    } catch (e) {
      if (token === previewOwner) {
        endPreview()
        fail(e)
      }
    }
  }
  function seek(value) {
    if (transport) transport.tickPosition = value
    updateTime(value, true)
  }
  function stop(reset = true) {
    ++audioOwner
    ++editVersion
    pendingMidi = null
    const synth = transport
    transport = null
    mode = 'idle'
    if (synth) {
      try {
        synth.stop()
      } finally {
        synth.destroy()
      }
    }
    ui.play.textContent = '재생'
    if (song && reset) updateTime(0, true)
  }
  function bounds() {
    const a = Math.round(Number(ui.loopA.value) * song.ppq),
      b = Math.round(Number(ui.loopB.value) * song.ppq)
    if (!(a >= 0 && a < b && b <= maxTick))
      throw new Error('반복 범위는 곡 안에서 A보다 B가 뒤에 있어야 합니다.')
    return { startTick: a, endTick: b }
  }
  function setLoop() {
    const range = loop ? bounds() : null
    if (transport) {
      transport.playbackRange = range
      transport.isLooping = loop
    }
    ui.loop.setAttribute('aria-pressed', String(loop))
    if (!loop && pendingMidi) usePendingMidi()
  }
  function body() {
    return { id: song.id, revision: song.revision, parts: draft.parts, edits: editList(song, draft.tracks) }
  }
  async function play() {
    if (!song || busy) return
    if (mode === 'loading') {
      stop(false)
      return
    }
    if (transport) {
      if (mode === 'playing') {
        transport.pause()
        usePendingMidi()
      } else if (!transport.play()) throw new Error('재생을 시작할 수 없습니다.')
      return
    }
    endPreview()
    const token = ++audioOwner
    const version = editVersion
    mode = 'loading'
    ui.play.textContent = '준비 취소'
    try {
      const synth = bridge.createSynth()
      transport = synth
      const [font, midi] = await Promise.all([bridge.loadSoundFont(), prepareMidi()])
      if (token !== audioOwner || !active()) return
      const start = tick
      synth.positionChanged.on((event) => {
        if (token !== audioOwner || switching) return
        const wrapped = loop && mode === 'playing' && event.currentTick < tick
        updateTime(event.currentTick, mode === 'playing')
        if (wrapped && pendingMidi) usePendingMidi()
      })
      synth.stateChanged.on((event) => {
        if (token !== audioOwner || switching) return
        mode = event.state === bridge.playingState ? 'playing' : 'paused'
        ui.play.textContent = mode === 'playing' ? '일시정지' : '재생'
      })
      synth.finished.on(() => {
        if (token === audioOwner && !loop) stop()
      })
      synth.loadSoundFont(font, false)
      synth.loadMidiFile(midi)
      setLoop()
      synth.tickPosition = start
      if (!synth.play()) throw new Error('현재 프로젝트를 재생할 수 없습니다.')
      if (version !== editVersion) refreshSound()
    } catch (error) {
      if (token === audioOwner) {
        stop(false)
        fail(error)
      }
    }
  }
  async function prepareMidi() {
    const audibleTracks = all()
      .filter((t) => !mute.has(t.id) && (!solo.size || solo.has(t.id)))
      .map((t) => t.id)
    const file = await bridge.command({ op: 'export', format: 'midi', ...body(), audibleTracks })
    return bridge.readSmf(decode(file.data))
  }
  function usePendingMidi() {
    const synth = transport,
      next = pendingMidi
    if (!synth || !next || switching) return
    pendingMidi = null
    switching = true
    const position = tick,
      resume = mode === 'playing'
    try {
      synth.loadMidiFile(next)
      setLoop()
      synth.tickPosition = position
      if (resume && !synth.play()) throw new Error('편집한 파트를 재생할 수 없습니다.')
    } catch (e) {
      stop(false)
      fail(e)
    } finally {
      switching = false
    }
  }
  function refreshSound() {
    ++editVersion
    pendingMidi = null
    if (!transport || mode === 'loading' || preparing?.owner === audioOwner) return
    const request = { owner: audioOwner }
    preparing = request
    void (async () => {
      try {
        while (active() && request.owner === audioOwner) {
          const version = editVersion,
            previousTick = tick
          const midi = await prepareMidi()
          if (!active() || request.owner !== audioOwner) return
          if (version !== editVersion) continue
          pendingMidi = midi
          if (!loop || mode !== 'playing' || tick < previousTick) usePendingMidi()
          return
        }
      } catch (e) {
        if (active() && request.owner === audioOwner) fail(e)
      } finally {
        if (preparing === request) preparing = null
      }
    })()
  }
  const roll = pianoRoll(ui.roll, {
    add: (t, p) => addNote({ tick: t, pitch: p, duration: step(), velocity: 96 }),
    select: (i) => {
      if (busy) return
      selected = i
      drawRoll()
      void previewNote(track()?.notes[i])
    },
    seek,
    move: (dt, dp) => {
      const n = track()?.notes[selected]
      if (n && writable())
        editNote({ ...n, tick: Math.max(0, n.tick + dt), pitch: clamp(n.pitch + dp, 0, 127) })
    },
    remove: removeNote,
  })
  function mutate(fn) {
    if (busy) return
    const next = { ...draft, tracks: [...draft.tracks], parts: [...draft.parts] }
    fn(next)
    past.push(draft)
    future = []
    draft = next
    render()
    refreshSound()
  }
  function modifyNotes(fn) {
    if (!writable()) {
      message('원본 악보 트랙입니다. 파트를 추가해 MIDI를 입력하세요.')
      return
    }
    const t = track()
    mutate((next) => {
      const items = draft.parts.includes(t) ? next.parts : next.tracks
      const notes = [...t.notes]
      fn(notes)
      items[items.indexOf(t)] = { ...t, notes }
    })
  }
  function addNote(n) {
    if (busy) return
    if (!writable()) {
      message('파트를 추가해 새 음표를 입력하세요.')
      return
    }
    modifyNotes((notes) => {
      selected = notes.length
      notes.push(draft.parts.includes(track()) ? { ...n, id: crypto.randomUUID() } : n)
    })
    void previewNote(n)
  }
  function editNote(n) {
    if (!busy && selected >= 0 && writable()) {
      modifyNotes((notes) => {
        notes[selected] = n
      })
      void previewNote(n)
    }
  }
  function removeNote() {
    if (selected >= 0)
      modifyNotes((notes) => {
        notes.splice(selected, 1)
        selected = -1
      })
  }
  function values() {
    const n = {
      pitch: ui.pitch.valueAsNumber,
      velocity: ui.velocity.valueAsNumber,
      tick: Math.round(ui.tick.valueAsNumber * song.ppq),
      duration: Math.round(ui.duration.valueAsNumber * song.ppq),
    }
    if (
      !fields.every((k) => Number.isSafeInteger(n[k])) ||
      n.pitch < 0 ||
      n.pitch > 127 ||
      n.velocity < 1 ||
      n.velocity > 127 ||
      n.tick < 0 ||
      n.duration < 1
    ) {
      throw new Error('음높이 0–127, 세기 1–127, 양수 길이를 입력하세요.')
    }
    return n
  }
  function drawRoll() {
    if (!song || !track()) return
    const t = track(),
      n = t.notes[selected]
    roll.draw({
      ppq: song.ppq,
      first,
      high,
      notes: t.notes,
      drum: t.channel === 9,
      selected,
      step: step(),
      meter: (v) => meterAt(song, v),
    })
    ui.pitch.value = n?.pitch ?? Math.min(high, 60)
    ui.tick.value = (n?.tick ?? tick) / song.ppq
    ui.velocity.value = n?.velocity ?? 96
    ui.duration.value = (n?.duration ?? step()) / song.ppq
    ui.apply.disabled = ui.delete.disabled = busy || !n || !writable()
    ui.insert.disabled = busy || !writable()
  }
  function drawScore() {
    if (view !== 'score' || !score || !song) return
    const i = song.tracks.findIndex((t) => t.id === selectedTrack)
    const index = song.tracks[i]?.index
    if (score.tracks[index]) {
      barBoxes = bridge.drawScore(ui.score, score, index, ui.profile.value)
      scoreCursor = document.createElement('span')
      scoreCursor.className = 'ms-bar-highlight'
      ui.score.append(scoreCursor)
      lastBar = null
      updateTime(tick)
    }
  }
  function chooseTrack(id) {
    selectedTrack = id
    selected = -1
    if (draft.parts.includes(track()) || song.kind !== 'gp') view = 'roll'
    const n = track()?.notes[0]
    if (track()?.channel === 9) high = 55
    else if (n) high = clamp(n.pitch + 12, 24, 127)
    render()
    drawScore()
  }
  function buttons() {
    ui.tracks.replaceChildren(
      ...all().map((t) => {
        const row = document.createElement('div')
        row.className = 'ms-track'
        const name = labelButton(t.name, () => chooseTrack(t.id))
        name.setAttribute('aria-current', String(t.id === selectedTrack))
        row.append(name)
        for (const [label, set] of [
          ['M', mute],
          ['S', solo],
        ]) {
          const b = labelButton(label, () => {
            if (set.has(t.id)) set.delete(t.id)
            else set.add(t.id)
            buttons()
            refreshSound()
          })
          b.setAttribute('aria-label', t.name + (label === 'M' ? ' 음소거' : ' 솔로'))
          b.setAttribute('aria-pressed', String(set.has(t.id)))
          row.append(b)
        }
        return row
      }),
    )
  }
  function render() {
    ui.document.hidden = !song
    if (!song) return
    if (!track()) {
      selectedTrack = all()[0]?.id
      selected = -1
    }
    ui.name.textContent = song.title
    ui.saved.textContent = dirty() ? '편집 중' : '저장됨'
    ui.save.disabled = busy || !dirty()
    ui.original.hidden = !song.source
    ui.undo.disabled = busy || !past.length
    ui.redo.disabled = busy || !future.length
    ui.scoreView.hidden = !score
    ui.scoreView.disabled = !song.tracks.some((t) => t.id === selectedTrack)
    ui.score.hidden = ui.profile.hidden = view !== 'score'
    ui.editor.hidden = view === 'score'
    ui.scoreView.setAttribute('aria-pressed', String(view === 'score'))
    ui.rollView.setAttribute('aria-pressed', String(view === 'roll'))
    maxTick = Math.max(song.ticks ?? 0, 4 * song.ppq)
    for (const t of all()) for (const n of t.notes) maxTick = Math.max(maxTick, n.tick + n.duration)
    ui.seek.max = maxTick
    ui.seek.step = 1
    buttons()
    drawRoll()
    updateTime(tick)
  }
  function install(s) {
    endPreview()
    stop()
    song = s
    baseline = { tracks: s.tracks, parts: s.parts }
    draft = baseline
    past = []
    future = []
    selected = -1
    first = 0
    high = 78
    tick = 0
    mute = new Set(
      all()
        .filter((t) => t.muted)
        .map((t) => t.id),
    )
    solo = new Set(
      all()
        .filter((t) => t.solo)
        .map((t) => t.id),
    )
    loop = false
    anchor = null
    ui.loop.setAttribute('aria-pressed', 'false')
    score = null
    scoreCursor = null
    barBoxes.clear()
    ui.score.replaceChildren()
    if (song.kind === 'gp' && song.source) {
      try {
        score = bridge.score(decode(song.source.data))
      } catch (e) {
        fail(e)
      }
    }
    view = score ? 'score' : 'roll'
    chooseTrack(all()[0]?.id)
    ui.library.value = s.id
  }
  function viewport() {
    return {
      selectedTrack,
      selected,
      noteId: track()?.notes[selected]?.id,
      first,
      high,
      view,
      tick,
      loop,
      a: ui.loopA.value,
      b: ui.loopB.value,
      mute: [...mute],
      solo: [...solo],
    }
  }
  function restoreView(state, sameDraft = false) {
    if (all().some((t) => t.id === state.selectedTrack)) chooseTrack(state.selectedTrack)
    selected = sameDraft
      ? state.selected
      : state.noteId === undefined
        ? -1
        : (track()?.notes.findIndex((note) => note.id === state.noteId) ?? -1)
    first = state.first
    high = state.high
    view = score && song.tracks.some((t) => t.id === selectedTrack) ? state.view : 'roll'
    loop = state.loop
    ui.loopA.value = state.a
    ui.loopB.value = state.b
    mute = new Set(state.mute)
    solo = new Set(state.solo)
    render()
    drawScore()
    updateTime(Math.min(state.tick, maxTick))
    if (loop && Number(ui.loopB.value) * song.ppq > maxTick) loop = false
    setLoop()
  }
  ui.score.onclick = (event) => {
    if (!song || view !== 'score') return
    const r = ui.score.getBoundingClientRect()
    const x = event.clientX - r.left + ui.score.scrollLeft,
      y = event.clientY - r.top + ui.score.scrollTop
    const cell = [...barBoxes].find(([, b]) => x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h)
    if (!cell) return
    const occurrences = song.bars.filter((b) => b.index === cell[0])
    const bar =
      occurrences.find((b) => b.tick <= tick && tick < b.end) ??
      occurrences.find((b) => b.tick >= tick) ??
      occurrences[0]
    if (!bar) return
    if (event.shiftKey && anchor) {
      ui.loopA.value = Math.min(anchor.tick, bar.tick) / song.ppq
      ui.loopB.value = Math.max(anchor.end, bar.end) / song.ppq
      loop = true
      setLoop()
      seek(Math.min(anchor.tick, bar.tick))
    } else {
      anchor = bar
      seek(bar.tick)
    }
  }
  function discard() {
    return !song || !dirty() || window.confirm('저장하지 않은 편집을 버리고 열까요?')
  }
  async function library() {
    const { projects } = await bridge.command({ op: 'list' })
    if (!active()) return
    ui.library.replaceChildren(
      new Option('프로젝트 선택', ''),
      ...projects.map((p) => new Option(p.title, p.id)),
    )
    if (song) ui.library.value = song.id
  }
  async function operation(fn) {
    if (busy || !active()) return
    busy = true
    ui.editor.inert = true
    ui.document.setAttribute('aria-busy', 'true')
    render()
    const id = ++owner
    for (const el of [ui.create, ui.import, ui.library, ui.reload, ui.export, ui.addTrack]) el.disabled = true
    try {
      message('')
      await fn()
    } catch (e) {
      if (active() && id === owner) {
        if (e.code === 'conflict' || e.code === 'conflict_cas')
          message(
            '다른 편집기에서 저장했습니다. 편집본을 다른 이름으로 저장하거나 다시 열어 최신본을 확인하세요.',
          )
        else fail(e)
      }
    } finally {
      if (active() && id === owner) {
        busy = false
        ui.editor.inert = false
        ui.document.removeAttribute('aria-busy')
        for (const el of [ui.create, ui.import, ui.library, ui.reload, ui.export, ui.addTrack])
          el.disabled = false
        render()
      }
    }
  }
  function remember() {
    if (!song) return
    const unsaved = dirty()
    const state = { viewport: viewport() }
    if (unsaved) Object.assign(state, { song, baseline, draft, past, future })
    bridge.remember(song.id, state, unsaved)
  }
  async function open(command, { reload = false } = {}) {
    const prior = command.op === 'open' && !reload ? bridge.recall(command.id) : null
    const result = prior?.song ?? (await bridge.command(command))
    if (!active()) return
    remember()
    install(result)
    if (prior?.draft) {
      baseline = prior.baseline
      draft = prior.draft
      past = prior.past
      future = prior.future
    }
    if (prior) restoreView(prior.viewport, !!prior.draft)
    remember()
    await library()
  }
  ui.library.onchange = () => {
    const id = ui.library.value
    if (!id) {
      ui.library.value = song?.id ?? ''
      return
    }
    void operation(() => open({ op: 'open', id }))
  }
  listen(ui.create, () => {
    return operation(() => open({ op: 'new', title: ui.title.value.trim() || 'Untitled' }))
  })
  listen(ui.import, () => ui.file.click())
  ui.file.onchange = () => {
    const file = ui.file.files[0]
    ui.file.value = ''
    if (file)
      void operation(async () =>
        open({
          op: 'import',
          name: file.name,
          data: bridge.encode(new Uint8Array(await file.arrayBuffer())),
        }),
      )
  }
  listen(ui.reload, () => {
    if (discard()) return operation(() => open({ op: 'open', id: song.id }, { reload: true }))
  })
  listen(ui.save, () =>
    operation(async () => {
      const result = await bridge.command({ op: 'save', ...body() })
      if (active()) {
        // Saving commits this document without unloading the score or transport.
        const noteId = track()?.notes[selected]?.id
        song = result
        baseline = { tracks: result.tracks, parts: result.parts }
        draft = baseline
        past = []
        future = []
        selected = noteId === undefined ? -1 : (track()?.notes.findIndex(n => n.id === noteId) ?? -1)
        render()
        remember()
        message('저장했습니다.')
      }
    }),
  )
  listen(ui.copy, () =>
    operation(async () => {
      const title = window.prompt('새 프로젝트 제목', song.title + ' (편집본)')?.trim()
      if (title) await open({ op: 'save-as', ...body(), title })
    }),
  )
  listen(ui.export, () =>
    operation(async () => {
      const f = await bridge.command({ op: 'export', format: 'midi', ...body() })
      if (active()) download(f, 'audio/midi')
    }),
  )
  listen(ui.original, () => download(song.source, 'application/octet-stream'))
  listen(ui.play, play)
  listen(ui.stop, () => stop())
  ui.seek.oninput = () => seek(Number(ui.seek.value))
  listen(ui.loop, () => {
    const enabled = !loop
    if (enabled) bounds()
    loop = enabled
    setLoop()
  })
  for (const el of [ui.loopA, ui.loopB])
    el.onchange = () => {
      try {
        setLoop()
      } catch (e) {
        loop = false
        setLoop()
        fail(e)
      }
    }
  listen(ui.addTrack, () => {
    const channels = new Set(all().flatMap((t) => t.channels ?? [t.channel]))
    const instruments = {
      bass: ['Bass', 33],
      drums: ['Drums', 0],
      piano: ['Piano', 0],
      guitar: ['Guitar', 29],
    }
    const kind = ui.instrument.value,
      [name, program] = instruments[kind]
    const channel =
      kind === 'drums' ? 9 : Array.from({ length: 16 }, (_, i) => i).find((i) => i !== 9 && !channels.has(i))
    if (channel === undefined) throw new Error('새 파트에 쓸 MIDI 채널이 없습니다.')
    // A drum overlay shares the source kit and must not send a program change.
    const patch = kind === 'drums' && channels.has(9) ? {} : { program }
    const part = { id: crypto.randomUUID(), name, ...patch, channel, notes: [] }
    mutate((next) => {
      next.parts.push(part)
    })
    view = 'roll'
    chooseTrack(part.id)
  })
  listen(ui.scoreView, () => {
    view = 'score'
    render()
    drawScore()
  })
  listen(ui.rollView, () => {
    view = 'roll'
    render()
  })
  ui.profile.onchange = drawScore
  listen(ui.prev, () => {
    first = Math.max(0, first - song.ppq * 16)
    drawRoll()
  })
  listen(ui.next, () => {
    first += song.ppq * 16
    drawRoll()
  })
  listen(ui.up, () => {
    high = Math.min(127, high + 12)
    drawRoll()
  })
  listen(ui.down, () => {
    high = Math.max(24, high - 12)
    drawRoll()
  })
  ui.snap.onchange = drawRoll
  listen(ui.insert, () => addNote(values()))
  listen(ui.apply, () => editNote({ ...track().notes[selected], ...values() }))
  listen(ui.delete, removeNote)
  function undo(from, to) {
    if (!busy && from.length) {
      to.push(draft)
      draft = from.pop()
      selected = -1
      render()
      refreshSound()
    }
  }
  listen(ui.undo, () => undo(past, future))
  listen(ui.redo, () => undo(future, past))
  host.onkeydown = (e) => {
    if (!song || /INPUT|SELECT|TEXTAREA/.test(e.target.tagName)) return
    if (e.code === 'Space' && e.target.tagName !== 'BUTTON') {
      e.preventDefault()
      void play().catch(fail)
    }
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'z') {
      e.preventDefault()
      e.shiftKey ? undo(future, past) : undo(past, future)
    }
  }
  let scoreWidth = 0
  const resize = new ResizeObserver(() => {
    const width = ui.score.clientWidth
    if (width && width !== scoreWidth) {
      scoreWidth = width
      drawScore()
    }
  })
  resize.observe(ui.score)
  void operation(async () => {
    await library()
    if (!active()) return
    const id = bridge.project ?? bridge.lastProject
    if (id) await open({ op: 'open', id })
  })
  return () => {
    remember()
    owner++
    resize.disconnect()
    window.removeEventListener('beforeunload', beforeUnload)
    endPreview()
    stop(false)
    roll.close()
    host.onkeydown = null
    host.replaceChildren()
  }
}
