/** What the Lanes screen says about its moves: of each flow the last, until its time is over. */

import { computed, signal } from '@preact/signals-react'
import { pushShellToast } from '../../../shell/shell-state'
import type { PatchbaySnapshot } from '../patchbay-model'
import type { MoveWords } from './lane-moves'

/** An undo saves over one of these versions of the flow, and over no other. */
export interface UndoOver {
  readonly flow: string
  readonly revisions: readonly (string | undefined)[]
}

interface Said {
  readonly words: MoveWords
  readonly undoOver: UndoOver | null
}

/** As long as the same words would stand on the stage. */
const TOAST_LASTS_MS = 6_000

/** `patches` is read inside a signal, so an undo goes with the flow it would have saved over. */
export function createLaneWords(patches: () => PatchbaySnapshot | null, onStage: () => boolean) {
  const said = signal<readonly Said[]>([])
  let count = 0

  /** Somebody else changed or deleted the flow since. */
  const undoGone = (over: UndoOver | null) => {
    const now = patches()
    return over !== null && now !== null
      && !now.patches.some(({ id, revision }) => id === over.flow && over.revisions.includes(revision))
  }
  const words = computed(() => said.value.map((one) => (undoGone(one.undoOver) ? { ...one.words, undo: null } : one.words)))
  const keepOnly = (stays: (words: MoveWords) => boolean) => { said.value = said.peek().filter((one) => stays(one.words)) }

  return {
    words,
    say: (next: Omit<MoveWords, 'id'>, undoOver: UndoOver | null = null) => {
      if (!onStage()) {
        // A toast has no room for a way back.
        const text = next.flow === null ? next.text : `${next.flow.name}: ${next.text}`
        pushShellToast(text, next.tone === 'done' ? 'success' : 'error', TOAST_LASTS_MS)
        return
      }
      count += 1
      keepOnly(({ flow }) => flow?.id !== next.flow?.id)
      said.value = [...said.peek(), { words: { ...next, id: count }, undoOver }]
    },
    unsay: (flow: string) => keepOnly((one) => one.flow?.id !== flow),
    dismiss: (id: number) => keepOnly((one) => one.id !== id),
    clear: () => keepOnly(() => false),
  }
}
