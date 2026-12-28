// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { notationBits, trackViews, writeNotation } from '../../../../tools/alphatex/studio-web/gp-track-views.mjs'
import { locate, shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { findSymbol } from '../../../../tools/alphatex/studio-web/gp-gesture.mjs'
import { editPitch } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { previewSurface } from '../../../../tools/alphatex/studio-web/gp-preview.mjs'
import { removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { scoreScreen, screenTracks, screenView } from '../../../../tools/alphatex/studio-web/gp-screen.mjs'

const source = '\\track "Guitar" \\instrument 25 :4 0.1 r r r | 0.2 r r r ' +
  '\\track "Middle" \\instrument 25 :1 r | r ' +
  '\\track "Keys" \\staff {score} \\tuning piano \\instrument 0 :4 c4 r r r | d4 r r r'
const open = () => openGpArchive(source, { engine, zip })
const options = { follow: true, layout: 'auto', flow: 'page', zoom: 100, numbers: true,
  parts: 'picked', tabRhythm: 'Automatic' }

function rendered(view, profile = 'tab') {
  const settings = new engine.Settings()
  Object.assign(settings.core, { engine: 'svg', useWorkers: false, includeNoteBounds: true, enableLazyLoading: false })
  const { Score, ScoreTab, Tab } = engine.StaveProfile
  settings.display.staveProfile = { score: Score, 'score-tab': ScoreTab, tab: Tab }[profile]
  view.configure(settings)
  const renderer = new engine.rendering.ScoreRenderer(settings)
  renderer.width = 900
  let failure
  renderer.error.on(error => { failure = error })
  try {
    renderer.renderScore(view.score, view.tracks)
    if (failure) throw failure
    const rows = view.score.masterBars.map((_, i) => renderer.boundsLookup.findMasterBarByIndex(i))
    expect(rows.map(row => row?.index)).toEqual(view.score.masterBars.map(bar => bar.index))
    const beats = rows.flatMap(row => row.bars.flatMap(b => b.beats))
    return { beats, rows, settings }
  } finally { renderer.destroy() }
}

const tabOnly = { showTablature: true, showStandardNotation: false }

const special = (notation, music) => openGpArchive(
  '\\track "Guitar" \\staff {' + notation + '} \\instrument 25 ' + music, { engine, zip })
const focused = { ...options, parts: 'active' }
const position = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 1, anchor: 0 }

it('expands a compressed rest only while using the GP measure counts and preserves the other projection', () => {
  const { current } = special('score', ':1 0.1 | r | r | r | r | 3.1')
  current.score.stylesheet.perTrackMultiBarRest = new Set([0])
  current.score.tracks[0].systemsLayout = [2, 2, 2]
  const cache = {}
  const view = layout => screenView(engine, current, 0, 'score', { ...focused, layout }, cache)
  expect(view('auto').score).toBe(current.score)
  const saved = view('source')
  const { rows } = rendered(saved, 'score')
  expect(rows.map(b => b.isFirstOfLine)).toEqual([true, false, true, false, true, false])
  expect(rows.map(b => b.index)).toEqual([0, 1, 2, 3, 4, 5])
  expect(saved.score.stylesheet.perTrackMultiBarRest.size).toBe(0)
  expect(view('auto').score).toBe(current.score)
  expect(current.score.stylesheet.perTrackMultiBarRest.has(0)).toBe(true)
})

it.each(['numbered', 'slash'])('selects each chord head alongside %s without changing the saved notation', notation => {
  const archive = special(notation, ':4 (0.1 0.2) r r r')
  const { score, bytes } = archive.current, before = bytes.slice()
  const flag = notation === 'numbered' ? 'showNumbered' : 'showSlash'
  const original = { [flag]: true, showStandardNotation: false, showTablature: false }
  expect(score.tracks[0].staves[0]).toMatchObject(original)
  const { ui, dialog } = shell(document.createElement('div'))
  const screen = scoreScreen(ui, dialog, {
    engine, current: () => archive.current, position: () => position, commit: () => true, reading() {},
    fail(error) { throw error }, redraw() {},
  })
  const view = screen.plan(position, ui.profile.value)
  expect(view.score.tracks[0].staves[0]).toMatchObject({ ...original, showStandardNotation: true })
  const { beats, rows } = rendered(view, 'score-tab')
  const bars = new Map(rows.map((row, i) => [i, row.visualBounds]))
  const chord = beats.find(beat => beat.notes?.length === 2)
  expect(chord).toBeDefined()
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  onTestFinished(() => vi.unstubAllGlobals())
  const draw = (_host, copy, _track, _choice, visit) => {
    expect(copy === view.score).toBe(true)
    beats.forEach(visit)
    return bars
  }
  const surface = previewSurface(ui.paper, draw, () => {}, { mode: () => 'bars', string: () => null, plan: screen.plan })
  onTestFinished(surface.destroy)
  surface.paint(score, position, ui.profile.value)
  const marker = ui.paper.querySelector('.ms-gp-selected-note')
  for (const { note, noteHeadBounds: box } of chord.notes) {
    const hit = findSymbol(beats, bars, box.x + box.w / 2, box.y + box.h / 2, ui.profile.value, 0)
    expect(hit).toEqual({ track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: note.index })
    surface.highlight(locate(ui, score, hit))
    expect(marker.hidden).toBe(false)
    expect(parseFloat(marker.style.left)).toBeCloseTo(box.x)
    expect(parseFloat(marker.style.top)).toBeCloseTo(box.y)
  }
  const { bars: visits, lookup } = archive.performance({ listen: true })
  const selected = marker.style.top
  surface.play(visits[0].index, visits[0].tick, lookup)
  const playhead = ui.paper.querySelector('.ms-gp-playhead')
  const first = beats.find(b => b.beat.index === 0 && Number.isFinite(b.onNotesX))
  expect(playhead.hidden).toBe(false)
  expect(parseFloat(playhead.style.left) + parseFloat(playhead.style.width) / 2).toBeCloseTo(first.onNotesX)
  expect(marker.style.top).toBe(selected)
  ui.zoom.value = '125'
  ui.zoom.dispatchEvent(new Event('change'))
  const enlarged = screen.plan(position, ui.profile.value)
  expect(enlarged.score === view.score).toBe(true)
  const settings = new engine.Settings()
  const scale = settings.display.scale
  enlarged.configure(settings)
  expect(settings.display.scale).toBeCloseTo(scale * 1.25)
  expect(score.tracks[0].staves[0]).toMatchObject(original)
  expect(archive.current.bytes).toEqual(before)
  expect(archive.canUndo).toBe(false)
  archive.edit(editPitch(position, 'remove'))
  // Once the extra head is gone the file notation alone suffices.
  expect(screen.plan({ ...position, note: 0 }, ui.profile.value).score === archive.current.score).toBe(true)
  const reopened = openGpArchive(archive.current.bytes, { engine, zip })
  expect(reopened.current.score.tracks[0].staves[0]).toMatchObject(original)
  archive.undo()
  const restored = screen.plan(position, ui.profile.value)
  // A negative toBe matcher also traverses the two cyclic score graphs
  // for a deep-equality diagnostic. Only the identity matters after undo.
  expect(restored.score === view.score).toBe(false)
  expect(restored.score.tracks[0].staves[0].showStandardNotation).toBe(true)
  expect(archive.current.bytes).toEqual(before)
})

it.each(['numbered', 'slash'])('reveals a second voice in %s even in another bar', notation => {
  const { current } = special(notation, '\\voice :1 r | r \\voice :1 r | :4 0.3 r r r')
  const view = screenView(engine, current, 0, 'score-tab', focused)
  const { beats, rows } = rendered(view, 'score-tab')
  const second = beats.find(b => b.beat.voice.index === 1 && b.beat.voice.bar.index === 1 && b.notes?.length)
  const box = second.notes[0].noteHeadBounds
  const bars = new Map(rows.map((row, i) => [i, row.visualBounds]))
  expect(findSymbol(beats, bars, box.x + box.w / 2, box.y + box.h / 2, 'score-tab', 1))
    .toEqual({ track: 0, staff: 0, bar: 1, voice: 1, beat: 0, note: 0 })
  expect(current.score.tracks[0].staves[0].showStandardNotation).toBe(false)
})

it('adds a guide only on a visible staff with no other way to select its notes', () => {
  const { current } = special('numbered', ':4 0.1 r r r ' +
    '\\track "Tab" \\staff {tabs slash} \\instrument 25 :4 (0.2 0.1) r r r ' +
    '\\track "Chord" \\staff {slash} \\instrument 25 :4 (0.2 0.1) r r r')
  for (const track of [0, 1]) {
    const view = screenView(engine, current, track, 'score-tab', focused)
    expect(view.score).toBe(current.score)
  }
  const all = screenView(engine, current, 0, 'score-tab', { ...options, parts: 'all' })
  expect(all.score.tracks.map(track => track.staves[0].showStandardNotation)).toEqual([false, false, true])
  expect(current.score.tracks.every(track => !track.staves[0].showStandardNotation)).toBe(true)
})

function tabEnsemble(indices = [0]) {
  // A third-party editor sees GP's technical strings. It can save a TAB
  // flag even on the part that Studio later restores as keyboard input.
  const { bytes } = open().current
  const files = zip.unzipSync(bytes)
  const views = trackViews(files, 'Content/score.gpif')
  const raw = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  for (const i of indices) writeNotation(views, raw, i, notationBits.tab)
  const result = openGpArchive(zip.zipSync({ ...files, ...views }), { engine, zip })
  for (const i of indices) expect(result.current.score.tracks[i].staves[0]).toMatchObject(tabOnly)
  return result
}

it('keeps a TAB-only guitar and piano selectable through profile changes without saving the screen notation', () => {
  const archive = tabEnsemble(), snapshot = archive.current
  const { score, tree } = snapshot, before = snapshot.bytes.slice()
  const { ui } = shell(document.createElement('div'))
  const shown = [0, 2], chosen = new Set(shown.map(i => tree.parts.get(tree.order[i])))
  expect(score.tracks[0].staves[0]).toMatchObject(tabOnly)
  const pos = { track: 0, staff: 0, bar: 1, beat: 0, note: 0, voice: 0, anchor: 0 }
  for (const profile of ['score', 'score-tab', 'tab']) {
    ui.profile.value = profile
    const cursor = locate(ui, score, pos, () => shown)
    expect(cursor).toEqual(pos)
    expect(ui.profile.value).toBe(profile)
    const view = screenView(engine, snapshot, cursor.track, profile, { ...options, chosen })
    const { rows, beats } = rendered(view, profile)
    const bars = new Map(rows.map((row, i) => [i, row.visualBounds]))
    expect(new Set(beats.map(b => b.beat.voice.bar.staff.track.index))).toEqual(new Set(shown))
    for (const track of shown) {
      const beat = beats.find(b => b.beat.voice.bar.staff.track.index === track &&
        b.beat.voice.bar.index === cursor.bar && b.notes?.length)
      const head = beat.notes[0].noteHeadBounds
      const hit = findSymbol(beats, bars, head.x + head.w / 2, head.y + head.h / 2, profile, cursor.voice)
      expect(hit).toMatchObject({ track, staff: 0, bar: cursor.bar, beat: 0, note: 0 })
      if (track === 0 && profile !== 'score') expect(hit.inputString).toBe(2)
      else expect(hit.inputString).toBeUndefined()
      expect(locate(ui, score, { ...cursor, ...hit }, () => view.tracks)).toEqual({ ...pos, track })
      expect(ui.profile.value).toBe(profile)
    }
    expect(score.tracks[0].staves[0]).toMatchObject(tabOnly)
  }
  expect(archive.current).toBe(snapshot)
  expect(archive.dirty).toBe(false)
  expect(archive.canUndo).toBe(false)
  expect(snapshot.bytes).toEqual(before)
  archive.edit(removeTrack({ track: 1 }))
  const reopened = openGpArchive(archive.current.bytes, { engine, zip })
  expect(reopened.current.score.tracks[0].staves[0]).toMatchObject(tabOnly)
})

it('keeps the guitar TAB when a piano with a saved TAB flag needs standard notation', () => {
  const { current } = tabEnsemble([0, 2])
  const piano = current.score.tracks[2].staves[0]
  expect(piano).toMatchObject({ ...tabOnly, isStringed: false })
  const view = screenView(engine, current, 2, 'score-tab', { ...options, parts: 'all' })
  const { beats } = rendered(view, 'score-tab')
  expect(beats.some(b => b.beat.voice.bar.staff.track.index === 2 && b.notes?.length)).toBe(true)
  expect(view.score.tracks[0].staves[0]).toMatchObject(tabOnly)
  expect(piano).toMatchObject(tabOnly)
})

it('updates displayed frets in place and removes extra heads when moving across chords and rests', () => {
  const { score } = openGpArchive(':4 3.2 4.2 (3.2 1.1) r', { engine, zip }).current
  const { ui } = shell(document.createElement('div'))
  const point = (beat, note = 0) => locate(ui, score, { ...position, beat, note })
  point(0)
  const option = ui.note.options[0]
  const text = option.firstChild
  expect(option.label).toContain('3프렛')
  point(1)
  expect(ui.note.selectedOptions[0]).toBe(option)
  expect(option.firstChild).toBe(text)
  expect(option.label).toContain('4프렛')
  point(2, 1)
  expect(ui.note.value).toBe('1')
  expect(ui.note.options).toHaveLength(2)
  point(1)
  expect(ui.note.options).toHaveLength(1)
  expect(ui.note.selectedOptions[0]).toBe(option)
  point(3)
  expect(ui.note.disabled).toBe(true)
  expect(ui.note.options).toHaveLength(0)
  point(0)
  expect(ui.note.selectedOptions[0].label).toContain('3프렛')
  expect(ui.note.disabled).toBe(false)
})

it('moves an empty string cursor onto a visible head when switching off TAB', () => {
  const { score } = open().current
  const { ui } = shell(document.createElement('div'))
  const empty = locate(ui, score, { ...position, note: -1 })
  expect(empty.note).toBe(-1)
  ui.profile.value = 'score'
  expect(locate(ui, score, empty)).toEqual({ ...position, note: 0 })
  expect(ui.note.value).toBe('0')
})

it('rejects a profile when none of the visible staves support it', () => {
  const { score } = tabEnsemble().current
  const { ui } = shell(document.createElement('div'))
  for (const [track, profile] of [[0, 'score'], [2, 'tab']]) {
    ui.profile.value = profile
    expect(locate(ui, score, { track }).track).toBe(track)
    expect(ui.profile.querySelector('[value="' + profile + '"]').disabled).toBe(true)
    expect(ui.profile.value).toBe('score-tab')
  }
})

it('finds the original piano note and a TAB string on a mixed score at two zoom levels', () => {
  const { current } = open()
  const guitar = current.score.tracks[0].staves[0]
  const original = [guitar.showStandardNotation, guitar.showTablature]
  const chosen = new Set([0, 2].map(i => current.tree.parts.get(current.tree.order[i])))
  const heights = []
  for (const zoom of [75, 150]) {
    const view = screenView(engine, current, 0, 'tab', { ...options, chosen, zoom, flow: 'row' })
    expect(view.tracks).toEqual([0, 2])
    const { rows, beats } = rendered(view)
    expect(rows[1].visualBounds.x).toBeGreaterThan(rows[0].visualBounds.x)
    const bars = new Map(rows.map((row, i) => [i, row.visualBounds]))
    const tab = beats.find(b => b.beat.voice.bar.staff.track.index === 0 && b.notes?.length)
    const piano = beats.find(b => b.beat.voice.bar.staff.track.index === 2 && b.notes?.length)
    const box = piano.notes[0].noteHeadBounds
    const key = findSymbol(beats, bars, box.x + box.w / 2, box.y + box.h / 2, 'tab', 0)
    expect(key).toMatchObject({ track: 2, staff: 0, bar: 0, beat: 0, note: 0 })
    const line = tab.barBounds.visualBounds
    expect(findSymbol(beats, bars, tab.onNotesX, line.y, 'tab', 0))
      .toMatchObject({ track: 0, staff: 0, bar: 0, inputString: 1 })
    heights.push(line.h)
  }
  expect(heights[1]).toBeGreaterThan(heights[0])
  expect([guitar.showStandardNotation, guitar.showTablature]).toEqual(original)
})

it('reuses the engraved ensemble, keeps the viewport under a click and yields to manual scroll during playback', () => {
  const { current } = open(), { score } = current
  const view = screenView(engine, current, 0, 'score-tab', { ...options, parts: 'all' })
  const { rows, beats } = rendered(view, 'score-tab')
  const bars = new Map(rows.map((row, i) => [i, row.visualBounds]))
  const host = document.createElement('div')
  Object.defineProperties(host, { clientWidth: { value: 280 }, clientHeight: { value: 65 } })
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  onTestFinished(() => vi.unstubAllGlobals())
  const draw = vi.fn((paper, _score, _track, _profile, visit) => {
    paper.replaceChildren()
    beats.forEach(visit)
    return bars
  })
  const select = vi.fn(pos => surface.show(score, pos, 'score-tab', { reveal: false }))
  const surface = previewSurface(host, draw, select, {
    mode: () => 'bars', string: () => null, plan: () => view,
  })
  onTestFinished(surface.destroy)
  surface.show(score, position, 'score-tab')
  const head = beats.find(b => b.beat.voice.bar.staff.track.index === 2 && b.notes?.length).notes[0].noteHeadBounds
  host.scrollTop = head.y - 16
  host.scrollLeft = Math.max(0, head.x - 30)
  const before = [host.scrollLeft, host.scrollTop]
  const event = { clientX: head.x + head.w / 2 - host.scrollLeft, clientY: head.y + head.h / 2 - host.scrollTop,
    pointerId: 4, isPrimary: true, button: 0, preventDefault() {} }
  host.onpointerdown(event)
  host.onpointerup(event)
  expect(select).toHaveBeenCalledOnce()
  expect(select.mock.lastCall[0]).toMatchObject({ track: 2, staff: 0, beat: 0, note: 0 })
  expect(draw).toHaveBeenCalledOnce()
  expect([host.scrollLeft, host.scrollTop]).toEqual(before)
  const marker = host.querySelector('.ms-gp-selected-note')
  expect(parseFloat(marker.style.top)).toBeCloseTo(head.y)
  surface.play(0)
  host.scrollTop = 2000
  host.dispatchEvent(new Event('scroll'))
  surface.play(1)
  expect(host.scrollTop).toBe(2000)
  surface.play(undefined)
  surface.play(0)
  expect(host.scrollTop).toBeLessThan(2000)
  surface.playbackView({ cursor: 'none', follow: false })
  expect(host.querySelector('.ms-gp-playing').hidden).toBe(true)
  surface.show(score, { ...position, selected: false }, 'score-tab')
  expect(marker.hidden).toBe(true)
  expect(host.querySelector('.ms-gp-active-staff').hidden).toBe(true)
  expect(draw).toHaveBeenCalledOnce()
})

it('keeps TAB when changing focus to a piano in an ensemble and follows IDs when reordering', () => {
  const archive = open(), snapshot = archive.current
  const host = document.createElement('div')
  document.body.append(host)
  onTestFinished(() => host.remove())
  const { ui, dialog } = shell(host)
  const order = snapshot.tree.order
  let pos = { track: 0, bar: 1, staff: 0, voice: 0, beat: 1, note: 0, anchor: 0 }
  const screen = scoreScreen(ui, dialog, {
    engine, current: () => snapshot, position: () => pos, commit: () => true,
    fail(error) { throw error }, reading() {},
    redraw(move) {
      pos = locate(ui, snapshot.score, { ...pos, ...move }, screen.tracks)
      screen.plan(pos, ui.profile.value)
      screen.draw(ui.tools)
    },
  })
  ui.profile.value = 'tab'
  screen.draw(ui.tools)
  const view = id => ui.tools.querySelector('[data-view="' + id + '"]')
  view('track-2').click()
  expect(screen.tracks()).toEqual([0, 2])
  pos = locate(ui, snapshot.score, { ...pos, track: 2 }, screen.tracks)
  expect(ui.profile.value).toBe('tab')
  view('in').click()
  expect(pos).toMatchObject({ track: 2, bar: 1, beat: 1, anchor: 0 })
  expect(ui.zoom.value).toBe('110')
  view('track-0').click()
  expect(screen.tracks()).toEqual([2])
  expect(ui.profile.selectedOptions[0].disabled).toBe(false)
  expect(ui.profile.value).toBe('score-tab')
  expect(screenTracks([order[2], order[1], 'new'], 1, { ...options, chosen: new Set([order[2], order[0]]) }))
    .toEqual([0, 1])
  view('reset').click()
  expect(ui.zoom.value).toBe('100')
  expect(archive.current).toBe(snapshot)
  expect(archive.canUndo).toBe(false)
})

it('does not let a new part inherit visibility from a discarded part with the same GP ID', () => {
  const archive = open()
  const { tree } = archive.current
  const chosen = new Set([tree.parts.get(tree.order[2])])
  const visible = () => screenView(engine, archive.current, 0, 'score-tab', { ...options, chosen }).tracks
  expect(visible()).toEqual([0, 2])
  archive.edit(removeTrack({ track: 2 }))
  archive.edit(copyTrack({ track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }, { name: 'Replacement', empty: true }))
  expect(archive.current.tree.order[2]).toBe(tree.order[2])
  expect(visible()).toEqual([0])
  archive.undo()
  archive.undo()
  expect(visible()).toEqual([0, 2])
  archive.redo()
  archive.redo()
  expect(visible()).toEqual([0])
})
