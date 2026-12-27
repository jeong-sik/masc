// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { atDiagram } from '../../../../tools/alphatex/studio-web/gp-scale-data.mjs'
import { selectedFrets, showDiagrams } from '../../../../tools/alphatex/studio-web/gp-scale-panel.mjs'
import { scaleFile, scalePicture, scaleSize } from '../../../../tools/alphatex/studio-web/gp-scale-svg.mjs'

const at = { track: 0, staff: 0, voice: 0, note: 0, beat: 0, bar: 0, anchor: 0 }
const current = archive => atDiagram(archive.current.tree, archive.current.score, at)
function page(pos = at) {
  const archive = openGpArchive(':4 0.1 1.1 r r | :2 0.2 1.2', { engine, zip })
  archive.setHarmony({ first: 0, last: 1 }, { tonic: 'F', scale: 'major', chord: null })
  const host = document.createElement('section')
  const draw = () => gpInspector(host, 'scale', archive.current, pos, edit => {
    archive.edit(edit)
    draw()
  }, { engine, zip })
  draw()
  const field = key => host.querySelector('[data-scale="' + key + '"]')
  const point = id => host.querySelector('[data-point="' + id + '"]')
  const input = (id, value, event = 'change') => {
    field(id).value = value
    field(id).dispatchEvent(new Event(event, { bubbles: true }))
  }
  const key = (id, value) => point(id).dispatchEvent(new KeyboardEvent('keydown', { key: value, bubbles: true }))
  return { archive, host, field, point, input, key }
}

it('seeds a reverse selection with only the played strings and opens its original beat from the diagram strip', () => {
  const pos = { ...at, beat: 1, anchor: 1, anchorBeat: 0 }
  const { archive, field } = page(pos)
  const staff = archive.current.score.tracks[0].staves[0]
  expect(selectedFrets(staff, pos)).toEqual([{ string: 1, fret: 1 }, { string: 2, fret: 0 }])
  field('save').click()
  const copy = openGpArchive(archive.current.bytes, { engine, zip })
  expect(current(copy)).toBeUndefined()
  const diagram = atDiagram(copy.current.tree, copy.current.score, pos)
  expect(diagram.points.map(p => p.text)).toEqual(['F', 'B'])
  const strip = document.createElement('section')
  let chosen
  showDiagrams(strip, copy.current, at, next => { chosen = next })
  expect(strip.hidden).toBe(false)
  strip.querySelector('button').click()
  expect(chosen).toEqual({ voice: 0, beat: 1, note: 0 })
  showDiagrams(strip, copy.current, { ...at, bar: 1 }, () => {})
  expect(strip.hidden).toBe(true)
  field('remove').click()
  expect(archive.current.tree.diagrams.size).toBe(0)
  archive.undo()
  expect(atDiagram(archive.current.tree, archive.current.score, pos)).toEqual(diagram)
})

it('edits an individual point, its orientation and a scale spelling without inserting notes', async () => {
  const { archive, field, point, key, input } = page()
  const pitches = a => a.current.score.tracks[0].staves[0].bars[0].voices[0].beats.flatMap(b => b.notes.map(n => n.realValue))
  const before = pitches(archive)
  expect(field('tonic').value).toBe('F')
  field('populate').click()
  expect(point('1:6').textContent).toContain('Bb')
  expect(point('1:1').querySelector('path')).not.toBeNull()
  key('1:6', 'Delete')
  expect(point('1:6').getAttribute('aria-pressed')).toBe('false')
  key('1:6', 'Enter')
  input('text', '<&', 'input')
  input('symbol', 'square', 'input')
  input('fill', '#be4036', 'input')
  field('vertical').click()
  input('name', '<script> ⚑')
  field('save').click()
  const diagram = current(archive)
  expect(diagram.vertical).toBe(true)
  expect(diagram.points.find(p => p.string === 1 && p.fret === 6)).toMatchObject({
    text: '<&', symbol: 'square', fill: '#be4036',
  })
  expect(pitches(archive)).toEqual(before)
  const svg = scalePicture(diagram)
  expect(svg.querySelector('script')).toBeNull()
  expect(svg.querySelector('title').textContent).toBe('<script> ⚑')
  expect(svg.querySelector('[role=button]')).toBeNull()
  const { width, height } = scaleSize(diagram)
  expect(svg.getAttribute('viewBox')).toBe([0, 0, width, height].join(' '))
  const reader = new FileReader()
  const contents = await new Promise((resolve, reject) => {
    reader.onload = () => resolve(reader.result)
    reader.onerror = () => reject(reader.error)
    reader.readAsText(scaleFile(diagram))
  })
  const doc = new DOMParser().parseFromString(contents, 'image/svg+xml')
  expect(doc.documentElement.localName).toBe('svg')
  expect(doc.querySelector('script')).toBeNull()
  expect(doc.querySelector('title').textContent).toBe(diagram.name)
})

it('requires an explicit choice before dropping hidden points and refuses impossible fret windows', () => {
  const { archive, field, input } = page()
  const original = archive.current
  input('first', '1')
  expect(field('trim').hidden).toBe(false)
  field('save').click()
  expect(archive.current).toBe(original)
  input('first', '126')
  field('save').click()
  expect(archive.current).toBe(original)
  input('first', '1')
  field('trim').click()
  field('save').click()
  expect(current(archive).points).toHaveLength(0)
})
