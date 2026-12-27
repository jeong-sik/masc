import { attr, gpPlace, integer, one, property, refs, textOf } from './gp-tree.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { noteLinks, problem } from './gp-transpose-fingering.mjs'
import { keepTies } from './gp-continuity.mjs'

function connected(beats) {
  keepTies(beats)
  const inside = new Set(beats)
  for (const beat of beats) {
    if ((beat.isLegatoOrigin || beat.graceType) && !inside.has(beat.nextBeat)
        || (beat.isLegatoDestination || beat.previousBeat?.graceType) && !inside.has(beat.previousBeat))
      throw new Error('레가토나 꾸밈음으로 이어진 박을 모두 선택하세요.')
    for (const note of beat.notes) for (const key of noteLinks)
      if (note[key] && !inside.has(note[key].beat))
        throw new Error('슬라이드, 해머온·풀오프, 이음줄로 이어진 두 음을 함께 선택하세요.')
  }
}

// A count is the number of existing beats to replace. Zero means insert
// before the cursor. A vacant voice has no written beat to copy or replace.
export function spans(tree, score, start, { end, count }) {
  const staff = selectedStaff(score, start)
  const { voice } = start
  integer(voice, 0, 3, '성부')
  integer(start.bar, 0, staff.bars.length - 1, '시작 마디')
  const byCount = count !== undefined
  if (!byCount && (!end || end.track !== start.track || end.staff !== start.staff || end.voice !== voice))
    throw new Error('한 트랙, 한 보표, 한 성부 안에서 박을 선택하세요.')
  const last = byCount ? staff.bars.length - 1 : integer(end.bar, start.bar, staff.bars.length - 1, '끝 마디')
  const rows = []
  let remaining = count
  for (let index = start.bar; index <= last; index++) {
    const pos = { ...start, bar: index, beat: index === start.bar ? start.beat : 0 }
    const { measure, line, bar, beats, staffSlot } = gpPlace(tree, score, pos)
    const written = line ? bar.voices[voice]?.beats : []
    if (!measure || !written || written.length !== beats.length)
      problem({ pos }, '악보 파일에서 이 성부와 박을 확인할 수 없습니다.')
    if (bar.simileMark) problem({ pos }, '앞 마디 반복 기호가 있는 마디는 박을 따로 옮길 수 없습니다.')
    if (count !== 0 && !written.length)
      problem({ pos }, '빈 성부입니다. 박을 추가하거나 앞에 끼워 넣으세요.')
    const first = integer(pos.beat, 0, Math.max(0, written.length - 1), '시작 박')
    const limit = byCount ? Math.min(written.length, first + remaining)
      : index === last ? integer(end.beat, first, written.length - 1, '끝 박') + 1 : written.length
    const ids = refs(line, 'Beats')
    const selected = written.slice(first, limit).map((beat, i) => ({ beat, id: ids[beats[first + i]],
      pos: { ...pos, beat: first + i } }))
    rows.push({ bar, first, selected, written, ids, slots: beats, staffSlot })
    if (byCount) {
      remaining -= selected.length
      if (!remaining) break
    }
  }
  if (remaining) throw new Error('교체할 박이 부족합니다. 붙이는 횟수를 줄이거나 앞에 끼워 넣으세요.')
  const selected = rows.flatMap(row => row.selected)
  connected(selected.map(item => item.beat))
  // A sustained note may skip rests in earlier bars. An insertion between
  // its endpoints can extend the tie even if it inserts only more rests.
  if (byCount) connected(staff.bars.slice(0, start.bar).flatMap(b => b.voices[voice]?.beats ?? [])
    .concat(rows[0].written.slice(0, start.beat)))
  return { rows, selected, voice, staff }
}

function fileReference(node, allowed) {
  for (const child of node.getElementsByTagName('*'))
    if (child !== allowed && child.hasAttribute('ref')) return true
  return node.hasAttribute('ref')
}

const connectedSlideFlags = 1 | 2 // GPIF shift and legato slides
function inspectNote(note, head, item) {
  const tied = one(head, 'Tie')
  if (!note.isPercussion && Number(textOf(head, 'InstrumentArticulation')) !== 0)
    problem(item, '이 악기만의 주법 번호가 있어 마디 단위로 복사해야 합니다.')
  if (!head || fileReference(head)
      || attr(tied, 'destination') === 'true' && !note.tieOrigin
      || attr(tied, 'origin') === 'true' && !note.tieDestination
      || one(property(head, 'HopoOrigin'), 'Enable') && !note.hammerPullDestination
      || one(property(head, 'HopoDestination'), 'Enable') && !note.hammerPullOrigin
      || (Number(textOf(property(head, 'Slide'), 'Flags')) & connectedSlideFlags) && !note.slideTarget)
    problem(item, '음표의 연결을 확인할 수 없습니다. 붙임줄이나 연결 주법을 확인하세요.')
}

// alphaTab drops a dangling slide or tie while reading. Inspect the GPIF
// row as well, so that pasting it next to a new note cannot activate it.
export function writtenRow(tree, item) {
  const { beat, id } = item
  const pulse = tree.row('Beats', id), reference = one(pulse, 'Rhythm')
  const rhythm = tree.row('Rhythms', attr(reference, 'ref'))
  const legato = one(pulse, 'Legato')
  if (attr(legato, 'destination') === 'true' && !beat.isLegatoDestination)
    problem(item, '레가토를 시작하는 박을 찾을 수 없습니다.')
  if (one(pulse, 'Chord')) problem(item, '보표의 코드 도표가 연결된 박은 마디 단위로 복사하세요.')
  if (beat.fermata || beat.lyrics?.some(Boolean) && !one(pulse, 'Lyrics'))
    problem(item, '마디의 페르마타나 트랙의 가사가 연결된 박은 따로 옮길 수 없습니다.')
  if (!rhythm || fileReference(pulse, reference) || fileReference(rhythm))
    problem(item, '이 파일에 연결된 기호를 박 단위로 옮길 수 없습니다.')
  const heads = refs(pulse, 'Notes').filter(id => id !== '-1').map(id => tree.row('Notes', id))
  if (heads.length !== beat.notes.length) problem(item, '복사할 음표의 수를 확인할 수 없습니다.')
  heads.forEach((head, i) => inspectNote(beat.notes[i], head, item))
  return { pulse, rhythm, heads }
}
