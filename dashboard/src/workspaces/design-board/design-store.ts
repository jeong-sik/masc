/** What the board knows of the design studio, read again whenever the studio says that something changed, and while it
 *  draws something that the board shows. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { err } from '../../lib/result'
import type { Card, Draft, Drawing, Pin, ProjectPage, Release, Round } from './design-answers'
import type { Acts, Line, Reply } from './design-line'

/** `whole` says that this is all there is, as far as the studio has told. `trouble` is why the latest reading failed
 *  while an earlier one still stands. */
export type Known<T> =
  | { readonly kind: 'unread' }
  | { readonly kind: 'known'; readonly value: T; readonly whole: boolean; readonly trouble?: string }
  | { readonly kind: 'failed'; readonly say: string }

/** What the latest reading says, once it has come to its end. What is shown can be older. */
export const latestIn = <T>(known: Known<T>): T | null =>
  known.kind === 'known' && known.whole && known.trouble === undefined ? known.value : null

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
  readonly project?: string
  readonly brief: string
  readonly owner: string
  readonly readers: readonly string[]
  /** By number, newest first. */
  readonly drafts: readonly Draft[]
  /** By number, newest first. */
  readonly rounds: readonly Round[]
  readonly pins: readonly Pin[]
  readonly releases: readonly Release[]
}

/** The latest round in which a person chose this draft. */
export const choiceOf = ({ rounds }: Pick<Design, 'rounds'>, draft: number): Round | undefined =>
  rounds.find(({ answer }) => answer?.answer === 'this' && answer.draft === draft)
export const isChosen = (design: Pick<Design, 'rounds'>, draft: number) => choiceOf(design, draft) !== undefined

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
    const failed = (trouble: string, discard = false) => {
      into.value = before.kind === 'known' && !discard
        ? { ...before, trouble }
        : { kind: 'failed', say: trouble }
    }
    if (!reply.ok) return failed(reply.error, reply.discardPrevious)
    const next = reply.value.next_offset
    if (next !== undefined && (!Number.isSafeInteger(next) || next <= (offset ?? 0))) {
      return failed('디자인 스튜디오의 다음 페이지 번호가 올바르지 않습니다.')
    }
    value = join(value, reply.value)
    offset = next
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

/** Nobody tells the board that a drawing is there. While one is made, it looks again after so many ms. */
export const LOOKS_AGAIN_MS = 3_000

function watched<T>(known: Signal<Known<T>>, read: Read, goesOn: (value: T) => boolean): Watched<T> {
  let next: ReturnType<typeof setTimeout> | undefined
  const one: Watched<T> = {
    known,
    watchers: 0,
    read: again(async holds => {
      clearTimeout(next)
      await read(holds)
      const now = known.peek()
      if (now.kind === 'known' && goesOn(now.value)) {
        next = setTimeout(() => { if (one.watchers > 0) void one.read.now() }, LOOKS_AGAIN_MS)
      }
    }),
  }
  return one
}

const isDrawing = ({ state }: Pick<Drawing, 'state'>): boolean => state === 'drawing'

export interface DesignStore {
  readonly front: ReadonlySignal<Known<Front>>
  design(name: string): ReadonlySignal<Known<Design>>
  /** One that no design belongs to has nothing in it. */
  project(name: string): ReadonlySignal<Known<ProjectPage>>
  /** Reads now, and again after every `refresh` until the returned function is called. */
  watchFront(): () => void
  watchDesign(name: string): () => void
  watchProject(name: string): () => void
  refresh(): void
  /** Reads a design now, whether somebody watches it or not. */
  readDesign(name: string): Promise<void>
  readProject(name: string): Promise<void>
  /** Shows what a person just did there, before the next reading says it too. */
  amend(name: string, change: (design: Design) => Design): void
  amendProject(name: string, change: (page: ProjectPage) => ProjectPage): void
  /** The same after a person put designs into a project, or took some out. */
  arranged(change: Acts['arrange']): void
}

export function openStore(line: Line): DesignStore {
  const front = signal<Known<Front>>({ kind: 'unread' })
  const frontRead = watched(front, holds => readPages(front, holds, offset => line.read('board', { offset }), (before, page) => ({
    waiting: added(before?.waiting, page.waiting, round => round.ask),
    cards: { ...before?.cards, ...page.cards },
    designs: added(before?.designs, page.designs, card => card.design),
  })), value => value.designs.some(({ last }) => isDrawing(last)))

  const designs = new Map<string, Watched<Design>>()
  function designOf(name: string): Watched<Design> {
    const had = designs.get(name)
    if (had !== undefined) return had
    const known = signal<Known<Design>>({ kind: 'unread' })
    const readPage = async (offset?: number) => {
      const page = await line.read('design', { design: name, offset })
      if (page.ok && page.value.design !== name) return err('요청한 디자인과 다른 기록을 받았습니다.')
      return page
    }
    const one = watched(known, holds => readPages(known, holds, readPage, (before, page) => ({
      design: page.design,
      project: page.project,
      brief: page.brief,
      owner: page.owner,
      readers: page.readers,
      drafts: added(before?.drafts, page.drafts, draft => draft.n),
      rounds: added(before?.rounds, page.rounds, round => round.round),
      pins: added(before?.pins, page.pins, pin => pin.id),
      releases: added(before?.releases, page.releases, release => release.version),
    })), ({ drafts }) => drafts.some(isDrawing))
    designs.set(name, one)
    return one
  }

  const projects = new Map<string, Watched<ProjectPage>>()
  function projectOf(name: string): Watched<ProjectPage> {
    const had = projects.get(name)
    if (had !== undefined) return had
    const known = signal<Known<ProjectPage>>({ kind: 'unread' })
    const readPage = async () => {
      const page = await line.read('project', { project: name })
      if (page.ok && page.value.project !== name) return err('요청한 프로젝트와 다른 기록을 받았습니다.')
      return page
    }
    // The studio tells it in one page.
    const one = watched(known,
      holds => readPages<ProjectPage & { readonly next_offset?: number }, ProjectPage>(known, holds, readPage, (_, page) => page),
      page => [...page.designs, ...page.foundations].some(isDrawing))
    projects.set(name, one)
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

  function amend<T>({ known, read }: Watched<T>, change: (value: T) => T): void {
    const had = known.peek()
    if (had.kind === 'known') known.value = { ...had, value: change(had.value) }
    read.outdate()
  }

  return {
    front,
    design: name => designOf(name).known,
    project: name => projectOf(name).known,
    watchFront: () => watch(frontRead),
    watchDesign: name => watch(designOf(name)),
    watchProject: name => watch(projectOf(name)),
    refresh() {
      for (const one of [frontRead, ...designs.values(), ...projects.values()]) if (one.watchers > 0) void one.read.now()
    },
    readDesign: name => designOf(name).read.now(),
    readProject: name => projectOf(name).read.now(),
    amend: (name, change) => amend(designOf(name), change),
    amendProject: (name, change) => amend(projectOf(name), change),
    arranged({ project, was = project, into, out }) {
      const moved = <T extends { readonly design: string; readonly project?: string }>(one: T): T => ({
        ...one,
        project: into.includes(one.design) ? project
          : one.project !== was ? one.project
          : out.includes(one.design) ? undefined : project,
      })
      const had = front.peek()
      if (had.kind === 'known') {
        const { cards, designs } = had.value
        front.value = { ...had, value: {
          ...had.value, designs: designs.map(moved),
          cards: Object.fromEntries(Object.entries(cards).map(([name, card]) => [name, moved(card)])),
        } }
      }
      frontRead.read.outdate()
      for (const one of designs.values()) amend<Design>(one, moved)
      // What the designs of a project share is for the studio to say, also of one that a design has left.
      for (const { known, read, watchers } of projects.values()) {
        known.value = { kind: 'unread' }
        read.outdate()
        if (watchers > 0) void read.now()
      }
    },
  }
}

export const isClosed = (round: Round) => round.answer !== null || round.withdrawn !== null

/** One question as the readings have it. A question that was closed never opens again, so a reading that says so wins. */
export function roundOf(store: DesignStore, design: string, number: number): Round | undefined {
  const front = store.front.value
  const history = store.design(design).value
  const waiting = front.kind === 'known'
    ? front.value.waiting.find(round => round.design === design && round.round === number) : undefined
  const kept = history.kind === 'known' ? history.value.rounds.find(round => round.round === number) : undefined
  return kept !== undefined && (waiting === undefined || isClosed(kept)) ? kept : waiting
}
