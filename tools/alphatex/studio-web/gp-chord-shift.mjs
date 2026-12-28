import { chordShapes, inspectShape } from './chord-shapes.mjs'
import { checkedDiagram, checkWindow, diagramInstrument, fingerGroups, fretRows,
  notesFor, positionsOf, suggestedFingers } from './gp-chord-shape.mjs'
import { chordFingers, chordItem } from './gp-chord.mjs'
import { attr, children, one } from './gp-tree.mjs'
import { hearingAt, readChordDefinition } from './harmony.mjs'

const tone = pitch => hearingAt({ tensions: [] }, pitch)
const lowest = notes => Math.min(...notes.map(note => note.pitch))
const highPitch = 127

// The importer can silently substitute string zero or fret zero on malformed
// input. Do not turn a guessed position into the musician's new diagram.
function readFingers(place, pos, source) {
  const diagram = one(chordItem(place, pos, source), 'Diagram')
  const { strings, firstFret } = source.chord
  const fingers = chordFingers(place, pos, source)
  if (!diagram) return fingers
  if (children(diagram, 'Fingering').length > 1 ||
      diagram.hasAttribute('stringCount') && Number(attr(diagram, 'stringCount')) !== strings.length ||
      diagram.hasAttribute('baseFret') && Number(attr(diagram, 'baseFret')) !== firstFret - 1)
    throw new Error('코드 도표의 줄 수와 첫 프렛, 운지 설정을 확인하세요.')
  function check(nodes, finger) {
    const used = new Set()
    for (const node of nodes) {
      const line = attr(node, 'string'), fret = attr(node, 'fret')
      const index = strings.length - Number(line) - 1
      if (!line.trim() || !fret.trim() || !Number.isInteger(index) || index < 0 || index >= strings.length || used.has(index)
        || strings[index] !== firstFret - 1 + Number(fret))
        throw new Error('코드 도표의 줄과 프렛을 구별할 수 없습니다.')
      if (finger && !fingers[index] && attr(node, 'finger') !== 'None')
        throw new Error('코드 도표의 손가락을 읽을 수 없습니다.')
      used.add(index)
    }
  }
  check(children(diagram, 'Fret'), false)
  check(children(one(diagram, 'Fingering'), 'Position'), true)
  fingerGroups(strings, fingers)
  return fingers
}

function slide(instrument, notes, step, fingers) {
  const moved = notes.map(({ string, pitch, fret }) => ({ string, pitch: pitch + step, fret: fret + step }))
  if (moved.some(n => n.fret < 0 || n.fret > instrument.frets - instrument.capo)) return
  const shape = inspectShape(moved)
  if (shape.low && shape.high - shape.low >= fretRows) return
  const strings = positionsOf(instrument, moved)
  const automatic = suggestedFingers(shape, strings.length)
  let hand = fingers.map((finger, i) => strings[i] > 0 ? finger : '')
  // Open strings now share the lowest fret. Barre them with a free index
  // finger before considering a different assignment for the whole shape.
  const opens = notes.filter(note => !note.fret)
  if (opens.length) {
    if (!hand.some(Boolean) || hand.includes('Index')) hand = automatic
    else for (const note of opens) hand[note.string - 1] = 'Index'
  }
  if (shape.groups.length && !automatic.some(Boolean) && moved.some(n => n.fret && !hand[n.string - 1])) return
  return { strings, fingers: hand }
}

function sounding(notes, step) {
  const tones = new Map()
  for (const { pitch } of notes) {
    const note = tone(pitch + step)
    tones.set(note.pc, note)
  }
  return { bottom: lowest(notes) + step, tones, count: notes.length }
}

// Use the actual strings, including omissions and a non-root bass. A new
// shape may use another octave, but cannot invent or drop a pitch class.
function refinger(instrument, name, { tones, bottom, count }) {
  const request = { chord: readChordDefinition(name).core, missing: [], tones: [...tones.values()], bass: tone(bottom) }
  const choices = chordShapes(instrument, request, { double: count > tones.size })
  const distance = shape => Math.abs(lowest(shape.notes) - bottom)
  const difference = shape => Math.abs(shape.notes.length - count)
  const best = choices.sort((a, b) => distance(a) - distance(b) || difference(a) - difference(b))[0]
  if (!best) throw new Error('이 악기의 프렛 범위에서 구성음과 베이스를 유지하는 운지를 찾을 수 없습니다.')
  return { strings: positionsOf(instrument, best.notes) }
}

export function shiftedDiagram(tree, score, place, pos, source, name, step) {
  const { strings, firstFret, showName, showDiagram, showFingering } = source.chord
  const display = { showName, showDiagram, showFingering }
  const fingers = readFingers(place, pos, source)
  if (!strings.length) return { name, strings, firstFret, fingers, ...display }
  const instrument = diagramInstrument(tree, score, pos)
  const notes = notesFor(instrument, strings)
  checkWindow(instrument, inspectShape(notes), firstFret)
  if (!notes.length) return { name, strings, firstFret, fingers, ...display }
  if (notes.some(note => note.pitch + step < 0 || note.pitch + step > highPitch))
    throw new Error('코드 운지의 실음이 MIDI 음역을 벗어납니다.')
  const target = sounding(notes, step)
  const moved = slide(instrument, notes, step, fingers) ?? refinger(instrument, name, target)
  const actual = sounding(notesFor(instrument, moved.strings), 0)
  if (tone(actual.bottom).pc !== tone(target.bottom).pc || actual.tones.size !== target.tones.size ||
      [...target.tones.keys()].some(pc => !actual.tones.has(pc)))
    throw new Error('이조한 도표의 구성음이나 베이스가 달라졌습니다.')
  return { ...checkedDiagram(tree, score, pos, { name, ...moved }), ...display }
}
