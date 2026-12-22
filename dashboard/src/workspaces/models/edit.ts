/**
 * One thing a person changed on the Models screen: how the settings look with it, and what is sent to save it.
 *
 * `draw` works on whatever settings it is given and not on a copy taken when the person acted. After a conflict the
 * same edit is drawn on the settings someone else saved, so what they changed elsewhere is kept.
 */

import type { BilingualCopy } from '../../lib/copy'
import type { Change } from './changes'
import type { ModelSettings } from './model-types'
import type { Part, Target } from './parts'
import type { StepDraft } from './step-draft'

/** What a person writes to make an order. */
export interface NewOrderForm {
  readonly name: string
  readonly drafts: readonly StepDraft[]
  readonly everybody: boolean
}

export interface Edit {
  readonly target: Target
  /** The other parts it writes, such as a model it describes. */
  readonly also?: readonly Part[]
  /** What the line at the foot of the screen says once it is saved. */
  readonly says: BilingualCopy
  /** What it is about, for a note that stands where the change itself cannot be seen. */
  readonly title: BilingualCopy
  /** `null` when what it changes is not there any more. */
  readonly draw: (settings: ModelSettings) => ModelSettings | null
  /** What to send, read off the settings with the edit drawn on them. `before` is the settings without it. */
  readonly changes: (drawn: ModelSettings, before: ModelSettings) => readonly Change[]
  /** The parts that taking it back writes, where they are not the ones it wrote. `before` is the settings it was saved on. */
  readonly undoes?: (before: ModelSettings) => readonly Part[]
  /** What a new order was made of. It is opened again when the name is taken. */
  readonly form?: NewOrderForm
}

/** Every part an edit writes, its target first. */
export const partsOf = ({ target, also = [] }: Edit): readonly Part[] => [target, ...also]

export const undoneParts = (edit: Edit, before: ModelSettings): readonly Part[] => edit.undoes?.(before) ?? partsOf(edit)

/** An edit with what it cannot be saved without. Both are read off the same drawing, so what they send twice is sent once. */
export function withMore(edit: Edit, more: Edit): Edit {
  return {
    ...edit,
    also: [...edit.also ?? [], ...partsOf(more)],
    draw: (settings) => {
      const drawn = edit.draw(settings)
      return drawn && more.draw(drawn)
    },
    changes: (drawn, before) => {
      const seen = new Set<string>()
      return [...edit.changes(drawn, before), ...more.changes(drawn, before)].filter((change) => {
        const text = JSON.stringify(change)
        if (seen.has(text)) return false
        seen.add(text)
        return true
      })
    },
    undoes: (before) => [...undoneParts(edit, before), ...undoneParts(more, before)],
  }
}

/** One edit that stands for two of the same target. It is spoken of as the second. */
export const both = (first: Edit, second: Edit): Edit => ({ ...withMore(first, second), says: second.says, title: second.title })
