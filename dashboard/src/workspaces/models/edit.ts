/**
 * One thing a person changes on the Models screen: how the settings look with it, and what is sent to save it.
 *
 * `draw` works on whatever settings it is given and not on a copy taken when the person acted. After a conflict the
 * same edit is drawn on the settings someone else saved, so what they changed elsewhere is kept.
 */

import type { BilingualCopy } from '../../lib/copy'
import type { Change } from './changes'
import type { ModelSettings } from './model-types'
import { heldBy, holdSame, type Part, type Target } from './parts'

export interface Edit {
  readonly target: Target
  /** The other parts that saving it, or taking it back, writes. */
  readonly also?: readonly Part[]
  /** What the line at the foot of the screen says once it is saved. */
  readonly says: BilingualCopy
  /** The same as something done, for the line that says it was taken back: by then the sentence above is not so any more. */
  readonly deed: BilingualCopy
  /** What it is about, for the line that says it was not saved. */
  readonly title: BilingualCopy
  /** What is said when it cannot be drawn, unless that is because what it changes is gone. */
  readonly gone?: BilingualCopy
  /** What the line says when the settings have it already, and nothing is sent. Without it nothing is said. */
  readonly held?: BilingualCopy
  /** What the server says in its answer to the save. It is told from here only when that answer is lost. */
  readonly unanswered?: BilingualCopy
  /** The screen shows it once it is saved, and not while it is out: what asks about it stands on what goes with it. */
  readonly isUndrawn?: boolean
  /** `null` when there is nothing left to change. */
  readonly draw: (settings: ModelSettings) => ModelSettings | null
  /** What to send, read off the settings as they are drawn at the end. `before` is the settings without it. */
  readonly changes: (drawn: ModelSettings, before: ModelSettings) => readonly Change[]
}

/** Every part an edit writes, its target first. */
export const partsOf = ({ target, also = [] }: Edit): readonly Part[] => [target, ...also]

/** Whether the settings have it already. */
export function isHeldBy(settings: ModelSettings, edit: Edit): boolean {
  const drawn = edit.draw(settings)
  const parts = partsOf(edit)
  return drawn !== null && holdSame(heldBy(parts, drawn), heldBy(parts, settings))
}

/** An edit with another one on top, saved as one. It is spoken of as the first. */
export function joined(edit: Edit, more: Edit): Edit {
  return {
    ...edit,
    also: [...edit.also ?? [], ...partsOf(more)],
    draw: (settings) => {
      const drawn = edit.draw(settings)
      return drawn && more.draw(drawn)
    },
    changes: (drawn, before) => [...edit.changes(drawn, before), ...more.changes(drawn, before)],
  }
}
