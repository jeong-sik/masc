import { editMeasure } from './gp-range.mjs'
import { maxCopies } from './gp-paste-options.mjs'

export const maxBlankBars = maxCopies

// Search selects the first match. Keep Enter on "insert measure" and
// "빈 마디 추가" adding after the cursor unless the side is specified.
export const insertActions = [
  { id: 'insertBar', op: 'insert', label: '다음에 빈 마디 추가', keys: 'insert measure after' },
  { id: 'insertBeforeBar', op: 'insertBefore', label: '앞에 빈 마디 추가', keys: 'insert before measure' },
]

export function insertAtCursor({ op }, index, apply, count = 1) {
  return apply(editMeasure(index, op, count), {
    bar: op === 'insertBefore' ? index : index + 1, beat: 0, note: 0,
  })
}
