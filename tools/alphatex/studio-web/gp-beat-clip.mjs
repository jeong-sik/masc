import { append, attr, field, gpTree, integer, one, refs } from './gp-tree.mjs'
import { alignVoices, rest, writeRhythm } from './gp-rhythm.mjs'
import { ordinaryRests, writtenCapacity } from './gp-capacity.mjs'
import { writtenDuration } from './gp-beat-check.mjs'
import { quarterLength } from './musicxml-note.mjs'
import { ticksPerQuarter } from '../score-performance.mjs'
import { rowTransfer } from './gp-transfer.mjs'
import { checkVoices, rhythm as rhythmFields } from './gp-voice-assist-check.mjs'
import { meterOf, spans, writtenRow } from './gp-beat-clip-links.mjs'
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
  const { selected, staff, rows } = spans(tree, score, start, { end })
  const bars = rows.every(row => row.selected.length === row.written.length)
    ? rows.map(row => ({ ...meterOf(row.bar.masterBar), count: row.written.length })) : null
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
  clips.set(clip, { ids, bytes, bars, tree: snapshot, part: partOf(tree, score, start, staff),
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
  expected.meterRest = beat.isFullBarRest ? quarterLength(beat) : beat.meterRest
  // Cuts keep the original onset. Pasted rests follow the destination.
  for (const key of ['duration', 'dots', 'tupletNumerator', 'tupletDenominator', 'playbackStart', 'playbackDuration'])
    expected[key] = beat[key]
  return { id: attr(pulse, 'id'), beat: expected }
}

// A shared head can be assigned different strings in two chords. Give
// converted heads their own rows, retaining any vacant GPIF note slots.
function converted(tree, clip, take, plan, index, beat, bar) {
  const original = clip.tree.row('Beats', clip.ids[index])
  const pulse = tree.create('Beats', original, clip.tree), heads = []
  tree.setLinks(pulse, 'Rhythms', [take('Rhythms', attr(one(original, 'Rhythm'), 'ref'))])
  const ids = refs(original, 'Notes').map(id => {
    if (id === '-1') return id
    const head = tree.create('Notes', clip.tree.row('Notes', id), clip.tree)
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
      const { bar, selected, incoming = selected.length } = rows[row]
      const id = clip.ids[index]
      if (rests) {
        const ref = attr(one(clip.tree.row('Beats', id), 'Rhythm'), 'ref')
        items.push(silent(tree, take('Rhythms', ref), beat, model))
      } else {
        const adapt = plan && (!plan.same || plan.display || bar.clefOttava !== beat.clefOttava)
        const next = adapt ? converted(tree, clip, take, plan, index, beat, bar) : take('Beats', id)
        items.push({ id: next, beat })
      }
      if (incoming && ++slot === incoming) {
        row++
        slot = 0
      }
    }
  }
  return items
}

// A lone whole rest inherits its measure. Once we add another beat it
// would last four quarters, even in 5/8. Spell its original length out
// and keep the existing text and markings on the first resulting rest.
function metered(tree, ids, written, bar, model) {
  const links = [], beats = []
  let index = 0
  for (const id of ids) {
    if (id === '-1') { links.push(id); continue }
    const beat = written[index++]
    const meter = beat.meterRest ?? (beat.voice && beat.isFullBarRest ? quarterLength(beat) : undefined)
    if (!meter || written.length === 1 && beat.playbackDuration === bar.masterBar.calculateDuration()) {
      links.push(id)
      beats.push(beat)
      continue
    }
    const values = ordinaryRests(meter.map(BigInt))
    if (!values?.length) throw new Error('온쉼표를 마디 길이만큼 나눌 수 없습니다.')
    // A single whole figure would be read as the new meter again.
    if (written.length === 1 && values.length === 1 && values[0].duration === 'Whole') {
      const half = { ...values[0], duration: 'Half' }
      values.splice(0, 1, half, half)
    }
    for (const [i, value] of values.entries()) {
      const figure = { duration: writtenDuration(value.duration), dots: value.dots }
      const [n, d] = quarterLength(figure)
      const part = new model.Beat()
      part.dynamics = model.DynamicValue.MF
      if (i) links.push(rest(tree, value))
      else {
        const pulse = tree.create('Beats', tree.row('Beats', id))
        const rhythm = tree.create('Rhythms', tree.at(pulse, 'Rhythms', 0))
        writeRhythm(rhythm, value)
        tree.setLinks(pulse, 'Rhythms', [attr(rhythm, 'id')])
        links.push(attr(pulse, 'id'))
      }
      const original = i ? part : beat
      const retained = Object.fromEntries(rhythmFields.map(key => [key, original[key]]))
      beats.push({ ...retained, ...figure, notes: [], lyrics: original.lyrics, playbackStart: original.playbackStart,
        tupletNumerator: part.tupletNumerator, tupletDenominator: part.tupletDenominator,
        playbackDuration: ticksPerQuarter * n / d })
    }
  }
  return { links, beats }
}

function apply(tree, { rows, voice, replacing }, items, model, changes) {
  const counts = new Map()
  // Detach all shared bars and voices before replacing any of their links.
  const edits = rows.map(row => {
    const measure = tree.at(tree.masters[row.bar.index], 'Bars', row.staffSlot, true, counts)
    return { ...row, measure, line: tree.at(measure, 'Voices', voice, true, counts) }
  })
  let offset = 0, align = false
  for (const { measure, line, bar, written, first, selected, slots, ids, incoming } of edits) {
    const target = line ?? tree.create('Voices')
    if (!line) {
      const links = refs(measure, 'Voices')
      while (links.length < voice) links.push('-1')
      links[voice] = attr(target, 'id')
      tree.setLinks(measure, 'Voices', links)
      align = true
    }
    const count = selected.length
    const added = items.slice(offset, offset + (incoming ?? (count || items.length)))
    let links = ids
    if (incoming !== undefined) {
      links = added.map(item => item.id)
    } else if (count) {
      for (const [i, item] of added.entries()) ids[slots[first + i]] = item.id
    } else {
      const at = slots[first] ?? ids.length
      links = ids.slice(0, at).concat(added.map(item => item.id), ids.slice(at))
    }
    const edit = changes.get(bar) ?? { voices: bar.voices.slice(), retimed: new Set() }
    if (edit.retimed.has(voice)) throw new Error('같은 마디와 성부에 두 번 붙일 수 없습니다.')
    const result = metered(tree, links, written.slice(0, first).concat(added.map(item => item.beat), written.slice(first + count)), bar, model)
    tree.setLinks(target, 'Beats', result.links)
    edit.voices[voice] = { beats: result.beats }
    if (replacing) edit.retimed.add(voice)
    changes.set(bar, edit)
    offset += added.length
  }
  if (align) alignVoices(tree, rows[0].staffSlot)
}

export function cutBeats(start, end) {
  return (tree, score, _views, _id, engine) => {
    const range = spans(tree, score, start, { end, cut: true })
    const rests = range.selected.map(item => {
      const { rhythm } = writtenRow(tree, item)
      return silent(tree, attr(rhythm, 'id'), item.beat, engine.model)
    })
    const changes = new Map()
    apply(tree, range, rests, engine.model, changes)
    return checkVoices(score, { changes })
  }
}

// Address each measure independently. A destination whole rest occupies
// one GPIF slot whether the source contains one, four or sixteen attacks.
export function pasteVoiceParts(parts) {
  if (!parts.length) throw new Error('붙여 넣을 성부를 선택하세요.')
  return paste(parts.map(({ block, pos }) => ({ block, pos: { ...pos, beat: 0, note: 0 } })), { whole: true })
}

export function pasteVoiceBars(block, pos) {
  return pasteVoiceParts([{ block, pos }])
}

export function pasteBeats(block, pos, { mode = 'insert', times = 1 } = {}) {
  return paste([{ block, pos }], { mode, times })
}

function placePart(tree, score, model, changes, { clip, pos, whole, mode, times }) {
  const count = mode === 'replace' ? clip.ids.length * times : 0
  const range = spans(tree, score, pos, whole ? { bars: clip.bars } : { count })
  for (const item of range.selected) writtenRow(tree, item)
  const rests = mode === 'rhythm' || clip.part.drums !== range.staff.isPercussion
  if (whole && rests) throw new Error('타악기와 선율 악기 사이에서 성부를 교체할 수 없습니다.')
  const slots = whole ? range.rows.flatMap(({ bar, incoming }) =>
    Array.from({ length: incoming }, (_, beat) => ({ pos: { ...pos, bar: bar.index, beat } }))) : range.selected
  const plan = rests ? null : pitchPlan(clip, partOf(tree, score, pos, range.staff), pos, slots)
  if (clip.tree.diagrams.size && plan && !plan.same)
    throw new Error('음계도는 같은 조율과 카포의 보표로 옮기거나 리듬만 붙여 넣으세요.')
  const items = repeatBeats(tree, clip, plan, rests, times, range.rows, model)
  apply(tree, range, items, model, changes)
  return range.rows
}

function paste(parts, { whole = false, mode = 'insert', times = 1 }) {
  return (tree, score, _views, _id, engine) => {
    if (!['insert', 'replace', 'rhythm'].includes(mode)) throw new Error('박을 붙여 넣는 방법을 선택하세요.')
    integer(times, 1, maxBeatCopies, '붙여 넣는 횟수')
    let remaining = new engine.Settings().importer.maxDecodingBufferSize
    const writes = parts.map(({ block, pos }) => {
      const clip = clips.get(block)
      if (!clip) throw new Error('붙여 넣을 박을 먼저 복사하세요.')
      if (whole && !clip.bars) throw new Error('성부의 첫 박부터 마지막 박까지 마디 전체를 복사하세요.')
      remaining -= clip.bytes * times
      if (remaining < 0) throw new Error('기보 엔진의 읽기 한도를 넘습니다. 박의 수나 붙이는 횟수를 줄이세요.')
      return { clip, pos, whole, mode, times }
    })
    // All replacements share one draft and one expected score, including
    // two different voices that write into the same measure.
    const changes = new Map()
    const ranges = writes.map(write => ({ pos: write.pos, rows: placePart(tree, score, engine.model, changes, write) }))
    const verify = checkVoices(score, { changes })
    if (!whole) return verify
    return next => {
      verify(next)
      for (const { pos, rows } of ranges) for (const { bar } of rows) {
        const info = writtenCapacity(next.score, { ...pos, bar: bar.index })
        if (!['full', 'under', 'pickup'].includes(info.status))
          throw new Error((bar.index + 1) + '마디에 붙이지 못했습니다. ' + info.reason)
        if (meterOf(bar.masterBar).pickup !== meterOf(next.score.masterBars[bar.index]).pickup)
          throw new Error('못갖춘마디의 길이가 달라져 붙여넣기를 취소했습니다.')
      }
    }
  }
}
