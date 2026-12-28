// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { scoreScreen } from '../../../../tools/alphatex/studio-web/gp-screen.mjs'
import { readWidths } from '../../../../tools/alphatex/studio-web/gp-design-widths.mjs'
import { readSystems } from '../../../../tools/alphatex/studio-web/gp-design-systems.mjs'

function mount() {
  const bars = Array(5).fill(':1 0.1').join(' | ')
  const source = '\\track "Lead" \\instrument 25 ' + bars + ' \\track "Echo" \\instrument 25 ' + bars
  const archive = openGpArchive(source, { engine, zip })
  const host = document.createElement('div')
  document.body.append(host)
  onTestFinished(() => host.remove())
  const { dialog, ui } = shell(host)
  const errors = []
  const pos = { track: 0, staff: 0, bar: 0, beat: 0, voice: 0, note: 0 }
  let view
  function draw(move) {
    Object.assign(pos, move)
    view = screen.plan(pos, ui.profile.value)
    screen.draw(ui.tools)
  }
  const screen = scoreScreen(ui, dialog, {
    engine, position: () => pos, current: () => archive.current, commit: () => true,
    fail(e) { errors.push(e.message) }, redraw: draw,
    apply(change) { archive.edit(change); draw() },
  })
  draw()
  const control = key => ui.tools.querySelector('[data-view="' + key + '"]')
  const click = key => control(key).click()
  const change = (key, value) => {
    const field = control(key)
    field.value = value
    field.dispatchEvent(new Event('change', { bubbles: true }))
  }
  const read = (fn, part) => {
    const { tree, score } = openGpArchive(archive.current.bytes, { engine, zip }).current
    return fn(tree, score, part)
  }
  return { ui, control, change, click, draw, archive, view: () => view, errors,
    counts: (part = 0) => read(readSystems, part).counts, widths: (part = 0) => read(readWidths, part) }
}

it('edits the visible set, keeps part and ensemble widths separate and rejects old handles', () => {
  const { ui, click, change, control, draw, archive, view, widths, errors } = mount()
  change('flow', 'row')
  click('design')
  expect(control('flow').value).toBe('page')
  expect(control('layout').value).toBe('source')
  expect(typeof view().decorate).toBe('function')
  expect(archive.canUndo).toBe(false)
  change('designWeight', '1.75')
  click('designSet')
  expect(widths()).toEqual([1.75, 1, 1, 1, 1])
  const old = control('designReset')
  click('all')
  expect(view().tracks).toEqual([0, 1])
  const current = archive.current
  old.click()
  expect(archive.current).toBe(current)
  expect(errors).toHaveLength(1)
  draw({ bar: 1 })
  change('designWeight', '2')
  click('designSet')
  expect(widths(null)).toEqual([1, 2, 1, 1, 1])
  expect(widths()).toEqual([1.75, 1, 1, 1, 1])
  expect(widths(1)).toEqual([1, 1, 1, 1, 1])
  click('designRow')
  expect(widths(null)).toEqual([1, 1, 1, 1, 1])
  archive.undo()
  draw()
  expect(control('designWeight').valueAsNumber).toBe(2)
  ui.finishDesign.click()
  expect(view().decorate).toBeUndefined()
  expect(control('layout').value).toBe('source')
  expect(ui.finishDesign.hidden).toBe(true)
  expect(archive.canRedo).toBe(true)
})

it('redistributes bars without inserting music, accepts explicit counts and retains redo after errors', () => {
  const { ui, click, control, change, archive, draw, counts, errors } = mount()
  const before = counts(null)
  click('design')
  change('designSize', '2')
  click('designDefault')
  expect(counts()).toEqual([2, 2, 1])
  click('designMore')
  expect(counts()).toEqual([3, 1, 1])
  click('designLess')
  expect(counts()).toEqual([2, 2, 1])
  click('designBreak')
  expect(counts()).toEqual([1, 1, 2, 1])
  expect(control('designLess').disabled).toBe(true)
  click('designJoin')
  expect(counts()).toEqual([2, 2, 1])
  change('designCounts', '3 2')
  click('designLayout')
  expect(counts()).toEqual([3, 2])
  expect(counts(null)).toEqual(before)
  archive.undo()
  draw()
  const saved = archive.current
  for (const bad of ['1 1', '3.5 1.5', '0 5']) {
    change('designCounts', bad)
    click('designLayout')
  }
  change('designWeight', '0')
  click('designSet')
  expect(errors).toHaveLength(4)
  expect(archive.current).toBe(saved)
  expect(archive.canRedo).toBe(true)
  change('flow', 'row')
  expect(ui.finishDesign.hidden).toBe(true)
  expect(control('designLayout')).toBeNull()
  archive.redo()
  expect(counts()).toEqual([3, 2])
})
