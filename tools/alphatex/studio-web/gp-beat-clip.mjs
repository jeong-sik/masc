import { append, attr, field, gpTree, integer, one, refs } from './gp-tree.mjs'
import { alignVoices } from './gp-rhythm.mjs'
import { rowTransfer } from './gp-transfer.mjs'
import { checkVoices } from './gp-voice-assist-check.mjs'
import { spans, writtenRow } from './gp-beat-clip-links.mjs'
import { copyModel, partOf, pitchPlan, writePositions } from './gp-beat-clip-pitch.mjs'

import { maxCopies as maxBeatCopies } from './gp-paste-options.mjs'

export { maxBeatCopies }
const clips = new WeakMap()

// Even a GPIF row shared by many beats is expanded once per occurrence by
// the reader. Count those occurrences before allocating repeated attacks.
function rowSize() {
  const encoder = new TextEncoder(), serializer = new XMLSerializer(), sizes = new WeakMap()
  return node => {
    if (!sizes.has(node)) sizes.set(node, encoder.encode(serializer.serializeToString(node)).length)
    return sizes.get(node)
  }
}

export function copyBeats({ tree, score }, start, end) {
  const { selected, staff } = spans(tree, score, start, { end })
  const doc = tree.doc.implementation.createDocument(null, 'GPIF')
  field(append(doc.documentElement, 'MasterTrack'), 'Tracks', tree.order[start.track])
  append(append(doc.documentElement, 'MasterBars'), 'MasterBar')
  const snapshot = gpTree(doc)
  const take = rowTransfer(tree, snapshot), size = rowSize()
  let bytes = 0
  const ids = selected.map(item => {
    const { pulse, rhythm, heads } = writtenRow(tree, item)
    bytes += size(pulse) + size(rhythm)
    for (const head of heads) bytes += size(head)
    return take('Beats', item.id)
  })
  const clip = Object.freeze({ length: ids.length })
  clips.set(clip, { ids, bytes, tree: snapshot, part: partOf(tree, score, start, staff),
    beats: copyModel(selected.map(item => item.beat)) })
  return clip
}

// Link the original rhythm row, including dots and tuplet ratios.
// The new rest owns no attack, lyric, note effect or diagram reference.
function silent(tree, rhythm, beat, model) {
  if (beat.graceType) throw new Error('꾸밈음은 같은 길이의 쉼표로 바꿀 수 없습니다.')
  const pulse = tree.create('Beats')
  field(pulse, 'Dynamic', 'MF')
  tree.setLinks(pulse, 'Rhythms', [rhythm])
  const expected = new model.Beat()
  expected.dynamics = model.DynamicValue.MF
  // Cuts keep the original onset. Pasted rests follow the destination.
  for (const key of ['duration', 'dots', 'tupletNumerator', 'tupletDenominator', 'playbackStart', 'playbackDuration'])
    expected[key] = beat[key]
  return { id: attr(pulse, 'id'), beat: expected }
}

// A shared head can be assigned different strings in two chords. Give
// converted heads their own rows, retaining any vacant GPIF note slots.
function converted(tree, clip, take, plan, index, beat, bar) {
  const original = clip.tree.row('Beats', clip.ids[index])
  const pulse = tree.create('Beats', original), heads = []
  tree.setLinks(pulse, 'Rhythms', [take('Rhythms', attr(one(original, 'Rhythm'), 'ref'))])
  const ids = refs(original, 'Notes').map(id => {
    if (id === '-1') return id
    const head = tree.create('Notes', clip.tree.row('Notes', id))
    heads.push(head)
    return attr(head, 'id')
  })
  tree.setLinks(pulse, 'Notes', ids)
  writePositions(plan, index, beat, heads, bar)
  return attr(pulse, 'id')
}

function repeatBeats(tree, clip, plan, rests, times, rows, model) {
  const take = rowTransfer(clip.tree, tree), items = []
  let row = 0, slot = 0
  for (let pass = 0; pass < times; pass++) {
    const beats = rests ? clip.beats : copyModel(clip.beats)
    for (const [index, beat] of beats.entries()) {
      const { bar, selected } = rows[row]
      const id = clip.ids[index]
      if (rests) {
        const ref = attr(one(clip.tree.row('Beats', id), 'Rhythm'), 'ref')
        items.push(silent(tree, take('Rhythms', ref), beat, model))
      } else {
        const adapt = plan && (!plan.same || plan.display || bar.clefOttava !== beat.clefOttava)
        const next = adapt ? converted(tree, clip, take, plan, index, beat, bar) : take('Beats', id)
        items.push({ id: next, beat })
      }
      if (selected.length && ++slot === selected.length) {
        row++
        slot = 0
      }
    }
  }
  return items
}

function apply(tree, score, { rows, voice, retimed }, items) {
  const counts = new Map(), changes = new Map()
  // Detach all shared bars and voices before replacing any of their links.
  const edits = rows.map(row => {
    const measure = tree.at(tree.masters[row.bar.index], 'Bars', row.staffSlot, true, counts)
    return { ...row, measure, line: tree.at(measure, 'Voices', voice, true, counts) }
  })
  let offset = 0, align = false
  for (const { measure, line, bar, written, first, selected, slots, ids } of edits) {
    const target = line ?? tree.create('Voices')
    if (!line) {
      const links = refs(measure, 'Voices')
      while (links.length < voice) links.push('-1')
      links[voice] = attr(target, 'id')
      tree.setLinks(measure, 'Voices', links)
      align = true
    }
    const count = selected.length
    const added = count ? items.slice(offset, offset + count) : items
    if (count) {
      for (const [i, item] of added.entries()) ids[slots[first + i]] = item.id
      tree.setLinks(target, 'Beats', ids)
    } else {
      const at = slots[first] ?? ids.length
      tree.setLinks(target, 'Beats', ids.slice(0, at).concat(added.map(item => item.id), ids.slice(at)))
    }
    const voices = bar.voices.slice()
    voices[voice] = { beats: written.slice(0, first).concat(added.map(item => item.beat), written.slice(first + count)) }
    changes.set(bar, { voices, retimed })
    offset += added.length
  }
  if (align) alignVoices(tree, rows[0].staffSlot)
  return checkVoices(score, { changes })
}

export function cutBeats(start, end) {
  return (tree, score, _views, _id, engine) => {
    const range = spans(tree, score, start, { end, cut: true })
    const rests = range.selected.map(item => {
      const { rhythm } = writtenRow(tree, item)
      return silent(tree, attr(rhythm, 'id'), item.beat, engine.model)
    })
    return apply(tree, score, range, rests)
  }
}

export function pasteBeats(block, pos, { mode = 'insert', times = 1 } = {}) {
  return (tree, score, _views, _id, engine) => {
    const clip = clips.get(block)
    if (!clip) throw new Error('붙여 넣을 박을 먼저 복사하세요.')
    if (!['insert', 'replace', 'rhythm'].includes(mode)) throw new Error('박을 붙여 넣는 방법을 선택하세요.')
    integer(times, 1, maxBeatCopies, '붙여 넣는 횟수')
    if (clip.bytes * times > new engine.Settings().importer.maxDecodingBufferSize)
      throw new Error('기보 엔진의 읽기 한도를 넘습니다. 박의 수나 붙이는 횟수를 줄이세요.')
    const count = mode === 'replace' ? block.length * times : 0
    const range = spans(tree, score, pos, { count })
    for (const item of range.selected) writtenRow(tree, item)
    const rests = mode === 'rhythm' || clip.part.drums !== range.staff.isPercussion
    const plan = rests ? null : pitchPlan(clip, partOf(tree, score, pos, range.staff), pos, range.selected)
    const items = repeatBeats(tree, clip, plan, rests, times, range.rows, engine.model)
    return apply(tree, score, range, items)
  }
}
