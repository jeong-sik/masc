/** What the Lanes screen says about its moves: of each flow the last, until its time is over. */

import { computed, signal } from '@preact/signals-react'
import { pushShellToast } from '../../../shell/shell-state'
import type { PatchbaySnapshot } from '../../../patchbay/patchbay-model'
import type { MoveWords } from './lane-moves'

/** Reverting a creation deletes the saved patch. Reverting an edit rewrites it. */
export interface UndoOver {
  readonly flow: string
  readonly revision: string
  readonly needs: 'editable' | 'deletable'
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

  const canUndo = (over: UndoOver) => {
    const now = patches()?.patches.find(patch => patch.id === over.flow)
    return now?.revision === over.revision && now.access?.[over.needs] === true
  }
  const words = computed(() => said.value.map(({ words, undoOver }) =>
    undoOver !== null && !canUndo(undoOver) ? { ...words, undo: null } : words))
  const keepOnly = (stays: (words: MoveWords) => boolean) => { said.value = said.peek().filter((one) => stays(one.words)) }

  return {
    words, canUndo,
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
