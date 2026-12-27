import { openGpArchive } from './gp-archive.mjs'
import { openGpPrint } from './gp-print.mjs'
import { downloadBlob } from './score-download.mjs'
import { openWaveExport } from './wave-export.mjs'
import { exportAsciiTab } from './ascii-tab.mjs'
import { beatCount, playedSelection, selectedBars, writtenTools } from './gp-selection.mjs'
import { exportMusicXml } from './musicxml-export.mjs'
import { gpInspector, inspectorTabs } from './gp-inspector.mjs'
import { previewSurface, writtenPosition } from './gp-preview.mjs'
import { noteAt } from './gp-pitches.mjs'
import { plainly } from './note-midi.mjs'

function shell(host) {
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-gp-editor'
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  dialog.setAttribute('aria-label', 'GP 기보 편집')
  dialog.innerHTML = `
    <header>
      <strong>GP 기보</strong><h3 data-gp="title"></h3><small data-gp="dirty"></small>
      <div class="ms-gp-actions">
      <button data-gp="undo" title="실행 취소" aria-label="실행 취소">↶</button>
      <button data-gp="redo" title="다시 실행" aria-label="다시 실행">↷</button>
      <button data-gp="play">처음부터 재생</button><button data-gp="repeat">마디 반복</button>
      <button data-gp="print" aria-haspopup="dialog">기보 인쇄</button>
      <select data-gp="format" aria-label="내려받을 파일 형식">
        <option value="gp">Guitar Pro</option><option value="mid">MIDI</option><option value="atex">AlphaTex</option>
        <option value="musicxml">MusicXML</option><option value="mxl">압축 MusicXML</option>
        <option value="txt">텍스트 TAB</option></select>
      <button data-gp="download">내려받기</button>
      </div>
      <button data-gp="save" class="ms-primary">사본 저장</button>
      <button data-gp="close">닫기</button>
    </header>
    <div class="ms-gp-location">
      <select data-gp="track" aria-label="트랙"></select><select data-gp="staff" aria-label="보표"></select>
      <button data-gp="before" aria-label="앞 마디">‹</button>
      <label>마디<input data-gp="bar" type="number" min="1"></label><span data-gp="length"></span>
      <button data-gp="after" aria-label="다음 마디">›</button>
      <button data-gp="span" aria-label="마디 구간 편집"></button>
      <label>성부<select data-gp="voice"></select></label><label>박<select data-gp="beat"></select></label>
      <button data-gp="meter" aria-label="성부의 박자 확인"></button>
      <label>음표<select data-gp="note"></select></label>
      <select data-gp="profile" aria-label="표기"><option value="score-tab">오선보 + TAB</option>
        <option value="score">오선보</option><option value="tab">TAB</option></select>
    </div>
    <div class="ms-gp-main">
      <div class="ms-score" data-gp="paper" tabindex="0" role="region" aria-label="편집 중인 GP 악보"></div>
      <aside><nav data-gp="tabs" aria-label="기보 도구"></nav><section data-gp="tools"></section></aside>
    </div>
    <footer><span data-gp="message" role="status"></span><span data-gp="caution"></span></footer>`
  host.append(dialog)
  return { dialog, ui: Object.fromEntries(Array.from(dialog.querySelectorAll('[data-gp]'), el => [el.dataset.gp, el])) }
}

const bounded = (i, items) => Number.isInteger(i) ? Math.max(0, Math.min(i, items.length - 1)) : 0
function options(select, values, selected) {
  const rows = values.map((name, i) => {
    const option = document.createElement('option')
    option.value = String(i)
    option.textContent = name
    return option
  })
  select.replaceChildren(...rows)
  select.value = String(selected)
  select.disabled = !rows.length
}

function locate(ui, score, request) {
  const track = bounded(request.track, score.tracks), part = score.tracks[track]
  const staff = bounded(request.staff, part.staves), stave = part.staves[staff]
  const bar = bounded(request.bar, stave.bars), measure = stave.bars[bar]
  const voice = bounded(request.voice, measure.voices)
  const beats = measure.voices[voice]?.beats ?? []
  const beat = bounded(request.beat, beats), heads = beats[beat]?.notes ?? []
  const note = request.note === -1 && heads.length ? -1 : bounded(request.note, heads)
  options(ui.track, score.tracks.map((t, i) => (i + 1) + ' · ' + t.name), track)
  options(ui.staff, part.staves.map((_, i) => '보표 ' + (i + 1)), staff)
  ui.staff.hidden = part.staves.length === 1
  options(ui.voice, measure.voices.map((_, i) => String(i + 1)), voice)
  options(ui.beat, beats.map((b, i) => (i + 1) + (b.isRest ? ' · 쉼' : '')), beat)
  options(ui.note, heads.map(n => n.isStringed
    ? (stave.tuning.length + 1 - n.string) + '번 줄 · ' + n.fret + '프렛'
    : 'MIDI ' + n.realValue), note)
  ui.bar.value = String(bar + 1)
  ui.bar.max = String(stave.bars.length)
  ui.length.textContent = '/ ' + stave.bars.length
  ui.before.disabled = !bar
  ui.after.disabled = bar + 1 >= stave.bars.length
  return { track, staff, bar, voice, beat, note }
}

export function showGpEditor(host, { bridge, zip, bytes, title, profile, position, sourceOnly, saved, closed }) {
  const engine = bridge.notationEngine
  const archive = openGpArchive(bytes, { engine, zip })
  const { ui, dialog } = shell(host)
  let pos, page = 'effects', player, printing, waveExport, playing = null, pending = false, disposed = false
  if (bridge.renderWave) {
    const item = document.createElement('option')
    item.value = 'wav'
    item.textContent = 'WAV 오디오'
    ui.format.append(item)
  }
  const active = () => !disposed && !bridge.signal.aborted
  const report = (text, error = false) => {
    if (!active()) return
    ui.message.textContent = text
    ui.message.classList.toggle('is-error', error)
  }
  const surface = previewSurface(ui.paper, bridge.drawScore, select)
  const positions = new Map()
  const selection = writtenTools({ archive, position: () => pos, select, report, fail, apply, refresh: inspect })
  const spanLabel = () => {
    const { first, last } = selectedBars(pos)
    return (first === last ? String(first + 1) : (first + 1) + '–' + (last + 1)) + '마디'
  }
  const stop = () => {
    player?.stop()
    playing = null
    surface.play(undefined)
    ui.play.textContent = '처음부터 재생'
    ui.repeat.textContent = pos && pos.anchor !== pos.bar ? '구간 반복' : '마디 반복'
  }
  function fail(error) {
    if (!active()) return
    stop()
    report(error.message, true)
  }
  function writtenRange({ bars }) {
    return playedSelection(selectedBars(pos), bars)
  }
  function playback(repeat) {
    if (pending) return
    const toggling = playing && playing.repeat === repeat
    stop()
    if (toggling) return
    try {
      const performance = archive.performance({ listen: true })
      const range = repeat ? writtenRange(performance) : null
      player ??= bridge.createPlayer({
        began() {}, loading() {}, ended: stop, failed: fail,
        place(tick) {
          if (active() && playing) surface.play(playing.bars.findLast(b => b.tick <= tick)?.index)
        },
      })
      playing = { repeat, bars: performance.bars }
      player.play(() => performance.bytes, { ...plainly, repeat: range }, range?.startTick ?? 0)
      const control = repeat ? ui.repeat : ui.play
      control.textContent = '정지'
    } catch (error) { fail(error) }
  }
  function refresh() {
    ui.title.textContent = archive.current.score.title || title
    ui.dirty.textContent = archive.dirty ? '편집 중' : ''
    ui.undo.disabled = !archive.canUndo || pending
    ui.redo.disabled = !archive.canRedo || pending
    ui.save.disabled = ui.download.disabled = ui.print.disabled = ui.close.disabled = pending
    ui.tools.inert = pending
  }
  function inspect() {
    for (const node of ui.tabs.children) node.setAttribute('aria-pressed', String(node.dataset.panel === page))
    ui.span.setAttribute('aria-pressed', String(pos.bar !== pos.anchor))
    ui.span.textContent = pos.bar === pos.anchor ? '구간 선택' : spanLabel()
    if (!playing?.repeat) ui.repeat.textContent = pos.bar !== pos.anchor ? '구간 반복' : '마디 반복'
    beatCount(ui.meter, archive.current.score, pos)
    if (page === 'range') return selection.draw(ui.tools)
    gpInspector(ui.tools, page, archive.current, pos, apply, { engine, zip })
  }
  function select(change = {}, redraw = false) {
    if (pending) return
    const { score } = archive.current
    const previous = pos
    pos = locate(ui, score, { ...pos, ...change })
    pos.anchor = bounded(change.anchor ?? (change.bar === undefined ? previous?.anchor : pos.bar) ?? pos.bar, score.masterBars)
    if (playing?.repeat && (pos.bar !== previous.bar || pos.anchor !== previous.anchor)) stop()
    if (change.anchor !== undefined && pos.anchor !== pos.bar && !redraw) page = 'range'
    if (redraw || pos.track !== previous?.track) surface.paint(score, pos, ui.profile.value)
    surface.highlight(pos, true)
    refresh()
    inspect()
  }
  function apply(change, move = {}) {
    if (pending) return false
    try {
      stop()
      positions.set(archive.current.id, pos)
      archive.edit(change)
      report('기보에 반영했습니다.')
      select(move, true)
      return true
    } catch (error) { fail(error); inspect(); return false }
  }
  function history(step) {
    if (pending) return
    try {
      stop()
      positions.set(archive.current.id, pos)
      archive[step]()
      select(positions.get(archive.current.id) ?? {}, true)
      report(step === 'undo' ? '실행을 취소했습니다.' : '다시 실행했습니다.')
    } catch (error) { fail(error) }
  }
  const name = () => (archive.current.score.title.trim() || title || 'Score').replace(/[\\/]/gu, '-')
  async function save() {
    if (pending) return
    pending = true
    refresh()
    report('새 프로젝트에 저장하고 있습니다.')
    try {
      const current = archive.current
      const result = await bridge.command({ op: 'import', gpCopy: true, name: name() + '.gp', data: bridge.encode(current.bytes) })
      if (!active()) return
      archive.saved(current.id)
      report('프로젝트 목록에 “' + result.title + '” 사본을 저장했습니다.')
      saved(result)
    } catch (error) { fail(error) }
    finally { pending = false; if (active()) refresh() }
  }
  function download() {
    if (waveExport || pending) return
    try {
      const extension = ui.format.value, current = archive.current
      let file
      switch (extension) {
        case 'wav':
          stop()
          waveExport = openWaveExport(host, {
            bridge, title: name(),
            tracks: current.score.tracks.map(({ name }, id) => ({ name, id })),
            ranges: [{ label: spanLabel() + ' · 첫 연주', ticks: writtenRange }],
            performance: part => archive.performance({ listen: true, part }),
            closed() { waveExport = null; if (active()) ui.download.focus() },
          })
          return
        case 'gp': file = current.bytes; break
        case 'txt': {
          const { text, warnings } = exportAsciiTab(current.score, { track: pos.track })
          if (!window.confirm([...warnings, '텍스트 TAB을 내려받을까요?'].join('\n'))) return
          downloadBlob(new Blob([text], { type: 'text/plain;charset=utf-8' }), name() + '-' + (pos.track + 1) + '.txt')
          report('선택한 트랙을 텍스트 TAB으로 내보냈습니다.')
          return
        }
        case 'mid': file = archive.performance().bytes; break
        case 'atex': file = new engine.exporter.AlphaTexExporter().export(current.score, new engine.Settings()); break
        case 'musicxml':
        case 'mxl': file = exportMusicXml(current.score, { engine, zip, compressed: extension === 'mxl' }); break
        default: throw new Error('저장할 파일 형식을 고르세요.')
      }
      downloadBlob(new Blob([file], { type: 'application/octet-stream' }), name() + '.' + extension)
    } catch (error) { fail(error) }
  }
  function dispose() {
    if (disposed) return
    disposed = true
    dialog.onclose = null
    waveExport?.destroy()
    printing?.destroy()
    surface.destroy()
    player?.close()
    dialog.remove()
    closed()
  }
  function leave() {
    if (pending || archive.dirty && !window.confirm('저장하지 않은 GP 기보 편집을 닫을까요?')) return
    dispose()
  }
  for (const [key, title] of Object.entries({ ...inspectorTabs, range: '구간' })) {
    const button = document.createElement('button')
    button.dataset.panel = key
    button.textContent = title
    button.onclick = () => { page = key; inspect(); ui.tools.scrollTop = 0 }
    ui.tabs.append(button)
  }
  for (const [i, key] of ['track', 'staff', 'bar', 'voice', 'beat', 'note'].entries()) {
    ui[key].onchange = () => {
      const next = { [key]: Number(ui[key].value) - Number(key === 'bar') }
      for (const rest of ['track','staff','bar','voice','beat','note'].slice(i + 1)) if (rest !== 'bar') next[rest] = 0
      select(next)
    }
  }
  ui.profile.value = ['score', 'tab'].includes(profile) ? profile : 'score-tab'
  ui.profile.onchange = () => select({}, true)
  ui.before.onclick = e => select({ bar: pos.bar - 1, beat: 0, note: 0, anchor: e.shiftKey ? pos.anchor : undefined })
  ui.after.onclick = e => select({ bar: pos.bar + 1, beat: 0, note: 0, anchor: e.shiftKey ? pos.anchor : undefined })
  ui.span.onclick = ui.meter.onclick = () => { page = 'range'; ui.tools.scrollTop = 0; inspect() }
  ui.play.onclick = () => playback(false)
  ui.repeat.onclick = () => playback(true)
  ui.undo.onclick = () => history('undo')
  ui.redo.onclick = () => history('redo')
  ui.save.onclick = save
  ui.print.onclick = () => {
    if (pending || printing) return
    stop()
    try {
      printing = openGpPrint(host, {
        bridge, score: archive.current.score, track: pos.track, profile: ui.profile.value, title: name(),
        selection: pos.bar === pos.anchor ? null : selectedBars(pos),
        closed() { printing = null; if (active()) ui.print.focus() },
      })
    } catch (error) { fail(error) }
  }
  ui.download.onclick = download
  ui.format.onchange = () => {
    if (ui.format.value === 'txt') report('선택한 트랙 한 개를 줄과 프렛, 음가가 있는 텍스트로 저장합니다.')
    else if (['musicxml', 'mxl'].includes(ui.format.value))
      report('MusicXML에는 일부 주법, 음색과 조판 설정이 빠집니다. 원래 기보는 GP 사본에 보관하세요.')
    else report('')
  }
  ui.close.onclick = leave
  dialog.oncancel = event => { event.preventDefault(); leave() }
  dialog.onclose = dispose
  dialog.onkeydown = event => {
    event.stopPropagation()
    if (pending || event.isComposing) return
    const key = event.key.toLowerCase()
    if (key === 'p' && (event.metaKey || event.ctrlKey)) {
      event.preventDefault()
      ui.print.click()
      return
    }
    if (key === 's' && (event.metaKey || event.ctrlKey)) {
      event.preventDefault()
      void save()
      return
    }
    if (event.target.closest('input,textarea,select')) return
    if (event.target === ui.paper && (event.metaKey || event.ctrlKey) && !event.altKey) {
      const action = { c: 'copyBars', x: 'cutBars', v: 'pasteBars', d: 'doubleBars' }[key]
      if (action || key === 'a') {
        event.preventDefault()
        if (event.repeat) return
        if (key === 'a') select({ anchor: 0, bar: archive.current.score.masterBars.length - 1, beat: 0, note: 0 })
        else selection.command(action)
        return
      }
    }
    if ((event.metaKey || event.ctrlKey) && key === 'z') {
      event.preventDefault()
      history(event.shiftKey ? 'redo' : 'undo')
    } else if (event.target === ui.paper && ['ArrowLeft', 'ArrowRight'].includes(event.key)) {
      event.preventDefault()
      const delta = event.key === 'ArrowRight' ? 1 : -1
      if (event.shiftKey) {
        select({ anchor: pos.anchor, bar: pos.bar + delta, beat: 0, note: 0 })
        return
      }
      const beat = noteAt(archive.current.score, pos)?.beat ??
        archive.current.score.tracks[pos.track].staves[pos.staff].bars[pos.bar].voices[pos.voice]?.beats[pos.beat]
      const other = delta > 0 ? beat?.nextBeat : beat?.previousBeat
      if (other) select({ bar: other.voice.bar.index, voice: other.voice.index, beat: other.index, note: 0 })
    } else if (event.code === 'Space' && !event.target.closest('button')) {
      event.preventDefault()
      if (!event.repeat) playback(false)
    }
  }
  try {
    dialog.showModal()
    select(writtenPosition(archive.current.score, position), true)
    ui.caution.textContent = [archive.converted && '기존 형식을 GP로 옮겼습니다. 원본의 세부 표기를 확인하세요.',
      sourceOnly && '원본 기보만 편집합니다. Studio에서 추가한 파트와 믹스는 기존 프로젝트에 남습니다.'].filter(Boolean).join(' ')
    report('악보에서 마디나 음표를 골라 편집하세요.')
  } catch (error) { dispose(); throw error }
  return { destroy: dispose, repaint: surface.repaint, dirty: () => archive.dirty || pending }
}
