/**
 * The line every change of the Models screen goes out on. One thing is out at a time, and only what is saved stays on
 * the screen.
 *
 * - While a change is out it is drawn, and nothing else can be changed.
 * - When the settings moved on (409) they are read again. While the parts the change writes hold what they held, it is
 *   sent again. When somebody changed them, the person decides.
 * - When no answer comes the settings are read again, and they say whether it was saved. While they cannot be read either,
 *   nobody knows, and the change stays out until they are.
 *
 * An account to connect, or a key for one, goes out on it too. Those are not drawn, and nothing here keeps what was sent.
 *
 * It outlives the screen: a change that is out when the screen closes is still saved, and one that was not says so when
 * the screen opens again.
 */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import type { BilingualCopy } from '../../lib/copy'
import type { Change } from './changes'
import { partsOf, type Edit } from './edit'
import type { ModelSettings } from './model-types'
import { accountsNamed, heldBy, holdSame, spotOf, type Held, type Part } from './parts'
import type { Refusal } from './refusals'
import type { LineServer, SaveAnswer, UndoChanges } from './save'

export type Outcome =
  | { readonly kind: 'saved' }
  /**
   * `sent` is the settings as they would have been. The refusals number the steps by them. It is `null` where the screen
   * has not seen them: they are in a file, or in what takes a save back.
   */
  | { readonly kind: 'refused'; readonly refusals: readonly Refusal[]; readonly sent: ModelSettings | null }
  /** Somebody else changed the same part, which now holds `held`. */
  | { readonly kind: 'overtaken'; readonly held: Held }
  /** What it changes is not there any more. */
  | { readonly kind: 'gone' }
  /**
   * It is not in the settings. `held` is what its parts had when it was sent and no answer came: it can still arrive, and
   * a step would then be added twice.
   */
  | { readonly kind: 'failed'; readonly message: string; readonly held?: Held }

export type NotSaved = Exclude<Outcome, { readonly kind: 'saved' }>

/** What is out. */
export type Out =
  /**
   * `on` is the revision it was sent on: settings of another one have it already. It is `null` until it is sent.
   * `isUnheard` when no answer came and the settings cannot be read, so that nobody knows whether it is saved.
   */
  | { readonly kind: 'change'; readonly edit: Edit; readonly on: string | null; readonly isUnheard: boolean }
  | { readonly kind: 'go'; readonly way: Way; readonly isUnheard: boolean }
  | { readonly kind: 'account'; readonly isUnheard: boolean }
  | { readonly kind: 'read_file' }

export interface Unsaved {
  readonly edit: Edit
  readonly why: NotSaved
}

/** What a save did to the parts it wrote, and what the server gave for taking it back. */
interface Saved {
  /** The settings it was saved onto. */
  readonly onto: ModelSettings
  readonly warnings: readonly BilingualCopy[]
  /** `null` when there is no way back. */
  readonly changes: UndoChanges | null
  readonly before: Held
  readonly after: Held
}

/** A save is taken back, and what was taken back is made again. */
export type Way = 'back' | 'again'

/** What was saved with an edit, or by going one way or the other with it. `changes` turns that round. */
export interface Kept extends Saved {
  readonly id: number
  readonly edit: Edit
  readonly changes: UndoChanges
}

/** What can be done from here each way, the nearest first. */
export type History = Readonly<Record<Way, readonly Kept[]>>

const NO_HISTORY: History = { back: [], again: [] }

const historyFrom = (way: Way, ahead: readonly Kept[], behind: readonly Kept[]): History =>
  way === 'back' ? { back: ahead, again: behind } : { back: behind, again: ahead }

/** What the line about a save says, until it is closed or something else is saved. */
export interface Told extends Saved {
  readonly id: number
  readonly edit: Edit
  /** Which way a person went with it, and `null` for the save itself. */
  readonly way: Way | null
  /** What became of going that way, `null` while nobody knows. */
  readonly outcome: Outcome | null
}

/** What a person asked for that the settings had already. Nothing was changed, so the save before it can still be taken back. */
export interface Already {
  readonly id: number
  readonly words: readonly BilingualCopy[]
}

/** An account that going that way would write again, and that has been disconnected since. */
export const goneSince = ({ edit, onto }: Pick<Told, 'edit' | 'onto'>, { services }: ModelSettings): string | undefined =>
  partsOf(edit).flatMap((part) => accountsNamed(part, onto)).find((name) => !services.some(({ accounts }) => accounts.some((account) => account.name === name)))

/** `saved` is `null` when the settings held it already, and nothing was sent. */
type Written = NotSaved | { readonly kind: 'saved'; readonly saved: Saved | null }

/** What is sent on some settings, how they look with it, and what its parts hold then. */
interface Writing {
  readonly changes: readonly Change[] | UndoChanges
  /** `null` where the screen cannot draw it. */
  readonly drawn: ModelSettings | null
  readonly wanted: Held
  /** What is told in the place of the answer when that is lost, and it was saved all the same. */
  readonly unanswered: readonly BilingualCopy[]
}

type Failed = Extract<Outcome, { readonly kind: 'failed' }>

/** What came of something that was sent without being drawn. `value` is what the server made of it. */
export type Done<T, R> =
  | { readonly kind: 'done'; readonly value: T }
  | { readonly kind: 'refused'; readonly refusals: readonly R[] }
  | Failed
  | { readonly kind: 'unconfirmed' }

/** What the server answers to it. With `failed` it said so itself; `unheard` leaves open whether it was done. */
export type UndrawnAnswer<T, R> = Exclude<Done<T, R>, { readonly kind: 'unconfirmed' }> | Extract<SaveAnswer, { readonly kind: 'moved_on' | 'turned_down' }> | { readonly kind: 'unheard'; readonly message: string }

export interface SaveLine {
  readonly now: ReadonlySignal<Out | null>
  readonly told: ReadonlySignal<Told | null>
  /** It ends at a save that nothing takes back, and starts anew with an account that was connected. */
  readonly history: ReadonlySignal<History>
  /** It is over when anything else goes out. */
  readonly already: ReadonlySignal<Already | null>
  /** The last change that was not saved, when no form says so itself. It is over when what it was about is changed again, or something else is saved. */
  readonly unsaved: ReadonlySignal<Unsaved | null>
  /** Why the server did not take in a settings file that was changed outside MASC, with the revision of that file. */
  readonly notTakenIn: ReadonlySignal<{ readonly file: string; readonly why: NotSaved } | null>
  /**
   * Aborted once the settings have been another file than the one they are now, and then replaced by a new one. What an
   * account listed is only good until then, even when that file is restored (A → B → A). It is kept here because a change
   * that was not saved outlives the form its model was chosen in. A read that failed says nothing of the file.
   */
  readonly fileChanged: ReadonlySignal<AbortSignal>
  /**
   * `isHeard` says whether the form it was made in is still open when the answer comes, and `last` is what that form was
   * told of the save before. The receipt carries this edit's warnings even
   * when another screen has already dismissed the shared save message.
   */
  save(edit: Edit, isHeard?: () => boolean, last?: NotSaved | null): Promise<Written>
  /**
   * Takes the nearest save back, or makes the one again that was taken back last. When somebody has changed the same since,
   * that is `overtaken`, which asks. `isAgreed` is the yes to that question: pressing the same once more is not. It is
   * `gone` with an account that it would write again.
   */
  go(way: Way, isAgreed?: boolean): Promise<Outcome>
  /** Takes in a settings file that was changed outside MASC. */
  readFile(): Promise<Outcome>
  /** Reads the settings. Only a server that does not run, as it waits for its file, takes a changed one in with that. */
  readAgain(): Promise<Outcome>
  /**
   * Sends an account to connect, or a key for one, once nothing else is out. Only `send` has what it sends, as that can
   * be a key. It reads off the settings what to send, and is called again when they have moved on. When no answer
   * comes, `seen` tells from newer settings that it was done all the same.
   */
  sendUndrawn<T, R>(
    send: (settings: ModelSettings) => Promise<UndrawnAnswer<T, R>>, seen?: (settings: ModelSettings) => T | null,
  ): Promise<Done<T, R>>
  /** Closes the line about the last save, or about what was so already. What can be done from here stays. */
  dismissTold(): void
  dismissUnsaved(): void
  clear(): void
}

const failed = (message = ''): Failed => ({ kind: 'failed', message })

/** What the parts have to hold for a change to be sent once more: what they held when the person was told, or pressed. */
function groundsOf(last: Outcome | null | undefined): readonly Held[] {
  return (last?.kind === 'overtaken' || last?.kind === 'failed') && last.held ? [last.held] : []
}

const isFileChanged = ({ changedRevision }: ModelSettings): boolean => typeof changedRevision === 'string'

export const isUnheard = (out: Out | null): boolean => out !== null && out.kind !== 'read_file' && out.isUnheard

/** The settings as the screen shows them: with the change that is out, until they have it themselves or nobody knows of it. */
export function withOut(settings: ModelSettings, out: Out | null): ModelSettings {
  if (out?.kind !== 'change' || out.edit.isUndrawn || out.isUnheard || (out.on !== null && out.on !== settings.revision)) return settings
  return out.edit.draw(settings) ?? settings
}

export function createSaveLine(server: LineServer): SaveLine {
  const now = signal<Out | null>(null)
  const told = signal<Told | null>(null)
  const history = signal<History>(NO_HISTORY)
  const already = signal<Already | null>(null)
  const unsaved = signal<Unsaved | null>(null)
  const notTakenIn = signal<{ readonly file: string; readonly why: NotSaved } | null>(null)
  let file: string | null = null
  let sameFile = new AbortController()
  const fileChanged = signal(sameFile.signal)
  let lastId = 0
  /** Aborted when a session ends. What was out then is nobody's any more. */
  let session = new AbortController()
  /** The last thing that went out, to its end. */
  let running: Promise<unknown> = Promise.resolve()

  function endFile() {
    sameFile.abort()
    sameFile = new AbortController()
    fileChanged.value = sameFile.signal
  }

  server.follow(({ revision, changedRevision }) => {
    const seen = typeof changedRevision === 'string' ? changedRevision : revision
    if (file !== null && file !== seen) endFile()
    file = seen
  })

  async function alone<W>(
    out: Out,
    act: (sessionSignal: AbortSignal) => Promise<W | Failed>,
    settle: (written: W | Failed) => void,
  ): Promise<W | Failed> {
    if (now.peek() !== null) return failed()
    const sessionSignal = session.signal
    now.value = out
    already.value = null
    const acting = act(sessionSignal).catch((error: unknown) => failed(error instanceof Error ? error.message : String(error)))
    running = acting
    const written = await acting
    if (sessionSignal.aborted) return written
    settle(written)
    now.value = null
    return written
  }

  /**
   * The settings after a save that nobody answered. While they cannot be read, the change stays out: a person who is told
   * that it failed would make it again.
   */
  async function readBack(sessionSignal: AbortSignal): Promise<{ readonly read: ModelSettings | null; readonly wasUnheard: boolean }> {
    if (sessionSignal.aborted) return { read: null, wasUnheard: false }
    const waiting = new AbortController()
    const stop = () => waiting.abort()
    sessionSignal.addEventListener('abort', stop, { once: true })
    try {
      const next = server.nextRead(waiting.signal)
      const read = await server.reread()
      if (read !== null) return { read, wasUnheard: false }
      if (sessionSignal.aborted) return { read: null, wasUnheard: false }
      const out = now.peek()
      if (out !== null && out.kind !== 'read_file') now.value = { ...out, isUnheard: true }
      return { read: await next, wasUnheard: true }
    } finally {
      waiting.abort()
      sessionSignal.removeEventListener('abort', stop)
    }
  }

  /** The parts have to hold one of `grounds` for this to be sent. A part that is not named there may hold anything. */
  async function write(
    sessionSignal: AbortSignal, parts: readonly Part[], grounds: readonly Held[], draw: (settings: ModelSettings) => Writing | null,
  ): Promise<Written> {
    let settings = await server.stored()
    let expected = grounds
    for (;;) {
      if (settings === null || sessionSignal.aborted) return failed()
      const writing = draw(settings)
      if (writing === null) return { kind: 'gone' }
      const { changes, drawn, wanted, unanswered } = writing
      const before = heldBy(parts, settings)
      if (holdSame(wanted, before)) return { kind: 'saved', saved: null }
      if (!expected.some((ground) => holdSame(ground, before))) return { kind: 'overtaken', held: before }
      expected = [before]
      if (isFileChanged(settings)) return failed()
      const out = now.peek()
      if (out?.kind === 'change') now.value = { ...out, on: settings.revision }
      const answer = await server.save(settings.revision, changes)
      switch (answer.kind) {
        case 'saved': {
          const read = await server.reread()
          // Settings that moved on once more can hold what somebody else did to the same parts since.
          const after = read?.revision === answer.revision ? heldBy(parts, read) : wanted
          return { kind: 'saved', saved: { onto: settings, warnings: answer.warnings, changes: answer.undo, before, after } }
        }
        case 'refused':
          return { kind: 'refused', refusals: answer.refusals, sent: drawn }
        case 'turned_down':
          return failed(answer.message)
        case 'moved_on': {
          // The server had another file, also when the one that was sent on is back by the next read.
          endFile()
          const read = await server.reread()
          // Sent on the same revision, it would only be answered the same way.
          if (read?.revision === settings.revision) return failed()
          settings = read
          break
        }
        case 'failed': {
          // The answer was lost, not necessarily the save.
          const { read, wasUnheard } = await readBack(sessionSignal)
          if (sessionSignal.aborted || read === null) return failed()
          if (holdSame(wanted, heldBy(parts, read))) return { kind: 'saved', saved: { onto: settings, warnings: unanswered, changes: null, before, after: wanted } }
          // What went wrong with the connection is over once the settings are read.
          return { ...failed(wasUnheard ? '' : answer.message), held: before }
        }
      }
    }
  }

  /** `isDue` says of the settings, as they are read here, whether the server is to take in their file. */
  async function rereadWithFile(sessionSignal: AbortSignal, isDue: (settings: ModelSettings) => boolean): Promise<Written> {
    const settings = await server.reread()
    if (settings === null || sessionSignal.aborted) return failed()
    const { changedRevision: file } = settings
    if (typeof file !== 'string' || !isDue(settings)) return { kind: 'saved', saved: null }
    const written = await takeInFile(file)
    if (!sessionSignal.aborted) notTakenIn.value = written.kind === 'saved' ? null : { file, why: written }
    return written
  }

  async function takeInFile(file: string): Promise<Written> {
    const answer = await server.save(file, [])
    const read = await server.reread()
    switch (answer.kind) {
      case 'refused':
        return { kind: 'refused', refusals: answer.refusals, sent: null }
      // The server cannot use the file, and a sentence is all it says.
      case 'turned_down':
        return { kind: 'refused', refusals: [{ code: 'unreadable', message: answer.message }], sent: null }
      case 'saved':
      case 'moved_on':
      case 'failed':
        return read !== null && !isFileChanged(read) ? { kind: 'saved', saved: null } : failed(answer.kind === 'failed' ? answer.message : '')
    }
  }

  async function untilDone<T, R>(
    sessionSignal: AbortSignal, send: (settings: ModelSettings) => Promise<UndrawnAnswer<T, R>>, seen: (settings: ModelSettings) => T | null,
  ): Promise<Done<T, R>> {
    let settings = await server.stored()
    for (;;) {
      if (settings === null || sessionSignal.aborted || isFileChanged(settings)) return failed()
      const answer = await send(settings)
      switch (answer.kind) {
        case 'refused':
          return answer
        case 'done':
        case 'failed':
          await server.reread()
          return answer
        case 'unheard': {
          const { read } = await readBack(sessionSignal)
          // A missing or inconclusive observation does not rule out a committed change.
          if (sessionSignal.aborted || read === null) return { kind: 'unconfirmed' }
          const value = seen(read)
          return value === null ? { kind: 'unconfirmed' } : { kind: 'done', value }
        }
        case 'moved_on':
        case 'turned_down': {
          if (answer.kind === 'moved_on') endFile()
          const read = await server.reread()
          // Sent on the same revision, it would only be answered the same way.
          if (read === null || read.revision === settings.revision) return failed(answer.kind === 'turned_down' ? answer.message : '')
          settings = read
        }
      }
    }
  }

  /** Whoever closes the question whether to go on all the same has not said yes. It is asked again. */
  function dismissTold() {
    already.value = null
    told.value = null
  }

  return {
    now,
    told,
    history,
    already,
    unsaved,
    notTakenIn,
    fileChanged,
    save(edit, isHeard = () => false, last = null) {
      const parts = partsOf(edit)
      const draw = (settings: ModelSettings): Writing | null => {
        const drawn = edit.draw(settings)
        return drawn && { changes: edit.changes(drawn, settings), drawn, wanted: heldBy(parts, drawn), unanswered: edit.unanswered ? [edit.unanswered] : [] }
      }
      const send = (sessionSignal: AbortSignal) => {
        const missed = unsaved.peek()
        const isSame = missed !== null && spotOf(missed.edit.target) === spotOf(edit.target)
        if (isSame) unsaved.value = null
        const grounds = groundsOf(last ?? (isSame ? missed.why : null))
        return write(sessionSignal, parts, grounds.length > 0 ? grounds : [{}], draw)
      }
      return alone({ kind: 'change', edit, on: null, isUnheard: false }, send, (written) => {
        if (written.kind !== 'saved') {
          if (!isHeard()) unsaved.value = { edit, why: written }
          return
        }
        unsaved.value = null
        const id = (lastId += 1)
        const { saved } = written
        // The server can find the settings to be so already where the screen did not.
        const isChanged = saved !== null && saved.changes?.length !== 0
        const words = saved ? [edit.says, ...saved.warnings] : edit.held ? [edit.held] : []
        if (isChanged) {
          const { changes } = saved
          history.value = changes === null ? NO_HISTORY : { back: [{ ...saved, changes, id, edit }, ...history.peek().back], again: [] }
          told.value = { ...saved, id, edit, way: null, outcome: null }
        } else if (words.length > 0) {
          dismissTold()
          already.value = { id, words }
        }
      })
    },
    go(way, isAgreed = false) {
      const [kept] = history.peek()[way]
      if (kept === undefined || now.peek() !== null) return Promise.resolve(failed())
      const { id, edit, changes, before, after } = kept
      const last = told.peek()
      const outcome = last?.id === id && last.way === way ? last.outcome : null
      told.value = { ...kept, way, outcome }
      already.value = null
      // Without the yes, what somebody else changed is no ground. It is compared anew, as they may have put it back since.
      const grounds = [after, ...(outcome?.kind === 'overtaken' && !isAgreed ? [] : groundsOf(outcome))]
      const draw = (settings: ModelSettings): Writing | null =>
        goneSince(kept, settings) === undefined ? { changes, drawn: null, wanted: before, unanswered: [] } : null
      return alone({ kind: 'go', way, isUnheard: false }, (sessionSignal) => write(sessionSignal, partsOf(edit), grounds, draw), (written) => {
        const [, ...ahead] = history.peek()[way]
        const behind = history.peek()[way === 'back' ? 'again' : 'back']
        if (written.kind === 'saved') {
          unsaved.value = null
          const { saved } = written
          // Somebody else can have done it already, or its answer was lost. Then nothing turns it round, nor what lies beyond.
          history.value = historyFrom(way, ahead, saved?.changes?.length ? [{ ...saved, changes: saved.changes, id, edit }, ...behind] : [])
        }
        // Trying again would only be answered the same way.
        if (written.kind === 'refused' || written.kind === 'gone') history.value = historyFrom(way, [], behind)
        told.value = { ...kept, way, outcome: written, warnings: written.kind === 'saved' ? written.saved?.warnings ?? [] : [] }
      })
    },
    readFile: () => alone({ kind: 'read_file' }, (sessionSignal) => rereadWithFile(sessionSignal, () => true), () => {}),
    readAgain: () => alone({ kind: 'read_file' }, (sessionSignal) => rereadWithFile(sessionSignal, ({ running }) => !running), () => {}),
    async sendUndrawn<T, R>(send: (settings: ModelSettings) => Promise<UndrawnAnswer<T, R>>, seen: (settings: ModelSettings) => T | null = () => null) {
      const mine = session.signal
      while (!mine.aborted && now.peek() !== null) await running
      // It was given in a session that is over by now, and is sent in no other.
      if (mine.aborted) return failed()
      return alone<Done<T, R>>({ kind: 'account', isUnheard: false }, (sessionSignal) => untilDone(sessionSignal, send, seen), (done) => {
        if (done.kind !== 'done') return
        unsaved.value = null
        told.value = null
        history.value = NO_HISTORY
      })
    },
    dismissTold,
    dismissUnsaved() {
      unsaved.value = null
    },
    clear() {
      const ending = session
      session = new AbortController()
      now.value = null
      told.value = null
      history.value = NO_HISTORY
      already.value = null
      unsaved.value = null
      notTakenIn.value = null
      ending.abort()
    },
  }
}
