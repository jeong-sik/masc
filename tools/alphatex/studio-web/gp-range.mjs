import { append, attr, children, field, gpTree, one, refs } from './gp-tree.mjs'
import { transfer } from './gp-transfer.mjs'
import { copyBarSettings } from './gp-harmony-edit.mjs'
import { relocateEvents } from './gp-continuity.mjs'
import { arrangeEvents, copyEvents } from './gp-range-events.mjs'
import { arrangeMix, copyMixSpan } from './gp-range-mix.mjs'
import { bindMix } from './gp-mix-edit.mjs'
import { pasteCopies } from './gp-paste-options.mjs'
import { checkInstruments, checkWritten, insertion, instruments, rememberBars, selection } from './gp-range-structure.mjs'

const clips = new WeakMap()
const partIdentities = tree => tree.order.map(id => tree.parts.get(id))

// The GP reader chains each voice to the same numbered slot in the
// following measure, including through empty measures. Change the width
// of the staff once, preserving holes and every occupied slot.
export function alignVoices(tree, staffSlot) {
  const rows = tree.masters.map(master => {
    const bar = tree.at(master, 'Bars', staffSlot)
    return { master, slots: refs(bar, 'Voices') }
  })
  const width = rows.reduce((n, row) => Math.max(n, row.slots.findLastIndex(id => id !== '-1') + 1), 1)
  for (const { master, slots } of rows) {
    if (slots.length === width) continue
    const measure = tree.at(master, 'Bars', staffSlot, true)
    if (!measure) throw new Error('이 보표의 마디를 찾을 수 없습니다.')
    while (slots.length < width) slots.push('-1')
    tree.setLinks(measure, 'Voices', slots.slice(0, width))
  }
}

// A bar reference has a single staff. A voice also belongs to one bar.
// Clone both when duplicating a measure, while beats still use copy-on-write.
export function anotherBar(tree, id, blank) {
  if (id === '-1') return id
  const bar = tree.create('Bars', tree.row('Bars', id))
  if (blank) {
    for (const tag of ['SimileMark', 'XProperties']) one(bar, tag)?.remove()
    tree.setLinks(bar, 'Voices', Array(Math.max(1, refs(bar, 'Voices').length)).fill('-1'))
  } else tree.setLinks(bar, 'Voices', refs(bar, 'Voices').map(voiceId =>
    voiceId === '-1' ? voiceId : attr(tree.create('Voices', tree.row('Voices', voiceId)), 'id')))
  return attr(bar, 'id')
}

export function copyWritten({ archiveId, tree, score }, first, last, { cut = false } = {}) {
  if (typeof archiveId !== 'symbol') throw new Error('복사할 악보를 다시 여세요.')
  selection(tree, score, first, last, 'copy')
  const end = last + 1
  const doc = tree.doc.implementation.createDocument(null, 'GPIF')
  const events = copyEvents(tree, first, end, doc, cut)
  field(append(doc.documentElement, 'MasterTrack'), 'Tracks', tree.order.join(' '))
  const bars = append(doc.documentElement, 'MasterBars')
  for (const master of tree.masters.slice(first, end)) bars.appendChild(doc.importNode(master, true))
  const snapshot = gpTree(doc)
  snapshot.masters.forEach((master, i) => copyBarSettings(tree, tree.masters[first + i], snapshot, master))
  transfer(tree, snapshot, snapshot.masters)
  const block = Object.freeze({ first, last, length: end - first })
  clips.set(block, {
    archiveId, tree: snapshot, tempo: score.tempo, instruments: instruments(tree, score), parts: partIdentities(tree),
    written: rememberBars(score, first, end), events, mix: copyMixSpan(tree, score, first, end),
  })
  return block
}

// Internally spans are half-open and always address the input order. Audio
// events and notation use the very same permutation, including on a move
// towards the end of the score.
const span = (start, end, clip) => ({ start, end, clip })
function arrange(tree, score, pieces, deleting) {
  const spans = pieces.filter(piece => piece.start !== piece.end)
  const mix = arrangeMix(tree, score, spans)
  if (deleting) {
    relocateEvents(tree, deleting.first, -deleting.length)
    if (deleting.first === 0) one(one(tree.root, 'MasterTrack'), 'Anacrusis')?.remove()
  } else arrangeEvents(tree, spans, score.tempo)
  const plan = [], masters = []
  for (const [piece, { start, end, clip }] of spans.entries()) {
    let rows
    if (!clip) rows = tree.masters.slice(start, end)
    else if (clip.measure) {
      rows = [clip.measure]
      copyBarSettings(tree, tree.masters[start], tree, clip.measure)
    } else {
      rows = clip.tree.masters.map(master => tree.doc.importNode(master, true))
      rows.forEach((master, i) => copyBarSettings(clip.tree, clip.tree.masters[i], tree, master))
      transfer(clip.tree, tree, rows)
    }
    const entries = clip ? clip.written : rememberBars(score, start, end)
    if (entries.length !== end - start || entries.length !== rows.length)
      throw new Error('원본과 읽어 들인 악보의 마디 수가 달라 편집을 취소했습니다.')
    for (const [i, entry] of entries.entries()) {
      masters.push(rows[i])
      plan.push({ ...entry, copy: clip ? piece + 1 : 0, omit: clip?.omit })
    }
  }
  const slots = score.tracks.reduce((n, track) => n + track.staves.length, 0)
  const parent = one(tree.root, 'MasterBars'), kept = new Set(masters)
  for (const node of tree.masters) if (!kept.has(node)) node.remove()
  let cursor = tree.masters.find(node => kept.has(node)) ?? null
  const widths = Array.from({ length: slots }, () => new Set())
  for (const master of masters) {
    const ids = refs(master, 'Bars')
    if (ids.length !== slots || ids.includes('-1'))
      throw new Error('각 마디에 모든 보표가 있어야 구간을 편집할 수 있습니다.')
    for (const [slot, id] of ids.entries()) widths[slot].add(refs(tree.row('Bars', id), 'Voices').length)
    if (master !== cursor) parent.insertBefore(master, cursor)
    else {
      do { cursor = cursor.nextElementSibling } while (cursor && cursor.localName !== 'MasterBar')
    }
  }
  tree.masters = masters
  bindMix(tree, mix)
  for (const [slot, width] of widths.entries()) if (width.size > 1) alignVoices(tree, slot)
  return checkWritten(masters, plan)
}

export function pasteWritten(block, before, options = {}) {
  return (tree, score, _views, archiveId, engine) => {
    const clip = clips.get(block)
    if (!clip || clip.archiveId !== archiveId)
      throw new Error('이 악보 창에서 복사한 마디만 붙여넣을 수 있습니다.')
    checkInstruments(tree, score, clip.instruments)
    insertion(tree, score, before)
    const copies = pasteCopies(clip, options, new engine.Settings().importer.maxDecodingBufferSize)
    const check = arrange(tree, score, [span(0, before), ...copies.map(c => span(block.first, block.last + 1, c)),
      span(before, tree.masters.length)])
    return next => {
      // The isolated XML draft gets temporary identities. The reopened
      // candidate inherits the editor's actual parts, including undo.
      const parts = partIdentities(next.tree)
      if (parts.length !== clip.parts.length || parts.some((part, i) => part !== clip.parts[i]))
        throw new Error('복사한 뒤 트랙이 교체되었습니다. 구간을 다시 복사하세요.')
      check(next)
    }
  }
}

export function deleteWritten(first, last) {
  return (tree, score) => {
    selection(tree, score, first, last, 'delete')
    return arrange(tree, score, [span(0, first), span(last + 1, tree.masters.length)],
      { first, length: last - first + 1 })
  }
}

// A single-bar duplicate shares its GPIF beats until either occurrence
// changes. Use the same timeline as a passage paste for tempo, instruments,
// mixer envelopes and holds. A sync point belongs to the original recording.
export function editMeasure(index, op) {
  if (op === 'remove') return deleteWritten(index, index)
  return (tree, score) => {
    const current = tree.masters[index], before = index + 1
    if (!current) throw new Error('편집할 마디를 선택하세요.')
    if (op !== 'insert' && op !== 'duplicate') throw new Error('마디 편집 방법을 선택하세요.')
    if (op === 'duplicate') selection(tree, score, index, index, op)
    insertion(tree, score, before)
    const measure = current.cloneNode(true)
    for (const key of ['Repeat', 'AlternateEndings', 'Directions', 'Section', 'DoubleBar']) one(measure, key)?.remove()
    tree.setLinks(measure, 'Bars', refs(current, 'Bars').map(id => anotherBar(tree, id, op === 'insert')))
    const length = tree.masters.length
    if (op === 'insert') {
      one(measure, 'Fermatas')?.remove()
      current.after(measure)
      relocateEvents(tree, before, 1)
      const plan = rememberBars(score, 0, length)
      plan.splice(before, 0, { added: true })
      return checkWritten(children(one(tree.root, 'MasterBars'), 'MasterBar'), plan)
    }
    const [original] = rememberBars(score, index, before)
    const clip = {
      measure, tempo: score.tempo, events: copyEvents(tree, index, before, tree.doc, false),
      mix: copyMixSpan(tree, score, index, before),
      written: [{ ...original, start: false, count: 0, endings: 0, implicit: false, opening: null,
        labels: { ...original.labels, section: [] } }],
    }
    return arrange(tree, score, [span(0, before), span(index, before, clip), span(before, length)])
  }
}

export function moveWritten(first, last, before) {
  return (tree, score) => {
    selection(tree, score, first, last, 'move')
    const end = last + 1, length = tree.masters.length
    if (before >= first && before <= end) throw new Error('선택한 구간 밖에서 다른 이동 위치를 정하세요.')
    insertion(tree, score, before)
    const range = span(first, end)
    return arrange(tree, score, before < first
      ? [span(0, before), range, span(before, first), span(end, length)]
      : [span(0, first), span(end, before), range, span(before, length)])
  }
}
