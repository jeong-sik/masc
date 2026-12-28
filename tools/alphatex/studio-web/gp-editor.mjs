import { openGpArchive } from './gp-archive.mjs'
import { writeLabel } from './studio-labels.mjs'
import { openGpPrint } from './gp-print.mjs'
import { openMidiOutput } from './gp-midi-output.mjs'
import { downloadBlob } from './score-download.mjs'
import { openWaveExport } from './wave-export.mjs'
import { scoreBacking } from './gp-backing.mjs'
import { exportAsciiTab } from './ascii-tab.mjs'
import { beatCount, selectedBars, writtenTools } from './gp-selection.mjs'
import { exportMusicXml } from './musicxml-export.mjs'
import { gpInspector, inspectorTabs } from './gp-inspector.mjs'
import { showDiagrams } from './gp-scale-panel.mjs'
import { pendingLyrics } from './gp-lyrics-panel.mjs'
import { pendingTuning } from './gp-tuning-panel.mjs'
import { compositionAudition } from './composition-audition.mjs'
import { writtenChord, writtenNote } from './gp-composition-audition.mjs'
import { writtenMusic } from './gp-composition.mjs'
import { pendingDiagrams } from './gp-diagram-drafts.mjs'
import { pendingPerformance } from './gp-performance-panel.mjs'
import { pendingDrumMix } from './gp-drum-mix.mjs'
import { pendingInterpretation } from './gp-interpretation-panel.mjs'
import { previewSurface, writtenPosition } from './gp-preview.mjs'
import { noteAt } from './gp-pitches.mjs'
import { mixer } from './gp-mixer.mjs'
import { dryMaster } from './gp-master-panel.mjs'
import { workspacePanels } from './gp-workspace.mjs'
import { trackOverview } from './gp-overview.mjs'
import { editingPalette } from './gp-palette.mjs'
import { scorePlayback } from './gp-playback.mjs'
import { shell, locate } from './gp-editor-ui.mjs'
import { writtenEntry } from './gp-entry.mjs'
import { scoreScreen, showsTab } from './gp-screen.mjs'
import { notationFlags } from './gp-track-views.mjs'
import { adjacentBeat, fromPlayedBeats, isBeatRange, passageName, withBeatAnchor } from './gp-beat-selection.mjs'
import { passageTools } from './gp-passage-tools.mjs'
import { moveToString } from './gp-transpose.mjs'
import { writtenCommands } from './gp-command-list.mjs'
import { commandPalette, shortcutKeys, shortcutLabel } from './gp-command-palette.mjs'
import { instrumentTools } from './gp-instrument-panel.mjs'
import { copyHarmonyFields, projectHarmony } from './gp-harmony.mjs'
import { harmonyOf } from './gp-harmony-edit.mjs'
import { compositionTools } from './gp-compose-panel.mjs'

export function showGpEditor(host, { bridge, zip, bytes, title, profile, position, sourceOnly, project, saved, closed, clipboard = {} }) {
  const engine = bridge.notationEngine
  const archive = openGpArchive(bytes, { engine, zip, harmony: projectHarmony(project) })
  let linked = archive.converted ? null : project, composer, instruments
  const { ui, dialog } = shell(host)
  const lower = { compose: ui.compose, instrument: ui.instrument, mix: ui.mix, practice: ui.practice, backing: ui.recording }
  const empty = document.createElement('section')
  empty.dataset.gp = 'noSelection'
  empty.innerHTML = '<p>편집할 음표나 쉼표를 누르세요.</p><button type="button">마지막 위치 다시 선택 · Enter</button>'
  empty.querySelector('button').onclick = resumeSelection
  let accompaniment
  let soundDesk, mastering = dryMaster()
  let pos, page = 'effects', printing, waveExport, pending = false, disposed = false
  if (bridge.renderWave) {
    const item = document.createElement('option')
    item.value = 'wav'
    item.textContent = bridge.encodeAudio ? '오디오 파일' : 'WAV 오디오'
    ui.format.append(item)
  }
  const active = () => !disposed && !bridge.signal.aborted
  // Navigation keeps an address even after Escape. No edit may use that
  // address as its target until the musician selects a position again.
  const selected = () => !!pos && pos.selected !== false
  const clearedHint = '선택을 해제했습니다. Enter로 마지막 위치를 다시 선택할 수 있습니다.'
  const report = (text, error = false, previous) => {
    if (!active() || previous && previous !== ui.message.textContent) return
    writeLabel(ui.message, text)
    ui.message.classList.toggle('is-error', error)
  }
  function pick(move) {
    if (selected() && !move.unit && ui.unit.value === 'bars' &&
        ['track', 'staff', 'voice', 'bar', 'anchor', 'beat', 'note'].every(key => pos[key] === move[key]) &&
        (move.inputString === undefined || entry.state().string === move.inputString)) {
      surface.highlight(pos)
      return
    }
    select(move, { reveal: false })
  }
  const surface = previewSurface(ui.paper, bridge.drawScore, pick, {
    clear,
    begin() {
      if (pending) return false
      if (entry.state().digits) entry.cancel(false)
      return true
    },
    mode: () => ui.unit.value, string: () => entry.state().string,
    moveString: (start, string) => apply(moveToString(start, string), { inputString: string }),
    plan: (position, profile) => screen.plan(position, profile),
  })
  const positions = new Map()
  // A revision id belongs to the edit that produced it, including after
  // undo/redo. Only sound changes keep the running clock and selection.
  const liveEdits = new Set()
  const selection = writtenTools({ archive, position: () => pos, select, report, fail, apply, refresh: inspect })
  const passage = passageTools({ archive, clipboard, position: () => pos, select, apply, refresh: inspect, report, fail, mode,
    engine, zip, commit })
  const entry = writtenEntry({
    archive, position: () => pos, profile: () => ui.profile.value, select, apply, report, fail,
    changed({ string, fret, digits }) {
      if (!active()) return
      const typing = ui.entry.classList.contains('is-entering')
      if (ui.entry.hidden !== !string) ui.entry.hidden = !string
      ui.entry.classList.toggle('is-entering', !!digits)
      writeLabel(ui.entry, string ? string + '번 줄 · ' +
        (digits ? digits + '…' : fret === null ? '빈 줄' : fret + '프렛') : '')
      if (typing !== !!digits) updateInstrument()
    },
  })
  const focusPaper = () => ui.paper.focus({ preventScroll: true })
  const screen = scoreScreen(ui, dialog, {
    engine, current: () => archive.current, position: () => pos, fail, commit: entry.commit, apply,
    applyStyle: change => commit(() => archive.edit(change), {}, 'score'),
    reading(on) { panels.reading(on) },
    redraw: (move = {}) => select({ inputString: entry.state().string, ...move }, { redraw: true, reveal: false }),
    playbackView: surface.playbackView,
  })
  const palette = commandPalette(host, {
    commands: () => writtenCommands({ current: archive.current, pos, ui, select, apply, selection, passage }),
    focus: focusPaper, commit: entry.commit, fail, keysChanged: tabKeys, visibility: updateInstrument,
  })
  const rememberCursor = () => positions.set(archive.current.id, { ...pos, inputString: entry.state().string, unit: ui.unit.value })
  const repeatLabel = () => isBeatRange(pos) ? '선택 박 반복' : pos?.anchor !== pos?.bar ? '구간 반복' : '마디 반복'
  const commitInput = () => !pending && entry.commit()
  const stringPlayer = compositionAudition(bridge, {
    pause: () => stop(), status: (message, prior) => report(message, false, prior), failed: fail,
  })
  function openPanel(key) {
    const tab = [...ui.tabs.children].find(node => node.dataset.panel === key)
    if (!tab) throw new Error('기보 도구를 찾을 수 없습니다.')
    tab.click()
  }
  const mix = (change, move) => commit(() => archive.edit(change), move, 'mix')
  const actions = { engine, select, clear, apply, mix, openPanel, commit: commitInput, follow: () => screen.follow,
    string: () => entry.state().string, focus: focusPaper, fail }
  const tools = editingPalette(ui.palette, actions)
  const overview = trackOverview(ui.overview, actions)
  const panels = workspacePanels(dialog, ui, {
    commit: commitInput, exitFocus: screen.exitFocus,
    paletteShown: updatePalette,
    changed(visible) {
      if (!visible) {
        soundDesk?.detach()
        composer?.stop()
        stringPlayer.stop()
        updateComposer()
        updateInstrument()
      } else if (pos) inspect()
    },
  })
  const rehearsal = scorePlayback(ui, {
    bridge, archive, active, commit: commitInput, playbackChanged: updateInstrument,
    stopPreview() {
      composer?.stop()
      instruments?.stop()
      stringPlayer.stop()
    },
    mastering: () => mastering, repeatLabel, rangeOf: writtenRange, fail,
    highlight(index, tick, lookup) {
      surface.play(index, tick, lookup)
      overview.play(index)
      accompaniment?.position()
    },
  })
  const stop = rehearsal.stop
  const previewString = pitch => previewPitches('transpose', [pitch])
  const previewVoicing = pitches => previewPitches('chord', pitches)
  function previewPitches(panel, pitches) {
    if (!active() || pending || !selected() || page !== panel) return
    const snapshot = archive.current, at = pos
    try {
      const state = writtenMusic(snapshot).state(at)
      const notes = pitches.map(pitch => ({ pitch, velocity: state.entry.velocity }))
      stringPlayer.listen(() => {
        if (!active() || archive.current !== snapshot || pos !== at || page !== panel || ui.inspector.hidden)
          throw new Error('미리 듣던 위치가 바뀌었습니다.')
        const tick = state.entry.tick
        return panel === 'chord' ? writtenChord(snapshot, at, { notes, tick }, state, archive)
          : writtenNote(snapshot, at, { pitch: pitches[0], tick }, state, archive)
      }, panel === 'chord' ? '코드 운지 미리 듣는 중' : '개방현 미리 듣는 중')
    } catch (error) { fail(error) }
  }
  function fail(error) {
    if (!active()) return
    stop()
    report(error.message, true)
  }
  function writtenRange(performance) {
    if (!selected()) throw new Error('연주할 마디나 박을 선택하세요.')
    return fromPlayedBeats(performance, pos)
  }
  function updatePalette() {
    if (pos && !ui.palette.hidden) tools.update(archive.current, pos)
  }
  let headerRevision
  function refresh() {
    // A harmony edit changes the revision without replacing score.
    headerRevision = archive.current.id
    writeLabel(ui.title, archive.current.score.title || title)
    writeLabel(ui.dirty, archive.dirty ? '편집 중' : '')
    ui.undo.disabled = !archive.canUndo || pending
    ui.redo.disabled = !archive.canRedo || pending
    ui.midiOut.disabled = pending
    ui.save.disabled = ui.download.disabled = ui.print.disabled = ui.close.disabled = ui.commands.disabled = pending
    ui.tools.inert = pending
    ui.overview.inert = ui.transport.inert = pending
    ui.palette.inert = pending || !selected()
    ui.showInspector.disabled = ui.showOverview.disabled = ui.showPalette.disabled = pending
    ui.scales.inert = pending
    ui.zoom.disabled = ui.focus.disabled = ui.finishDesign.disabled = ui.written.disabled = pending
    for (const panel of Object.values(lower)) panel.inert = pending || !selected() && panel !== ui.mix
    dialog.setAttribute('aria-busy', String(pending))
  }
  function updateComposer() {
    composer?.update({ position: pos, project: linked, busy: pending,
      visible: selected() && page === 'compose' && !ui.inspector.hidden })
  }
  function updateInstrument() {
    if (!instruments || !active() || !pos) return
    // A MIDI port can deliver messages while the editor is behind another
    // modal. Moving focus into a different dialog also hands back the port.
    const owner = dialog.ownerDocument.activeElement?.closest('dialog[open]')
    const visible = selected() && (!owner || owner === dialog) && page === 'instrument' &&
      !ui.inspector.hidden && !printing && !waveExport && !palette.opened && !pending
    instruments.update({ position: pos, visible, busy: !!entry.state().digits, playing: rehearsal.playing })
  }
  function inspect(gridArea) {
    stringPlayer.stop()
    for (const node of ui.tabs.children) {
      const pressed = String(node.dataset.panel === page)
      if (node.getAttribute('aria-pressed') !== pressed) node.setAttribute('aria-pressed', pressed)
    }
    const range = selected() && (pos.bar !== pos.anchor || isBeatRange(pos))
    const label = !selected() ? '선택 없음' : range ? passageName(pos) : '구간 선택'
    if (ui.span.getAttribute('aria-pressed') !== String(range)) ui.span.setAttribute('aria-pressed', range)
    writeLabel(ui.span, label)
    ui.span.setAttribute('aria-label', selected() ? '마디 구간 편집' : '마지막 위치 다시 선택')
    ui.span.title = selected() ? '' : '마지막 위치 다시 선택 · Enter'
    ui.clearSelection.disabled = ui.meter.disabled = ui.repeat.disabled = !selected()
    updatePalette()
    overview.update(archive.current, pos, gridArea)
    rehearsal.update(archive.current, pos)
    beatCount(ui.meter, archive.current.score, pos)
    const custom = Object.hasOwn(lower, page)
    if (ui.tools.hidden !== custom) ui.tools.hidden = custom
    const showHint = !selected() && page !== 'view' && page !== 'mix'
    for (const [id, section] of Object.entries(lower)) {
      const hidden = showHint || id !== page
      if (section.hidden !== hidden) section.hidden = hidden
    }
    // Keep the inspector docked on the same side so clearing a selection
    // cannot resize the page, or leave an old chord or practice form armed.
    if (!showHint) empty.remove()
    else if (ui.tools.hidden) ui.inspector.append(empty)
    else ui.tools.replaceChildren(empty)
    if (page === 'compose' && selected()) composer ??= compositionTools(ui.compose, {
      bridge, zip, archive, active, apply, pause: stop, report, fail,
      select: move => { if (commitInput()) select(move) },
      setHarmony: (span, choice) => commit(() => archive.setHarmony(span, choice)),
    })
    updateComposer()
    if (page === 'instrument' && selected()) instruments ??= instrumentTools(ui.instrument, {
      bridge, archive, active, apply, pause: stop, report, fail,
    })
    updateInstrument()
    if (page === 'mix') soundDesk ??= mixer(ui.mix, {
      engine, select, report, fail, signal: bridge.signal, settings: () => mastering,
      apply: mix,
      master(next) {
        rehearsal.setMastering(next)
        mastering = next
      },
    })
    soundDesk?.update(archive.current, pos, page === 'mix' && !ui.inspector.hidden)
    if (page === 'backing' && selected()) accompaniment ??= scoreBacking(ui.recording, {
      engine, zip, archive, rehearsal, position: () => pos, name, report,
    })
    accompaniment?.update(archive.current)
    if (showHint || ui.tools.hidden || ui.inspector.hidden) return
    if (page === 'view') return screen.draw(ui.tools)
    if (page === 'range') return selection.draw(ui.tools)
    if (page === 'passage') return passage.draw(ui.tools)
    gpInspector(ui.tools, page, archive.current, pos, apply, {
      engine, zip, stringCursor: entry.state().string, live: mix, previewString, previewVoicing,
    })
  }
  function clear() {
    if (pending || !selected()) return false
    surface.cancel()
    select({ selected: false }, { reveal: false })
    focusPaper()
    report(clearedHint)
    return true
  }
  function resumeSelection() {
    select({ bar: pos.bar })
    focusPaper()
  }
  function select(change = {}, { redraw = false, reveal = true } = {}) {
    if (pending) return
    const { score } = archive.current
    const previous = pos
    const hadSelection = selected()
    // Read both viewports together, before changing controls or drawing
    // the cursor. A new score, or a row of scale diagrams changing height,
    // needs the live dimensions after the new content has been placed.
    const reuse = previous && !redraw
    // Changing a loop selection may stop playback and scroll the grid.
    const gridArea = reuse && rehearsal.tick === null ? overview.viewport() : undefined
    const area = reuse && reveal && !archive.current.tree.diagrams.size ? surface.viewport() : undefined
    if (change.unit && change.unit !== ui.unit.value) ui.unit.value = change.unit
    const cursor = locate(ui, score, { ...pos, ...change, anchor: change.anchor ?? change.bar ?? previous?.anchor }, screen.tracks)
    const tab = score.tracks[cursor.track].staves[cursor.staff]
    const stringMode = ui.unit.querySelector('[value=string]')
    stringMode.disabled = !showsTab(tab, ui.profile.value)
    if (stringMode.disabled && ui.unit.value === 'string') ui.unit.value = 'bars'
    if (ui.paper.dataset.unit !== ui.unit.value) ui.paper.dataset.unit = ui.unit.value
    const cleared = change.selected === false || redraw && previous?.selected === false
    pos = cleared ? { ...cursor, selected: false, anchor: cursor.bar }
      : withBeatAnchor(score, cursor, previous, change, ui.unit.value)
    if (ui.paper.dataset.selected !== String(selected())) ui.paper.dataset.selected = String(selected())
    if (cleared) ui.beat.selectedIndex = ui.note.selectedIndex = -1
    else if (previous?.selected === false) report('', false, clearedHint)
    entry.cancel(true, change.inputString)
    if (previous && (pos.selected !== previous.selected || pos.bar !== previous.bar ||
        pos.anchor !== previous.anchor || pos.anchorBeat !== previous.anchorBeat ||
        isBeatRange(pos) && ['track', 'staff', 'voice', 'beat'].some(key => pos[key] !== previous[key]))) {
      rehearsal.moved()
    }
    if (!Object.hasOwn(lower, page) && change.anchor !== undefined && !redraw) {
      if (isBeatRange(pos)) page = 'passage'
      else if (pos.anchor !== pos.bar) page = 'range'
    }
    if (cleared) {
      ui.scales.hidden = true
      ui.scales.replaceChildren()
    } else showDiagrams(ui.scales, archive.current, pos, move => {
      if (pending || !entry.commit()) return
      screen.exitFocus()
      panels.revealInspector()
      page = 'scale'
      select(move)
      ui.tools.scrollTop = 0
    })
    surface.show(score, pos, ui.profile.value, { redraw, reveal, area })
    if (headerRevision !== archive.current.id || hadSelection !== selected()) refresh()
    inspect(gridArea)
  }
  function mode(unit, move = {}) {
    if (unit === 'beats' && !Object.hasOwn(lower, page)) page = 'passage'
    select({ unit, bar: pos.bar, beat: pos.beat, selected: pos.selected, ...move })
    focusPaper()
  }
  function apply(change, move = {}, afterWrite, rejected) {
    return commit(() => {
      archive.edit(change)
      afterWrite?.()
    }, move, 'selection', rejected)
  }
  // A temporary screen filter can hide the very notation just enabled.
  // Return to the saved view on that change, including undo and redo.
  function selectEdition(previous, move, liveMix) {
    const next = archive.current
    const index = move.track ?? pos.track
    const id = next.tree.order[index]
    if (id !== undefined && next.tree.parts.get(id) === previous.tree.parts.get(id)) {
      const old = previous.score.tracks[previous.tree.order.indexOf(id)]
      if (notationFlags(old.staves[0]) !== notationFlags(next.score.tracks[index].staves[0]))
        ui.profile.value = 'score-tab'
    }
    select(move, { redraw: previous.score !== next.score, reveal: !liveMix })
  }
  function commit(write, move = {}, target = 'selection', rejected) {
    if (pending || target === 'selection' && !selected()) return false
    const liveMix = target === 'mix'
    const before = archive.current
    try {
      if (!liveMix) stop()
      rememberCursor()
      write()
      if (liveMix && archive.current !== before) liveEdits.add(archive.current.id)
      report('기보에 반영했습니다.')
      selectEdition(before, move, liveMix)
      if (liveMix) {
        try { rehearsal.change() }
        catch (error) { fail(error) }
      }
      return true
    } catch (error) {
      if (liveMix && archive.current === before) report(error.message, true)
      else fail(error)
      // A rejected copy never replaced the score. Keep the form, focus
      // and its typed values when the caller can display the error there.
      if (rejected && archive.current === before) rejected(error)
      else inspect()
      return false
    }
  }
  function history(step) {
    if (pending) return
    if (step === 'undo' && entry.state().digits) {
      entry.cancel(false)
      return
    }
    try {
      const previous = archive.current
      rememberCursor()
      archive[step]()
      if (previous.id === archive.current.id) return
      const live = liveEdits.has(step === 'undo' ? previous.id : archive.current.id)
      if (!live) stop()
      selectEdition(previous, positions.get(archive.current.id) ?? {}, live)
      if (live) rehearsal.change()
      report(step === 'undo' ? '실행을 취소했습니다.' : '다시 실행했습니다.')
    } catch (error) { fail(error) }
  }
  const name = () => (archive.current.score.title.trim() || title || 'Score').replace(/[\\/]/gu, '-')
  async function save() {
    if (pending || !entry.commit()) return
    soundDesk?.detach()
    pending = true
    refresh()
    updateComposer()
    updateInstrument()
    report('새 프로젝트에 저장하고 있습니다.')
    try {
      const current = archive.current
      const fields = copyHarmonyFields(harmonyOf(current.tree))
      const result = await bridge.command({ op: 'import', gpCopy: true, name: name() + '.gp',
        ...fields, data: bridge.encode(current.bytes) })
      if (!active()) return
      archive.saved(current.id)
      linked = result
      report('프로젝트 목록에 “' + result.title + '” 사본을 저장했습니다.')
      saved(result)
    } catch (error) { fail(error) }
    finally {
      pending = false
      if (active()) { refresh(); updateComposer(); updateInstrument() }
    }
  }
  let external
  function openOutput() {
    if (external || pending || !entry.commit()) return
    stop()
    const opened = archive.current
    const chosen = selected() ? { ...pos } : null
    try {
      external = openMidiOutput(host, {
        tracks: opened.score.tracks,
        selection: chosen && {
          label: '선택 구간 (' + passageName(chosen) + ')',
          ticks: take => fromPlayedBeats(take, chosen),
        },
        perform: part => archive.performance({ listen: true, part }),
        signal: bridge.signal, current: () => active() && archive.current === opened,
        closed() { external = null; if (active()) ui.midiOut.focus() },
      })
    } catch (error) { fail(error) }
  }
  function download() {
    if (waveExport || pending || !entry.commit()) return
    try {
      const extension = ui.format.value, current = archive.current
      let file
      switch (extension) {
        case 'wav':
          stop()
          soundDesk?.detach()
          waveExport = openWaveExport(host, {
            bridge, title: name(), mastering, backing: accompaniment?.mix(),
            tracks: current.score.tracks.map(({ name }, id) => ({ name, id })),
            ranges: selected() ? [{ label: passageName(pos) + ' · 첫 연주', ticks: writtenRange }] : [],
            performance: rehearsal.prepare,
            closed() { waveExport = null; updateInstrument(); if (active()) ui.download.focus() },
          })
          updateInstrument()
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
    external?.destroy()
    dialog.onclose = null
    dialog.ownerDocument.removeEventListener('focusin', updateInstrument)
    entry.cancel()
    palette.destroy()
    instruments?.destroy()
    stringPlayer.close()
    composer?.destroy()
    soundDesk?.destroy()
    panels.destroy()
    tools.destroy?.()
    overview.destroy()
    accompaniment?.destroy()
    rehearsal.destroy()
    waveExport?.destroy()
    printing?.destroy()
    screen.destroy()
    surface.destroy()
    dialog.remove()
    closed()
  }
  function hasDrafts() {
    const { tree } = archive.current
    return screen.pending() || pendingTuning(ui.tools, tree) || pendingLyrics(ui.tools, tree) || pendingDiagrams(ui.tools, tree) ||
      pendingPerformance(ui.tools, tree) || pendingDrumMix(ui.tools, tree) || pendingInterpretation(ui.tools, tree)
  }
  function leave() {
    if (pending) return
    const drafts = hasDrafts()
    if (drafts || archive.dirty) {
      const details = drafts ? '적용하지 않은 초안과 저장하지 않은 편집을 버리고 닫을까요?' : '저장하지 않은 GP 기보 편집을 닫을까요?'
      if (!window.confirm(details)) return
    }
    dispose()
  }
  function tabKeys(keys) {
    for (const tab of ui.tabs.children) {
      const key = keys.get('panel.' + tab.dataset.panel)
      if (key) tab.setAttribute('aria-keyshortcuts', shortcutKeys(key))
      else tab.removeAttribute('aria-keyshortcuts')
      tab.title = key ? tab.textContent + ' · ' + shortcutLabel(key) : tab.textContent
    }
  }
  for (const [key, title] of Object.entries({ compose: '작곡', instrument: '악기 입력', mix: '믹서', practice: '연습',
    backing: '반주', view: '보기', ...inspectorTabs, range: '구간', passage: '박 · 성부' })) {
    const button = document.createElement('button')
    button.dataset.panel = key
    button.textContent = title
    button.onclick = () => {
      if (pending || key === 'instrument' && !entry.commit()) return
      const opening = ui.inspector.hidden
      page = key
      screen.exitFocus()
      panels.revealInspector()
      // Opening the inspector already calls inspect via workspacePanels.
      if (!opening) inspect()
      const panel = lower[key] ?? ui.tools
      panel.scrollTop = 0
      if (key === 'performance') {
        const duration = ui.tools.querySelector('[data-gp-field=performanceDuration]:enabled')
        const target = duration ?? ui.tools.querySelector('[data-gp-field=performanceScope]')
        target?.focus({ preventScroll: true })
        duration?.select()
      }
    }
    ui.tabs.append(button)
  }
  tabKeys(palette.keys)
  for (const [i, key] of ['track', 'staff', 'bar', 'voice', 'beat', 'note'].entries()) {
    ui[key].onchange = () => {
      const next = { [key]: Number(ui[key].value) - Number(key === 'bar') }
      for (const rest of ['track','staff','bar','voice','beat','note'].slice(i + 1)) if (rest !== 'bar') next[rest] = 0
      select(next)
    }
  }
  ui.profile.value = ['score', 'tab'].includes(profile) ? profile : 'score-tab'
  ui.entry.onclick = focusPaper
  ui.commands.onclick = palette.open
  const confirming = new Set([ui.save, ui.play, ui.repeat, ui.print, ui.download, ui.commands,
    ui.showInspector, ui.showPalette, ui.showOverview, ui.focus, ui.zoom])
  ui.paper.onblur = event => {
    const target = event.relatedTarget
    if (confirming.has(target) || [ui.transport, ui.palette, ui.overview].some(node => node.contains(target))) return
    entry.cancel(false)
  }
  ui.profile.onchange = () => select({}, { redraw: true, reveal: false })
  ui.before.onclick = e => select({ bar: pos.bar - 1, beat: 0, note: 0, anchor: e.shiftKey ? pos.anchor : undefined })
  ui.after.onclick = e => select({ bar: pos.bar + 1, beat: 0, note: 0, anchor: e.shiftKey ? pos.anchor : undefined })
  ui.unit.onchange = () => mode(ui.unit.value)
  ui.span.onclick = () => selected() ? openPanel(isBeatRange(pos) ? 'passage' : 'range') : resumeSelection()
  ui.clearSelection.onclick = clear
  ui.meter.onclick = () => openPanel('range')
  ui.play.onclick = () => rehearsal.toggle(false)
  ui.repeat.onclick = () => rehearsal.toggle(true)
  ui.undo.onclick = () => history('undo')
  ui.redo.onclick = () => history('redo')
  ui.save.onclick = save
  ui.print.onclick = () => {
    if (pending || printing || !entry.commit()) return
    stop()
    soundDesk?.detach()
    try {
      printing = openGpPrint(host, {
        bridge, tree: archive.current.tree, score: archive.current.score, track: pos.track,
        tracks: screen.tracks(), title: name(), concert: screen.concert,
        selection: pos.bar === pos.anchor ? null : selectedBars(pos),
        closed() { printing = null; updateInstrument(); if (active()) ui.print.focus() },
      })
      updateInstrument()
    } catch (error) { fail(error) }
  }
  ui.download.onclick = download
  confirming.add(ui.midiOut)
  ui.midiOut.onclick = openOutput
  ui.format.onchange = () => {
    if (ui.format.value === 'txt') report('선택한 트랙 한 개를 줄과 프렛, 음가가 있는 텍스트로 저장합니다.')
    else if (['musicxml', 'mxl'].includes(ui.format.value))
      report('MusicXML에는 일부 주법, 음색과 조판 설정이 빠집니다. 원래 기보는 GP 사본에 보관하세요.')
    else report('')
  }
  ui.close.onclick = leave
  const onScore = el => el === ui.paper || ui.overview.contains(el) && el.closest('[data-overview=cell]')
  function escapeScore() {
    if (surface.cancel()) return true
    if (entry.state().digits) {
      entry.cancel(false)
      return true
    }
    return screen.exitFocus() || screen.exitDesign() || clear()
  }
  dialog.oncancel = event => {
    event.preventDefault()
    if (pending) return
    if (onScore(dialog.ownerDocument.activeElement)) {
      if (escapeScore()) return
    } else if (screen.exitFocus() || screen.exitDesign()) return
    leave()
  }
  dialog.onclose = dispose
  dialog.onkeydown = event => {
    event.stopPropagation()
    if (pending || event.isComposing) return
    const key = event.key.toLowerCase()
    if (key === 'escape' && onScore(event.target)) {
      if (event.repeat || escapeScore()) event.preventDefault()
      return
    }
    if (!selected() && event.target === ui.paper && key === 'enter' && !event.metaKey && !event.ctrlKey && !event.altKey) {
      event.preventDefault()
      if (!event.repeat) resumeSelection()
      return
    }
    if (event.key === 'F6' && (event.metaKey || event.ctrlKey) && palette.handle(event)) return
    if (ui.compose.contains(event.target) && event.target.closest('input,textarea,select,[contenteditable]')) return
    if (event.target === ui.paper && (screen.handle(event) || entry.handle(event) || palette.handle(event))) return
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
    if (onScore(event.target) && (event.metaKey || event.ctrlKey) && !event.altKey) {
      if (!selected() && ['c', 'x', 'v', 'd'].includes(key)) {
        event.preventDefault()
        return
      }
      if (event.shiftKey && key === 'v') {
        event.preventDefault()
        if (event.repeat || !entry.commit()) return
        openPanel('range')
        selection.showPaste(ui.tools)
        return
      }
      if (/^[1-4]$/.test(key)) {
        event.preventDefault()
        if (!event.repeat && entry.commit()) select({ voice: Number(key) - 1, beat: 0, note: 0 })
        return
      }
      const beats = isBeatRange(pos) && !event.shiftKey
      const part = beats && { c: 'copyBeats', x: 'cutBeats', v: 'pasteBeats', d: 'doubleBeats' }[key]
      if (part) {
        event.preventDefault()
        if (!event.repeat && entry.commit()) passage.command(part)
        return
      }
      const action = { c: 'copyBars', x: 'cutBars', v: 'pasteBars', d: 'doubleBars' }[key]
      if (action || key === 'a') {
        event.preventDefault()
        if (event.repeat || !entry.commit()) return
        if (key === 'a') select({ unit: 'bars', anchor: 0, bar: archive.current.score.masterBars.length - 1, beat: 0, note: 0 })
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
        if (isBeatRange(pos)) {
          const next = adjacentBeat(archive.current.score, pos, delta)
          if (next) select(next)
          return
        }
        select({ anchor: pos.anchor, bar: pos.bar + delta, beat: 0, note: 0 })
        return
      }
      const beat = noteAt(archive.current.score, pos)?.beat ??
        archive.current.score.tracks[pos.track].staves[pos.staff].bars[pos.bar].voices[pos.voice]?.beats[pos.beat]
      const other = delta > 0 ? beat?.nextBeat : beat?.previousBeat
      if (other) select({ bar: other.voice.bar.index, voice: other.voice.index, beat: other.index, note: 0 })
    } else if (event.code === 'Space' && !event.target.closest('button,summary')) {
      event.preventDefault()
      if (!event.repeat) rehearsal.space()
    }
  }
  try {
    dialog.ownerDocument.addEventListener('focusin', updateInstrument)
    dialog.showModal()
    panels.layout()
    select(writtenPosition(archive.current.score, position))
    focusPaper()
    ui.caution.textContent = [archive.converted && '기존 형식을 GP로 옮겼습니다. 원본의 세부 표기를 확인하세요.',
      sourceOnly && '원본 기보만 편집합니다. Studio에서 추가한 파트와 믹스는 기존 프로젝트에 남습니다.'].filter(Boolean).join(' ')
    report('마디나 음표를 선택하세요. TAB에서 ↑↓로 줄을 고르고 숫자로 프렛을 입력합니다.')
  } catch (error) { dispose(); throw error }
  return { destroy: dispose, repaint: surface.repaint,
    dirty: () => archive.dirty || pending || hasDrafts() }
}
