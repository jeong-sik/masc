import { bindArrangementPort } from './arrangement-port.mjs'
import { arrangementPanel } from './arrangement-panel.mjs'
import { barsSelection, selectionBar, selectionSpan, proposalAudition } from './proposal-audition.mjs'
import { keeperAccessPanel } from './keeper-access.mjs'
import { applySourceEdits, fileSounds, lacksChannel, neutralSound, newPartSound, partLane, partSoundAt, performanceMidi, trackSoundAt, trackSounds, validatePartRoutes } from '../studio-performance.mjs'
import { instrumentName, instrumentOptions } from './instruments.mjs'
import { pianoRoll, pitchName, write, arrangementView, observeStudioGestures, trackColor, studioPalette, rhythmTicks } from './piano-roll.mjs'
import { editOverlaps, phraseOf, placed, quantized, shifted, stepOccupancy, tieTarget } from './note-edits.mjs'
import { changedTracks, isSameState, stepsAfterSave, stepsOnTop, stepTo, takenIn } from './song-merge.mjs'

const decode = (data) => Uint8Array.from(atob(data), (c) => c.charCodeAt(0))
const clamp = (n, low, high) => Math.min(high, Math.max(low, n))
// The metronome's own level is a quarter of the peaks of a full band.
const clickVolume = 2
const fields = ['tick', 'duration', 'pitch', 'velocity']
function noteValues(note) {
  return Object.fromEntries(fields.map((k) => [k, note[k]]))
}
function editList(original, edited) {
  const removed = [], result = []
  const [saved, here] = [original, edited].map((tracks) => new Map(tracks.map((t) => [t.id, t])))
  for (const id of new Set([...saved.keys(), ...here.keys()])) {
    const before = saved.get(id), after = here.get(id), track = after ?? before
    if (before === after) continue
    const old = new Map(before?.notes.map((n) => [n.id, n]))
    for (const n of after?.notes ?? []) {
      const prev = old.get(n.id)
      if (prev) {
        old.delete(n.id)
        if (fields.some((f) => n[f] !== prev[f])) result.push({ kind: 'change', id: n.id, ...noteValues(n) })
      } else
        result.push({
          kind: 'insert',
          id: n.id,
          track: track.index,
          channel: n.channel ?? track.channel,
          ...noteValues(n),
        })
    }
    for (const id of old.keys()) removed.push({ kind: 'remove', id })
  }
  return removed.concat(result)
}
const isConflict = (error) => ['conflict', 'conflict_cas'].includes(error?.code)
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
    d = 4,
    nextMeter = Infinity
  for (const meter of song.meters) {
    if (meter.tick > tick) { nextMeter = meter.tick; break }
    bar += Math.ceil((meter.tick - start) / ((song.ppq * 4 * n) / d))
    start = meter.tick
    n = meter.numerator
    d = meter.denominator
  }
  const beats = Math.floor((tick - start) / ((song.ppq * 4) / d))
  bar += Math.floor(beats / n)
  const beat = 1 + (beats % n)
  const barTicks = (song.ppq * 4 * n) / d
  return {
    bar,
    beat,
    barTicks,
    barStart: start + Math.floor((tick - start) / barTicks) * barTicks,
    beatTicks: song.ppq * 4 / d, meterStart: start, nextMeter,
    label: bar + '.' + beat,
  }
}
function beatAt(song, tick) {
  const { barStart, beatTicks: ticks } = meterAt(song, tick)
  return { start: barStart + Math.floor((tick - barStart) / ticks) * ticks, ticks }
}

export function mountStudio(host, bridge) {
  host.innerHTML = `
  <section class="music-studio" aria-label="Music Studio">
    <header class="ms-appbar">
      <h2>Music Studio</h2>
      <span class="ms-app-rule"></span>
      <h3 data-el="name"></h3><span class="ms-save-state" data-el="saved"></span>
      <details class="ms-popover ms-library" data-el="libraryMenu"><summary>프로젝트</summary>
        <div><label>저장한 프로젝트<select data-el="library" aria-label="프로젝트"></select></label>
          <span data-el="libraryStatus" role="status" hidden></span><button data-el="refreshLibrary">목록 새로고침</button>
          <form data-el="newForm"><input data-el="title" aria-label="새 프로젝트 제목" placeholder="새 프로젝트 제목"><button data-el="create" type="submit">새 MIDI 곡</button></form></div></details>
      <button data-el="import">파일 열기</button><input data-el="file" type="file" accept=".wav,.wave,.mid,.midi,.rmi,.rmid,.gp,.gpx,.gp3,.gp4,.gp5,.cpr,.dawproject" hidden>
      <details class="ms-popover ms-import-details" data-el="warnings" hidden><summary>가져오기 정보</summary><div><ul data-el="warningList"></ul></div></details>
      <button data-el="cprShow" hidden>Cubase 편곡 보기</button>
      <button class="ms-primary" data-el="save">저장</button>
      <details class="ms-popover ms-keeper" data-el="keeperMenu" hidden></details>
      <details class="ms-popover ms-files" data-el="fileMenu"><summary aria-label="프로젝트 파일 작업" title="파일 작업">···</summary><div>
        <button data-el="copy">다른 이름으로 저장</button><button data-el="reload">저장본 다시 열기</button>
        <button data-el="export">MIDI 내보내기</button><button data-el="original">원본 다운로드</button></div></details>
    </header>
    <p class="ms-message" data-el="message" role="status"></p>
    <div class="ms-start" data-el="start" hidden>
      <div class="ms-start-grid" aria-hidden="true"></div>
      <div class="ms-start-pane">
        <h3>새 프로젝트</h3>
        <form data-el="startForm"><label>곡 이름<input data-el="startTitle" type="text" placeholder="Untitled"></label>
          <button class="ms-primary" type="submit">새 MIDI 곡</button></form>
        <button data-el="startImport">파일에서 열기</button>
      </div>
      <section class="ms-start-library"><h3>저장한 프로젝트</h3><p data-el="recentStatus" role="status" hidden></p>
        <div data-el="recent"></div><button data-el="retryLibrary" hidden>목록 다시 읽기</button></section>
    </div>
    <section class="ms-cpr" data-el="inspect" hidden aria-label="Cubase 프로젝트">
      <header><div><h3 data-el="cprTitle"></h3><p data-el="cprInfo"></p></div>
        <div class="ms-cpr-actions"><button data-el="cprLibrary" class="ms-primary" hidden>라이브러리에 넣기</button><button data-el="cprLibraryNew" hidden>새 프로젝트로 넣기</button>
        <button data-el="cprReturn">작업실로 돌아가기</button></div></header>
      <div class="ms-cpr-view" data-el="cprArrange"></div>
      <p class="ms-cpr-coverage" data-el="cprCoverage" role="status"></p>
      <details class="ms-cpr-sections"><summary>프로젝트 섹션</summary><ul data-el="cprSections"></ul></details>
      <p>라이브러리에 넣으면 MIDI 트랙을 들으며 새 파트를 더할 수 있고, 권한을 준 Keeper가 이 프로젝트를 읽습니다. 원본 CPR은 바뀌지 않습니다.</p>
      <button data-el="cprImport">다른 파일 열기</button>
    </section>
    <section class="ms-audio" data-el="audio" aria-label="WAV 샘플 편집기" hidden></section>
    <section class="ms-document" data-el="document" hidden>
      <div class="ms-transport">
        <div class="ms-controls"><button data-el="stop" title="정지">정지</button><button data-el="play" title="재생 / 일시정지 · Space">재생</button></div>
        <output class="ms-position" data-el="time" aria-label="재생 위치 (마디.박)"></output>
        <span class="ms-tempo" data-el="meter"></span><input data-el="seek" type="range" aria-label="재생 위치" min="0">
        <div class="ms-practice"><label>빠르기<select data-el="speed" aria-label="재생 빠르기"><option value="1">100%</option><option value=".9">90%</option><option value=".8">80%</option><option value=".7">70%</option><option value=".6">60%</option><option value=".5">50%</option></select></label>
          <button data-el="metronome" aria-pressed="false">메트로놈</button><button data-el="countIn" aria-pressed="false" title="재생하기 전에 한 마디를 셉니다">한 마디 세기</button></div>
        <div class="ms-loop"><button data-el="loop" aria-pressed="false">구간 반복</button>
          <label>A<input data-el="loopA" type="number" min="0" step=".25" value="0" aria-label="반복 시작 (4분음표)"></label>
          <label>B<input data-el="loopB" type="number" min=".25" step=".25" value="4" aria-label="반복 끝 (4분음표)"></label><span>박</span></div>
      </div>
      <section class="ms-arrangement" aria-label="Arrangement">
        <div class="ms-arr-title"><h3>Arrangement</h3><span data-el="count"></span>
          <details class="ms-popover ms-add" data-el="addMenu"><summary aria-label="악기 트랙 추가" title="악기 트랙 추가">＋</summary>
            <div><label>새 파트 악기<select data-el="instrument" aria-label="새 파트 악기"><option value="bass">Bass</option><option value="drums">Drums</option><option value="piano">Piano</option><option value="guitar">Guitar</option></select></label><button data-el="addTrack">파트 추가</button></div></details>
        </div><div class="ms-arr-ruler" data-el="ruler"></div>
        <div class="ms-arr-rows" data-el="tracks"></div>
      </section>
      <details class="ms-arrange-panel" data-el="arrangePanel" hidden></details>
      <section class="ms-edit-zone">
        <div class="ms-editor-bar">
          <h3 data-el="trackName"></h3>
          <div class="ms-sound"><select data-el="program" aria-label="악기"></select>
            <label>볼륨 <input data-el="level" type="range" min="0" max="127"><output data-el="levelText"></output></label>
            <label>좌우 <input data-el="pan" type="range" min="0" max="127"><output data-el="panText"></output></label></div>
          <div class="ms-view-tabs"><button data-el="rollView" title="MIDI 피아노롤">Key Editor</button><button data-el="scoreView">악보 · TAB</button></div>
          <select data-el="profile" aria-label="악보 형식"><option value="score-tab">악보 + TAB</option><option value="tab">TAB</option><option value="score">오선보</option></select>
          <div data-el="rollTools" class="ms-tools"><label>음가·Snap <select data-el="snap"><option value="1">1/1</option><option value="2">1/2</option><option value="4">1/4</option><option value="8">1/8</option><option value="16" selected>1/16</option><option value="32">1/32</option><option value="64">1/64</option></select></label>
            <label>리듬 <select data-el="feel"><option value="straight">기본</option><option value="dotted">점음표</option><option value="double-dotted">겹점음표</option><option value="triplet">셋잇단음표</option></select></label>
            <div class="ms-group"><button data-el="prev" aria-label="이전 구간" title="이전 구간">‹</button><select data-el="zoom" aria-label="피아노롤 표시 범위"><option value="4">4박</option><option value="8">8박</option><option value="16" selected>16박</option><option value="32">32박</option><option value="64">64박</option></select><button data-el="next" aria-label="다음 구간" title="다음 구간">›</button></div>
            <div class="ms-group"><button data-el="down" aria-label="낮은 옥타브" title="낮은 옥타브">−8va</button><button data-el="up" aria-label="높은 옥타브" title="높은 옥타브">+8va</button></div>
            <div class="ms-group"><button data-el="undo" aria-label="실행 취소" title="실행 취소">↶</button><button data-el="redo" aria-label="다시 실행" title="다시 실행">↷</button></div>
          </div>
        </div>
        <div data-el="score" class="ms-score" title="마디 클릭으로 이동, Shift+클릭으로 구간 반복" aria-label="악보 · TAB"></div>
        <div data-el="editor" class="ms-editor">
          <div class="ms-roll" data-el="roll"></div>
          <div class="ms-inspector"><span class="ms-note-name" data-el="noteName"></span>
            <label>음높이 <input data-el="pitch" type="number" min="0" max="127"></label>
            <label>시작 박 <input data-el="tick" type="number" min="0" step="any"></label>
            <label>길이(박) <input data-el="duration" type="number" min="0" step="any"></label>
            <label>세기 <input data-el="velocity" type="number" min="1" max="127"></label>
            <button data-el="insert" title="입력 후 다음 위치로 진행 (피아노롤에서 Enter)">음표 입력 ↵</button>
            <button data-el="rest" title="선택한 음표를 쉼표로 바꾸거나 커서를 한 음가만큼 진행 (피아노롤에서 R)">쉼표 R</button>
            <button data-el="tie" title="같은 높이의 바로 다음 음표와 연결 (피아노롤에서 T)">붙임줄 T</button>
            <button data-el="setLength" title="선택한 음표에 현재 음가와 리듬 적용">음가 적용</button>
            <button data-el="quantize" title="선택한 음표의 시작을 격자에 맞춤 (피아노롤에서 Q)">격자 맞춤</button>
            <button data-el="apply">적용</button><button data-el="delete">삭제</button>
            <div class="ms-group"><button data-el="copyNotes" title="선택한 음표 복사 (피아노롤에서 ⌘C·Ctrl+C)">복사</button>
              <button data-el="pasteNotes" title="복사한 음표를 커서나 재생 위치의 박에 붙여넣기 (피아노롤에서 ⌘V·Ctrl+V)">붙여넣기</button>
              <button data-el="repeatNotes" title="선택한 음표를 바로 뒤 박부터 한 번 더 (피아노롤에서 ⌘D·Ctrl+D)">반복</button></div>
          </div>
        </div>
      </section>
    </section>
  </section>`
  const ui = Object.fromEntries(Array.from(host.querySelectorAll('[data-el]'), (el) => [el.dataset.el, el]))
  let song,
    draft,
    baseline,
    selectedTrack,
    // IDs of the picked notes. The inspector shows the last one, and leaves empty
    // the fields the others do not share with it.
    picked = [],
    mixed = [],
    phrase = null,
    entry = null,
    past = [],
    future = [],
    score,
    view = 'roll'
  let inspecting = false, waveEditor, cubaseView
  const span = () => Number(ui.zoom.value)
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
    preparing = null
  let owner = 0,
    busy = false,
    transport = null,
    audioOwner = 0,
    // The range that repeats, in ticks.
    loop = null,
    mode = 'idle'
  ui.fileMenu.onclick = (e) => {
    if (e.target.tagName === 'BUTTON') ui.fileMenu.open = false
  }
  let disposed = false, libraryRequest = null, initialOpen = null
  const active = () => !disposed && !bridge.signal.aborted
  const selectAccess = bridge.keeperAccess && keeperAccessPanel(ui.keeperMenu, bridge.keeperAccess, active)
  const arrangements = bridge.arrangements ?? bindArrangementPort(import.meta.url, bridge.signal)
  const takePlayer = arrangements && proposalAudition(bridge)
  let range, rangeAnchor, rangeFocus
  const proposals = arrangements && arrangementPanel(ui.arrangePanel, arrangements, {
    active,
    rangeLabel(row) {
      if (!song || song.revision !== row.expected_revision) return ''
      const span = selectionSpan(song, row.start_tick, row.end_tick - 1, Math.max(row.end_tick, maxTick))
      return span ? span.firstBar + '–' + span.lastBar + '마디' : ''
    },
    stopAudition: stopTake,
    // A Cubase song's audio tracks with events, any of which a request can
    // take as its source.
    audioTracks: async target => (await bridge.command({ op: 'arrangement', id: target.id }))
      .tracks.filter(t => t.kind === 'Audio' && t.events.length).map(({ index, name }) => ({ index, name: name || '오디오 ' + (index + 1) })),
    barsRange: (first, last) => song ? barsSelection(song, first, last, maxTick) : null,
    audition: async (row, proposed) => {
      if (busy || dirty() || row.expected_revision !== song.revision || row.project_id !== song.id)
        throw new Error('제안의 저장본을 열어 미리 들어주세요.')
      stop(false)
      endPreview()
      return takePlayer.play({ song, proposal: row, proposed, audibleTracks: audibleTrackIds() })
    },
    apply: async row => {
      if (busy || dirty() || row.project_id !== song.id) throw new Error('현재 편집을 먼저 저장하세요.')
      const state = viewport()
      return operation(async () => {
        stopTake()
        const applied = await arrangements.action('apply_arrangement', { project_id: row.project_id, request_id: row.request_id })
        if (applied.state !== 'applied') throw new Error('편곡의 적용 결과를 다시 확인하세요.')
        if (active()) {
          await open({ op: 'open', id: row.project_id }, { reload: true })
          if (active()) { restoreView(state); remember() }
        }
        return applied
      }, true)
    },
  })
  function stopTake() {
    takePlayer?.stop()
    proposals?.listening(null)
  }
  const all = () => [...draft.tracks, ...draft.parts]
  const track = () => all().find((t) => t.id === selectedTrack)
  const pickedNotes = () => {
    const ids = new Set(picked)
    return track()?.notes.filter((n) => ids.has(n.id)) ?? []
  }
  const lead = () => track()?.notes.find((n) => n.id === picked.at(-1))
  const writable = () => draft.parts.includes(track()) || ['midi', 'dawproject'].includes(song.kind)
  const dirty = () => draft !== baseline
  // A part keeps its sound in its own fields, a track of the source what was changed about it.
  const soundOf = (t) => (draft.parts.includes(t) ? t : t.sound ?? {})
  const portAt = (t, tick) => t.ports?.findLast(p => p.tick <= tick)?.port ?? 0
  let fileSettings
  // The sound of a track at a tick of the song. The settings of the file are read once.
  function soundAt(t, { channel = t.channel, port }, tick) {
    if (fileSettings?.midi !== song.midi) fileSettings = { midi: song.midi, sounds: fileSounds(song.midi) }
    if (draft.parts.includes(t)) return partSoundAt(fileSettings.sounds, t, tick)
    return trackSoundAt(fileSettings.sounds, { port: port ?? portAt(t, tick), channel }, tick, t.sound)
  }
  const step = () => rhythmTicks(song.ppq, Number(ui.snap.value), ui.feel.value)
  function configureRhythm() {
    if (!step()) {
      ui.feel.value = 'straight'
      if (!step()) ui.snap.value = '4'
    }
    const unavailable = '이 파일의 MIDI 해상도에서 정확히 표현할 수 없는 음가입니다.'
    for (const option of ui.snap.options) {
      option.disabled = !rhythmTicks(song.ppq, Number(option.value), ui.feel.value)
      option.title = option.disabled ? unavailable : ''
    }
    for (const option of ui.feel.options) {
      option.disabled = !rhythmTicks(song.ppq, Number(ui.snap.value), option.value)
      option.title = option.disabled ? unavailable : ''
    }
  }
  const message = (text) => {
    if (active()) write(ui.message, text)
  }
  function fail(error) {
    message(error?.message ?? String(error))
  }
  // Keep events from this editor in input order. A slow or unavailable Lane
  // cannot delay editing, and its failure never replaces the musician's error.
  let pendingDiagnostic = Promise.resolve()
  function diagnostic(event, outcome, reason) {
    if (!active()) return
    pendingDiagnostic = pendingDiagnostic.then(() => {
      if (bridge.signal.aborted) return
      if (bridge.recordDiagnostic) return bridge.recordDiagnostic(event, outcome, reason)
      return bridge.command({ op: 'record-diagnostic', event, outcome, reason })
    }).catch(() => {})
  }
  const stopObservingGestures = observeStudioGestures(host, event =>
    diagnostic(event, 'unsupported', 'not_implemented'))
  async function saveProject(command) {
    try {
      const result = await bridge.command(command)
      diagnostic('project_save', 'ok', 'saved')
      return result
    } catch (error) {
      if (isConflict(error) && error?.studioSaveDisposition !== 'unconfirmed') diagnostic('project_save', 'error', 'conflict')
      else if (error?.studioSaveDisposition === 'rejected') diagnostic('project_save', 'error', 'save_rejected')
      else diagnostic('project_save', 'outcome_unknown', 'receipt_unconfirmed')
      throw error
    }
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
    write(ui.time, String(gp ? gp.index + 1 : beat.bar).padStart(3, '0') + '.' + String(beat.beat).padStart(2, '0'))
    write(ui.meter, Math.round(tempo.bpm) + ' BPM · ' + meter.numerator + '/' + meter.denominator)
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
    arrangement.position(tick)
    ui.seek.value = String(tick)
    // The page does not turn under a drag, which would carry its notes along.
    if (follow && !roll.dragging() && (tick < first || tick >= first + song.ppq * span())) {
      first = Math.floor(tick / (song.ppq * span())) * song.ppq * span()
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
    stopTake()
    endPreview()
    if (!n || !audibleTrackIds().includes(selectedTrack)) return
    const token = previewOwner,
      t = track(),
      timing = { ppq: song.ppq, tempos: song.tempos, tick: n.tick ?? insertionPoint().tick, duration: n.duration ?? step() }
    try {
      const synth = bridge.createSynth()
      preview = synth
      const font = await bridge.loadSoundFont()
      if (token !== previewOwner || !active()) return
      synth.finished.on(() => {
        if (token === previewOwner) endPreview()
      })
      synth.loadSoundFont(font, false)
      synth.loadMidiFile(bridge.previewMidi(n.channel ?? t.channel, soundAt(t, n, timing.tick), n.pitch, n.velocity, timing))
      if (!synth.play()) throw new Error('음표를 미리 들을 수 없습니다.')
    } catch (e) {
      if (token === previewOwner) {
        endPreview()
        fail(e)
      }
    }
  }
  // What plays: the range that repeats, or the whole song.
  const played = () => loop ?? { startTick: 0, endTick: maxTick }
  // The player finishes by playing the last tick. After it, it would wait for sound that never
  // comes. Before a range that repeats, it would play that once and miss its end.
  const standAt = (synth, value) => {
    const { startTick, endTick } = played()
    synth.tickPosition = Math.min(Math.max(value, startTick), endTick - 1)
  }
  // The player, as soon as it has a song.
  const player = () => (mode === 'loading' ? null : transport)
  function seek(value) {
    entry = null
    const synth = player()
    if (synth) standAt(synth, value)
    updateTime(value, true)
    if (!picked.length) drawRoll()
  }
  function stop(reset = true) {
    stopTake()
    ++audioOwner
    ++editVersion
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
    write(ui.play, '재생')
    ui.play.dataset.mode = 'idle'
    if (song && reset) updateTime(0, true)
  }
  function bounds() {
    const a = Math.round(Number(ui.loopA.value) * song.ppq),
      b = Math.round(Number(ui.loopB.value) * song.ppq)
    if (!(a >= 0 && a < b && b <= maxTick))
      throw new Error('반복 범위는 곡 안에서 A보다 B가 뒤에 있어야 합니다.')
    return { startTick: a, endTick: b }
  }
  const isOn = (button) => button.getAttribute('aria-pressed') === 'true'
  // How the song is played. A player is told all of it with its song, and each when it changes.
  const controls = {
    speed: (synth) => { synth.playbackSpeed = Number(ui.speed.value) },
    metronome: (synth) => { synth.metronomeVolume = isOn(ui.metronome) ? clickVolume : 0 },
    countIn: (synth) => { synth.countInVolume = isOn(ui.countIn) ? clickVolume : 0 },
    loop(synth) {
      synth.playbackRange = loop
      synth.isLooping = !!loop
    },
  }
  function control(name) {
    const synth = player()
    if (synth) controls[name](synth)
  }
  function setLoop(range) {
    loop = range
    control('loop')
    ui.loop.setAttribute('aria-pressed', String(!!range))
    updateArrangement()
  }
  function sourceEdits() {
    if (!['midi', 'dawproject'].includes(song.kind)) return []
    // Coalesce nudges and inspector edits between ties. A tie must observe its two
    // attacks as they stood at that edit, including notes inserted in this draft.
    const checkpoint = draft.sourceTie
    const changes = editList(checkpoint?.tracks ?? song.tracks, draft.tracks)
    return checkpoint ? checkpoint.edits.concat(changes) : changes
  }
  function body() {
    if (song.kind === 'audio') return { id: song.id, revision: song.revision, audioEdit: draft.audioEdit }
    return { id: song.id, revision: song.revision, parts: draft.parts, edits: sourceEdits(), sounds: trackSounds(draft.tracks) }
  }
  async function play() {
    if (!song || busy) return
    stopTake()
    if (mode === 'loading') {
      stop(false)
      return
    }
    const { startTick, endTick } = played()
    // With nothing left to play it starts over.
    if (tick >= endTick) seek(startTick)
    if (transport) {
      if (mode === 'playing') return transport.pause()
      // The page can stand where the song or its range had ended before a change in the pause.
      if (transport.tickPosition !== tick) standAt(transport, tick)
      if (!transport.play()) throw new Error('재생을 시작할 수 없습니다.')
      return
    }
    endPreview()
    const token = ++audioOwner
    const version = editVersion
    mode = 'loading'
    write(ui.play, '준비 취소')
    try {
      const synth = bridge.createSynth()
      transport = synth
      const [font, midi] = await Promise.all([bridge.loadSoundFont(), prepareMidi()])
      if (token !== audioOwner || !active()) return
      const start = tick
      synth.positionChanged.on((event) => {
        if (token === audioOwner) updateTime(event.currentTick, mode === 'playing')
      })
      synth.stateChanged.on((event) => {
        if (token !== audioOwner) return
        mode = event.state === bridge.playingState ? 'playing' : 'paused'
        ui.play.dataset.mode = mode
        write(ui.play, mode === 'playing' ? '일시정지' : '재생')
      })
      synth.finished.on(() => {
        if (token === audioOwner && !loop) stop()
      })
      synth.loadSoundFont(font, false)
      synth.loadMidiFile(midi)
      for (const tell of Object.values(controls)) tell(synth)
      standAt(synth, start)
      if (!synth.play()) throw new Error('현재 프로젝트를 재생할 수 없습니다.')
      if (version !== editVersion) refreshSound()
    } catch (error) {
      if (token === audioOwner) {
        stop(false)
        fail(error)
      }
    }
  }
  // When a soloed track is taken away, the others are heard again.
  const soloed = () => new Set(all().map((t) => t.id).filter((id) => solo.has(id)))
  function audibleTrackIds() {
    const alone = soloed()
    return all()
      .filter((t) => !mute.has(t.id) && (!alone.size || alone.has(t.id)))
      .map((t) => t.id)
  }
  async function prepareMidi() {
    validatePartRoutes(draft.parts, draft.tracks)
    const midi = applySourceEdits(song.kind, song.midi, sourceEdits())
    return bridge.readSmf(await performanceMidi(song, midi, draft.parts, audibleTrackIds(), trackSounds(draft.tracks), maxTick))
  }
  // The song that plays goes on as the edited one, without a break.
  function refreshSound() {
    ++editVersion
    if (!transport || mode === 'loading' || preparing?.owner === audioOwner) return
    const request = { owner: audioOwner }
    preparing = request
    void (async () => {
      try {
        while (active() && request.owner === audioOwner) {
          const version = editVersion
          const midi = await prepareMidi()
          if (!active() || request.owner !== audioOwner) return
          if (version !== editVersion) continue
          const place = tick
          bridge.swapSong(transport, midi)
          // The player names the tick after the one it stands at, where a note would go in late.
          if (mode !== 'playing') updateTime(place)
          return
        }
      } catch (e) {
        if (active() && request.owner === audioOwner) fail(e)
      } finally {
        if (preparing === request) preparing = null
      }
    })()
  }
  let colors = studioPalette(host)
  const palette = () => colors
  const arrangement = arrangementView(ui.tracks, ui.ruler, palette, {
    choose: chooseTrack,
    seek,
    range: proposals && ((id, start, end) => { if (!busy) selectRange(id, start, end) }),
    rangeMenu: openRangeMenu,
    rangeKey(id, direction, extend) {
      if (busy) return
      if (selectedTrack !== id) chooseTrack(id)
      const previous = selectionBar(song, rangeFocus ?? tick, maxTick)
      if (!previous) return
      const target = direction > 0 ? previous.endTick : Math.max(0, previous.startTick - 1)
      selectRange(id, extend ? rangeAnchor ?? previous.startTick : target, target)
      if (range) seek(selectionBar(song, rangeFocus, maxTick).startTick)
    },
    mix: (id, action) => {
      const set = action === 'mute' ? mute : solo
      if (set.has(id)) set.delete(id)
      else set.add(id)
      updateArrangement()
      refreshSound()
    },
  })
  const roll = pianoRoll(ui.roll, palette, {
    add: (t, p) => addNote({ tick: t, pitch: p, duration: step(), velocity: 96 }),
    pick(ids, audition) {
      if (busy) return
      picked = ids
      entry = null
      drawRoll()
      if (audition) void previewNote(lead())
    },
    pickAll() {
      if (busy || !track()) return
      picked = track().notes.map((n) => n.id)
      entry = null
      drawRoll()
    },
    seek: value => { picked = []; seek(value) },
    move(by) {
      if (busy || !track() || !writable()) return
      if (picked.length) return changeBy(by)
      const at = insertionPoint()
      placeEntry(Math.max(0, at.tick + (by.tick ?? 0)), clamp(at.pitch + (by.pitch ?? 0), 0, 127), at.velocity)
    },
    change(by, dragged) {
      if (busy || !picked.length) return
      const reason = writable() ? changeBy(by) : 'read_only'
      const outcome = reason === 'draft_changed' ? 'ok' : reason === 'invalid_edit' ? 'error' : 'ignored'
      if (dragged) diagnostic('note_drag', outcome, reason)
    },
    enter: () => ui.insert.click(),
    rest: enterRest,
    tie: tieNotes,
    quantize: quantizeNotes,
    remove: removeNotes,
    copy: copyNotes,
    cut() {
      copyNotes()
      removeNotes()
    },
    paste: pasteNotes,
    repeat: repeatNotes,
    key: (pitch) => {
      if (busy || !track()) return
      const at = insertionPoint()
      placeEntry(at.tick, pitch, at.velocity)
      void previewNote({ pitch, velocity: at.velocity })
    },
  })
  function mutate(fn) {
    if (busy) return
    const next = { ...draft, tracks: [...draft.tracks], parts: [...draft.parts] }
    fn(next)
    commit(next)
  }
  function commit(next) {
    stopTake()
    past.push(stepTo(draft))
    future = []
    draft = next
    render()
    if (song.kind !== 'audio') refreshSound()
  }
  function sourceOnly() {
    if (writable()) return false
    message('원본 악보 트랙입니다. 파트를 추가해 음표를 입력하거나 붙여 넣으세요.')
    return true
  }
  function setNotes(notes, sourceTie) {
    const t = track()
    mutate((next) => {
      const items = draft.parts.includes(t) ? next.parts : next.tracks
      items[items.indexOf(t)] = { ...t, notes }
      if (sourceTie && items === next.tracks)
        next.sourceTie = { tracks: next.tracks, edits: sourceEdits().concat(sourceTie) }
    })
  }
  function setSound(field, value) {
    const t = track()
    if (busy || !t) return
    const own = draft.parts.includes(t), { [field]: before, ...rest } = soundOf(t)
    // A track of the source plays as its file says where nothing is changed.
    const next = own || value !== neutralSound[field] ? value : undefined
    if (next === before) return
    const sound = next === undefined ? rest : { ...rest, [field]: next }
    if (own && partLane(sound) !== partLane(t)
        && editOverlaps({ ...draft, parts: draft.parts.map((part) => (part === t ? sound : part)) }, sound, sound.notes.map((n) => [undefined, n]))) {
      drawSound()
      message('원본 드럼 킷을 쓰는 다른 트랙과 같은 자리에 같은 음이 있어 악기를 바꾸지 않았습니다. 그 음을 먼저 옮기거나 지우세요.')
      return
    }
    message(notices())
    mutate((changed) => {
      const items = own ? changed.parts : changed.tracks
      const { sound: _, ...plain } = t
      items[items.indexOf(t)] = own ? sound : { ...plain, ...(Object.keys(sound).length ? { sound } : {}) }
    })
    // While the song plays, the change is heard in it.
    if (['idle', 'paused'].includes(mode)) void previewNote(lead() ?? track().notes[0] ?? { pitch: 60, velocity: 96 })
  }
  let menu
  function drawSound() {
    const t = track()
    if (!t) return
    const { program, level = neutralSound.level, pan = neutralSound.pan } = soundOf(t), drums = t.channel === 9
    const unset = !draft.parts.includes(t) ? '원본 · ' + instrumentName(t.program ?? 0, drums)
      : drums && draft.tracks.some(({ channel, channels = [channel] }) => channels.includes(9)) ? '원본 드럼 킷'
        : program === undefined ? instrumentName(0, drums) : undefined
    const shown = JSON.stringify([drums, unset, drums && program])
    if (menu !== shown) {
      menu = shown
      ui.program.replaceChildren(...instrumentOptions(drums, unset, program))
    }
    ui.program.value = String(program ?? '')
    ui.level.value = String(level)
    ui.pan.value = String(pan)
    drawSoundText()
    ui.program.disabled = ui.level.disabled = ui.pan.disabled = busy
  }
  function drawSoundText() {
    const side = Number(ui.pan.value) - neutralSound.pan
    write(ui.levelText, ui.level.value)
    write(ui.panText, side === 0 ? '가운데' : (side < 0 ? '왼쪽 ' : '오른쪽 ') + Math.abs(side))
  }
  function insertionPoint() {
    return entry ?? { tick, pitch: Math.min(high, 60), velocity: 96 }
  }
  function show(at, pitch) {
    const page = song.ppq * span()
    if (at < first || at >= first + page) first = Math.floor(at / page) * page
    if (pitch > high || pitch <= high - 25) high = clamp(pitch + 12, 24, 127)
  }
  function placeEntry(at, pitch, velocity) {
    picked = []
    entry = { tick: at, pitch, velocity }
    show(at, pitch)
    drawRoll()
  }
  function enterRest() {
    if (busy || !track() || !writable()) return
    const n = lead()
    const at = n ?? insertionPoint()
    if (n) removeNotes()
    placeEntry(at.tick + (n?.duration ?? step()), at.pitch, at.velocity)
  }
  function tieNotes() {
    if (busy || !track() || !writable()) return
    const t = track(), n = picked.length === 1 ? lead() : undefined
    const next = n && tieTarget(draft, t, n)
    if (!next) {
      if (n) message('같은 높이의 다음 음이 바로 이어지고 다른 음과 겹치지 않아야 붙임줄을 쓸 수 있습니다.')
      return
    }
    message(notices())
    const joined = { ...n, duration: n.duration + next.duration }
    setNotes(t.notes.filter((other) => other !== next).map((other) => (other === n ? joined : other)),
      { kind: 'tie', id: n.id, nextId: next.id })
    void previewNote(joined)
  }
  const newNote = (t, n) => (draft.parts.includes(t)
    ? { ...n, id: crypto.randomUUID() }
    : { ...n, id: 'new:' + crypto.randomUUID(), channel: t.channel, port: portAt(t, n.tick) })
  function addNote(n, advance = false) {
    if (busy || sourceOnly()) return
    const t = track()
    const selectedNote = lead()
    // A source note can start just before a same-tick MIDI Port change. Step
    // past the selected note itself when the inspector still addresses it.
    const routePort = advance && selectedNote?.tick === n.tick && selectedNote.pitch === n.pitch
      ? selectedNote.port ?? 0 : portAt(t, n.tick)
    const space = stepOccupancy(draft, t, { ...n, channel: t.channel, port: routePort })
    if (space.kind === 'occupied') {
      if (advance) {
        placeEntry(space.end, n.pitch, n.velocity)
        message(notices())
      } else message('이 위치에서 같은 음이 이미 재생됩니다.')
      return
    }
    if (space.kind === 'overlap') {
      message('다음 음표와 겹칩니다. 음가를 줄이거나 시작 박을 옮기세요.')
      return
    }
    if (!Number.isSafeInteger(n.tick + n.duration)) {
      message('음표 끝이 MIDI 틱 범위를 벗어납니다.')
      return
    }
    message(notices())
    const added = newNote(t, n)
    picked = [added.id]
    setNotes([...t.notes, added])
    if (advance) placeEntry(n.tick + n.duration, n.pitch, n.velocity)
    else entry = null
    void previewNote(n)
  }
  // One edit of the picked notes, which either all change or stay as they are.
  function changeNotes(change) {
    if (busy || !track() || !writable()) return 'read_only'
    return applyChanges(pickedNotes().map((note) => [note, change(note)]))
  }
  function applyChanges(pairs) {
    const t = track(), savedTracks = draft.sourceTie?.tracks ?? song.tracks
    const saved = draft.tracks.includes(t) && new Set(savedTracks.find(({ id }) => id === t.id)?.notes.map((n) => n.id))
    // A note not saved yet plays on the port in force where it is put.
    const changes = pairs.filter(([note, next]) => fields.some((f) => next[f] !== note[f]))
      .map(([note, next]) => [note, saved && !saved.has(note.id) ? { ...next, port: portAt(t, next.tick) } : next])
    if (!changes.length) return 'unchanged'
    if (!changes.every(([, n]) => Number.isSafeInteger(n.tick + n.duration))) {
      message('음표 끝이 MIDI 틱 범위를 벗어납니다.')
      return 'invalid_edit'
    }
    if (editOverlaps(draft, t, changes)) {
      message('같은 음과 겹칩니다. 음가를 줄이거나 시작 박을 옮기세요.')
      return 'invalid_edit'
    }
    message(notices())
    const edited = new Map(changes)
    setNotes(t.notes.map((n) => edited.get(n) ?? n))
    void previewNote(lead())
    return 'draft_changed'
  }
  const changeBy = (by) => changeNotes(shifted(pickedNotes(), by, step()))
  function applyValues() {
    const from = lead(), to = values()
    // Notes keep their places to each other. A length or velocity is typed for all.
    const move = shifted(pickedNotes(), { tick: to.tick - from.tick, pitch: to.pitch - from.pitch }, step())
    const typed = Object.fromEntries(['duration', 'velocity'].filter((f) => ui[f].value !== '').map((f) => [f, to[f]]))
    changeNotes((n) => ({ ...move(n), ...typed }))
  }
  function quantizeNotes() {
    if (busy || !picked.length || sourceOnly()) return
    const { changes, stuck } = quantized(draft, track(), pickedNotes(), step())
    if (applyChanges(changes) !== 'invalid_edit' && stuck) message(stuck + '개 음은 옮길 자리에 같은 높이의 음이 있어 그대로 두었습니다.')
  }
  function removeNotes() {
    if (busy || !picked.length || sourceOnly()) return
    const removed = new Set(pickedNotes())
    picked = []
    setNotes(track().notes.filter((n) => !removed.has(n)))
  }
  function copyNotes() {
    const notes = pickedNotes()
    if (busy || !notes.length) return
    phrase = phraseOf(notes, song.ppq, (at) => beatAt(song, at))
    drawRoll()
  }
  function putPhrase(copied, at) {
    if (sourceOnly()) return
    const t = track(), added = placed(copied, at, song.ppq).map((n) => newNote(t, n))
    if (editOverlaps(draft, t, added.map((n) => [undefined, n]))) {
      message('붙일 자리에 같은 높이의 음이 이미 있습니다. 그 음을 지우거나 다른 자리를 고르세요.')
      return
    }
    message(notices())
    picked = added.map((n) => n.id)
    entry = null
    show(added[0].tick, added[0].pitch)
    setNotes([...t.notes, ...added])
  }
  function pasteNotes() {
    if (busy || !phrase) return
    if (!track()) return message('붙여 넣을 파트가 없습니다. 파트를 먼저 추가하세요.')
    const { start, ticks } = beatAt(song, tick)
    putPhrase(phrase, entry?.tick ?? (tick - start < ticks / 2 ? start : start + ticks))
  }
  function repeatNotes() {
    const notes = pickedNotes()
    if (busy || !notes.length) return
    const copied = phraseOf(notes, song.ppq, (at) => beatAt(song, at))
    putPhrase(copied, copied.start + copied.length)
  }
  function values() {
    const n = {
      pitch: ui.pitch.valueAsNumber,
      velocity: ui.velocity.valueAsNumber,
      tick: Math.round(ui.tick.valueAsNumber * song.ppq),
      duration: Math.round(ui.duration.valueAsNumber * song.ppq),
    }
    for (const field of mixed) if (ui[field].value === '') n[field] = lead()[field]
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
      n = lead()
    roll.draw({
      ppq: song.ppq,
      trackIndex: all().indexOf(t),
      beats: span(),
      first,
      high,
      notes: t.notes,
      drum: t.channel === 9,
      picked: new Set(picked),
      writable: writable(),
      entry: n ? null : entry,
      step: step(),
      meter: (v) => meterAt(song, v),
    })
    const at = n ?? insertionPoint(), chosen = pickedNotes()
    write(ui.noteName, picked.length > 1 ? picked.length + '개 음' : n || entry ? pitchName(at.pitch) : 'Note')
    ui.pitch.value = at.pitch
    ui.tick.value = at.tick / song.ppq
    ui.velocity.value = at.velocity
    ui.duration.value = (n?.duration ?? step()) / song.ppq
    // Where the picked notes differ, a field is empty until a value is typed for all.
    mixed = ['duration', 'velocity'].filter((field) => chosen.some((note) => note[field] !== n[field]))
    for (const field of ['duration', 'velocity']) ui[field].placeholder = mixed.includes(field) ? '여러 값' : ''
    for (const field of mixed) ui[field].value = ''
    ui.apply.disabled = ui.delete.disabled = busy || !n || !writable()
    ui.setLength.disabled = ui.apply.disabled || chosen.every((note) => note.duration === step())
    ui.tie.disabled = ui.apply.disabled || picked.length > 1 || !tieTarget(draft, t, n)
    ui.quantize.disabled = ui.repeatNotes.disabled = ui.apply.disabled
    ui.copyNotes.disabled = busy || !n
    ui.pasteNotes.disabled = busy || !phrase || !writable()
    ui.insert.disabled = ui.rest.disabled = busy || !writable()
  }
  function drawScore() {
    if (inspecting || view !== 'score' || !score || !song) return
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
  function updateProposalPanel() {
    proposals?.update(song && !inspecting && song.kind !== 'audio' ? song : undefined,
      song && !inspecting && song.kind !== 'audio' ? track() : undefined, range, song && dirty(), busy)
  }
  function selectRange(id, start, end) {
    if (!proposals || !song || !track() || selectedTrack !== id) return
    const next = selectionSpan(song, start, end, maxTick)
    if (!next) {
      range = rangeAnchor = rangeFocus = undefined
      updateProposalPanel()
      updateArrangement()
      return
    }
    rangeAnchor = start
    rangeFocus = end
    if (range?.startTick === next.startTick && range.endTick === next.endTick) return
    range = next
    updateProposalPanel()
    updateArrangement()
  }
  function openRangeMenu(id, at) {
    if (busy || !song) return
    if (selectedTrack !== id) chooseTrack(id)
    if (!range || (at != null && (at < range.startTick || at >= range.endTick))) selectRange(id, at ?? tick, at ?? tick)
    if (range && proposals) {
      proposals.open()
      diagnostic('context_menu', 'ok', 'arrangement_selection')
    }
  }
  function chooseTrack(id) {
    if (selectedTrack !== id) {
      range = rangeAnchor = rangeFocus = undefined
      stopTake()
    }
    selectedTrack = id
    picked = []
    entry = null
    if (draft.parts.includes(track()) || song.kind !== 'gp') view = 'roll'
    const n = track()?.notes[0]
    if (track()?.channel === 9) high = 55
    else if (n) high = clamp(n.pitch + 12, 24, 127)
    render()
    drawScore()
  }
  function updateArrangement() {
    if (!song) return
    const length = Math.max(song.ppq * 16, maxTick)
    function marks(width) {
      if (song.bars?.length) {
        const labels = []
        let lastX = -Infinity
        for (const bar of song.bars) {
          const x = (bar.tick / length) * width
          if (x - lastX >= 52) {
            labels.push({ tick: bar.tick, bar: bar.index + 1 })
            lastX = x
          }
        }
        return labels
      }
      const items = [],
        minTicks = (length * 60) / Math.max(1, width)
      for (let i = 0; i < song.meters.length; i++) {
        const meter = song.meters[i],
          end = Math.min(length, song.meters[i + 1]?.tick ?? length)
        const start = meterAt(song, meter.tick)
        const stride = 2 ** Math.max(0, Math.ceil(Math.log2(minTicks / start.barTicks)))
        for (let j = 0; meter.tick + j * start.barTicks < end; j += stride)
          items.push({ tick: meter.tick + j * start.barTicks, bar: start.bar + j })
      }
      return items
    }
    arrangement.draw({
      range,
      tracks: all(),
      selected: selectedTrack,
      solo: soloed(),
      mute,
      length,
      marks,
      loop,
    })
  }
  // An edit, an undo or a save can take picked notes away.
  function keepPicked() {
    const ids = new Set(track()?.notes.map((n) => n.id))
    if (!picked.every((id) => ids.has(id))) picked = picked.filter((id) => ids.has(id))
  }
  function render() {
    const audio = song?.kind === 'audio'
    ui.document.hidden = !song || inspecting || audio
    ui.audio.hidden = !audio || inspecting
    ui.start.hidden = !!song || inspecting
    ui.inspect.hidden = !inspecting
    ui.save.disabled = !song || inspecting || busy || !dirty()
    ui.fileMenu.hidden = !song || inspecting
    selectAccess?.(inspecting || busy ? undefined : song)
    ui.warnings.hidden = inspecting || !song?.warnings?.length
    if (!song || inspecting || audio) updateProposalPanel()
    if (!song || inspecting) return
    write(ui.name, song.title)
    write(ui.saved, dirty() ? '편집 중' : '저장됨')
    ui.original.hidden = !audio && !song.source
    ui.cprShow.hidden = song.kind !== 'cubase' || !song.source
    write(ui.export, audio ? 'WAV 내보내기' : 'MIDI 내보내기')
    if (audio) {
      waveEditor.render(draft.audioEdit, busy, past.length > 0, future.length > 0)
      return
    }
    if (!track()) {
      selectedTrack = all()[0]?.id
      entry = null
    }
    keepPicked()
    write(ui.trackName, track()?.name ?? '')
    ui.trackName.style.setProperty('--track', trackColor(Math.max(0, all().indexOf(track()))))
    drawSound()
    write(ui.count, String(all().length))
    ui.rollTools.hidden = view !== 'roll'
    ui.undo.disabled = busy || !past.length
    ui.redo.disabled = busy || !future.length
    ui.scoreView.hidden = !score
    ui.scoreView.disabled = !song.tracks.some((t) => t.id === selectedTrack)
    ui.score.hidden = ui.profile.hidden = view !== 'score'
    ui.editor.hidden = view === 'score'
    ui.scoreView.setAttribute('aria-pressed', String(view === 'score'))
    ui.rollView.setAttribute('aria-pressed', String(view === 'roll'))
    // A range goes on repeating when the last note in it is taken away.
    maxTick = Math.max(song.ticks ?? 0, 4 * song.ppq, loop?.endTick ?? 0)
    for (const t of all()) for (const n of t.notes) maxTick = Math.max(maxTick, n.tick + n.duration)
    if (proposals && track() && !range) {
      rangeFocus = rangeAnchor = tick
      range = selectionSpan(song, tick, tick, maxTick)
    }
    updateProposalPanel()
    ui.seek.max = maxTick
    ui.seek.step = 1
    updateArrangement()
    drawRoll()
    updateTime(tick)
  }
  function initialDraft(s) {
    return s.kind === 'audio' ? { audioEdit: s.audio.edit } : { tracks: s.tracks, parts: identified(s.parts) }
  }
  // Notes are picked by ID, and a part can be stored without them. A note without
  // one is named by its place, so it has the same name whenever the song is read.
  const identified = (parts) => parts.map((part) => {
    if (part.notes.every((n) => n.id != null)) return part
    const taken = new Set(part.notes.map((n) => n.id))
    const named = ({ tick, pitch }) => {
      let turn = 0, id
      do id = ['at', tick, pitch, turn++].join(':')
      while (taken.has(id))
      taken.add(id)
      return id
    }
    return { ...part, notes: part.notes.map((n) => (n.id != null ? n : { ...n, id: named(n) })) }
  })
  function install(s) {
    endPreview()
    stop(false)
    waveEditor?.deactivate()
    if (song?.id !== s.id || song.revision !== s.revision) range = rangeAnchor = rangeFocus = undefined
    song = s
    inspecting = false
    baseline = initialDraft(s)
    draft = baseline
    past = []
    future = []
    refused = undefined
    picked = []
    first = 0
    high = 78
    tick = 0
    ui.library.value = s.id
    ui.warnings.open = false
    score = null
    if (s.kind === 'audio') {
      waveEditor.open(s.audio)
      render()
      return
    }
    configureRhythm()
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
    loop = null
    anchor = null
    ui.loop.setAttribute('aria-pressed', 'false')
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
    ui.warningList.replaceChildren(
      ...(s.warnings ?? []).map((warning) => {
        const item = document.createElement('li')
        item.textContent = warning
        return item
      }),
    )
    view = score ? 'score' : 'roll'
    chooseTrack(all()[0]?.id)
  }
  function viewport() {
    if (song.kind === 'audio') return waveEditor.viewport()
    return {
      selectedTrack,
      rangeAnchor, rangeFocus,
      picked,
      zoom: ui.zoom.value,
      snap: ui.snap.value, feel: ui.feel.value, entry,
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
  function restoreView(state) {
    if (song.kind === 'audio') {
      render()
      waveEditor.restore(state)
      return
    }
    if (all().some((t) => t.id === state.selectedTrack)) {
      chooseTrack(state.selectedTrack)
      if (Number.isFinite(state.rangeAnchor) && Number.isFinite(state.rangeFocus)) selectRange(selectedTrack, state.rangeAnchor, state.rangeFocus)
    }
    picked = state.picked ?? []
    ui.zoom.value = state.zoom ?? '16'
    if (state.snap) ui.snap.value = state.snap
    if (state.feel) ui.feel.value = state.feel
    configureRhythm()
    entry = state.entry ?? null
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
    setLoop(loop)
  }
  function scoreBarAt(event) {
    if (!song || busy || view !== 'score') return
    const r = ui.score.getBoundingClientRect()
    const x = event.clientX - r.left + ui.score.scrollLeft,
      y = event.clientY - r.top + ui.score.scrollTop
    const cell = [...barBoxes].find(([, b]) => x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h)
    if (!cell) return
    const occurrences = song.bars.filter((b) => b.index === cell[0])
    return occurrences.find((b) => b.tick <= tick && tick < b.end) ??
      occurrences.find((b) => b.tick >= tick) ?? occurrences[0]
  }
  if (proposals) ui.score.oncontextmenu = event => {
    const bar = scoreBarAt(event)
    if (bar) {
      event.preventDefault()
      openRangeMenu(selectedTrack, bar.tick)
    }
  }
  ui.score.onclick = event => {
    const bar = scoreBarAt(event)
    if (!bar) return
    if (proposals) selectRange(selectedTrack, event.shiftKey && anchor ? anchor.tick : bar.tick, bar.tick)
    if (event.shiftKey && anchor) {
      ui.loopA.value = Math.min(anchor.tick, bar.tick) / song.ppq
      ui.loopB.value = Math.max(anchor.end, bar.end) / song.ppq
      setLoop(bounds())
      seek(Math.min(anchor.tick, bar.tick))
    } else {
      anchor = bar
      seek(bar.tick)
    }
  }
  function discard() {
    return !song || !dirty() || window.confirm('저장하지 않은 편집을 버리고 열까요?')
  }
  function libraryStatus(text, failed = false) {
    for (const el of [ui.libraryStatus, ui.recentStatus]) {
      el.textContent = text
      el.hidden = !text
    }
    ui.retryLibrary.hidden = !failed
  }
  async function library() {
    libraryRequest?.abort()
    const request = new AbortController()
    libraryRequest = request
    libraryStatus('프로젝트 목록을 읽는 중…')
    try {
      const { projects } = await bridge.command({ op: 'list' }, request.signal)
      if (!active() || request.signal.aborted) return
      ui.library.replaceChildren(
        new Option('프로젝트 선택', ''),
        ...projects.map((p) => new Option(p.title, p.id)),
      )
      ui.recent.replaceChildren(
        ...projects.map((p) => labelButton(p.title, () => operation(() => open({ op: 'open', id: p.id })))),
      )
      libraryStatus(projects.length ? '' : '저장한 프로젝트가 없습니다.')
      if (song) ui.library.value = song.id
    } catch (error) {
      if (active() && !request.signal.aborted) libraryStatus('프로젝트 목록을 읽지 못했습니다. ' + error.message, true)
    } finally {
      if (libraryRequest === request) libraryRequest = null
    }
  }
  function cancelInitialOpen() {
    initialOpen?.abort()
    initialOpen = null
  }
  async function operation(fn, propagate = false) {
    if (busy || !active()) return
    cancelInitialOpen()
    busy = true
    ui.editor.inert = true
    ui.document.setAttribute('aria-busy', 'true')
    render()
    const id = ++owner
    const commands = [ui.create, ui.import, ui.startImport, ui.cprImport, ui.library, ui.reload, ui.export, ui.addTrack]
    for (const el of commands) el.disabled = true
    try {
      message('')
      told = false
      return await fn()
    } catch (e) {
      if (propagate) throw e
      if (active() && id === owner) {
        if (isConflict(e)) {
          told = missed = true
          // What was changed since can go together with the save that waits.
          refused &&= { draft: refused.draft }
          message('다른 곳에서 이 곡을 먼저 저장해서 하던 일을 마치지 못했습니다. 곡을 확인하고 다시 하세요.')
        } else fail(e)
      }
    } finally {
      if (active() && id === owner) {
        busy = false
        ui.editor.inert = false
        ui.document.removeAttribute('aria-busy')
        for (const el of commands) el.disabled = false
        render()
        if (missed) void catchUp()
      }
    }
  }
  // Shows what another editor saved, with the edits made here on top, and returns what
  // is new. From there, undo leads back through what this page has shown. Where the two
  // do not go together it says so and changes nothing.
  function takeIn(saved) {
    const audio = song.kind === 'audio', reimported = saved.source?.data !== song.source?.data
    const here = draft, before = baseline, theirs = initialDraft(saved)
    // What is undone on the way to a save that waits comes back with it. What was undone before that does not.
    const waited = refused?.draft
    const next = reimported ? isSameState(here, here.base ?? before) && theirs : takenIn(saved, before, here, theirs, waited)
    if (!next) {
      if (refused?.saved !== saved) refused = { saved, draft: waited ?? here }
      message(notices())
      return undefined
    }
    if (reimported) {
      const state = viewport()
      install(saved)
      restoreView(state)
      remember()
      return { reimported, changed: [] }
    }
    ;({ past, future } = stepsOnTop({ past: [...past, stepTo(here)], future }, saved, before, theirs))
    // Values that are typed and not applied yet stay in their fields.
    const shown = () => fields.map((name) => ui[name].value), typed = shown()
    if (!audio) drawRoll()
    const drawn = shown()
    refused = undefined
    song = saved
    baseline = theirs
    draft = next
    render()
    fields.forEach((name, i) => { if (typed[i] !== drawn[i]) ui[name].value = typed[i] })
    if (!audio) refreshSound()
    remember()
    return { reimported, changed: audio ? [] : changedTracks(here, next) }
  }
  const apartMessage = '다른 곳에서 이 곡을 저장했는데 여기서 고친 것과 합치지 못했습니다. 고친 것을 실행 취소하면 저장본을 불러옵니다. 남기려면 다른 이름으로 저장하세요.'
  const unreadMessage = '다른 곳에서 이 곡을 저장했는데 아직 불러오지 못했습니다.'
  const lackingMessage = '다시 실행한 편집과 합칠 수 없어, 다른 곳에서 저장한 변경을 뺐습니다. 실행 취소로 되돌릴 수 있습니다.'
  // One save can wait, or have come in, while this state leaves out another.
  const notices = (news) => [news, refused && (refused.saved ? apartMessage : unreadMessage), draft.lacking && lackingMessage].filter(Boolean).join(' ')
  function tellTaken({ reimported, changed }) {
    const names = changed.slice(0, 3).map(({ name }) => name).join(', ') + (changed.length > 3 ? ' 외 ' + (changed.length - 3) + '개' : '')
    message(notices('다른 곳에서 저장한 변경을 불러왔습니다' + (names && ': ' + names) + '.'
      + (reimported ? ' 원본 파일이 바뀌어 실행 취소 기록은 지웠습니다.' : ' 실행 취소로 되돌릴 수 있습니다.')))
  }
  // What comes in from elsewhere waits until no pointer is down: its message
  // moves the page, and would move it under a drag.
  const held = new Set()
  let handsOff
  const press = (e) => { if (e.button === 0) held.add(e.pointerId) }
  const release = (e) => {
    held.delete(e.pointerId)
    // The drag or click that ends here comes first.
    setTimeout(() => handsOff?.())
  }
  host.addEventListener('pointerdown', press, true)
  window.addEventListener('pointerup', release, true)
  window.addEventListener('pointercancel', release, true)
  // A menu of the system that opens under a press takes the release with it.
  const move = (e) => { if (!e.buttons && held.has(e.pointerId)) release(e) }
  window.addEventListener('pointermove', move, true)
  // Another editor, such as a Keeper, can save the song that is open here.
  // `told`: the page already says that the song was saved elsewhere, and what to do.
  // `refused`: the save that waits, read again when the page is opened again, and the state here when it began to.
  let looking = false, missed = false, told = false, refused, doubt
  async function catchUp() {
    missed = true
    if (looking) return
    looking = true
    while (missed && song && !busy && !inspecting && active()) {
      missed = false
      // What came while this one failed is asked all the same.
      await takeLatest().catch((e) => {
        if (!told) message(doubt = '다른 곳에서 저장한 것이 있는지 확인하지 못했습니다. ' + e.message)
      })
    }
    looking = told = false
  }
  async function takeLatest() {
    const { id, revision } = song
    let waits = refused
    // Another song, a save here or one that waits since then makes an answer old. An edit does not.
    const isOld = () => busy || inspecting || song.id !== id || song.revision !== revision || refused !== waits
    // The save that waited was taken back in the file.
    const isTakenBack = (answer) => {
      if (answer.revision !== revision) return false
      refused = undefined
      if ([apartMessage, unreadMessage].some((said) => ui.message.textContent.startsWith(said))) message(notices())
      return true
    }
    const latest = await bridge.command({ op: 'revision', id })
    if (!active()) return
    if (ui.message.textContent === doubt) message(notices())
    // The save that waits is not the last one any more, whether or not that can be read.
    if (waits && refused === waits && latest.revision !== waits.saved?.revision) refused = waits = { draft: waits.draft }
    if (isOld()) {
      missed = true
      return
    }
    if (isTakenBack(latest) || latest.revision === waits?.saved?.revision) return
    const saved = await bridge.command({ op: 'open', id })
    while (held.size) await new Promise((resolve) => { handsOff = resolve })
    if (!active()) return
    if (isOld()) {
      missed = true
      return
    }
    const taken = !isTakenBack(saved) && takeIn(saved)
    if (taken && !told) tellTaken(taken)
  }
  function remember() {
    if (!song) return
    const unsaved = dirty()
    const state = { viewport: viewport() }
    if (unsaved) Object.assign(state, { song, baseline, draft, past, future, refused: refused && { draft: refused.draft } })
    bridge.remember(song.id, state, unsaved)
  }
  async function open(command, { reload = false, signal } = {}) {
    const prior = command.op === 'open' && !reload ? bridge.recall(command.id) : null
    const result = prior?.song ?? (command.op === 'save-as' ? await saveProject(command) : await bridge.command(command, signal))
    if (!active() || signal?.aborted) return
    if (result.kind === 'audio' && !waveEditor) {
      const { audioEditor } = await import('./audio-editor.mjs')
      if (!active() || signal?.aborted) return
      waveEditor = audioEditor(ui.audio, palette, {
        error: fail,
        change: audioEdit => { if (!busy) commit({ ...draft, audioEdit }) },
        undo: () => undo(past, future),
        redo: () => undo(future, past),
        exportWave: (audioEdit, signal) => bridge.command({ op: 'export', format: 'wav', id: song.id, revision: song.revision, audioEdit }, signal),
        waveform: (range, signal) => bridge.command({ op: 'waveform', id: song.id, revision: song.revision, ...range }, signal),
      })
    }
    remember()
    install(result)
    if (prior?.draft) {
      // Older Dashboard drafts stored inserted source notes without IDs. An
      // unsaved note also needs an ID when it participates in a later source tie.
      const recover = snapshot => {
        if (![snapshot.tracks, snapshot.parts].some(items => items?.some(t => t.notes.some(n => n.id == null)))) return snapshot
        return { ...snapshot, parts: identified(snapshot.parts), tracks: snapshot.tracks.map(t => ({
          ...t, notes: t.notes.map(n => n.id != null ? n : { ...n, id: 'new:' + crypto.randomUUID(),
            port: portAt(t, n.tick) }),
        })) }
      }
      baseline = prior.baseline
      draft = recover(prior.draft)
      past = prior.past
      future = prior.future
      refused = prior.refused
    }
    if (prior) restoreView(prior.viewport)
    remember()
    if (command.op !== 'open' || reload) void library()
    // Unsaved edits are kept with the song they were made on, which can have been saved elsewhere since.
    if (prior?.song || missed) void catchUp()
  }
  ui.library.onchange = () => {
    ui.libraryMenu.open = false
    const id = ui.library.value
    if (!id) {
      ui.library.value = song?.id ?? ''
      return
    }
    void operation(() => open({ op: 'open', id }))
  }
  function newSong(title) {
    ui.libraryMenu.open = false
    return operation(() => open({ op: 'new', title: title.trim() || 'Untitled' }))
  }
  ui.newForm.onsubmit = (e) => {
    e.preventDefault()
    void newSong(ui.title.value)
  }
  ui.startForm.onsubmit = (e) => {
    e.preventDefault()
    void newSong(ui.startTitle.value)
  }
  function pickFile() {
    ui.file.click()
  }
  listen(ui.import, pickFile)
  listen(ui.startImport, pickFile)
  listen(ui.refreshLibrary, library)
  listen(ui.retryLibrary, library)
  // A CPR shown from a file can go into the library: as a new revision of the
  // Cubase project first put in under its file name, or else of the same
  // title, or as a new project. One shown from the library is already there.
  let cubaseFile = null
  async function offerLibrary(file, title) {
    cubaseFile = file
    ui.cprLibrary.hidden = ui.cprLibraryNew.hidden = true
    if (!file) return
    let projects = []
    try { ({ projects } = await bridge.command({ op: 'list' })) } catch { /* offer a new project only */ }
    if (!active() || cubaseFile !== file) return
    const cubase = projects.filter(p => p.kind === 'cubase')
    file.target = cubase.find(p => p.sourceName === file.name) ?? cubase.find(p => p.title === title) ?? null
    ui.cprLibrary.textContent = file.target ? `'${file.target.title}' 의 새 revision 으로 넣기` : '라이브러리에 넣기'
    ui.cprLibrary.hidden = false
    ui.cprLibraryNew.hidden = !file.target
  }
  async function putInLibrary(asNew) {
    const file = cubaseFile, data = bridge.encode(file.bytes)
    if (asNew || !file.target) return open({ op: 'import', name: file.name, data })
    // A new revision replaces the open draft, so unsaved edits are saved first.
    if ((song?.id === file.target.id && dirty()) || bridge.recall(file.target.id)?.draft) {
      throw new Error(`'${file.target.title}' 에 저장하지 않은 편집이 있습니다. 저장하거나 되돌린 뒤 다시 넣으세요.`)
    }
    const { revision } = await bridge.command({ op: 'open', id: file.target.id })
    return open({ op: 'reimport', id: file.target.id, revision, name: file.name, data })
  }
  listen(ui.cprLibrary, () => operation(async () => { await putInLibrary(false); inspecting = false; render(); drawScore() }))
  listen(ui.cprLibraryNew, () => operation(async () => { await putInLibrary(true); inspecting = false; render(); drawScore() }))
  listen(ui.cprShow, () => operation(async () => {
    const [parser, view] = await Promise.all([import('./cubase-project.mjs'), import('./cubase-arrange.mjs')])
    const bytes = Uint8Array.from(atob(song.source.data), c => c.charCodeAt(0))
    if (active()) showCubase(parser.inspectCubaseProject(bytes, song.source.name), view, null, song.kind === 'cubase' ? keptWaves(song.id) : null)
  }))
  // A library Cubase project's waveform summaries, which the host makes from
  // the audio files its clips name.
  const keptWaves = id => ({
    load: async ({ folder, file }) => {
      const { status, data } = await bridge.command({ op: 'waves', id, folder, file })
      return { status, ...(data ? { data: Uint8Array.from(atob(data), c => c.charCodeAt(0)) } : {}) }
    },
    keep: ({ folder, file }, bytes) => bridge.command({ op: 'put_waves', id, folder, file, data: bridge.encode(bytes) }),
  })
  function showCubase(doc, view, file, kept = null) {
    void offerLibrary(file, doc.name.replace(/\.cpr$/i, ''))
    endPreview()
    stop(false)
    waveEditor?.deactivate()
    inspecting = true
    ui.cprTitle.textContent = doc.name
    const fileSize = new Intl.NumberFormat(undefined, {
      style: 'unit',
      unit: 'kilobyte',
      maximumFractionDigits: 1,
    }).format(doc.byteLength / 1000)
    ui.cprInfo.textContent = [doc.application ?? 'Cubase', doc.applicationVersion, 'CPR', fileSize]
      .filter(Boolean)
      .join(' · ')
    const sections = doc.sections.length ? doc.sections : ['확인된 섹션 없음']
    ui.cprSections.replaceChildren(...sections.map((text) => {
      const li = document.createElement('li')
      li.textContent = text
      return li
    }))
    ui.cprCoverage.textContent = !doc.trackListComplete
      ? '일부 중첩 트랙의 구조를 읽지 못해 확인된 트랙만 표시합니다.'
      : !doc.timelineComplete ? '일부 이벤트(코드 트랙 등)를 읽지 못해 읽은 이벤트만 그립니다.' : ''
    ui.cprCoverage.hidden = !ui.cprCoverage.textContent
    render()
    cubaseView ??= view.arrangeView(ui.cprArrange, palette)
    cubaseView.show(doc, kept)
  }
  listen(ui.cprReturn, () => {
    inspecting = false
    render()
    drawScore()
    if (missed) void catchUp()
  })
  listen(ui.cprImport, pickFile)
  ui.file.onchange = () => {
    const file = ui.file.files[0]
    ui.file.value = ''
    if (!file) return
    void operation(async () => {
      if (file.name.toLowerCase().endsWith('.cpr')) {
        let parser, doc, view, bytes
        try {
          ;[parser, view] = await Promise.all([import('./cubase-project.mjs'), import('./cubase-arrange.mjs')])
          bytes = new Uint8Array(await file.arrayBuffer())
          doc = parser.inspectCubaseProject(bytes, file.name)
        } catch (error) {
          const reason = parser && error instanceof parser.CubaseProjectError ? error.code : 'read_failed'
          diagnostic('cpr_open', 'error', reason)
          throw error
        }
        if (active()) {
          showCubase(doc, view, { name: file.name, bytes })
          diagnostic('cpr_open', ...parser.openedOutcome(doc))
        }
      } else {
        try {
          const bytes = new Uint8Array(await file.arrayBuffer())
          await open({ op: 'import', name: file.name, data: bridge.encode(bytes) })
        } catch (error) {
          if (error.status === 413 && /\.wave?$/i.test(file.name))
            throw new Error('WAV가 서버 업로드 한도를 넘었습니다. TUI의 /music에서 WAV를 연 뒤 이 라이브러리에서 다시 여세요.')
          throw error
        }
      }
    })
  }
  listen(ui.reload, () => {
    if (discard()) return operation(() => open({ op: 'open', id: song.id }, { reload: true }))
  })
  listen(ui.save, () =>
    operation(async () => {
      let result
      try {
        result = await saveProject({ op: 'save', ...body() })
      } catch (error) {
        if (!isConflict(error)) throw error
        const saved = await bridge.command({ op: 'open', id: song.id }).catch(() => { throw error })
        // The other save was taken back since. The page can try again.
        if (saved.revision === song.revision) throw error
        const here = draft, taken = active() && takeIn(saved)
        if (!taken) return
        if (dirty()) message(notices('다른 곳에서 먼저 저장했습니다. 그 위에 여기서 고친 것을 얹었으니 확인하고 다시 저장하세요.'))
        // After a save whose answer was lost, the song holds what was here, and perhaps more.
        else if (!taken.reimported && isSameState(here, draft)) message('저장했습니다.')
        else tellTaken(taken)
        return
      }
      if (active()) {
        // Saving commits this document without unloading the score or transport,
        // and leaves the way back and forth.
        const before = baseline, here = draft
        song = result
        baseline = initialDraft(result)
        draft = baseline
        refused = undefined
        ;({ past, future } = stepsAfterSave({ past, future }, song, before, baseline, here))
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
      const audio = song.kind === 'audio'
      const f = await bridge.command({ op: 'export', format: audio ? 'wav' : 'midi', ...body() })
      if (active()) download(f, audio ? 'audio/wav' : 'audio/midi')
    }),
  )
  listen(ui.original, () => {
    if (song.kind !== 'audio') return download(song.source, 'application/octet-stream')
    return operation(async () => {
      const original = await bridge.command({ op: 'export', id: song.id, revision: song.revision, format: 'original' })
      if (active()) download(original, 'audio/wav')
    })
  })
  listen(ui.play, play)
  listen(ui.stop, () => stop())
  ui.seek.oninput = () => seek(Number(ui.seek.value))
  listen(ui.loop, () => setLoop(loop ? null : bounds()))
  ui.speed.onchange = () => control('speed')
  for (const name of ['metronome', 'countIn']) {
    listen(ui[name], () => {
      ui[name].setAttribute('aria-pressed', String(!isOn(ui[name])))
      control(name)
    })
  }
  for (const el of [ui.loopA, ui.loopB])
    el.onchange = () => {
      if (!loop) return
      try {
        setLoop(bounds())
      } catch (e) {
        setLoop(null)
        fail(e)
      }
    }
  listen(ui.addTrack, () => {
    ui.addMenu.open = false
    const instruments = {
      bass: ['Bass', 33],
      drums: ['Drums', 0],
      piano: ['Piano', 0],
      guitar: ['Guitar', 29],
    }
    const kind = ui.instrument.value,
      [name, program] = instruments[kind]
    const part = { id: crypto.randomUUID(), name, ...newPartSound(draft, kind === 'drums', program), notes: [] }
    if (lacksChannel(song, draft.parts, part))
      throw new Error(kind === 'drums' ? '이 파일에는 드럼 파트가 이미 있습니다. 그 파트에 음을 넣으세요.' : '새 파트에 쓸 MIDI 채널이 없습니다.')
    mutate((next) => {
      next.parts.push(part)
    })
    view = 'roll'
    chooseTrack(part.id)
  })
  ui.program.onchange = () => setSound('program', ui.program.value === '' ? undefined : Number(ui.program.value))
  for (const field of ['level', 'pan']) {
    ui[field].oninput = drawSoundText
    ui[field].onchange = () => setSound(field, Number(ui[field].value))
  }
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
    first = Math.max(0, first - song.ppq * span())
    drawRoll()
  })
  listen(ui.next, () => {
    first += song.ppq * span()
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
  ui.snap.onchange = ui.feel.onchange = () => {
    configureRhythm()
    drawRoll()
  }
  ui.zoom.onchange = () => {
    first = Math.floor(tick / (song.ppq * span())) * song.ppq * span()
    drawRoll()
  }
  listen(ui.insert, () => addNote(values(), true))
  listen(ui.rest, enterRest)
  listen(ui.tie, tieNotes)
  listen(ui.setLength, () => changeNotes((n) => ({ ...n, duration: step() })))
  listen(ui.quantize, quantizeNotes)
  listen(ui.apply, applyValues)
  listen(ui.delete, removeNotes)
  listen(ui.copyNotes, copyNotes)
  listen(ui.pasteNotes, pasteNotes)
  listen(ui.repeatNotes, repeatNotes)
  function undo(from, to) {
    if (!busy && from.length) {
      stopTake()
      to.push(stepTo(draft))
      draft = from.pop()()
      render()
      // A save that waits comes in once the edit that it did not go together with is undone.
      const taken = refused?.saved && takeIn(refused.saved)
      if (taken) return tellTaken(taken)
      if (refused && !refused.saved) void catchUp()
      if (song.kind !== 'audio') refreshSound()
      const said = notices()
      if (said || ui.message.textContent.endsWith(lackingMessage)) message(said)
    }
  }
  listen(ui.undo, () => undo(past, future))
  listen(ui.redo, () => undo(future, past))
  host.onkeydown = (e) => {
    // Fields that take text keep these keys for it. A slider does not.
    if (!song || inspecting || e.target.matches('textarea, input:not([type=range])')) return
    if (e.code === 'Space' && !/BUTTON|SELECT/.test(e.target.tagName)) {
      e.preventDefault()
      if (song.kind === 'audio') waveEditor.toggle()
      else void play().catch(fail)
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
  function repaintTheme() {
    if (!active()) return
    colors = studioPalette(host)
    arrangement.repaint()
    roll.repaint()
    waveEditor?.repaint()
    cubaseView?.repaint()
    drawScore()
  }
  // Applying unrelated Dashboard preferences can reassign the same theme attributes.
  const theme = new MutationObserver(changes => {
    if (changes.some(change => change.oldValue !== change.target.getAttribute(change.attributeName))) repaintTheme()
  })
  theme.observe(document.documentElement, {
    attributeOldValue: true, attributeFilter: ['data-theme', 'data-theme-preset', 'data-accent', 'data-contrast'],
  })
  const contrast = window.matchMedia?.('(prefers-contrast: more)')
  contrast?.addEventListener('change', repaintTheme)
  render()
  void library()
  const unfollow = bridge.follow?.(() => void catchUp())
  const project = bridge.project ?? bridge.lastProject
  if (project) {
    const request = new AbortController()
    initialOpen = request
    void open({ op: 'open', id: project }, { signal: request.signal })
      .catch(error => { if (active() && !request.signal.aborted) fail(error) })
      .finally(() => { if (initialOpen === request) initialOpen = null })
  }
  return () => {
    remember()
    disposed = true
    unfollow?.()
    host.removeEventListener('pointerdown', press, true)
    window.removeEventListener('pointerup', release, true)
    window.removeEventListener('pointercancel', release, true)
    window.removeEventListener('pointermove', move, true)
    cancelInitialOpen()
    libraryRequest?.abort()
    selectAccess?.(undefined)
    proposals?.close()
    owner++
    resize.disconnect()
    theme.disconnect()
    contrast?.removeEventListener('change', repaintTheme)
    arrangement.close()
    stopObservingGestures()
    window.removeEventListener('beforeunload', beforeUnload)
    endPreview()
    stop(false)
    waveEditor?.close()
    cubaseView?.close()
    roll.close()
    host.onkeydown = null
    host.replaceChildren()
  }
}
