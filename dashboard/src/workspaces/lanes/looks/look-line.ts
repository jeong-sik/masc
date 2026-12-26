/** The line above a look: one sentence that says what this screen shows and could not read. Its title says why. */

import type { Observed } from '../../../core/resource-cache'
import type { FlowRead } from '../lanes-flows-view'
import type { PatchbaySnapshot } from '../../../patchbay/patchbay-model'
import { momentOf } from './look-parts'

export interface Trouble {
  /** In the words of the screen. */
  readonly name: string
  readonly why: string
  /** Unix seconds since when only an older answer is there. Null when there is none, and when nobody knows since when. */
  readonly since: number | null
}

export function sourceTrouble(name: string, read: Observed<unknown>, until: number | null): readonly Trouble[] {
  switch (read.kind) {
    case 'loading': return []
    case 'value': return read.refreshError === undefined ? [] : [{ name, why: read.refreshError.message, since: until }]
    case 'failed': return [{ name, why: read.error.message, since: null }]
    case 'absent':
    case 'unreported': return [{ name, why: read.reason ?? '', since: null }]
  }
}

export function flowTrouble(read: FlowRead, until: number | null): readonly Trouble[] {
  switch (read.kind) {
    case 'loading': return []
    case 'failed': return [{ name: '흐름', why: read.message, since: null }]
    case 'value': return read.refreshError === null ? [] : [{ name: '흐름', why: read.refreshError, since: until }]
  }
}

/** What the server could not read for its own answer. `queues` says why no Keeper's queue was read, and is null when they were. */
export function answerTroubles(patches: PatchbaySnapshot | null, queues: string | null): readonly Trouble[] {
  const names = patches?.passageUnreadQueues ?? []
  const [only] = names
  const lines = patches?.passageUnreadableLines ?? 0
  return [
    ...(patches === null || patches.passageReadError === null ? [] : [{ name: '전달 기록', why: patches.passageReadError, since: null }]),
    ...(lines === 0 ? [] : [{ name: `전달 기록 ${lines.toLocaleString('ko-KR')}줄`, why: '', since: null }]),
    ...(queues !== null ? [{ name: 'Keeper 큐', why: queues, since: null }]
      : only === undefined ? []
        : names.length === 1 ? [{ name: `${only}의 큐`, why: '', since: null }]
          : [{ name: `Keeper ${names.length}명의 큐`, why: names.join(', '), since: null }]),
  ]
}

const HANGUL_FIRST = 0xac00
const HANGUL_LAST = 0xd7a3
const FINALS = 28

/** 을 after a final consonant, 를 after a vowel. */
function objectOf(name: string): string {
  const code = name.codePointAt(name.length - 1) ?? 0
  const closed = code >= HANGUL_FIRST && code <= HANGUL_LAST && (code - HANGUL_FIRST) % FINALS !== 0
  return `${name}${closed ? '을' : '를'}`
}

/** `cutAt` is when the live connection ended: null when it did not, and `unknown` when that was before this screen. */
export function lineOf(cutAt: number | 'unknown' | null, troubles: readonly Trouble[], now: number): { readonly text: string; readonly title: string } | null {
  const title = troubles.flatMap(({ name, why }) => (why === '' ? [] : [`${name}: ${why}`])).join('\n')
  // Everything stands still then. What else could not be read is a part of that.
  if (cutAt !== null) return { text: `실시간 연결이 ${cutAt === 'unknown' ? '' : `${momentOf(cutAt, now)}에 `}끊겼습니다.`, title }
  if (troubles.length === 0) return null
  const since = troubles.map((trouble) => trouble.since)
  const known = since.filter((at) => at !== null)
  const from = known.length === since.length ? `${momentOf(Math.min(...known), now)}부터 ` : ''
  return { text: `${from}${objectOf(troubles.map(({ name }) => name).join(', '))} 읽지 못했습니다.`, title }
}
