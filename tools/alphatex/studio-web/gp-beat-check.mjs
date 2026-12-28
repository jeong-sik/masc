import { durations, rhythmicValue } from './gp-rhythm.mjs'
import { problem } from './gp-transpose-fingering.mjs'
import { attr, one, property, textOf } from './gp-tree.mjs'

const figures = new Map(Object.keys(durations).map((name, i) => [name, 2 ** i]))
figures.set('Long', -4)
figures.set('DoubleWhole', -2)
const rhythmTags = new Set(['NoteValue', 'PrimaryTuplet', 'AugmentationDot'])
export const writtenDuration = value => figures.get(value)

// The reader ignores unknown rhythm fields, including a second tuplet.
// Moving even an unsplit beat with an uncertain length can displace all
// subsequent notes.
export function checkRhythm(source) {
  const { rhythm, beat } = source
  const tags = Array.from(rhythm.children, item => item.localName)
  const value = rhythmicValue(rhythm), duration = writtenDuration(textOf(rhythm, 'NoteValue'))
  // Grace groups can change model durations during layout.
  const mismatch = duration !== beat.duration || value.dots !== beat.dots ||
    (beat.hasTuplet ? value.numerator !== beat.tupletNumerator || value.denominator !== beat.tupletDenominator
      : value.numerator !== 1 || value.denominator !== 1)
  if (!duration || tags.some(tag => !rhythmTags.has(tag)) || tags.length !== new Set(tags).size ||
      !beat.graceType && mismatch)
    problem(source, '음표 길이나 잇단음표 비율을 정확히 읽을 수 없습니다.')
}

export function fileReference(node, allowed) {
  for (const child of node.getElementsByTagName('*'))
    if (child !== allowed && child.hasAttribute('ref')) return true
  return node.hasAttribute('ref')
}

// An unresolved GPIF link can disappear in the model, then acquire a
// different target on the next read if we move its beat.
const connectedSlideFlags = 1 | 2 // GPIF shift and legato slides
export const slideNeedsTarget = flags => (Number(flags) & connectedSlideFlags) !== 0
export function inspectNote(note, head, item) {
  const tied = one(head, 'Tie')
  if (!note.isPercussion && Number(textOf(head, 'InstrumentArticulation')) !== 0)
    problem(item, '이 악기만의 주법 번호가 있어 마디 단위로 복사해야 합니다.')
  if (!head || fileReference(head)
      || attr(tied, 'destination') === 'true' && !note.tieOrigin
      || attr(tied, 'origin') === 'true' && !note.tieDestination
      || one(property(head, 'HopoOrigin'), 'Enable') && !note.hammerPullDestination
      || one(property(head, 'HopoDestination'), 'Enable') && !note.hammerPullOrigin
      || slideNeedsTarget(textOf(property(head, 'Slide'), 'Flags')) && !note.slideTarget)
    problem(item, '음표의 연결을 확인할 수 없습니다. 붙임줄이나 연결 주법을 확인하세요.')
}

// Both halves of a double repeat look back two measures. A single
// repeat two measures later is independent of the edited range.
export function checkFollowingSimile(tree, staffSlot, last) {
  for (let i = last + 1; i <= last + 2 && i < tree.masters.length; i++) {
    const mark = textOf(tree.at(tree.masters[i], 'Bars', staffSlot), 'SimileMark')
    if (mark && (i === last + 1 || mark !== 'Simple'))
      throw new Error((i + 1) + '마디에서 반복하는 원래 마디의 박을 바꿀 수 없습니다.')
  }
}
