/**
 * Saves the edits of the Models screen, one after another, and keeps the ones
 * that are not saved.
 *
 * - An edit is drawn at once and sent at once. The next one is sent when the
 *   settings with the one before it have been read, so each is written on the
 *   revision it was drawn on.
 * - When the server says the settings moved on (409), they are read again and
 *   the edit is drawn on the new ones. If nobody changed the part it is about,
 *   it is sent again. If somebody did, the person decides.
 * - An edit that was refused or lost stays here with its reason until the
 *   person changes it, sends it again or lets it go. That holds while the
 *   screen is closed too: the line outlives it.
 */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import type { BilingualCopy } from '../../lib/copy'
import { both, partOf, sameTarget, staysWhenRefused, withMore, type Addition, type Edit, type Target } from './edit'
import type { ModelSettings } from './model-types'
import type { Refusal } from './refusals'
import type { SaveAnswer, UndoChanges } from './save'
import type { Change } from './changes'

export type EntryState =
  | { readonly kind: 'waiting' }
  /** `on` names the revisions it was sent on: settings of any other revision already have it. */
  | { readonly kind: 'sending'; readonly on: readonly string[] }
  /** `read` says that the settings that have it were read. */
  | { readonly kind: 'saved'; readonly on: readonly string[]; readonly read: boolean }
  | { readonly kind: 'refused'; readonly refusals: readonly Refusal[] }
  /** Somebody else changed the same part meanwhile. */
  | { readonly kind: 'overtaken' }
  /** What it changes is not there any more. */
  | { readonly kind: 'gone' }
  /** The settings file was changed outside MASC, and nothing is saved before it is read. */
  | { readonly kind: 'held' }
  | { readonly kind: 'failed'; readonly message: string }

export interface Entry {
  readonly id: number
  readonly edit: Edit
  readonly state: EntryState
  /** The part of the settings the edit was last drawn on (`partOf`). `null` until it is first drawn. */
  readonly ground: string | null
}

export type UndoState =
  | { readonly kind: 'offered' | 'sending' | 'overtaken' | 'done' }
  | { readonly kind: 'refused'; readonly refusals: readonly Refusal[] }
  | { readonly kind: 'failed'; readonly message: string }

/** The last save, and how to take it back. */
export interface Undo {
  readonly id: number
  readonly says: BilingualCopy
  readonly warnings: readonly string[]
  readonly state: UndoState
  readonly changes: UndoChanges
  readonly target: Target
  /** The part as the save left it. Taking the save back writes over whatever is there. */
  readonly ground: string
}

export interface LineServer {
  /** The settings the screen has. */
  stored(): Promise<ModelSettings | null>
  /** Reads the settings again. `null` when no answer came. */
  reread(): Promise<ModelSettings | null>
  save(revision: string, changes: readonly Change[] | UndoChanges): Promise<SaveAnswer>
}

export interface EditLine {
  readonly entries: ReadonlySignal<readonly Entry[]>
  readonly undo: ReadonlySignal<Undo | null>
  /** Resolves with where the edit came to rest. */
  add(edit: Edit): Promise<EntryState>
  /** Sends an entry again, with what it was refused for. For one that was overtaken this is the person's word to write over it. */
  retry(id: number, more?: Addition): void
  drop(id: number): void
  takeBack(id: number): void
  dismissUndo(id: number): void
  /** Takes in a settings file that was changed outside MASC, then sends what was held for it. Resolves with why it could not, or `null`. */
  readFile(): Promise<Exclude<SaveAnswer, { readonly kind: 'saved' | 'moved_on' }> | null>
  clear(): void
}

function isDrawn(entry: Entry, revision: string): boolean {
  switch (entry.state.kind) {
    case 'waiting':
      return true
    case 'sending':
    case 'saved':
      return entry.state.on.includes(revision)
    case 'refused':
    case 'overtaken':
    case 'held':
    case 'failed':
      return staysWhenRefused(entry.edit.target)
    case 'gone':
      return false
  }
}

/** The settings as the screen shows them: what the server said, and on top the edits it does not have yet. */
export function withEdits(settings: ModelSettings, entries: readonly Entry[]): ModelSettings {
  return entries.reduce(
    (drawn, entry) => (isDrawn(entry, settings.revision) ? entry.edit.draw(drawn) ?? drawn : drawn),
    settings,
  )
}

/** Saved, but the settings that have it did not come: until they do, the entry is what shows it. */
const isUnread = ({ state }: Entry): boolean => state.kind === 'saved' && !state.read

/** Whether an entry waits for the person. */
export function isAtRest(state: EntryState): boolean {
  return state.kind !== 'waiting' && state.kind !== 'sending' && state.kind !== 'saved'
}

const messageOf = (error: unknown): string => (error instanceof Error ? error.message : String(error))

/** The settings read after a 409 are the ones it was given: sending again would only be answered the same way. */
const stoodStill = (before: ModelSettings, after: ModelSettings): boolean =>
  before.revision === after.revision && typeof after.changedRevision !== 'string'

export function createEditLine(server: LineServer): EditLine {
  const entries = signal<readonly Entry[]>([])
  const undo = signal<Undo | null>(null)
  let lastId = 0
  let turn: Promise<unknown> = Promise.resolve()

  const inTurn = <T>(job: () => Promise<T>): Promise<T> => {
    const done = turn.then(job)
    turn = done.catch(() => undefined)
    return done
  }
  const entryOf = (id: number) => entries.peek().find((entry) => entry.id === id)
  const put = (id: number, state: EntryState, ground?: string) => {
    entries.value = entries.peek().map((entry) => (entry.id === id ? { ...entry, state, ground: ground ?? entry.ground } : entry))
  }

  /** A read that failed after a save leaves the screen a revision behind, so it is tried again first. */
  async function current(): Promise<ModelSettings | null> {
    if (!entries.peek().some(isUnread)) return server.stored()
    const settings = await server.reread()
    if (settings !== null) entries.value = entries.peek().filter((entry) => !isUnread(entry))
    return settings
  }

  /** An edit made on top of one that was not saved is sent together with it. */
  function takeOverEarlier(id: number): void {
    const later = entryOf(id)
    const earlier = later && entries.peek().find((entry) =>
      entry.id !== id && isAtRest(entry.state) && sameTarget(entry.edit.target, later.edit.target))
    if (!later || !earlier) return
    const joined = isDrawn(earlier, '') ? { edit: both(earlier.edit, later.edit), ground: earlier.ground } : {}
    entries.value = entries.peek().flatMap((entry) => {
      if (entry === earlier) return []
      return entry === later ? [{ ...later, ...joined }] : [entry]
    })
  }

  async function send(id: number): Promise<void> {
    takeOverEarlier(id)
    let settings = await current()
    let sentOn: readonly string[] = []
    for (;;) {
      const entry = entryOf(id)
      if (entry === undefined) return
      if (settings === null) return put(id, { kind: 'failed', message: '' })
      const { edit } = entry
      const drawn = edit.draw(settings)
      if (drawn === null) return put(id, { kind: 'gone' })
      const ground = partOf(edit.target, settings)
      const wanted = partOf(edit.target, drawn)
      sentOn = [...sentOn, settings.revision]
      if (wanted === ground) return put(id, { kind: 'saved', on: sentOn, read: true })
      if (entry.ground !== null && entry.ground !== ground) return put(id, { kind: 'overtaken' }, ground)
      if (typeof settings.changedRevision === 'string') return put(id, { kind: 'held' }, ground)
      put(id, { kind: 'sending', on: sentOn }, ground)
      const answer = await server.save(settings.revision, edit.changes(drawn, settings))
      switch (answer.kind) {
        case 'saved': {
          // The session it was made in is over, and with it the way back.
          if (entryOf(id) === undefined) return
          put(id, { kind: 'saved', on: sentOn, read: false })
          const kept = { id, says: edit.says, warnings: answer.warnings, changes: answer.undo, target: edit.target }
          undo.value = { ...kept, state: { kind: 'offered' }, ground: wanted }
          const after = await server.reread()
          if (after === null) return
          put(id, { kind: 'saved', on: sentOn, read: true })
          // Settings that moved on once more may already hold what somebody else did to the same part.
          const left = after.revision === answer.revision ? partOf(edit.target, after) : wanted
          if (undo.peek()?.id === id) undo.value = { ...kept, state: { kind: 'offered' }, ground: left }
          return
        }
        case 'refused':
          return put(id, { kind: 'refused', refusals: answer.refusals })
        case 'moved_on': {
          const after = await server.reread()
          if (after !== null && stoodStill(settings, after)) return put(id, { kind: 'failed', message: '' })
          settings = after
          break
        }
        case 'failed': {
          // The answer was lost, not necessarily the save.
          const after = await server.reread()
          const arrived = after !== null && partOf(edit.target, after) === wanted
          return put(id, arrived ? { kind: 'saved', on: sentOn, read: true } : { kind: 'failed', message: answer.message })
        }
      }
    }
  }

  async function sendBack(id: number): Promise<void> {
    let settings = await current()
    for (;;) {
      const last = undo.peek()
      if (last === null || last.id !== id) return
      const rest = (state: UndoState, ground = last.ground) => { undo.value = { ...last, state, ground } }
      if (settings === null) return rest({ kind: 'failed', message: '' })
      const ground = partOf(last.target, settings)
      if (ground !== last.ground) return rest({ kind: 'overtaken' }, ground)
      rest({ kind: 'sending' })
      const answer = await server.save(settings.revision, last.changes)
      switch (answer.kind) {
        case 'saved':
          await server.reread()
          return rest({ kind: 'done' })
        case 'refused':
          return rest({ kind: 'refused', refusals: answer.refusals })
        case 'failed':
          return rest({ kind: 'failed', message: answer.message })
        case 'moved_on': {
          const after = await server.reread()
          if (after !== null && stoodStill(settings, after)) return rest({ kind: 'failed', message: '' })
          settings = after
        }
      }
    }
  }

  const attempt = (id: number) => inTurn(() => send(id).catch((error: unknown) => put(id, { kind: 'failed', message: messageOf(error) })))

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
    undo,
    async add(edit) {
      const id = (lastId += 1)
      const kept = entries.peek().filter((entry) => entry.state.kind !== 'saved' || isUnread(entry))
      entries.value = [...kept, { id, edit, state: { kind: 'waiting' }, ground: null }]
      await attempt(id)
      return entryOf(id)?.state ?? { kind: 'gone' }
    },
    retry(id, more) {
      if (more) entries.value = entries.peek().map((entry) => (entry.id === id ? { ...entry, edit: withMore(entry.edit, more) } : entry))
      put(id, { kind: 'waiting' })
      void attempt(id)
    },
    drop(id) {
      entries.value = entries.peek().filter((entry) => entry.id !== id)
    },
    takeBack(id) {
      void inTurn(() => sendBack(id).catch((error: unknown) => {
        const last = undo.peek()
        if (last?.id === id) undo.value = { ...last, state: { kind: 'failed', message: messageOf(error) } }
      }))
    },
    dismissUndo(id) {
      if (undo.peek()?.id === id) undo.value = null
    },
    async readFile() {
      const answer = await inTurn(takeInFile)
      if (answer?.kind === 'refused' || answer?.kind === 'failed') return answer
      const held = entries.peek().filter((entry) => entry.state.kind === 'held')
      for (const entry of held) await attempt(entry.id)
      return null
    },
    clear() {
      entries.value = []
      undo.value = null
    },
  }
}
