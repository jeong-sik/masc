import { append, attr, child, children, field, gpPlace, one, property, textOf } from './gp-tree.mjs'
import { checkedDiagram, diagramInstrument, fingerNames, fretRows, notesFor } from './gp-chord-shape.mjs'
import { checkVoices, rhythm } from './gp-voice-assist-check.mjs'

const collection = 'DiagramCollection'
const legacyCollection = 'ChordCollection'
const workingSet = 'DiagramWorkingSet'
const flags = ['showName', 'showDiagram', 'showFingering']
const same = (a, b) => a.length === b.length && a.every((value, i) => value === b[i])
const staffNode = (place, pos) => children(one(place.part, 'Staves'), 'Staff')[pos.staff]
const entry = (owner, key) => children(one(property(owner, key), 'Items'), 'Item')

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

// alphaTab's Chord reports barres but does not expose individual fingers.
export function chordFingers(place, pos, beat) {
  const strings = beat.chord.strings
  const values = strings.map(() => '')
  const item = findDefinition(place, pos, beat.chordId)?.item
  const fingering = one(one(item, 'Diagram'), 'Fingering')
  for (const position of children(fingering, 'Position')) {
    const index = strings.length - 1 - Number(attr(position, 'string'))
    const raw = attr(position, 'finger')
    const finger = raw === 'Rank' ? 'Ring' : raw
    if (strings[index] > 0 && fingerNames.has(finger)) values[index] = finger
  }
  return values
}

function sameDefinition(place, pos, beat, value) {
  const chord = beat.chord
  return chord && chord.name === value.name && chord.firstFret === value.firstFret &&
    flags.every(key => chord[key] === value[key]) && same(chord.strings, value.strings) &&
    same(chordFingers(place, pos, beat), value.fingers)
}

function element(parent, tag, attributes) {
  const node = append(parent, tag)
  for (const [name, value] of Object.entries(attributes)) node.setAttribute(name, String(value))
  return node
}

function container(owner, key) {
  const prop = property(owner, key) ?? element(child(owner, 'Properties'), 'Property', { name: key })
  return child(prop, 'Items')
}

function writeDiagram(item, { strings, firstFret, fingers, ...options }) {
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
  for (const key of flags) {
    const name = key[0].toUpperCase() + key.slice(1)
    element(diagram, 'Property', { name, type: 'bool', value: options[key] })
  }
}

function addDefinition(place, pos, id, value) {
  const stave = staffNode(place, pos)
  const single = place.staff.track.staves.length === 1
  const hasLibrary = owner => property(owner, collection) ?? property(owner, legacyCollection)
  if (!stave && !single) throw new Error('이 파일에서는 보표별 코드 도표를 따로 저장할 수 없습니다.')
  const owner = single && !hasLibrary(stave) && hasLibrary(place.part) ? place.part : stave ?? place.part
  const key = attr(hasLibrary(owner), 'name') || collection
  const item = element(container(owner, key), 'Item', { id, name: value.name })
  if (value.strings.length) writeDiagram(item, value)
  container(owner, workingSet).appendChild(item.cloneNode(true))
}

// Entries imported from disk may belong to the musician's library even
// without a reference. Only retire an unused diagram created by this open
// archive. Its symbol identity survives undo/redo and changes on reopen.
const created = new WeakMap()
function retire(place, pos, source, archiveId) {
  const id = source.chordId
  if (!created.get(archiveId)?.has(id)) return false
  const definition = findDefinition(place, pos, id)
  if (!definition) return false
  const { owner, item } = definition
  if (owner === place.part && place.staff.track.staves.length !== 1) return false
  for (const bar of place.staff.bars) for (const voice of bar.voices) {
    if (voice.beats.some(beat => beat !== source && beat.chordId === id)) return false
  }
  for (const mirror of entry(owner, workingSet)) if (mirror.isEqualNode(item)) mirror.remove()
  item.remove()
  return true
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
    const after = gpPlace(next.tree, next.score, pos)
    const beat = after.bar.voices[pos.voice].beats[pos.beat]
    const fail = () => { throw new Error('다시 연 악보에서 코드 도표나 연결이 달라져 편집을 취소했습니다.') }
    if (beat.chordId !== id || id && !beat.chord) fail()
    for (const track of score.tracks) for (const staff of track.staves) {
      const saved = next.score.tracks[track.index].staves[staff.index]
      for (const [key, chord] of staff.chords ?? []) {
        if (removed && staff === place.staff && key === source.chordId) {
          if (saved.hasChord(key)) fail()
        } else if (saved.getChord(key)?.uniqueId !== chord.uniqueId) fail()
      }
    }
    if (!value) return
    if (!sameDefinition(after, pos, beat, value)) fail()
    if (!created.has(next.archiveId)) created.set(next.archiveId, new Set())
    created.get(next.archiveId).add(id)
  }
}

function editChord(pos, resolve) {
  return (tree, score, views, archiveId) => {
    const place = gpPlace(tree, score, pos, 'beat')
    const source = place.bar.voices[pos.voice]?.beats[pos.beat]
    if (!place.pulse || !source || children(place.pulse, 'Chord').length > 1 ||
        textOf(place.pulse, 'Chord') !== (source.chordId ?? ''))
      throw new Error('도표를 붙일 박을 다시 고르세요.')
    const { id, value } = resolve(place, tree, score)
    if (id === source.chordId) throw new Error(id ? '이미 이 박에 연결한 도표입니다.' : '이 박에는 코드가 없습니다.')
    if (value && sameDefinition(place, pos, source, value)) throw new Error('이미 이 박에 같은 도표가 있습니다.')
    if (value) addDefinition(place, pos, id, value)
    const removed = retire(place, pos, source, archiveId)
    field(place.pulse, 'Chord', id)
    return checkEdit(score, place, pos, source, id, value, removed)
  }
}

export function setChord(pos, value) {
  return editChord(pos, (place, tree, score) => {
    if (value === null) return { id: null }
    const id = crypto.randomUUID()
    if (place.staff.hasChord(id)) throw new Error('새 도표의 번호가 이미 쓰입니다.')
    return { id, value: checkedDiagram(tree, score, pos, value) }
  })
}

export function linkChord(pos, id) {
  return editChord(pos, (place, tree, score) => {
    const chord = place.staff.getChord(id)
    if (typeof id !== 'string' || !id || !chord || !findDefinition(place, pos, id))
      throw new Error('이 보표의 도표 목록에서 다시 고르세요.')
    if (chord.strings.length) notesFor(diagramInstrument(tree, score, pos), chord.strings)
    return { id }
  })
}
