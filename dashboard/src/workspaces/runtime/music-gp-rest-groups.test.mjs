// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { setBeatText } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { drawOriginalPart, previewSurface } from '../../../../tools/alphatex/studio-web/gp-preview.mjs'
import { scoreScreen, screenView } from '../../../../tools/alphatex/studio-web/gp-screen.mjs'
import { moveTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { groupedRests, setGroupedRests } from '../../../../tools/alphatex/studio-web/gp-track-views.mjs'

const part = 'Content/PartConfiguration'
const source = String.raw`\track "One" \instrument 25 :1 0.1 | r | r | r | r | 3.1
  \track "Two" \instrument 25 :1 0.2 | r | 1.2 | r | r | 3.2`
const open = (input = source) => openGpArchive(input, { engine, zip })
const pos = { bar: 0, track: 0, voice: 0, staff: 0, beat: 0, note: 0, anchor: 0 }
const settings = { zoom: 100, layout: 'auto', flow: 'page', parts: 'active', follow: true, numbers: true, tabRhythm: 'Automatic' }
const grouped = score => ['ensemble', 0, 1].map(key => groupedRests(score, key))
const project = (archive, options) => screenView(engine, archive.current, 0, 'score', { ...settings, ...options })

function render(view) {
  const config = new engine.Settings()
  Object.assign(config.core, { engine: 'svg', useWorkers: false, includeNoteBounds: true, enableLazyLoading: false })
  config.display.staveProfile = engine.StaveProfile.Score
  view.configure(config)
  const renderer = new engine.rendering.ScoreRenderer(config)
  renderer.width = 1160
  let failure
  renderer.error.on(error => { failure = error })
  const boxes = new Map(), beats = []
  const grouped = String.fromCodePoint(engine.model.MusicFontSymbol.RestHBarLeft)
  let hasGroup = false
  renderer.partialRenderFinished.on(event => {
    const svg = new DOMParser().parseFromString(event.renderResult, 'image/svg+xml')
    if (svg.documentElement.textContent.includes(grouped)) hasGroup = true
  })
  try {
    renderer.renderScore(view.score, view.tracks)
    if (failure) throw failure
    for (const master of view.score.masterBars) {
      const bounds = renderer.boundsLookup.findMasterBarByIndex(master.index)
      if (bounds) {
        boxes.set(master.index, bounds.visualBounds)
        for (const bar of bounds.bars) beats.push(...bar.beats)
      }
    }
    return { boxes, beats, hasGroup }
  } finally { renderer.destroy() }
}

it('touches just one view flag, keeps opaque bytes, and follows the part on reorder and undo', () => {
  const files = zip.unzipSync(open().current.bytes)
  files[part] = Uint8Array.from([...files[part], 0x5a, 0xef])
  const archive = open(zip.zipSync(files)), original = archive.current
  const midi = archive.performance().bytes
  archive.edit(setGroupedRests(0, true))
  const saved = open(archive.current.bytes), next = zip.unzipSync(saved.current.bytes)
  expect(grouped(saved.current.score)).toEqual([false, true, false])
  expect(Array.from(saved.performance().bytes)).toEqual(Array.from(midi))
  expect(Array.from(next['Content/score.gpif'])).toEqual(Array.from(files['Content/score.gpif']))
  expect(next[part].length).toBe(files[part].length)
  expect(Array.from(next[part]).flatMap((byte, index) => byte === files[part][index] ? [] : [index])).toEqual([11])
  archive.edit(setGroupedRests('ensemble', true))
  archive.edit(moveTrack(pos, 1))
  expect(grouped(open(archive.current.bytes).current.score)).toEqual([true, false, true])
  archive.undo()
  expect(grouped(archive.current.score)).toEqual([true, true, false])
  archive.undo()
  expect(grouped(archive.current.score)).toEqual([false, true, false])
  archive.undo()
  expect(archive.current.bytes).toBe(original.bytes)
  archive.redo()
  expect(grouped(archive.current.score)).toEqual([false, true, false])
  archive.edit(setGroupedRests(0, false))
  expect(Array.from(zip.unzipSync(archive.current.bytes)[part])).toEqual(Array.from(files[part]))
})

it('keeps attacks on other staves, written row counts and cues visible', () => {
  const archive = open()
  const indices = options => [...render(project(archive, options)).boxes.keys()]
  const all = [0, 1, 2, 3, 4, 5]
  archive.edit(setGroupedRests(0, true))
  expect(indices({})).toEqual([0, 1, 5])
  const projected = project(archive, { flow: 'row' })
  expect(projected.groupedRests).toBe(false)
  expect(groupedRests(projected.score, 0)).toBe(false)
  expect(groupedRests(archive.current.score, 0)).toBe(true)
  const row = render(projected)
  expect([...row.boxes.keys()]).toEqual(all)
  expect(row.hasGroup).toBe(false)
  expect(render(project(archive)).hasGroup).toBe(true)
  expect(indices({ expandRests: true })).toEqual(all)
  expect(indices({ layout: '2' })).toEqual(all)
  expect(indices({ parts: 'all' })).toEqual(all)
  archive.edit(setGroupedRests('ensemble', true))
  expect(indices({ parts: 'all' })).toEqual([0, 1, 2, 3, 5])
  archive.edit(setBeatText({ ...pos, bar: 3 }, 'cue'))
  expect(indices({})).toEqual(all)
  expect(grouped(archive.current.score)).toEqual([true, true, false])
})

it('keeps every seek position in the original part after reopening and expands the copy for cues', () => {
  const archive = open()
  archive.edit(setGroupedRests(0, true))
  const reopened = open(archive.current.bytes)
  const host = document.createElement('div')
  let shown
  const bridge = {
    notationEngine: engine,
    drawScore(_, score, index) {
      shown = render({ score, tracks: [index], configure() {} })
      return new Map(shown.boxes)
    },
  }
  const draw = index => drawOriginalPart(host, bridge, reopened.current.score, index, 'score')
  const boxes = draw(0)
  expect(shown.hasGroup).toBe(true)
  expect(boxes.size).toBe(6)
  const rest = shown.boxes.get(1)
  for (let i = 0; i < 4; i++) {
    const position = boxes.get(1 + i)
    expect(position.x).toBeCloseTo(rest.x + i * rest.w / 4)
    expect(position.w).toBeCloseTo(rest.w / 4)
    expect(position.y).toBe(rest.y)
  }
  expect(boxes.get(5)).toBe(shown.boxes.get(5))
  expect(draw(1).size).toBe(6)
  expect(shown.hasGroup).toBe(false)
  reopened.edit(setBeatText({ ...pos, bar: 3 }, 'count'))
  expect(draw(0).size).toBe(6)
  expect(shown.hasGroup).toBe(false)
  expect(grouped(reopened.current.score)).toEqual([false, true, false])
  reopened.undo()
  expect(draw(0).get(3).grouped).toBe(true)
})

it('refuses to turn a missing attack into a seekable rest in the original viewer', () => {
  const archive = open()
  archive.edit(setGroupedRests(0, true))
  const { score } = archive.current
  const { boxes } = render(project(archive))
  boxes.delete(5)
  const bridge = { notationEngine: engine, drawScore: () => boxes }
  expect(() => drawOriginalPart(document.createElement('div'), bridge, score, 0, 'score')).toThrow(/6마디/)
})

it('uses the same engraved rest for click, drag and playback at the original measure numbers', () => {
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  onTestFinished(() => vi.unstubAllGlobals())
  const archive = open()
  archive.edit(setGroupedRests(0, true))
  const view = project(archive), { boxes, beats } = render(view)
  const group = boxes.get(1)
  const host = document.createElement('div')
  const draw = vi.fn((_paper, _score, _track, _profile, visit) => {
    beats.forEach(visit)
    return new Map(boxes)
  })
  let cursor = pos
  const select = vi.fn(move => {
    cursor = { ...cursor, ...move }
    surface.show(view.score, cursor, 'score', { reveal: false })
  })
  const clear = vi.fn()
  const surface = previewSurface(host, draw, select, { mode: () => 'bars', string: () => null, plan: () => view, clear })
  onTestFinished(surface.destroy)
  surface.show(view.score, pos, 'score', { reveal: false })
  const point = i => ({ clientX: group.x + (i - 0.5) * group.w / 4, clientY: group.y + group.h / 2,
    pointerId: 1, isPrimary: true, button: 0, preventDefault() {} })
  host.onpointerdown(point(3))
  host.onpointerup(point(3))
  expect(cursor).toMatchObject({ bar: 3, anchor: 3 })
  const marker = host.querySelector('.ms-gp-selected-bar')
  expect(parseFloat(marker.style.left)).toBeCloseTo(group.x + 0.5 * group.w)
  surface.play(3)
  const playing = host.querySelector('.ms-gp-playing')
  expect(playing.style.left).toBe(marker.style.left)
  expect(parseFloat(playing.style.width)).toBeCloseTo(group.w / 4)
  host.onpointerdown(point(4))
  host.onpointermove(point(1))
  host.onpointerup(point(1))
  expect(cursor).toMatchObject({ anchor: 4, bar: 1 })
  expect(host.querySelectorAll('.ms-gp-range-bar:not([hidden])')).toHaveLength(3)
  expect(clear).not.toHaveBeenCalled()
  expect(draw).toHaveBeenCalledOnce()
})

it('applies the selected part and full score separately and expands the screen without making an edit', () => {
  const archive = open(), { ui, dialog } = shell(document.body)
  let selected = pos
  const screen = scoreScreen(ui, dialog, {
    engine, current: () => archive.current, position: () => selected, commit: () => true,
    fail(error) { throw error }, reading() {}, redraw: () => screen.draw(ui.tools),
    applyStyle(change) {
      archive.edit(change)
      screen.draw(ui.tools)
      return true
    },
  })
  onTestFinished(() => { screen.destroy(); dialog.remove() })
  const control = name => ui.tools.querySelector('[data-view="' + name + '"]')
  screen.draw(ui.tools)
  control('partRests').click()
  expect(grouped(archive.current.score)).toEqual([false, true, false])
  const applied = archive.current
  control('expandRests').click()
  expect(render(screen.plan(pos, 'score')).boxes.size).toBe(6)
  expect(archive.current).toBe(applied)
  control('expandRests').click()
  expect(render(screen.plan(pos, 'score')).boxes.size).toBe(3)
  const flow = value => {
    control('flow').value = value
    control('flow').dispatchEvent(new Event('change'))
  }
  flow('row')
  expect(control('partRests').checked).toBe(true)
  expect(control('expandRests').disabled).toBe(true)
  expect(render(screen.plan(pos, 'score')).boxes.size).toBe(6)
  flow('page')
  expect(control('expandRests').disabled).toBe(false)
  expect(render(screen.plan(pos, 'score')).boxes.size).toBe(3)
  expect(archive.current).toBe(applied)
  control('all').click()
  control('ensembleRests').click()
  expect(grouped(archive.current.score)).toEqual([true, true, false])
  expect(render(screen.plan(pos, 'score')).boxes.size).toBe(5)
  selected = { ...pos, track: 1 }
  screen.draw(ui.tools)
  const part = control('partRests')
  expect(control('restHint').textContent).toContain('총보')
  expect(part.labels[0].textContent).toContain('2번 트랙')
  expect(part.checked).toBe(false)
  part.labels[0].click()
  expect(grouped(open(archive.current.bytes).current.score)).toEqual([true, true, true])
  expect(render(screen.plan(selected, 'score')).boxes.size).toBe(5)
  archive.undo()
  expect(grouped(archive.current.score)).toEqual([true, true, false])
})

it('refuses unknown view groupings without losing the original or creating an undo step', () => {
  const files = zip.unzipSync(open().current.bytes), data = files[part]
  new DataView(data.buffer, data.byteOffset, data.byteLength).setUint32(0, 2)
  const archive = open(zip.zipSync(files)), before = archive.current
  expect(() => archive.edit(setGroupedRests(1, true))).toThrow(/파트별/)
  expect(archive.current).toBe(before)
  expect(archive.canUndo).toBe(false)
})
