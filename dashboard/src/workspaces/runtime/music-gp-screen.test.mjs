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

function rendered(view) {
  const settings = new engine.Settings()
  Object.assign(settings.core, { engine: 'svg', useWorkers: false, includeNoteBounds: true, enableLazyLoading: false })
  settings.display.staveProfile = engine.StaveProfile.Tab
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
