import { attr, children, field, integer, one, refs, textOf } from './gp-tree.mjs'
import { insertion } from './gp-range-structure.mjs'
import { relocateEvents, point } from './gp-continuity.mjs'

// Each new measure keeps the selected meter and key. Section names,
// jumps, repeats and holds stay on the original attack or boundary.
export function copyMaster(current) {
  const measure = current.cloneNode(true)
  for (const key of ['Repeat', 'AlternateEndings', 'Directions', 'Section', 'DoubleBar']) one(measure, key)?.remove()
  return measure
}

function emptyStaff(tree, bar) {
  for (const tag of ['SimileMark', 'XProperties']) one(bar, tag)?.remove()
  tree.setLinks(bar, 'Voices', Array(Math.max(1, refs(bar, 'Voices').length)).fill('-1'))
  return bar
}

// A bar reference belongs to a single staff and a voice to a single bar.
// Beats inside a duplicated voice still use copy-on-write.
export function anotherBar(tree, id, blank) {
  if (id === '-1') return id
  const bar = tree.create('Bars', tree.row('Bars', id))
  if (blank) emptyStaff(tree, bar)
  else tree.setLinks(bar, 'Voices', refs(bar, 'Voices').map(voiceId =>
    voiceId === '-1' ? voiceId : attr(tree.create('Voices', tree.row('Voices', voiceId)), 'id')))
  return attr(bar, 'id')
}

function checkSize(measure, staves, count, limit) {
  const writer = new XMLSerializer(), encoder = new TextEncoder()
  const bytes = node => encoder.encode(writer.serializeToString(node)).length
  // New bar IDs can be longer. The archive checks the complete size again
  // after writing those IDs, other entries and any updated timers.
  if ((bytes(measure) + staves.reduce((sum, bar) => sum + bytes(bar), 0)) * count > limit)
    throw new Error('빈 마디를 넣으면 악보 읽기 한도를 넘습니다. 마디 수를 줄이세요.')
}

function shiftLyrics(tree, before, count) {
  for (const id of tree.parts.keys()) {
    const part = tree.row('Tracks', id)
    for (const lyrics of children(part, 'Lyrics')) for (const line of children(lyrics, 'Line')) {
      if (!textOf(line, 'Text')) continue
      if (children(line, 'Offset').length > 1) throw new Error('가사 시작 마디가 두 곳에 기록되어 있습니다.')
      const start = integer(Number(textOf(line, 'Offset')), 0, tree.masters.length - 1, '가사 시작 마디')
      if (start >= before) field(line, 'Offset', start + count)
    }
  }
}

function shiftEvents(tree, before, count) {
  const track = one(tree.root, 'MasterTrack')
  const first = before === 0 && children(one(track, 'Automations'), 'Automation').map(point)
    .find(event => event?.type === 'Tempo' && event.index === 0 && event.position === 0)
  const tempo = first && first.node.cloneNode(true)
  relocateEvents(tree, before, count)
  if (tempo) {
    // Start the empty lead-in at the original speed. Only the original
    // downbeat carries the printed text and any transition from it.
    field(tempo, 'Linear', 'false')
    field(tempo, 'Visible', 'false')
    one(tempo, 'Text')?.remove()
    first.node.before(tempo)
  }
}

// Insert every staff in one pass so tempo and backing events are shifted
// exactly once, even when reflow needs a long run of extra measures.
export function insertBlanks(tree, score, index, before, count, limit) {
  const current = tree.masters[index]
  if (!current) throw new Error('편집할 마디를 선택하세요.')
  insertion(tree, score, before)
  const ids = refs(current, 'Bars')
  const slots = score.tracks.reduce((n, track) => n + track.staves.length, 0)
  if (ids.length !== slots || ids.includes('-1'))
    throw new Error('모든 보표에 기준 마디가 있어야 새 마디를 넣을 수 있습니다.')
  const measure = copyMaster(current)
  one(measure, 'Fermatas')?.remove()
  const staves = ids.map(id => emptyStaff(tree, tree.row('Bars', id).cloneNode(true)))
  if (count > 1) checkSize(measure, staves, count, limit)
  shiftLyrics(tree, before, count)
  shiftEvents(tree, before, count)
  const parent = one(tree.root, 'MasterBars')
  const next = tree.masters[before] ?? null
  const fragment = tree.doc.createDocumentFragment()
  for (let i = 0; i < count; i++) {
    const copy = measure.cloneNode(true)
    tree.setLinks(copy, 'Bars', staves.map(bar => attr(tree.create('Bars', bar), 'id')))
    fragment.appendChild(copy)
  }
  parent.insertBefore(fragment, next)
  tree.masters = children(parent, 'MasterBar')
}
