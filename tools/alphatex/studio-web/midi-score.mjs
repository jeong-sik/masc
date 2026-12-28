import { exportMidiSource } from '../midi-source.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { writeGpScore } from '../studio-gp-writer.mjs'
import { compositionAudition } from './composition-audition.mjs'
import { drawWrittenScore } from './gp-preview.mjs'
import { choice, scoreControls } from './midi-score-controls.mjs'
import { midiScoreLayout } from './midi-score-layout.mjs'
import { midiScoreFile, playInput } from './midi-score-source.mjs'
import { transcribeMidi } from './midi-transcription.mjs'
import { downloadBlob } from './score-download.mjs'
import { watchScoreWidth } from './score-width.mjs'

function changesText(source, { song, changes }, id) {
  const track = song.tracks.find(t => t.id === id)
  const pitches = new Map(track.notes.map(note => [note.id, note.pitch]))
  const rows = changes.filter(note => note.track === id)
  if (!rows.length) return '이 트랙의 시작과 길이는 모두 같습니다.'
  return ['음높이 · 시작 + 길이 (틱) · 원본 ' + source.ppq + ' PPQ → 악보 ' + song.ppq + ' PPQ',
    ...rows.map(row => 'MIDI ' + pitches.get(row.id) + ' · ' + row.from + ' + ' + row.duration +
      ' → ' + row.to + ' + ' + row.length)].join('\n')
}

export function openMidiScore(host, { bridge, zip, current, edit, closed }) {
  const { ui, dialog } = midiScoreLayout(host)
  const view = host.ownerDocument.defaultView, engine = bridge.notationEngine
  let disposed = false, revision = 0, pending, width
  let source, controls, preview
  const active = () => !disposed && !bridge.signal.aborted

  function status(message, error = false) {
    ui.status.setAttribute('role', error ? 'alert' : 'status')
    ui.status.textContent = message
  }

  const player = compositionAudition(bridge, {
    pause() { player.stop() },
    status(message) {
      ui.stop.disabled = !message
      ui.playing.textContent = message
    },
    failed(error) {
      if (active()) ui.playing.textContent = error.message
    },
  })

  function invalidate() {
    revision++
    if (pending !== undefined) view.cancelAnimationFrame(pending)
    pending = preview = undefined
    player.stop()
    ui.playing.textContent = ''
    ui.stop.disabled = ui.edit.disabled = ui.download.disabled = ui.converted.disabled = ui.original.disabled = true
    ui.target.textContent = ui.changed.textContent = ''
    ui.differences.hidden = true
    ui.recovery.hidden = true
    ui.reason.open = false
    ui.cause.textContent = ''
    ui.paper.hidden = false
    ui.paper.replaceChildren()
    ui.paper.scrollTop = ui.paper.scrollLeft = 0
    showScoreOnly(false)
    ui.focus.disabled = true
  }
  function showScoreOnly(on) {
    ui.focus.setAttribute('aria-pressed', String(on))
    ui.settings.hidden = !source || on
  }
  ui.focus.onclick = () => {
    if (preview) showScoreOnly(!ui.settings.hidden)
  }
  function failure(error) {
    invalidate()
    status(error.message, true)
  }
  function offerRecovery(error) {
    ui.rebuild.hidden = !controls?.target()
    ui.reason.hidden = !error
    ui.cause.textContent = error?.message ?? ''
    ui.recovery.hidden = ui.rebuild.hidden && ui.reason.hidden
    ui.paper.hidden = !ui.recovery.hidden
  }
  function inputFailure(error, message) {
    invalidate()
    offerRecovery(error)
    status(message + (source ? ' 기존 트랙과 설정은 그대로입니다.' : ''), true)
  }
  ui.rebuild.onclick = () => {
    convert()
    ui.paper.focus({ preventScroll: true })
  }
  // Replacing the SVG can briefly empty the scrollport and clamp its offset
  // to zero. Read the visitor's position while the previous score still exists.
  function followsOpening() {
    const { paper } = ui
    const limit = Math.max(0, paper.scrollHeight - paper.clientHeight)
    return !preview.first || paper.scrollTop === Math.min(preview.opening, limit)
  }
  function showFirstMeasure() {
    const { paper } = ui
    const box = preview.first
    if (!box || !paper.clientHeight) return
    const fits = box.y + box.h <= paper.clientHeight
    paper.scrollTop = fits ? 0 : Math.max(0, box.y - Math.max(0, (paper.clientHeight - box.h) / 2))
    preview.opening = paper.scrollTop
  }
  function draw() {
    if (!active() || !preview) return
    const { score, index } = preview
    const staff = score.tracks[index].staves[0]
    preview.profile = staff.isStringed && staff.showTablature && !staff.isPercussion ? ui.profile.value : 'score'
    const follow = followsOpening()
    const { scrollTop, scrollLeft } = ui.paper
    width = ui.paper.clientWidth
    const bars = drawWrittenScore(ui.paper, bridge.drawScore, score, index, preview.profile)
    preview.first = bars.get(0)
    if (follow) showFirstMeasure()
    else ui.paper.scrollTop = scrollTop
    ui.paper.scrollLeft = scrollLeft
  }
  function convert() {
    invalidate()
    if (!source || !controls) return
    const target = controls.target()
    if (!target) return status('악보로 옮길 트랙을 선택하세요.')
    const stamp = revision
    status('악보를 만들고 다시 열어 확인하고 있습니다.')
    pending = view.requestAnimationFrame(() => {
      if (!active() || stamp !== revision) return
      pending = undefined
      try {
        const plan = controls.plan()
        const result = transcribeMidi(source, plan)
        const { bytes, score } = writeGpScore({ engine, zip }, result.song)
        const index = result.song.tracks.findIndex(t => t.id === target.id)
        if (index < 0) throw new Error('미리 볼 악기를 선택하세요.')
        preview = { ...result, bytes, score, index, id: target.id, plan, opening: 0 }
        ui.target.textContent = (index + 1) + ' · ' + score.tracks[index].name
        const total = result.song.tracks.reduce((n, track) => n + track.notes.length, 0)
        ui.summary.textContent = '움직이거나 길이가 바뀐 음 ' + result.changes.length + '개 · 현재 트랙 비교'
        ui.differences.hidden = !result.changes.length
        if (result.changes.length) ui.changed.textContent = changesText(source, result, target.id)
        const tempos = result.tempoChanges ? ' · 템포 위치 반올림 ' + result.tempoChanges + '곳' : ''
        status(score.tracks.length + '트랙 · ' + score.masterBars.length + '마디 · 음 ' + total + '개' + tempos)
        draw()
        ui.focus.disabled = ui.edit.disabled = ui.download.disabled = false
        ui.original.disabled = ui.converted.disabled = !result.song.tracks[index].notes.length
      } catch (error) { failure(error) }
    })
  }
  function load(song, frameClock) {
    // Reading the track settings can still fail after the file was decoded.
    const nextControls = scoreControls(ui, song, convert)
    source = song
    controls = nextControls
    ui.title.textContent = song.title
    const timing = frameClock ? ' · 프레임 시각을 일정한 박으로 변환' : ''
    ui.info.textContent = '4분음표당 ' + song.ppq + '틱' + timing
    ui.settings.hidden = false
    controls.update()
  }
  // Decode before replacing the controls. The file picker cannot restore
  // the previous local file, and the controls own its track choices.
  function replaceInput(file) {
    const choose = file && file.patterns.length > 1
    if (!choose) load(file ? file.read(0) : current(), file?.frameClock)
    ui.pattern.onchange = null
    ui.pattern.parentElement.hidden = !choose
    ui.pattern.replaceChildren()
    if (!choose) return
    // A format-2 file is only a list of candidates until one is decoded.
    // The heading and active controls still describe the last usable input.
    if (!source) ui.title.textContent = file.title
    choice(ui.pattern, '', source ? file.title + ' · 패턴 선택' : '선택')
    file.patterns.forEach((name, i) => choice(ui.pattern, i, (i + 1) + ' · ' + name))
    ui.pattern.options[0].disabled = true
    ui.pattern.value = ''
    offerRecovery()
    status(source ? '새 패턴을 고르거나 이전 트랙을 눌러 악보를 다시 만드세요.' : '채보할 패턴을 하나 선택하세요.')
    let selected = ''
    ui.pattern.onchange = () => {
      const value = ui.pattern.value
      if (value === '') {
        ui.pattern.value = selected
        return
      }
      try {
        load(file.read(Number(value)), file.frameClock)
        selected = value
      } catch (error) {
        ui.pattern.value = selected
        inputFailure(error, '선택한 패턴을 열지 못했습니다.')
      }
    }
  }
  async function read(input) {
    if (!active() || !input) return
    invalidate()
    const stamp = revision
    status('MIDI 파일을 읽고 있습니다.')
    let buffer
    try {
      buffer = await input.arrayBuffer()
    } catch (error) {
      if (active() && stamp === revision) inputFailure(error, '기기에서 파일을 읽지 못했습니다.')
      return
    }
    if (!active() || stamp !== revision) return
    try { replaceInput(midiScoreFile(new Uint8Array(buffer), input.name)) }
    catch (error) { inputFailure(error, '선택한 MIDI 파일을 열지 못했습니다.') }
  }
  function project() {
    try { replaceInput() } catch (error) { inputFailure(error, '작업 중인 곡을 열지 못했습니다.') }
  }

  ui.project.hidden = !current
  ui.project.onclick = project
  ui.browse.onclick = () => ui.file.click()
  ui.file.onchange = () => {
    const input = ui.file.files[0]
    ui.file.value = ''
    void read(input)
  }
  function repaint() {
    try { draw() } catch (error) { failure(error) }
  }
  ui.profile.onchange = repaint
  ui.stop.onclick = player.stop
  ui.original.onclick = () => {
    const item = preview, song = source
    if (item) player.listen(() => playInput(song, item.plan, item.id), 'A · 변환 전')
  }
  ui.converted.onclick = () => {
    const item = preview
    if (item) player.listen(() => exportMidiSource(scorePerformance(engine, {
      score: item.score, settings: new engine.Settings(),
    }, { tracks: [item.index] }).midi), 'B · 변환 후')
  }
  ui.download.onclick = () => {
    if (preview) downloadBlob(new Blob([preview.bytes], { type: 'application/octet-stream' }), source.title + '.gp')
  }
  ui.edit.onclick = () => {
    if (!preview || !active()) return
    player.stop()
    try {
      const { bytes, index, profile } = preview
      edit({ bytes, title: source.title, profile, position: { track: index } })
    } catch (error) { status(error.message, true) }
  }
  function destroy() {
    if (disposed) return
    disposed = true
    stopWatchingWidth()
    invalidate()
    player.close()
    dialog.onclose = null
    dialog.remove()
    closed()
  }
  const stopWatchingWidth = watchScoreWidth(ui.paper, () => width, repaint, () => {
    if (preview && followsOpening()) showFirstMeasure()
  })
  ui.close.onclick = destroy
  dialog.onkeydown = event => event.stopPropagation()
  dialog.oncancel = event => { event.preventDefault(); destroy() }
  dialog.onclose = destroy
  try {
    dialog.showModal()
    if (current) project()
    else status('기기에서 MIDI 파일을 선택하세요. 원본은 브라우저에서만 읽습니다.')
  } catch (error) { destroy(); throw error }
  return { destroy, repaint, focus: () => ui.edit.focus() }
}
