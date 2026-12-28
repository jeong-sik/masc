import { keepTies, writtenBeats } from './gp-continuity.mjs'
import { child, children, integer, one, refs, textOf } from './gp-tree.mjs'

// Addresses are in the written score. An ending may follow the last closing
// bar, while ordinary bars after that closing can share its repeatGroup.
function repeatLinks(score, selected) {
  const groups = new Map()
  for (const bar of score.masterBars) {
    if (!bar.isRepeatStart && !bar.isRepeatEnd && !bar.alternateEndings) continue
    const group = bar.repeatGroup
    if (!groups.has(group)) groups.set(group, [group.opening.index])
    groups.get(group).push(bar.index)
  }
  for (const [group, markers] of groups) {
    if (markers.some(selected) && (!group.isClosed || !markers.every(selected)))
      throw new Error('도돌이표의 시작과 끝, 반복 괄호를 모두 선택하세요.')
  }
}

function linkedNotes(score, first, last) {
  const beats = writtenBeats(score, first, last)
  keepTies(beats)
  const inside = new Set(beats)
  for (const beat of beats) {
    if ((beat.isLegatoOrigin || beat.graceType) && !inside.has(beat.nextBeat)
        || (beat.isLegatoDestination || beat.previousBeat?.graceType) && !inside.has(beat.previousBeat))
      throw new Error('레가토나 꾸밈음으로 이어진 두 박을 함께 선택하세요.')
    for (const note of beat.notes) {
      const pairs = [note.hammerPullOrigin, note.hammerPullDestination, note.slideOrigin, note.slideTarget,
        note.slurOrigin, note.slurDestination]
      if (pairs.some(other => other && !inside.has(other.beat)))
        throw new Error('해머온·풀오프, 슬라이드, 이음줄로 이어진 두 음을 함께 선택하세요.')
    }
  }
}

// GPIF and alphaTab use the same names. Each sign points to a played
// measure in its own staff. The two halves also depend on each other.
export function simileReference(index, mark) {
  switch (mark) {
    case '':
    case 'None': return null
    case 'Simple': return { source: index - 1 }
    case 'FirstOfDouble': return { source: index - 2, partner: index + 1, partnerMark: 'SecondOfDouble' }
    case 'SecondOfDouble': return { source: index - 2, partner: index - 1, partnerMark: 'FirstOfDouble' }
    default: throw new Error((index + 1) + '마디의 앞 마디 반복 기호를 읽을 수 없습니다.')
  }
}

function simileLinks(tree, split) {
  for (const [index, master] of tree.masters.entries()) {
    for (const id of refs(master, 'Bars')) {
      const link = simileReference(index, textOf(tree.row('Bars', id), 'SimileMark'))
      if (link && (split(index, link.source) || link.partner !== undefined && split(index, link.partner)))
        throw new Error('마디 반복 기호와 원래 연주할 마디를 함께 선택하세요.')
    }
  }
}

export function selection(tree, score, first, last, action) {
  const end = tree.masters.length - 1
  integer(first, 0, end, '첫 마디')
  integer(last, first, end, '마지막 마디')
  if (action === 'delete' && first === 0 && last === end) throw new Error('최소 한 마디를 남겨 주세요.')
  if (action !== 'delete' && action !== 'duplicate' && first === 0 && one(one(tree.root, 'MasterTrack'), 'Anacrusis'))
    throw new Error('못갖춘마디는 곡의 맨 앞에만 둘 수 있습니다.')
  const selected = index => index >= first && index <= last
  linkedNotes(score, first, last)
  // Duplicating a single measure copies the music in place, without its
  // section, repeat signs, endings or jump targets.
  if (action !== 'duplicate') repeatLinks(score, selected)
  simileLinks(tree, (mark, source) => selected(mark) !== selected(source) && (action !== 'copy' || selected(mark)))
  const targets = tree.masters.some((m, i) => selected(i) && one(one(m, 'Directions'), 'Target'))
  if (targets && action === 'copy') throw new Error('같은 이동 목적지가 두 곳에 생깁니다. 목적지 기호를 빼고 복사하세요.')
  if (targets && action === 'delete' && tree.masters.some((m, i) => !selected(i) && one(one(m, 'Directions'), 'Jump')))
    throw new Error('이동 목적지를 지우기 전에 연결된 이동 기호를 확인하세요.')
}

export function insertion(tree, score, before) {
  integer(before, 0, tree.masters.length, '삽입 위치')
  if (before === 0 && one(one(tree.root, 'MasterTrack'), 'Anacrusis'))
    throw new Error('못갖춘마디 앞에 다른 마디를 넣을 수 없습니다.')
  if (before === 0) return
  linkedNotes(score, 0, before - 1)
  simileLinks(tree, (a, b) => (a < before) !== (b < before))
}

function equal(a, b) {
  return Object.is(a, b) || (Array.isArray(a) && Array.isArray(b) && a.length === b.length
    && a.every((item, i) => equal(item, b[i])))
}

// A clip can outlive a tuning change or a track added in the same window.
// The meaning of a string number or of a track-local sound ID must not change.
export function instruments(tree, score) {
  return score.tracks.map((track, i) => {
    const id = tree.order[i], part = tree.row('Tracks', id)
    const sounds = children(one(part, 'Sounds'), 'Sound').map(sound => [
      ...['Path', 'Name', 'Role'].map(key => textOf(sound, key)),
      ...['Program', 'MSB', 'LSB'].map(key => textOf(one(sound, 'MIDI'), key)),
    ])
    return [id, track.playbackInfo.program, track.playbackInfo.bank, sounds,
      track.staves.map(s => [s.isPercussion, s.capo, s.transpositionPitch, [...s.tuning]])]
  })
}

export function checkInstruments(tree, score, expected) {
  if (!equal(expected, instruments(tree, score)))
    throw new Error('복사한 뒤 트랙이나 조율이 달라졌습니다. 구간을 다시 복사하세요.')
}

function voiceNotes(voice, index) {
  if (voice.isEmpty) return []
  return [[index, voice.beats.map(beat => [
    beat.duration, beat.dots, beat.tupletNumerator, beat.tupletDenominator, beat.graceType,
    beat.isLegatoOrigin, beat.isLegatoDestination,
    beat.notes.map(n => [
      n.string, n.fret, n.realValue, n.percussionArticulation, n.isTieOrigin, n.isTieDestination,
      n.isHammerPullOrigin, n.slideInType, n.slideOutType, n.isSlurOrigin, n.isSlurDestination,
    ]),
  ])]]
}

function notation(score, bar) {
  return [bar.timeSignatureNumerator, bar.timeSignatureDenominator, bar.isFreeTime, bar.tripletFeel,
    score.tracks.map(track => track.staves.map(staff => {
      const measure = staff.bars[bar.index]
      if (!measure) throw new Error('각 보표에 같은 수의 마디가 있어야 구간을 편집할 수 있습니다.')
      return [measure.keySignature, measure.keySignatureType, measure.clef, measure.simileMark,
        measure.voices.flatMap(voiceNotes)]
    }))]
}

function labels(score, bar) {
  const result = { section: bar.section ? [bar.section.marker, bar.section.text] : [],
    text: [], lyrics: [], chords: [], timers: [] }
  for (const track of score.tracks) for (const staff of track.staves) {
    for (const voice of staff.bars[bar.index].voices) for (const beat of voice.beats) {
      const at = [track.index, staff.index, voice.index, beat.index]
      if (beat.text) result.text.push([...at, beat.text])
      if (beat.lyrics?.length) result.lyrics.push([...at, beat.lyrics.slice()])
      if (beat.chordId) result.chords.push([...at, beat.chordId, staff.getChord(beat.chordId)?.uniqueId])
      if (beat.showTimer) result.timers.push(at)
    }
  }
  return result
}

export function rememberBars(score, start, end) {
  return score.masterBars.slice(start, end).map(bar => ({
    index: bar.index, notes: notation(score, bar), start: bar.isRepeatStart,
    count: bar.repeatCount, endings: bar.alternateEndings,
    labels: labels(score, bar),
    implicit: bar.repeatGroup.opening === bar && bar.repeatGroup.isClosed && !bar.isRepeatStart,
    opening: bar.isRepeatEnd || bar.alternateEndings ? bar.repeatGroup.opening.index : null,
  }))
}

// A closing repeat without an explicit opening originally goes back to bar
// one. If that opening moves away from the beginning, make it explicit.
export function checkWritten(masters, plan) {
  for (const [index, entry] of plan.entries()) {
    if (!entry.implicit || index === 0) continue
    const repeat = child(masters[index], 'Repeat')
    repeat.setAttribute('start', 'true')
    if (!repeat.hasAttribute('end')) repeat.setAttribute('end', 'false')
  }
  return ({ score }) => {
    if (score.masterBars.length !== plan.length || score.tracks.some(track =>
      track.staves.some(staff => staff.bars.length !== plan.length)))
      throw new Error('다시 연 파일에서 보표마다 마디 수가 다릅니다.')
    for (const [i, entry] of plan.entries()) {
      // Fret entry can fill a newly inserted bar in this same transaction.
      // Its own pitch check covers that bar. Verify all surviving measures.
      if (entry.added) continue
      const actual = score.masterBars[i]
      if (!equal(entry.notes, notation(score, actual)))
        throw new Error((i + 1) + '마디의 기보가 달라져 편집을 취소했습니다.')
      const marks = labels(score, actual)
      for (const [key, expected] of Object.entries(entry.labels)) {
        if (!equal(entry.omit?.has(key) ? [] : expected, marks[key]))
          throw new Error((i + 1) + '마디의 구간·가사·연주 지시나 도표가 달라져 편집을 취소했습니다.')
      }
      const anchor = plan[actual.repeatGroup.opening.index]
      if (actual.isRepeatStart !== (entry.start || entry.implicit && i > 0)
        || actual.repeatCount !== entry.count || actual.alternateEndings !== entry.endings
        || entry.opening !== null && (anchor.index !== entry.opening || anchor.copy !== entry.copy))
        throw new Error('도돌이표와 반복 괄호의 연결이 바뀌어 편집을 취소했습니다.')
    }
  }
}
