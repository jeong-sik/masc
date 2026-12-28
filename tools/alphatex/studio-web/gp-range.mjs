import { append, attr, field, gpTree, one, refs } from './gp-tree.mjs'
import { alignVoices } from './gp-rhythm.mjs'
import { copyBarSettings } from './gp-harmony-edit.mjs'
import { relocateEvents } from './gp-continuity.mjs'
import { arrangeEvents, copyEvents } from './gp-range-events.mjs'
import { arrangeMix, copyMixSpan } from './gp-range-mix.mjs'
import { bindMix } from './gp-mix-edit.mjs'
import { checkInstruments, checkWritten, insertion, instruments, rememberBars, selection } from './gp-range-structure.mjs'

const clips = new WeakMap()
const links = { Bars: ['Voices'], Voices: ['Beats'], Beats: ['Notes', 'Rhythms'], Notes: [], Rhythms: [] }

// Copy the reachable GPIF tables so the source can be edited or undone.
// Each bar and voice owns its row. Beats, notes and rhythms may share rows
// within a copy and use gpPlace's copy on write.
function transfer(source, target, masters) {
  const shared = new Map()
  function importRow(table, id) {
    if (id === '-1') return id
    const original = source.row(table, id)
    if (!original) throw new Error('복사할 기보의 연결을 찾지 못했습니다.')
    if (shared.has(original)) return shared.get(original)
    const node = target.create(table, original), next = attr(node, 'id')
    if (table !== 'Bars' && table !== 'Voices') shared.set(original, next)
    for (const key of links[table]) {
      if (key === 'Rhythms') {
        const rhythm = attr(one(original, 'Rhythm'), 'ref')
        target.setLinks(node, key, [importRow(key, rhythm)])
      } else {
        const ids = refs(original, key)
        if (ids.length) target.setLinks(node, key, ids.map(ref => importRow(key, ref)))
      }
    }
    return next
  }
  for (const master of masters)
    target.setLinks(master, 'Bars', refs(master, 'Bars').map(id => importRow('Bars', id)))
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
    archiveId, tree: snapshot, tempo: score.tempo, instruments: instruments(tree, score),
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
  for (const { start, end, clip } of spans) {
    const rows = clip ? clip.tree.masters.map(master => tree.doc.importNode(master, true))
      : tree.masters.slice(start, end)
    if (clip) {
      rows.forEach((master, i) => copyBarSettings(clip.tree, clip.tree.masters[i], tree, master))
      transfer(clip.tree, tree, rows)
    }
    const entries = clip ? clip.written : rememberBars(score, start, end)
    if (entries.length !== end - start || entries.length !== rows.length)
      throw new Error('원본과 읽어 들인 악보의 마디 수가 달라 편집을 취소했습니다.')
    for (const [i, entry] of entries.entries()) {
      masters.push(rows[i])
      plan.push({ ...entry, copy: !!clip })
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

export function pasteWritten(block, before) {
  return (tree, score, _views, archiveId) => {
    const clip = clips.get(block)
    if (!clip || clip.archiveId !== archiveId)
      throw new Error('이 악보 창에서 복사한 마디만 붙여넣을 수 있습니다.')
    checkInstruments(tree, score, clip.instruments)
    insertion(tree, score, before)
    return arrange(tree, score, [span(0, before), span(block.first, block.last + 1, clip),
      span(before, tree.masters.length)])
  }
}

export function deleteWritten(first, last) {
  return (tree, score) => {
    selection(tree, score, first, last, 'delete')
    return arrange(tree, score, [span(0, first), span(last + 1, tree.masters.length)],
      { first, length: last - first + 1 })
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
