/** What the board knows of the design studio, read again whenever the studio says that something changed. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import type { Card, Draft, Pin, Release, Round, Since } from './design-answers'
import type { Line, Reply } from './design-line'

/** `whole` says that this is all there is, as far as the studio has told. `trouble` is why the latest reading failed
 *  while an earlier one still stands. */
export type Known<T> =
  | { readonly kind: 'unread' }
  | { readonly kind: 'known'; readonly value: T; readonly whole: boolean; readonly trouble?: string }
  | { readonly kind: 'failed'; readonly say: string }

/** Why the latest reading failed. */
export const troubleIn = (known: Known<unknown>): string | undefined =>
  known.kind === 'failed' ? known.say : known.kind === 'known' ? known.trouble : undefined

export interface Front {
  readonly waiting: readonly Round[]
  readonly cards: Readonly<Record<string, Card>>
  readonly designs: readonly Card[]
}

export interface Design {
  readonly design: string
  readonly brief: string
  readonly owner: string
  readonly readers: readonly string[]
  /** By number, newest first. */
  readonly drafts: readonly Draft[]
  readonly rounds: readonly Round[]
  readonly pins: readonly Pin[]
  readonly releases: readonly Release[]
}

/** Reads all pages of one answer. A first reading shows each page as it comes. A later one replaces the old at its end,
 *  unless somebody changed it meanwhile. */
async function readPages<Page extends { readonly next_offset?: number }, T>(
  into: Signal<Known<T>>, holds: () => boolean, read: (offset?: number) => Promise<Reply<Page>>,
  join: (before: T | undefined, page: Page) => T,
): Promise<void> {
  // Whoever asks for another try sees that it is under way.
  if (into.peek().kind === 'failed') into.value = { kind: 'unread' }
  const first = into.peek().kind !== 'known'
  let value: T | undefined
  let offset: number | undefined
  do {
    const reply = await read(offset)
    const before = into.peek()
    if (!reply.ok) {
      into.value = before.kind === 'known' ? { ...before, trouble: reply.error } : { kind: 'failed', say: reply.error }
      return
    }
    value = join(value, reply.value)
    const from = offset ?? 0
    offset = reply.value.next_offset !== undefined && reply.value.next_offset > from ? reply.value.next_offset : undefined
    if (first || (offset === undefined && holds())) into.value = { kind: 'known', value, whole: offset === undefined }
  } while (offset !== undefined)
}

type Read = (holds: () => boolean) => Promise<void>

interface Reading {
  now(): Promise<void>
  /** Something was changed that the reading under way may not know of. It is not shown, and it reads once more. */
  outdate(): void
}

/** Reads once more when it was asked again meanwhile: the reading under way may be older than what it was asked for.
 *  It begins a moment after it was asked for: a screen and the board around it ask in one go, and that is one reading. */
function again(read: Read): Reading {
  let under: Promise<void> | undefined
  let more = false
  let outdated = false
  const run = async () => {
    await Promise.resolve()
    try {
      do { more = outdated = false; await read(() => !outdated) } while (more)
    } finally {
      under = undefined
    }
  }
  return {
    now() {
      if (under !== undefined) more = true
      else under = run()
      return under
    },
    outdate() { more = outdated = true },
  }
}

function added<T, K>(before: readonly T[] | undefined, more: readonly T[], key: (item: T) => K): readonly T[] {
  if (before === undefined) return more
  const had = new Set(before.map(key))
  return [...before, ...more.filter(item => !had.has(key(item)))]
}

interface Watched<T> { readonly known: Signal<Known<T>>; readonly read: Reading; watchers: number }

function watched<T>(known: Signal<Known<T>>, read: Read): Watched<T> {
  return { known, read: again(read), watchers: 0 }
}

export interface DesignStore {
  readonly front: ReadonlySignal<Known<Front>>
  design(name: string): ReadonlySignal<Known<Design>>
  /** Reads now, and again after every `refresh` until the returned function is called. */
  watchFront(): () => void
  watchDesign(name: string): () => void
  refresh(): void
  /** Reads a design now, whether somebody watches it or not. */
  readDesign(name: string): Promise<void>
  /** Shows what a person just did there, before the next reading says it too. */
  amend(name: string, change: (design: Design) => Design): void
  /** Where a draft looks otherwise than the one that it was made from. */
  since(name: string, draft: number): ReadonlySignal<Known<Since>>
  /** Reads that, once: a draft never changes. */
  compare(name: string, draft: number): Promise<void>
}

export function openStore(line: Line): DesignStore {
  const front = signal<Known<Front>>({ kind: 'unread' })
  const frontRead = watched(front, holds => readPages(front, holds, offset => line.read('board', { offset }), (before, page) => ({
    waiting: added(before?.waiting, page.waiting, round => round.ask),
    cards: { ...before?.cards, ...page.cards },
    designs: added(before?.designs, page.designs, card => card.design),
  })))

  const designs = new Map<string, Watched<Design>>()
  function designOf(name: string): Watched<Design> {
    const had = designs.get(name)
    if (had !== undefined) return had
    const known = signal<Known<Design>>({ kind: 'unread' })
    const one = watched(known, holds => readPages(known, holds, offset => line.read('design', { design: name, offset }), (before, page) => ({
      design: page.design,
      brief: page.brief,
      owner: page.owner,
      readers: page.readers,
      drafts: added(before?.drafts, page.drafts, draft => draft.n),
      rounds: added(before?.rounds, page.rounds, round => round.round),
      pins: added(before?.pins, page.pins, pin => pin.id),
      releases: added(before?.releases, page.releases, release => release.version),
    })))
    designs.set(name, one)
    return one
  }

  const compared = new Map<string, { readonly known: Signal<Known<Since>>; under?: Promise<void> | undefined }>()
  function comparisonOf(name: string, draft: number) {
    const key = `${name}/${draft}`
    const one = compared.get(key) ?? { known: signal<Known<Since>>({ kind: 'unread' }) }
    compared.set(key, one)
    return one
  }

  function watch<T>(one: Watched<T>): () => void {
    const had = one.known.peek()
    // While nobody watched, nothing was read again.
    if (one.watchers === 0 && had.kind === 'known') one.known.value = { ...had, whole: false }
    one.watchers += 1
    void one.read.now()
    return () => { one.watchers -= 1 }
  }

  return {
    front,
    design: name => designOf(name).known,
    watchFront: () => watch(frontRead),
    watchDesign: name => watch(designOf(name)),
    refresh() {
      if (frontRead.watchers > 0) void frontRead.read.now()
      for (const one of designs.values()) if (one.watchers > 0) void one.read.now()
    },
    readDesign: name => designOf(name).read.now(),
    amend(name, change) {
      const { known, read } = designOf(name)
      const had = known.peek()
      if (had.kind === 'known') known.value = { ...had, value: change(had.value) }
      read.outdate()
    },
    since: (name, draft) => comparisonOf(name, draft).known,
    compare(name, draft) {
      const one = comparisonOf(name, draft)
      if (one.known.peek().kind === 'known') return Promise.resolve()
      one.under ??= (async () => {
        one.known.value = { kind: 'unread' }
        const reply = await line.read('since', { design: name, draft })
        one.known.value = reply.ok ? { kind: 'known', value: reply.value, whole: true } : { kind: 'failed', say: reply.error }
      })().finally(() => { one.under = undefined })
      return one.under
    },
  }
}

const closed = (round: Round) => round.answer !== null || round.withdrawn !== null

/** One question as the readings have it. A question that was closed never opens again, so a reading that says so wins. */
export function roundOf(store: DesignStore, design: string, number: number): Round | undefined {
  const front = store.front.value
  const history = store.design(design).value
  const waiting = front.kind === 'known'
    ? front.value.waiting.find(round => round.design === design && round.round === number) : undefined
  const kept = history.kind === 'known' ? history.value.rounds.find(round => round.round === number) : undefined
  return kept !== undefined && (waiting === undefined || closed(kept)) ? kept : waiting
}
