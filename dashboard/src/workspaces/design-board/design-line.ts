/** Asks the design studio's worker, one thing at a time. */

import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { WireParseError } from '../../lib/wire-schema'
import { readers, type Piece, type Results } from './design-answers'

/** What can be read, by the worker's name for it. */
export interface Readings {
  readonly board: { readonly offset?: number }
  readonly design: { readonly design: string; readonly offset?: number }
  readonly picture: { readonly sha: string; readonly from?: number }
}

/** What was read, or what to tell the person about why it was not. */
export type Reply<T> = Result<T, string>

/** Sends one action. `null` when this session may not ask any more. */
export type Post = (action: Readonly<Record<string, unknown>>) => Promise<Result<unknown, ApiError> | null>

function replyOf<T>(answer: Result<unknown, ApiError> | null, read: (raw: unknown) => T): Reply<T> {
  if (answer === null) return err('이 계정으로는 디자인 스튜디오를 쓸 수 없습니다.')
  if (!answer.ok) return err('디자인 스튜디오와 이어지지 않았습니다.')
  const { value } = answer
  const unread = err('디자인 스튜디오의 답을 읽지 못했습니다.')
  if (!isRecord(value)) return unread
  switch (value.status) {
    case 'confirmed':
      try {
        return ok(read(value.result))
      } catch (error) {
        if (!(error instanceof WireParseError)) throw error
        console.error('[design-board] An answer of the design studio does not fit:', error.message)
        return unread
      }
    case 'failed_before_effect':
      return err(isRecord(value.result) && typeof value.result.message === 'string'
        ? `디자인 스튜디오가 거절했습니다. ${value.result.message}`
        : '디자인 스튜디오가 거절했습니다.')
    default:
      return unread
  }
}

/** A piece of a kept file that somebody wants, and who takes the answer. */
export interface Wanted {
  readonly sha: string
  readonly from: number
  readonly take: (reply: Reply<Piece>) => void
}

export interface Line {
  read<K extends keyof Readings>(kind: K, fields: Readings[K]): Promise<Reply<Results[K]>>
  /** `next` says which piece to fetch whenever nobody waits for anything else. */
  fetchBetween(next: () => Wanted | undefined): void
  /** Something is wanted again. */
  wake(): void
}

/**
 * The worker answers one call at a time. A call sent beside another waits at the server, where nothing can go before it
 * any more: a question that is opened would wait for every picture that was asked for earlier. So one call is out at a
 * time, and the pieces of pictures go last.
 */
export function openLine(post: Post): Line {
  const waiting: (() => Promise<void>)[] = []
  let wanted: () => Wanted | undefined = () => undefined
  let busy = false

  const send = async <K extends keyof Results>(kind: K, fields: Readings[K]) =>
    replyOf(await post({ kind, ...fields }), readers[kind])
  function next(): (() => Promise<void>) | undefined {
    const reading = waiting.shift()
    if (reading !== undefined) return reading
    const piece = wanted()
    return piece && (async () => piece.take(await send('picture', { sha: piece.sha, from: piece.from })))
  }
  async function run() {
    if (busy) return
    busy = true
    try {
      for (let call = next(); call !== undefined; call = next()) await call()
    } finally {
      busy = false
    }
  }
  return {
    read: (kind, fields) => new Promise((resolve, reject) => {
      waiting.push(() => send(kind, fields).then(resolve, reject))
      void run()
    }),
    fetchBetween: (source) => { wanted = source },
    wake: () => { void run() },
  }
}
