// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { copyWritten, deleteWritten, moveWritten, pasteWritten } from '../../../../tools/alphatex/studio-web/gp-range.mjs'
import { copyHarmonyFields, copySheet, harmonySpans, mixedBars, projectHarmony } from '../../../../tools/alphatex/studio-web/gp-harmony.mjs'
import { harmonyOf } from '../../../../tools/alphatex/studio-web/gp-harmony-edit.mjs'

const choice = { tonic: 'C', scale: 'dorian', label: '후렴', chord: 'Cm7' }
const read = archive => harmonyOf(archive.current.tree)
const indices = archive => [...read(archive).keys()]
const bars = [0, 1, 0, 1, 2].map((index, i) => ({ index, tick: i * 3840, end: (i + 1) * 3840 }))

it('keeps the GP file byte-identical for a Studio harmony edit, even through undo and redo', () => {
  const archive = openGpArchive(':1 0.1 | r | 0.1', { engine, zip })
  const source = archive.current.bytes
  archive.setHarmony({ first: 0, last: 1 }, choice)
  expect(archive.dirty).toBe(true)
  expect(archive.current.bytes).toBe(source)
  expect(indices(archive)).toEqual([0, 1])
  archive.undo()
  expect(archive.dirty).toBe(false)
  expect(indices(archive)).toEqual([])
  archive.redo()
  expect(indices(archive)).toEqual([0, 1])
  expect(archive.current.bytes).toBe(source)
  expect(harmonySpans(read(archive), bars)).toEqual([{ ...choice, startTick: 0, endTick: 15360 }])
  archive.setHarmony({ first: 1, last: 1 }, null)
  expect(indices(archive)).toEqual([0])
  const fields = copyHarmonyFields(read(archive))
  const sheet = copySheet(fields.gpHarmony, bars)
  expect(sheet.sections.map(s => [s.startTick, s.endTick])).toEqual([[0, 3840], [7680, 11520]])
  const reopened = openGpArchive(source, { engine, zip, harmony: projectHarmony({ sheet, bars }) })
  expect(indices(reopened)).toEqual([0])
  expect(read(reopened).get(0)).toEqual(choice)
  expect(reopened.dirty).toBe(false)
})

it('moves and copies choices by bar identity, including clipboard contents kept through subsequent edits', () => {
  const archive = openGpArchive(':1 0.1 | 0.1 | 0.1', { engine, zip })
  archive.setHarmony({ first: 1, last: 1 }, choice)
  const block = copyWritten(archive.current, 1, 1)
  archive.edit(editMeasure(1, 'duplicate'))
  expect(indices(archive)).toEqual([1, 2])
  archive.edit(editMeasure(1, 'insert'))
  expect(indices(archive)).toEqual([1, 3])
  archive.edit(editMeasure(1, 'remove'))
  expect(indices(archive)).toEqual([2])
  archive.edit(moveWritten(2, 2, 0))
  expect(indices(archive)).toEqual([0])
  archive.edit(deleteWritten(0, 0))
  expect(indices(archive)).toEqual([])
  archive.edit(pasteWritten(block, 2))
  expect(indices(archive)).toEqual([2])
  archive.undo()
  archive.undo()
  expect(read(archive).get(0)).toEqual(choice)
})

it('requires an explicit choice when the same bar differs between passes or contains a mid-bar change', () => {
  const sheet = { sections: [{ startTick: 0, endTick: 4000, ...choice }] }
  const settings = projectHarmony({ sheet, bars })
  expect(mixedBars(settings)).toEqual([1, 2])
  const archive = openGpArchive(':1 0.1 | r | 0.1', { engine, zip, harmony: settings })
  expect(() => copyHarmonyFields(read(archive))).toThrow(/1, 2/)
  archive.setHarmony({ first: 1, last: 1 }, null)
  expect(mixedBars(read(archive))).toEqual([1])
  archive.setHarmony({ first: 0, last: 0 }, choice)
  expect(copyHarmonyFields(read(archive))).toEqual({ gpHarmony: [{ index: 0, ...choice }] })
  archive.undo()
  expect(mixedBars(read(archive))).toEqual([1])
  expect(sheet.sections[0].endTick).toBe(4000)
})
