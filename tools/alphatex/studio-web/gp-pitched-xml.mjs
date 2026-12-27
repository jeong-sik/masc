import { attr, child, children, editableHeads, gpPlace, gpTree, one, property, setProperty } from './gp-tree.mjs'
import { keepTies } from './gp-export-notation.mjs'
import { encodedInput, exportableScore, pitchedStaves, restorePitched } from './gp-staff-input.mjs'

const missing = () => { throw new Error('GP의 음높이와 운지를 원래 보표에 연결할 수 없습니다.') }
const stavesOf = (tree, track) => children(one(tree.row('Tracks', tree.order[track]), 'Staves'), 'Staff')
const decoder = new TextDecoder('utf-8', { fatal: true })
const encoder = new TextEncoder()
const scorePath = 'Content/score.gpif'

function notesOf(score, rows) {
  const positions = []
  for (const [track, staff] of rows)
    for (const bar of score.tracks[track].staves[staff].bars)
      for (const voice of bar.voices) for (const beat of voice.beats) for (const note of beat.notes)
        positions.push({ track, staff, bar: bar.index, voice: voice.index, beat: beat.index, note: note.index })
  return positions
}

const noteAt = (score, pos) => score.tracks[pos.track]?.staves[pos.staff]?.bars[pos.bar]
  ?.voices[pos.voice]?.beats[pos.beat]?.notes[pos.note]

// The logical XML in the editor has the same shape as notes entered with
// the keyboard. Its GP download and the original file retain string positions.
export function editPitched(engine, score, tree, encoded) {
  const rows = restorePitched(engine, score, encoded)
  if (!rows.length) return
  for (const [track, staff] of rows) {
    const stave = stavesOf(tree, track)[staff]
    if (!stave) missing()
    property(stave, 'Tuning')?.remove()
  }
  const positions = notesOf(score, rows)
  const heads = editableHeads(tree, score, positions)
  for (const [index, head] of heads.entries()) {
    if (!head) missing()
    const note = noteAt(score, positions[index])
    setProperty(head, 'String', 'String', null)
    setProperty(head, 'Fret', 'Fret', null)
    setProperty(head, 'Octave', 'Number', note.octave)
    setProperty(head, 'Tone', 'Step', note.tone)
  }
}

function donorTree(engine, zip, score) {
  const file = exportableScore(engine, score)
  const entry = zip.unzipSync(file, { filter: item => item.name === scorePath })[scorePath]
  return gpTree(new DOMParser().parseFromString(decoder.decode(entry), 'application/xml'))
}

// The GP exporter owns fingering. Copy only its encoding of string positions
// so reordering parts cannot replace metadata, automations or opaque GP data.
export function writePitched(engine, zip, { tree, score }) {
  const rows = pitchedStaves(score)
  if (!rows.length) return null
  const doc = tree.doc.cloneNode(true)
  const target = gpTree(doc)
  const positions = notesOf(score, rows)
  const donor = donorTree(engine, zip, score)
  keepTies(donor, score, rows)
  for (const [track, staff] of rows) {
    const from = property(stavesOf(donor, track)[staff], 'Tuning')
    if (!from) continue // An empty piano staff has no technical tuning.
    const to = stavesOf(target, track)[staff]
    if (!to || property(to, 'Tuning')) missing()
    child(to, 'Properties').appendChild(doc.importNode(from, true))
  }
  const heads = editableHeads(target, score, positions)
  for (const [i, pos] of positions.entries()) {
    const from = gpPlace(donor, score, pos).head
    const to = heads[i]
    if (!from || !to || !property(from, 'Fret') || !property(from, 'String')) missing()
    const props = child(to, 'Properties')
    for (const node of children(props, 'Property')) {
      if (['String', 'Fret', 'Tone', 'Octave', 'Midi'].includes(attr(node, 'name'))) node.remove()
    }
    for (const key of ['String', 'Fret', 'Midi']) {
      const value = property(from, key)
      if (!value) missing()
      props.appendChild(doc.importNode(value, true))
    }
  }
  const xml = encoder.encode(new XMLSerializer().serializeToString(doc))
  const input = encodedInput(rows)
  return { xml, input, verify(bytes) {
    const copy = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
    restorePitched(engine, copy, input)
    if (notesOf(copy, rows).length !== positions.length) missing()
    const mapping = new Map()
    for (const pos of positions) {
      const original = noteAt(score, pos), next = noteAt(copy, pos)
      if (!next || next.realValue !== original.realValue ||
          next.displayValueWithoutBend !== original.displayValueWithoutBend) missing()
      mapping.set(original, next)
    }
    for (const [original, next] of mapping) {
      for (const link of ['tieOrigin', 'tieDestination'])
        if ((mapping.get(original[link]) ?? null) !== (next[link] ?? null)) missing()
    }
  } }
}
