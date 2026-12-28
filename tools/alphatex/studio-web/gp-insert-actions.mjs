import { editMeasure } from './gp-range.mjs'
import { maxCopies } from './gp-paste-options.mjs'

export const maxBlankBars = maxCopies

// The command search, palette and measure inspector land on the first
// added bar. Only the inspector takes a count from an editable field.
export const insertActions = [
  { id: 'insertBeforeBar', op: 'insertBefore', label: '앞에 빈 마디 추가', keys: 'insert before measure' },
  { id: 'insertBar', op: 'insert', label: '다음에 빈 마디 추가', keys: 'insert measure after' },
]

export function insertAtCursor({ op }, index, apply, count = 1) {
  return apply(editMeasure(index, op, count), {
    bar: op === 'insertBefore' ? index : index + 1, beat: 0, note: 0,
  })
}
