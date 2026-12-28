import { cmpRational } from '../exact-time.mjs'
import { writtenCapacity } from './gp-capacity.mjs'
import { relocateEvents } from './gp-continuity.mjs'
import { lengthOf, planRebar } from './gp-rebar-plan.mjs'
import { alignVoices, anotherBar, editMeasure, rest, writeRhythm } from './gp-rhythm.mjs'
import { noteLinks, problem } from './gp-transpose-fingering.mjs'
import { attr, child, one, refs } from './gp-tree.mjs'
import { checkLinks, checkVoice, pitch, sameNote } from './gp-voice-assist-check.mjs'

// Split only the notation we know how to continue. Metadata on an attack
// belongs to its first fragment. Unsplit beats keep their entire GPIF row.
const attack = ['FreeText', 'Lyrics', 'Chord']
const fingers = ['LeftFingering', 'RightFingering']
const beatTags = new Set(['Dynamic', 'Rhythm', 'Notes', 'ConcertPitchStemOrientation',
  'TransposedPitchStemOrientation', 'UserTransposedPitchStemOrientation', ...attack])
const noteTags = new Set(['Tie', 'InstrumentArticulation', ...fingers])
const pitchProperties = new Set(['String', 'Fret', 'Octave', 'Tone', 'Midi', 'ConcertPitch',
  'TransposedPitch', 'ShowStringNumber'])
const otherLinks = noteLinks.filter(key => key !== 'tieOrigin' && key !== 'tieDestination')
const sound = pitch.filter(key => key !== 'isTieOrigin' && key !== 'isTieDestination')

function supported(node, tags, properties) {
  return Array.from(node.children).every(element => {
    if (element.localName === 'XProperties') return !element.childElementCount
    if (element.localName !== 'Properties') return tags.has(element.localName)
    return Array.from(element.children).every(prop => properties?.has(attr(prop, 'name')))
  })
}

function checkSplit(source) {
  if (source.parts.length === 1 && !source.parts[0].value) return
  if (source.beat.notes.some(head => head.isPercussion))
    problem(source, '마디 경계에 걸친 타악기 음표는 붙임줄로 나눌 수 없습니다.')
  if (!supported(source.pulse, beatTags)
      || source.heads.some(head => !supported(head, noteTags, pitchProperties))
      || source.beat.notes.some(head => otherLinks.some(key => head[key])))
    problem(source, '박에 붙은 주법이나 기호를 나눌 수 없습니다. 직접 나눈 뒤 다시 시도하세요.')
}

function writePart(tree, { source, value, index }) {
  if (!source) return rest(tree, value)
  if (!value) return source.id
  const pulse = tree.create('Beats', source.pulse)
  if (index) tree.diagrams.delete(attr(pulse, 'id'))
  const rhythm = tree.create('Rhythms', source.rhythm)
  writeRhythm(rhythm, value)
  tree.setLinks(pulse, 'Rhythms', [attr(rhythm, 'id')])
  if (index) for (const key of attack) one(pulse, key)?.remove()
  if (source.heads.length) {
    const notes = source.heads.map((original, i) => {
      const head = tree.create('Notes', original), old = source.beat.notes[i]
      if (index) {
        // The tied continuation has no new attack.
        tree.noteSound.delete(attr(head, 'id'))
        for (const key of fingers) one(head, key)?.remove()
      }
      const tie = child(head, 'Tie')
      tie.setAttribute('origin', String(index + 1 < source.parts.length || old.isTieOrigin))
      tie.setAttribute('destination', String(index > 0 || old.isTieDestination))
      return attr(head, 'id')
    })
    tree.setLinks(pulse, 'Notes', notes)
  }
  return attr(pulse, 'id')
}

// Use the normal insertion rules once, then extend that blank measure.
// Each new staff gets its own bar row. No harmony or mix point is copied.
function extend(tree, score, count) {
  const end = tree.masters.length, last = tree.masters.at(-1)
  const slots = score.tracks.reduce((n, track) => n + track.staves.length, 0)
  const ids = refs(last, 'Bars')
  if (ids.length !== slots || ids.includes('-1'))
    throw new Error('모든 보표에 마지막 마디가 있어야 새 마디를 붙일 수 있습니다.')
  editMeasure(end - 1, 'insert')(tree, score)
  const blank = last.nextElementSibling
  tree.masters.push(blank)
  if (count > 1) relocateEvents(tree, end + 1, count - 1)
  for (let i = 1; i < count; i++) {
    const copy = blank.cloneNode(true)
    tree.setLinks(copy, 'Bars', refs(blank, 'Bars').map(id => anotherBar(tree, id, true)))
    tree.masters.at(-1).after(copy)
    tree.masters.push(copy)
  }
}

function reflow(tree, { rows, staffSlot, voice }) {
  // Resolve shared rows in one batch before replacing any voice links.
  const counts = new Map()
  const edits = rows.filter(row => row.parts.length).map(row => {
    const bar = tree.at(tree.masters[row.pos.bar], 'Bars', staffSlot, true, counts)
    if (!bar) problem(row, '기보 파일에 해당하는 마디가 없습니다.')
    return { row, bar, line: tree.at(bar, 'Voices', voice, true, counts) }
  })
  let align = false
  for (const { row, bar, line } of edits) {
    const target = line ?? tree.create('Voices')
    if (!line) {
      const ids = refs(bar, 'Voices')
      while (ids.length < voice) ids.push('-1')
      ids[voice] = attr(target, 'id')
      tree.setLinks(bar, 'Voices', ids)
      align = true
    }
    tree.setLinks(target, 'Beats', row.parts.map(part => writePart(tree, part)))
  }
  if (align) alignVoices(tree, staffSlot)
}

function checkPart(row, part, actual, chains) {
  const { source, beat } = part
  if (actual.duration !== beat.duration || actual.dots !== beat.dots || actual.hasTuplet !== beat.hasTuplet
      || beat.hasTuplet && (actual.tupletNumerator !== beat.tupletNumerator || actual.tupletDenominator !== beat.tupletDenominator)
      || cmpRational(lengthOf(actual), part.length) !== 0)
    problem(row, '다시 연 악보의 음가가 달라 편집을 취소했습니다.')
  if (!source) {
    if (!actual.isRest || actual.notes.length) problem(row, '끝에 넣은 쉼표를 확인하지 못했습니다.')
    return
  }
  const original = source.beat, onset = part.index === 0
  if (actual.graceType !== original.graceType ||
      original.graceType && actual.playbackDuration !== original.playbackDuration)
    problem(source, '다시 연 꾸밈음의 위치나 연주 길이가 바뀌었습니다.')
  if (source.ornaments && onset) {
    const group = actual.graceGroup
    if (!group?.isComplete || group.beats.length !== source.ornaments.length ||
        group.beats.some((grace, i) => grace !== actual.voice.beats[actual.index - group.beats.length + i]))
      problem(source, '꾸밈음과 본음이 함께 옮겨지지 않았습니다.')
    const prior = group.beats[0].previousBeat
    if (group.beats[0].absolutePlaybackStart < 0 || actual.playbackDuration <= 0 || prior && prior.playbackDuration <= 0)
      problem(source, '꾸밈음을 연주할 시간이 부족합니다.')
  }
  const words = onset ? original.lyrics ?? [] : []
  if (actual.notes.length !== original.notes.length || actual.dynamics !== original.dynamics
      || (onset ? original.text !== actual.text || original.chordId !== actual.chordId : actual.text || actual.chordId)
      || words.length !== (actual.lyrics?.length ?? 0) || words.some((word, i) => word !== actual.lyrics[i]))
    problem(source, '다시 연 박의 음표, 가사 또는 기호가 달라 편집을 취소했습니다.')
  for (const [index, before] of original.notes.entries()) {
    const after = actual.notes[index]
    if (!sameNote(after, before, sound))
      problem(source, '다시 연 음의 높이나 운지가 달라 편집을 취소했습니다.')
    if (onset) chains.set(before, [])
    chains.get(before).push(after)
  }
}

function checkChains(chains) {
  for (const [old, notes] of chains) for (const [i, note] of notes.entries()) {
    const from = notes[i - 1] ?? chains.get(old.tieOrigin)?.at(-1)
    const to = notes[i + 1] ?? chains.get(old.tieDestination)?.[0]
    if ((note.tieOrigin ?? undefined) !== from || (note.tieDestination ?? undefined) !== to ||
        note.isTieDestination !== !!from || note.isTieOrigin !== !!to ||
        otherLinks.some(key => (note[key] ?? undefined) !== chains.get(old[key])?.[0]))
      throw new Error((note.beat.voice.bar.index + 1) + '마디의 붙임줄이나 연결 주법이 달라 편집을 취소했습니다.')
  }
}

function verify(score, next, { rows, stave, voice }) {
  const count = Math.max(score.masterBars.length, rows.at(-1).pos.bar + 1)
  if (next.masterBars.length !== count || next.tracks.length !== score.tracks.length ||
      score.tracks.some((track, i) => track.staves.length !== next.tracks[i].staves.length))
    throw new Error('다시 연 악보의 마디, 보표 또는 트랙 수가 달라졌습니다.')
  for (const [i, meter] of next.masterBars.entries()) {
    const expected = score.masterBars[i] ?? score.masterBars.at(-1)
    if (meter.timeSignatureNumerator !== expected.timeSignatureNumerator ||
        meter.timeSignatureDenominator !== expected.timeSignatureDenominator)
      throw new Error((i + 1) + '마디의 박자표가 달라져 편집을 취소했습니다.')
  }
  const untouched = new Map(), chains = new Map()
  for (const track of score.tracks) for (const staff of track.staves) {
    const after = next.tracks[track.index].staves[staff.index]
    if (!after || after.bars.length !== count) throw new Error('다시 연 보표의 마디 수가 달라졌습니다.')
    for (const bar of after.bars) {
      const before = staff.bars[bar.index]?.voices ?? []
      const row = staff === stave ? rows[bar.index - rows[0].pos.bar] : undefined
      if (row?.parts.length && !bar.voices[voice]) problem(row, '다시 연 악보에서 정리한 성부를 찾을 수 없습니다.')
      for (let slot = 0; slot < Math.max(before.length, bar.voices.length); slot++) {
        const actual = bar.voices[slot]
        if (row?.parts.length && slot === voice) {
          if (actual?.beats.length !== row.parts.length || writtenCapacity(next, row.pos).status !== 'full')
            problem(row, '정리한 마디의 박자가 맞지 않습니다.')
          row.parts.forEach((part, i) => checkPart(row, part, actual.beats[i], chains))
        } else checkVoice(before[slot], actual, untouched, undefined, (bar.index + 1) + '마디 ' + (slot + 1) + '성부')
      }
    }
  }
  checkLinks(untouched)
  checkChains(chains)
}

export function rebarVoice(pos, first, last) {
  return (tree, score, _views, _archiveId, engine) => {
    const limit = new engine.Settings().importer.maxDecodingBufferSize
    const plan = planRebar(tree, score, pos, first, last, limit, engine.model.GraceType)
    for (const source of plan.sources) checkSplit(source)
    const extra = plan.rows.at(-1).pos.bar + 1 - tree.masters.length
    if (extra > 0) extend(tree, score, extra)
    reflow(tree, plan)
    return next => verify(score, next.score, plan)
  }
}
