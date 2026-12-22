/** The way back from the last save. It sends what the server gave for it, once, and asks first when somebody else has changed the same parts since. */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import type { BilingualCopy } from '../../lib/copy'
import type { ModelSettings } from './model-types'
import { heldBy, holdSame, type Held, type Part } from './parts'
import type { Refusal } from './refusals'
import type { LineServer, UndoChanges } from './save'

export type UndoState =
  | { readonly kind: 'offered' | 'sending' | 'overtaken' | 'done' }
  /** The settings file was changed outside MASC, and nothing is saved before it is read. */
  | { readonly kind: 'held' }
  | { readonly kind: 'refused'; readonly refusals: readonly Refusal[] }
  | { readonly kind: 'failed'; readonly message: string }

export interface Undo {
  /** The entry that was saved. */
  readonly id: number
  readonly says: BilingualCopy
  readonly warnings: readonly string[]
  readonly state: UndoState
  readonly changes: UndoChanges
  readonly parts: readonly Part[]
  /** What the parts held after the save. Taking the save back writes over whatever they hold. */
  readonly ground: Held
}

export interface UndoLine {
  readonly undo: ReadonlySignal<Undo | null>
  offer(saved: Omit<Undo, 'state'>): void
  /** The settings with the save were read, and this is what its parts hold there. */
  settle(id: number, ground: Held): void
  takeBack(id: number): void
  dismiss(id: number): void
  clear(): void
}

export function createUndoLine({ server, inTurn, current }: {
  readonly server: Pick<LineServer, 'reread' | 'save'>
  readonly inTurn: <T>(job: () => Promise<T>) => Promise<T>
  readonly current: () => Promise<ModelSettings | null>
}): UndoLine {
  const undo = signal<Undo | null>(null)
  /** The line can be over by the time an answer comes: the person closed it, saved something else, or signed out. */
  const change = (id: number, next: Partial<Omit<Undo, 'id'>>) => {
    const last = undo.peek()
    if (last?.id === id) undo.value = { ...last, ...next }
  }

  async function sendBack(id: number): Promise<void> {
    let settings = await current()
    for (;;) {
      const last = undo.peek()
      if (last === null || last.id !== id) return
      if (settings === null) return change(id, { state: { kind: 'failed', message: '' } })
      const ground = heldBy(last.parts, settings)
      if (!holdSame(last.ground, ground)) return change(id, { state: { kind: 'overtaken' }, ground })
      if (typeof settings.changedRevision === 'string') return change(id, { state: { kind: 'held' } })
      const answer = await server.save(settings.revision, last.changes)
      switch (answer.kind) {
        case 'saved':
          await server.reread()
          return change(id, { state: { kind: 'done' }, warnings: answer.warnings })
        case 'refused':
          return change(id, { state: { kind: 'refused', refusals: answer.refusals } })
        case 'failed':
          return change(id, { state: { kind: 'failed', message: answer.message } })
        case 'moved_on': {
          const after = await server.reread()
          if (after !== null && stoodStill(settings, after)) return change(id, { state: { kind: 'failed', message: '' } })
          settings = after
        }
      }
    }
  }

  return {
    undo,
    offer(saved) {
      undo.value = { ...saved, state: { kind: 'offered' } }
    },
    settle(id, ground) {
      change(id, { ground })
    },
    takeBack(id) {
      const last = undo.peek()
      // One press is enough: the next ones find it on its way, or done.
      if (last?.id !== id || last.state.kind === 'sending' || last.state.kind === 'done') return
      change(id, { state: { kind: 'sending' } })
      void inTurn(() => sendBack(id).catch((error: unknown) => change(id, { state: { kind: 'failed', message: messageOf(error) } })))
    },
    dismiss(id) {
      if (undo.peek()?.id === id) undo.value = null
    },
    clear() {
      undo.value = null
    },
  }
}

export const messageOf = (error: unknown): string => (error instanceof Error ? error.message : String(error))

/** The settings read after a 409 are the ones it was given: sending again would only be answered the same way. */
export const stoodStill = (before: ModelSettings, after: ModelSettings): boolean =>
  before.revision === after.revision && typeof after.changedRevision !== 'string'
