// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { readSmf } from '../../lib/music-player/smf'
import { MESSAGE, playbackTiming, songForRange, songOf } from '../../lib/music-player/song'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setAutomation } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { children, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const reopen = bytes => openGpArchive(bytes, { engine, zip })
function open(source) {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(source, new engine.Settings())
  return reopen(new engine.exporter.Gp7Exporter().export(input.readScore()))
}

function metronome(archive, startTick, endTick) {
  const smf = readSmf(archive.performance().bytes)
  const wish = { speed: 100, fixedBpm: 120, repeat: null, metronome: true, countIn: true }
  const { map } = playbackTiming(smf, 48000, wish)
  const live = songOf(1, smf, map, wish, startTick)
  const print = songForRange(smf, map, { startTick, endTick }, wish)
  return { live, print }
}

const clicks = line => Array.from(line.time).filter((at, index) => line.messages[MESSAGE * index + 1] === 0x99)

it('counts three eighths in the second ending in both the full take and the printed range', () => {
  const score = open(String.raw`\ro \ts 4 4 :1 0.1 | \ae 1 \rc 2 \ts 3 8 :8 0.1 r r | \ae 2 \ts 3 8 :8 0.1 r r`)
  const { live, print } = metronome(score, 9120, 10560)
  expect(clicks(live.line)).toEqual([0, 24000, 48000, 72000, 96000, 108000, 120000,
    132000, 156000, 180000, 204000, 228000, 240000, 252000])
  expect(clicks(print.line)).toEqual([228000, 240000, 252000])
  for (const song of [live, print]) {
    expect(song.countIn.end).toBe(36000)
    expect(clicks(song.countIn)).toEqual([0, 12000, 24000])
  }
})

it('keeps the first full bar on the downbeat after a pickup', () => {
  const score = open(String.raw`\ac \ts 3 4 :8 0.1 | :4 0.1 r r | :4 0.1 r r`)
  const { live, print } = metronome(score, 480, 3360)
  expect(clicks(live.line)).toEqual([0, 12000, 36000, 60000, 84000, 108000, 132000])
  expect(clicks(print.line)).toEqual([12000, 36000, 60000])
  expect(live.countIn.end).toBe(72000)
})

function pedals(editor) {
  const { events } = midiSourcePattern(importMidiSource(editor.performance().bytes))
  return events.filter(e => e.kind === 'channel' && (e.bytes[0] & 0xf0) === 0xb0 && e.bytes[1] === 64)
    .map(e => [e.tick, e.bytes[2]])
}

it('links multiple pedal gestures by bar position when entered backwards and after saving', () => {
  const editor = open(String.raw`\track "Keys" \staff{score} \tuning piano \instrument 0 :4 c4 r r r | :4 c4 r r r`)
  const original = editor.current.bytes.slice()
  const motion = [[0.75, 'up'], [0.5, 'down'], [0.25, 'up'], [0, 'down']]
  for (const [ratio, value] of motion) editor.edit(setAutomation(at, 'SustainPedal', ratio, value))
  const first = [[0, 127], [960, 0], [1920, 127], [2880, 0]]
  expect(pedals(reopen(editor.current.bytes))).toEqual(first)
  editor.edit(setAutomation(at, 'SustainPedal', 0.75, null))
  expect(pedals(editor).at(-1)).toEqual([7680, 0])
  editor.undo()
  expect(pedals(editor)).toEqual(first)
  for (const _ of motion) editor.undo()
  expect(pedals(editor)).toEqual([])
  expect(Array.from(editor.current.bytes)).toEqual(Array.from(original))
})

it('inserts a tempo before a later point and replaces the matching position only once', () => {
  const editor = open(String.raw`\tempo 100 :4 0.1 r r r`)
  for (const [ratio, value] of [[0.75, 90], [0.25, 110], [0.25, 120]])
    editor.edit(setAutomation(at, 'Tempo', ratio, value, false, '2'))
  const { tree, score } = reopen(editor.current.bytes).current
  const points = children(one(one(tree.root, 'MasterTrack'), 'Automations'), 'Automation')
    .filter(item => textOf(item, 'Type') === 'Tempo')
  expect(points.map(item => Number(textOf(item, 'Position')))).toEqual([0, 0.25, 0.75])
  expect(score.masterBars[0].tempoAutomations.map(item => item.value)).toEqual([100, 120, 90])
})
