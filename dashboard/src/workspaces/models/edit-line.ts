/**
 * Saves the edits of the Models screen, one after another, and keeps the ones that are not saved.
 *
 * - An edit is drawn at once and sent at once. The next one is sent when the settings with the one before it have been
 *   read, so each is written on the revision it was drawn on.
 * - When the server says the settings moved on (409), they are read again and the edit is drawn on the new ones. If
 *   nobody changed the parts it writes, it is sent again. If somebody did, the person decides.
 * - An edit that was refused or lost stays here with its reason until the person changes it, sends it again or lets it
 *   go. That holds while the screen is closed too: the line outlives it.
 */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import { both, partsOf, undoneParts, withMore, type Edit } from './edit'
import { hasArrived, isAtRest, isUnread, type Entry, type EntryState } from './entries'
import type { ModelSettings } from './model-types'
import { heldBy, holdSame, sameTarget, staysOnScreen } from './parts'
import type { LineServer, SaveAnswer } from './save'
import { createUndoLine, messageOf, stoodStill, type Undo } from './undo-line'

export interface EditLine {
  readonly entries: ReadonlySignal<readonly Entry[]>
  readonly undo: ReadonlySignal<Undo | null>
  /** Resolves with where the edit came to rest. */
  add(edit: Edit): Promise<EntryState>
  /**
   * Sends an entry again, with what it was refused for. For one that was overtaken this is the person's word to write
   * over it. Resolves like `add`.
   */
  retry(id: number, more?: Edit): Promise<EntryState>
  drop(id: number): void
  takeBack(id: number): void
  dismissUndo(id: number): void
  /** Hears of newer settings: a save whose answer was lost can be in them after all. */
  settle(settings: ModelSettings): void
  /** Takes in a settings file that was changed outside MASC, then sends what was held for it. Resolves with why it could not, or `null`. */
  readFile(): Promise<Exclude<SaveAnswer, { readonly kind: 'saved' | 'moved_on' }> | null>
  clear(): void
}

export function createEditLine(server: LineServer): EditLine {
  const entries = signal<readonly Entry[]>([])
  let lastId = 0
  let turn: Promise<unknown> = Promise.resolve()

  const inTurn = <T>(job: () => Promise<T>): Promise<T> => {
    const done = turn.then(job)
    turn = done.catch(() => undefined)
    return done
  }
  const entryOf = (id: number) => entries.peek().find((entry) => entry.id === id)
  const change = (id: number, next: Partial<Omit<Entry, 'id'>>) => {
    entries.value = entries.peek().map((entry) => (entry.id === id ? { ...entry, ...next } : entry))
  }
  const drop = (id: number) => {
    entries.value = entries.peek().filter((entry) => entry.id !== id)
  }
  const atRest = () => entries.peek().filter(isAtRest).map(({ id }) => id)

  /** A read that failed after a save leaves the screen a revision behind, so it is tried again first. */
  async function current(): Promise<ModelSettings | null> {
    if (!entries.peek().some(isUnread)) return server.stored()
    const settings = await server.reread()
    if (settings !== null) entries.value = entries.peek().filter((entry) => !isUnread(entry))
    return settings
  }

  const wayBack = createUndoLine({ server, inTurn, current })

  /**
   * Goes on from an entry of the same target that is not saved. What stays on the screen was changed further, so the
   * two are saved together. One choice takes the place of the other. When somebody else's change came to light after
   * the person made this one, that question is still open.
   */
  function goOnFrom(other: Entry, id: number, settings: ModelSettings): void {
    const entry = entryOf(id)
    if (!entry || other.id === id || !isAtRest(other) || !sameTarget(other.edit.target, entry.edit.target)) return
    if (hasArrived(other, settings) || !staysOnScreen(entry.edit.target)) drop(other.id)
    else {
      const edit = other.id < id ? both(other.edit, entry.edit) : both(entry.edit, other.edit)
      // What the other one changes is gone. That one still says so, and this one is sent without it.
      if (edit.draw(settings) === null) return
      drop(other.id)
      change(id, { edit, ground: { ...entry.ground, ...other.ground } })
    }
    if (other.state.kind === 'overtaken' && !entry.seen.includes(other.id)) change(id, { state: { kind: 'overtaken' }, ground: other.ground })
  }

  async function send(id: number): Promise<void> {
    let settings = await current()
    if (settings !== null) for (const other of entries.peek()) goOnFrom(other, id, settings)
    let sentOn: readonly string[] = []
    for (;;) {
      const entry = entryOf(id)
      if (entry === undefined || entry.state.kind === 'overtaken') return
      if (settings === null) return change(id, { state: { kind: 'failed', message: '' } })
      const { edit } = entry
      const ground = heldBy(partsOf(edit), settings)
      sentOn = [...sentOn, settings.revision]
      const saved = { kind: 'saved', on: sentOn, read: true } as const
      if (hasArrived(entry, settings)) return change(id, { state: saved })
      const drawn = edit.draw(settings)
      if (drawn === null) return change(id, { state: { kind: 'gone' } })
      const wanted = heldBy(partsOf(edit), drawn)
      if (holdSame(wanted, ground)) return change(id, { state: saved })
      if (!holdSame(entry.ground, ground)) return change(id, { state: { kind: 'overtaken' }, ground })
      if (typeof settings.changedRevision === 'string') return change(id, { state: { kind: 'held' }, ground })
      change(id, { state: { kind: 'sending', on: sentOn }, ground })
      const answer = await server.save(settings.revision, edit.changes(drawn, settings))
      switch (answer.kind) {
        case 'saved': {
          // The session it was made in is over, and with it the way back.
          if (entryOf(id) === undefined) return
          change(id, { state: { ...saved, read: false } })
          const parts = undoneParts(edit, settings)
          wayBack.offer({ id, says: edit.says, warnings: answer.warnings, changes: answer.undo, parts, ground: heldBy(parts, drawn) })
          const after = await server.reread()
          if (after === null) return
          change(id, { state: saved })
          // Settings that moved on once more may already hold what somebody else did to the same parts.
          if (after.revision === answer.revision) wayBack.settle(id, heldBy(parts, after))
          return
        }
        case 'refused':
          return change(id, { state: { kind: 'refused', refusals: answer.refusals, sent: drawn } })
        case 'moved_on': {
          const after = await server.reread()
          if (after !== null && stoodStill(settings, after)) return change(id, { state: { kind: 'failed', message: '' } })
          settings = after
          break
        }
        case 'failed': {
          // The answer was lost, not necessarily the save.
          const after = await server.reread()
          const arrived = after !== null && holdSame(wanted, heldBy(partsOf(edit), after))
          return change(id, { state: arrived ? saved : { kind: 'failed', message: answer.message }, lost: wanted })
        }
      }
    }
  }

  const attempt = (id: number) =>
    inTurn(() => send(id).catch((error: unknown) => change(id, { state: { kind: 'failed', message: messageOf(error) } })))
  const settled = async (id: number): Promise<EntryState> => {
    await attempt(id)
    return entryOf(id)?.state ?? { kind: 'gone' }
  }

  async function takeInFile(): Promise<SaveAnswer | null> {
    const settings = await server.reread()
    if (settings === null) return { kind: 'failed', message: '' }
    if (typeof settings.changedRevision !== 'string') return null
    const answer = await server.save(settings.changedRevision, [])
    await server.reread()
    return answer
  }

  return {
    entries,
    undo: wayBack.undo,
    add(edit) {
      const id = (lastId += 1)
      const kept = entries.peek().filter((entry) => entry.state.kind !== 'saved' || isUnread(entry))
      entries.value = [...kept, { id, edit, state: { kind: 'waiting' }, ground: {}, lost: null, seen: atRest() }]
      return settled(id)
    },
    retry(id, more) {
      const entry = entryOf(id)
      if (entry) change(id, { state: { kind: 'waiting' }, seen: atRest(), ...(more && { edit: withMore(entry.edit, more) }) })
      return settled(id)
    },
    drop,
    settle(settings) {
      entries.peek().filter((entry) => isAtRest(entry) && hasArrived(entry, settings)).forEach(({ id }) => drop(id))
    },
    takeBack: wayBack.takeBack,
    dismissUndo: wayBack.dismiss,
    async readFile() {
      const answer = await inTurn(takeInFile)
      if (answer?.kind === 'refused' || answer?.kind === 'failed') return answer
      const held = entries.peek().filter((entry) => entry.state.kind === 'held')
      for (const entry of held) await attempt(entry.id)
      const back = wayBack.undo.peek()
      if (back?.state.kind === 'held') wayBack.takeBack(back.id)
      return null
    },
    clear() {
      entries.value = []
      wayBack.clear()
    },
  }
}
