/** Asks the design studio's worker: one question at a time, and pieces of pictures beside it. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { accessLost, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { WireParseError } from '../../lib/wire-schema'
import { readers, type ElementSources, type Facet, type Results, type Word } from './design-answers'
import type { forStudio } from './design-by-hand-changes'
import type { FlowBody, FlowEntry } from './design-flow'

export interface MixAmendEntry {
  readonly name: string
  readonly value: string
}

export interface MixFields {
  readonly design: string
  readonly base_draft: number
  readonly base_render: string
  readonly donor_design?: string
  readonly donor_draft?: number
  readonly donor_render?: string
  readonly facets?: readonly Facet[]
  readonly amend?: readonly MixAmendEntry[]
  readonly note?: string
}

interface HandFields {
  readonly design: string
  readonly draft: number
  readonly changes: ReturnType<typeof forStudio>
}

interface ComparisonSide {
  readonly draft: number
  readonly render: string
}

/** What can be read, by the worker's name for it. */
export interface Readings {
  readonly flows: { readonly design: string; readonly draft: number; readonly before?: number }
  readonly flow: { readonly design: string; readonly draft: number } & FlowEntry
  readonly board: { readonly offset?: number }
  readonly project: { readonly project: string }
  readonly design: { readonly design: string; readonly offset?: number }
  readonly release_files: { readonly design: string; readonly tar: string }
  /** The files of a draft for a site or an app. Nothing goes out, and there are none yet while the studio packs them. */
  readonly code: { readonly design: string; readonly draft: number }
  /** Also a tar of such files, or `most` bytes of it. */
  readonly pictures: { readonly of: readonly { readonly sha: string; readonly from: number; readonly most?: number }[] }
  readonly page: { readonly design: string; readonly draft: number; readonly from?: number }
  /** All that was measured in a picture of a draft. */
  readonly elements: { readonly design: string; readonly draft: number; readonly frame: string; readonly picture: string }
  readonly element_sources: { readonly design: string; readonly draft: number; readonly mark: string }
  readonly compare: { readonly design: string; readonly frame: string; readonly before: ComparisonSide; readonly after: ComparisonSide }
  readonly foundation: { readonly design: string; readonly draft: number; readonly render: string }
  readonly mix_preview: MixFields
  /** A page as it is with these changes. None of it is kept. */
  readonly hand_preview: HandFields & { readonly frame: string }
  readonly check_case: {
    readonly design: string
    readonly frame: string
    readonly side: ComparisonSide
    readonly case: { readonly state: string } | { readonly stress: string }
  }
}

/** What a person can do there. */
export interface Acts {
  readonly save_flow: { readonly previous: number; readonly flow: FlowBody }
  readonly pin: { readonly design: string } & Word
  readonly unpin: { readonly design: string; readonly id: number }
  readonly implementation: { readonly design: string; readonly draft: number; readonly previous?: string; readonly url: string }
  readonly unlink_implementation: { readonly design: string; readonly draft: number; readonly previous: string }
  readonly set_element_sources: Readings['elements'] & {
    readonly mark: string; readonly revision: number; readonly next: ElementSources
  }
  /** Lets a Keeper read and change a design, or no longer. */
  readonly reader: { readonly design: string; readonly keeper: string; readonly enabled: boolean }
  /** Lets a Keeper read and change every design that the project has by now. */
  readonly let_in: { readonly project: string; readonly keeper: string }
  /** Puts these designs into a project and takes those out, all of them or none. Under another name than it `was`, the
   *  project keeps the designs that it has. */
  readonly arrange: { readonly project: string; readonly was?: string; readonly into: readonly string[]; readonly out: readonly string[] }
  readonly mix_apply: MixFields
  /** Makes a new draft with these changes. */
  readonly hand_apply: HandFields & { readonly note: string }
}

/** What was read, or what to tell the person about why it was not. */
export type Reply<T> = Result<T, string> & { readonly discardPrevious?: boolean }

/** What became of an act. After `lost` it may be done or not, and the next reading of the design says which. */
export type Became<T> =
  | { readonly kind: 'done'; readonly value: T }
  | { readonly kind: 'refused'; readonly say: string; readonly discardPrevious?: boolean }
  /** `isLate`: no answer came in time, and a shorter one still may. */
  | { readonly kind: 'lost'; readonly say: string; readonly isLate: boolean; readonly discardPrevious?: boolean }

/** Sends one action. `null` when this session may not ask any more. */
export type Post = (action: Readonly<Record<string, unknown>>) => Promise<Result<unknown, ApiError> | null>

const refused = (more = '') => ({ kind: 'refused', say: `디자인 스튜디오가 거절했습니다.${more}` }) as const
const lost = (say: string, isLate = false) => ({ kind: 'lost', say, isLate }) as const

function becameOf<T>(answer: Result<unknown, ApiError> | null, read: (raw: unknown) => T): Became<T> {
  // Losing the session invalidates a reading. An act sent before the
  // session changed may still have taken effect, so keep its outcome lost.
  if (answer === null) {
    return { ...lost('이 계정으로는 디자인 스튜디오를 쓸 수 없습니다.'), discardPrevious: true }
  }
  if (!answer.ok) {
    const { kind, status } = answer.error
    if (kind === 'epoch_stale') {
      return { ...lost('이 계정으로는 디자인 스튜디오를 쓸 수 없습니다.'), discardPrevious: true }
    }
    if (status === 401 || status === 403 || status === 404) {
      return { ...refused(), discardPrevious: true }
    }
    if (accessLost(answer.error)) {
      return { ...lost('이 계정으로는 디자인 스튜디오를 쓸 수 없습니다.'), discardPrevious: true }
    }
    return kind === 'validation' ? refused() : lost('디자인 스튜디오와 이어지지 않았습니다.', kind === 'timeout' || kind === 'network')
  }
  const { value } = answer
  const unread = lost('디자인 스튜디오의 답을 읽지 못했습니다.')
  if (!isRecord(value)) return unread
  switch (value.status) {
    case 'confirmed':
      try {
        return { kind: 'done', value: read(value.result) }
      } catch (error) {
        if (!(error instanceof WireParseError)) throw error
        console.error('[design-board] An answer of the design studio does not fit:', error.message)
        return unread
      }
    case 'failed_before_effect': {
      const result = isRecord(value.result) ? value.result : undefined
      const message = typeof result?.message === 'string' ? result.message : undefined
      // What the studio could not do is no refusal, and its message says what that was.
      if (result?.code === 'unavailable' && message !== undefined) return { kind: 'refused', say: message }
      const refusal = refused(message === undefined ? '' : ` ${message}`)
      return result?.code === 'missing' ? { ...refusal, discardPrevious: true } : refusal
    }
    default:
      return unread
  }
}

/** One call without an answer must not hold up all the others. It is not taken back: the studio may still do it. */
function inTime<T>(answer: Promise<Became<T>>): Promise<Became<T>> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => resolve(lost('디자인 스튜디오가 답하지 않습니다.', true)), DEFAULT_POST_TIMEOUT_MS)
    void answer.then(resolve, reject).finally(() => clearTimeout(timer))
  })
}

const replyOf = <T>(became: Became<T>): Reply<T> =>
  became.kind === 'done' ? ok(became.value)
    : became.discardPrevious ? { ok: false, error: became.say, discardPrevious: true }
    : err(became.say)

/** Brings kept files that somebody wants. What it asks goes beside the questions, which wait for each other. */
export type Errand = (ask: <K extends keyof Readings>(kind: K, fields: Readings[K]) => Promise<Became<Results[K]>>) => Promise<void>

export interface Line {
  read<K extends keyof Readings>(kind: K, fields: Readings[K]): Promise<Reply<Results[K]>>
  /** Leave superseded read calls out of the worker queue. */
  readIfCurrent<K extends keyof Readings>(kind: K, fields: Readings[K], current: () => boolean): Promise<Reply<Results[K]> | null>
  /** For a reading that takes the studio long. It goes beside the others, so that none of them waits for it. */
  readBeside<K extends keyof Readings>(kind: K, fields: Readings[K]): Promise<Reply<Results[K]>>
  /** What a person does goes before everything that is only read. */
  act<K extends keyof Acts>(kind: K, fields: Acts[K]): Promise<Became<Results[K]>>
  /** Check when the act reaches the front of the queue. A null result means it was never sent. */
  actIfCurrent<K extends keyof Acts>(kind: K, fields: Acts[K], current: () => boolean): Promise<Became<Results[K]> | null>
  /** `next` gives an errand whenever there is room for one more, and names no file in it that another one is out for. */
  fetchBeside(next: () => Errand | undefined): void
  /** Something is wanted again. */
  wake(): void
}

/**
 * So many errands are out at once. Each of them takes the worker some thousandths of a second and the way there and back
 * up to a quarter of one, so one after the other they would spend their time on the way. A browser has six connections to a
 * server that speaks HTTP/1.1. The stream of changes has one, a question must find another, and the rest of the dashboard
 * asks for things too.
 */
const ERRANDS_AT_ONCE = 3

/**
 * What a person asks and does goes out one call at a time, since a call that is sent waits at the server, where nothing
 * can go before it any more: a word that is left would wait for all that was only to be read. The errands go beside that.
 * They are few at once and soon answered, so a question waits for those alone that are out already.
 */
export function openLine(post: Post): Line {
  type Call = () => Promise<void>
  const acts: Call[] = []
  const readings: Call[] = []
  let next: () => Errand | undefined = () => undefined
  let busy = false
  let errands = 0

  const send = <K extends keyof Results>(kind: K, fields: object) =>
    inTime(post({ kind, ...fields }).then(answer => becameOf(answer, readers[kind])))
  async function run() {
    if (busy) return
    busy = true
    try {
      for (let call = acts.shift() ?? readings.shift(); call !== undefined; call = acts.shift() ?? readings.shift()) await call()
    } finally {
      busy = false
    }
  }
  async function sendOut(errand: Errand) {
    errands += 1
    try {
      await errand(send)
    } finally {
      errands -= 1
      fill()
    }
  }
  function fill() {
    while (errands < ERRANDS_AT_ONCE) {
      const errand = next()
      if (errand === undefined) return
      void sendOut(errand)
    }
  }
  const queued = <T>(row: Call[], call: () => Promise<T>) => new Promise<T>((resolve, reject) => {
    row.push(() => call().then(resolve, reject))
    void run()
  })
  return {
    read: (kind, fields) => queued(readings, async () => replyOf(await send(kind, fields))),
    readIfCurrent: (kind, fields, current) => queued(readings, async () => current() ? replyOf(await send(kind, fields)) : null),
    readBeside: async (kind, fields) => replyOf(await send(kind, fields)),
    act: (kind, fields) => queued(acts, () => send(kind, fields)),
    actIfCurrent: (kind, fields, current) => queued(acts, async () => current() ? send(kind, fields) : null),
    fetchBeside: (source) => { next = source },
    wake: fill,
  }
}
