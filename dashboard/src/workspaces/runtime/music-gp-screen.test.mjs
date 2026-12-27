// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { locate, shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { findSymbol } from '../../../../tools/alphatex/studio-web/gp-gesture.mjs'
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
  try {
    renderer.renderScore(view.score, view.tracks)
    const rows = view.score.masterBars.map((_, i) => renderer.boundsLookup.findMasterBarByIndex(i))
    const beats = rows.flatMap(row => row.bars.flatMap(b => b.beats))
    return { beats, rows, settings }
  } finally { renderer.destroy() }
}

const tabOnly = { showTablature: true, showStandardNotation: false }

function tabEnsemble(indices = [0]) {
  const { score } = open().current
  for (const i of indices) Object.assign(score.tracks[i].staves[0], tabOnly)
  return openGpArchive(new engine.exporter.Gp7Exporter().export(score), { engine, zip })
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
