import { append, attr, child, children, field, gpPlace, one, property, sameGpXml, textOf } from './gp-tree.mjs'
import { checkedDiagram, diagramInstrument, fingerNames, fretRows, notesFor } from './gp-chord-shape.mjs'
import { checkVoices, rhythm } from './gp-voice-assist-check.mjs'

const collection = 'DiagramCollection'
const legacyCollection = 'ChordCollection'
const workingSet = 'DiagramWorkingSet'
const flags = ['showName', 'showDiagram', 'showFingering']
const same = (a, b) => a.length === b.length && a.every((value, i) => value === b[i])
const staffNode = (place, pos) => children(one(place.part, 'Staves'), 'Staff')[pos.staff]
const entry = (owner, key) => children(one(owner, 'Properties'), 'Property')
  .filter(node => attr(node, 'name') === key).flatMap(node => children(one(node, 'Items'), 'Item'))

// The GP reader also accepts collections owned by the whole track. A
// conflicting id at two scopes must never cause us to delete either item.
function findDefinition(place, pos, id) {
  const matches = []
  for (const owner of [staffNode(place, pos), place.part]) {
    for (const key of [collection, legacyCollection]) {
      for (const item of entry(owner, key)) if (attr(item, 'id') === id) matches.push({ owner, item })
    }
  }
  return matches.length === 1 ? matches[0] : null
}

export function chordItem(place, pos, beat) {
  const item = findDefinition(place, pos, beat.chordId)?.item
  if (!beat.chord || !item || attr(item, 'name') !== beat.chord.name || children(item, 'Diagram').length > 1)
    throw new Error('박에 연결된 코드 도표를 구별할 수 없습니다.')
  return item
}

// alphaTab's Chord reports barres but does not expose individual fingers.
export function chordFingers(place, pos, beat) {
  const strings = beat.chord.strings
  const values = strings.map(() => '')
  const item = findDefinition(place, pos, beat.chordId)?.item
  const fingering = one(one(item, 'Diagram'), 'Fingering')
  for (const position of children(fingering, 'Position')) {
    const line = attr(position, 'string')
    if (!line) continue
    const index = strings.length - 1 - Number(line)
    const raw = attr(position, 'finger')
    const finger = raw === 'Rank' ? 'Ring' : raw
    if (strings[index] > 0 && fingerNames.has(finger)) values[index] = finger
  }
  return values
}

function sameShape(place, pos, beat, value) {
  const chord = beat.chord
  return chord && chord.name === value.name && chord.firstFret === value.firstFret &&
    same(chord.strings, value.strings) && same(chordFingers(place, pos, beat), value.fingers)
}

const sameDisplay = (chord, value) => flags.every(key => chord[key] === value[key])

function element(parent, tag, attributes) {
  const node = append(parent, tag)
  for (const [name, value] of Object.entries(attributes)) node.setAttribute(name, String(value))
  return node
}

function container(owner, key) {
  const prop = property(owner, key) ?? element(child(owner, 'Properties'), 'Property', { name: key })
  return child(prop, 'Items')
}

function writeDiagram(item, { strings, firstFret, fingers }) {
  const baseFret = firstFret - 1
  const diagram = element(item, 'Diagram', {
    stringCount: strings.length, fretCount: fretRows, baseFret, barStates: strings.map(() => 1).join(' '),
  })
  // GPIF counts from the lowest string and stores offsets from the
  // base fret, even when the sounding position is an open string.
  const position = i => ({ string: strings.length - i - 1, fret: strings[i] - baseFret })
  for (const [i, fret] of strings.entries()) if (fret >= 0) element(diagram, 'Fret', position(i))
  const hand = append(diagram, 'Fingering')
  for (const [i, finger] of fingers.entries()) if (finger) element(hand, 'Position', { ...position(i), finger })
  return diagram
}

function setDisplay(diagram, options) {
  for (const key of flags) {
    const name = key[0].toUpperCase() + key.slice(1)
    const matching = children(diagram, 'Property').filter(node => attr(node, 'name') === name)
    if (!matching.length) matching.push(element(diagram, 'Property', { name, type: 'bool' }))
    for (const node of matching) node.setAttribute('value', String(options[key]))
  }
}

function addDefinition(place, pos, source, id, value) {
  const stave = staffNode(place, pos)
  const single = place.staff.track.staves.length === 1
  const hasLibrary = owner => property(owner, collection) ?? property(owner, legacyCollection)
  if (!stave && !single) throw new Error('이 파일에서는 보표별 코드 도표를 따로 저장할 수 없습니다.')
  const owner = single && !hasLibrary(stave) && hasLibrary(place.part) ? place.part : stave ?? place.part
  const key = attr(hasLibrary(owner), 'name') || collection
  const list = container(owner, key)
  // For a visibility-only edit keep the original degree spellings,
  // finger encodings and properties the reader does not expose.
  let item, diagram
  if (sameShape(place, pos, source, value)) {
    if (sameDisplay(source.chord, value)) throw new Error('이미 이 박에 같은 도표가 있습니다.')
    const original = findDefinition(place, pos, source.chordId)
    if (!original) throw new Error('기존 도표의 표시 설정을 구별할 수 없습니다.')
    item = list.appendChild(original.item.cloneNode(true))
    item.setAttribute('id', id)
    diagram = one(item, 'Diagram')
  } else {
    item = element(list, 'Item', { id, name: value.name })
    // An imported zero-string diagram can carry display settings even on
    // a piano staff. A plain name still needs no Diagram element.
    if (value.strings.length || value.firstFret !== 1 || value.showDiagram || value.showFingering || !value.showName)
      diagram = writeDiagram(item, value)
  }
  if (diagram) setDisplay(diagram, value)
  container(owner, workingSet).appendChild(item.cloneNode(true))
}

// Entries imported from disk may belong to the musician's library even
// without a reference. Only retire an unused diagram created by this open
// archive. Its symbol identity survives undo/redo and changes on reopen.
const created = new WeakMap()
function retire(place, pos, source, archiveId, selected) {
  const id = source.chordId
  if (!created.get(archiveId)?.has(id)) return false
  const definition = findDefinition(place, pos, id)
  if (!definition) return false
  const { owner, item } = definition
  if (owner === place.part && place.staff.track.staves.length !== 1) return false
  for (const bar of place.staff.bars) for (const voice of bar.voices) {
    if (voice.beats.some(beat => beat !== source && beat.chordId === id && !selected?.has(beat))) return false
  }
  for (const mirror of entry(owner, workingSet)) if (sameGpXml(mirror, item)) mirror.remove()
  item.remove()
  return true
}

function newId(score) {
  const id = crypto.randomUUID()
  if (score.tracks.some(track => track.staves.some(staff => staff.hasChord(id))))
    throw new Error('새 도표의 번호가 이미 쓰입니다.')
  return id
}

function fail() {
  throw new Error('다시 연 악보에서 코드 도표나 연결이 달라져 편집을 취소했습니다.')
}

function checkDefinition(next, pos, id, value) {
  const after = gpPlace(next.tree, next.score, pos)
  const beat = after.bar.voices[pos.voice]?.beats[pos.beat]
  if (beat?.chordId !== id || id && !beat.chord) fail()
  if (!value) return
  chordItem(after, pos, beat)
  if (!sameShape(after, pos, beat, value) || !sameDisplay(beat.chord, value)) fail()
  for (const track of next.score.tracks) for (const staff of track.staves) {
    if (staff.hasChord(id) !== (staff === after.staff)) fail()
  }
  if (!created.has(next.archiveId)) created.set(next.archiveId, new Set())
  created.get(next.archiveId).add(id)
}

// A passage may also change the notes in this revision. Its pitch plan
// checks those changes, while all references in this group share one item.
export function replaceChordGroup(score, archiveId, rows, value) {
  const { place, pos, source } = rows[0]
  const id = newId(score)
  addDefinition(place, pos, source, id, value)
  const removed = retire(place, pos, source, archiveId, new Set(rows.map(row => row.source)))
  for (const row of rows) field(row.place.pulse, 'Chord', id)
  return { id, removed, check: next => checkDefinition(next, pos, id, value) }
}

function checkEdit(score, place, pos, source, id, value, removed) {
  // Project the one expected reference change onto the common check for
  // note values, attack times, lyrics, links and all other voices.
  const voices = [...place.bar.voices], voice = voices[pos.voice], beats = [...voice.beats]
  const expected = Object.fromEntries(rhythm.map(key => [key, source[key]]))
  beats[pos.beat] = { ...expected, chordId: id, notes: source.notes, lyrics: source.lyrics, playbackStart: source.playbackStart }
  voices[pos.voice] = { isEmpty: voice.isEmpty, beats }
  const check = checkVoices(score, { changes: new Map([[place.bar, { voices }]]) })
  return next => {
    check(next)
    for (const track of score.tracks) for (const staff of track.staves) {
      const saved = next.score.tracks[track.index].staves[staff.index]
      for (const [key, chord] of staff.chords ?? []) {
        if (removed && staff === place.staff && key === source.chordId) {
          if (saved.hasChord(key)) fail()
        } else if (saved.getChord(key)?.uniqueId !== chord.uniqueId) fail()
      }
    }
    checkDefinition(next, pos, id, value)
  }
}

function editChord(pos, resolve) {
  return (tree, score, views, archiveId) => {
    const place = gpPlace(tree, score, pos, 'beat')
    const source = place.bar.voices[pos.voice]?.beats[pos.beat]
    if (!place.pulse || !source || children(place.pulse, 'Chord').length > 1 ||
        textOf(place.pulse, 'Chord') !== (source.chordId ?? ''))
      throw new Error('도표를 붙일 박을 다시 고르세요.')
    const { id, value } = resolve({ place, tree, score })
    if (id === source.chordId) throw new Error(id ? '이미 이 박에 연결한 도표입니다.' : '이 박에는 코드가 없습니다.')
    if (value) addDefinition(place, pos, source, id, value)
    const removed = retire(place, pos, source, archiveId)
    field(place.pulse, 'Chord', id)
    return checkEdit(score, place, pos, source, id, value, removed)
  }
}

export function setChord(pos, value) {
  return editChord(pos, ({ tree, score }) => {
    if (value === null) return { id: null }
    return { id: newId(score), value: checkedDiagram(tree, score, pos, value) }
  })
}

export function linkChord(pos, id) {
  return editChord(pos, ({ place, tree, score }) => {
    const chord = place.staff.getChord(id)
    if (typeof id !== 'string' || !id || !chord || !findDefinition(place, pos, id))
      throw new Error('이 보표의 도표 목록에서 다시 고르세요.')
    if (chord.strings.length) notesFor(diagramInstrument(tree, score, pos), chord.strings)
    return { id }
  })
}
