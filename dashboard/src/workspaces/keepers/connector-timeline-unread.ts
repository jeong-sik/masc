import { isRecord } from '../../lib/type-guards'
import { calendarDay, type TimelineFilters, type TimelineOutcome } from './connector-timeline-model'
import { decisionStates } from './connector-decision-model'
import { isChannel, providers, receiptActions, receiptFlow, receiptPrecedes, stateOutcome, type Receipt } from './external-activity'

/** One or more records a folded line counts together. */
export interface Tallied {
  readonly keeper: string | null
  readonly connection: { readonly providerId: string; readonly providerLabel: string }
  readonly operation: string
  readonly outcome: TimelineOutcome
  readonly count: number
}

/** Receipts of one kind the server counted and this screen has not read. */
export interface ReceiptCount extends Tallied {
  /** When their five minutes began, in Unix seconds. */
  readonly at: number
  readonly service: Receipt['service']
  readonly kind: Receipt['kind']
  readonly state: Receipt['state']
}

/** Records before `until`, in Unix seconds, may be missing from the list. With
 *  a `from`, the ones before that are another gap's, or are all there. */
export interface Gap {
  readonly kind: 'tool' | 'receipt' | 'decision'
  readonly from?: number
  readonly until: number
  readonly keeper?: string
  /** The services the records can belong to. Without it, any service. */
  readonly services?: ReadonlySet<string>
}

/** A stretch of the clock, in Unix seconds: `from` inclusive, `until` exclusive. */
export interface Stretch {
  readonly from: number
  readonly until: number
}

/** The receipts read for one opened stretch. */
export interface StretchRead {
  readonly entries: readonly Receipt[]
  /** Null once the whole stretch is read, undefined before its first page. */
  readonly next?: string | null
  readonly pending: boolean
  readonly failed: boolean
}

export interface UnreadReceipts {
  readonly counts: readonly ReceiptCount[]
  /** Receipts at or after this are read or counted. */
  readonly countedFrom: number
  /** Receipts at or after this are read. */
  readonly readFrom: number
  readonly stretches: ReadonlyMap<string, StretchRead>
  /** Absent while there is no older receipt to read, or no page yet. Without
   *  webhooks it reads past any number of them to the messages. */
  readonly read?: (stretch: Stretch, channelsOnly: boolean) => void
}

export interface Unread {
  readonly receipts?: UnreadReceipts
  readonly gaps: readonly Gap[]
  /** When the last of the newest pages ends, in Unix seconds. A list that none
   *  of their records is for is read on from here. */
  readonly newestEnd?: number
}

export const stretchKey = ({ from, until }: Stretch, channelsOnly: boolean) => `${channelsOnly ? 'channels' : 'all'}:${from}-${until}`

/** What is read of a stretch. All of its receipts include its messages. */
export function stretchRead(stretches: UnreadReceipts['stretches'], stretch: Stretch, channelsOnly: boolean) {
  const all = stretches.get(stretchKey(stretch, false))
  return channelsOnly && all?.next !== null ? stretches.get(stretchKey(stretch, true)) : all
}

/** Records of the same instant can stand on both sides of a page's end. A read
 *  behind a page starts this much later, in seconds, and keeps each one once. */
export const SAME_INSTANT = 0.001

// Every window on the list is made of whole steps, whatever its time zone.
export const COUNT_STEP_SECONDS = 300
export const countStep = (seconds: number) => Math.floor(seconds / COUNT_STEP_SECONDS) * COUNT_STEP_SECONDS

function invalid(): never { throw new Error('수발신 건수의 형식이 올바르지 않습니다.') }

const named = <T extends object>(names: T, value: unknown): value is Extract<keyof T, string> =>
  typeof value === 'string' && Object.hasOwn(names, value)

export function decodeReceiptCounts(raw: unknown, { from, until }: Stretch): ReceiptCount[] {
  if (!isRecord(raw) || raw.schema !== 'masc.external_activity.counts.v1' || raw.step !== COUNT_STEP_SECONDS
    || raw.from !== from || !Array.isArray(raw.counts)) return invalid()
  return raw.counts.map((value: unknown) => {
    if (!isRecord(value)) return invalid()
    const { at, keeper, service, kind, state, count } = value
    if (typeof at !== 'number' || at !== countStep(at) || at < from || at >= until
      || (keeper !== null && typeof keeper !== 'string') || !named(providers, service) || !named(receiptActions, kind)
      || !named(stateOutcome, state) || typeof count !== 'number' || !Number.isSafeInteger(count) || count < 1) return invalid()
    return {
      at, keeper, service, kind, state, count, operation: receiptActions[kind], outcome: stateOutcome[state],
      connection: { providerId: service, providerLabel: providers[service] },
    }
  })
}

const sameKind = (at: number, { keeper, service, kind, state }: Pick<ReceiptCount, 'keeper' | 'service' | 'kind' | 'state'>) =>
  JSON.stringify([countStep(at), keeper, service, kind, state])

/** The counts left once the receipts already on the list are taken out. The
 *  server counted everything older than `tail`. */
export function withoutRead(counts: readonly ReceiptCount[], tail: Receipt, read: readonly Receipt[]): ReceiptCount[] {
  const seen = new Map<string, number>()
  for (const receipt of read) {
    if (!receiptPrecedes(tail, receipt)) continue
    const key = sameKind(receipt.ts, receipt)
    seen.set(key, (seen.get(key) ?? 0) + 1)
  }
  return counts.flatMap(counted => {
    const count = counted.count - (seen.get(sameKind(counted.at, counted)) ?? 0)
    return count > 0 ? [{ ...counted, count }] : []
  })
}

/** A count has no text, no place and no exact time, and a message that was sent
 *  can still have lost its files. These choices cannot be applied to it. */
export const canCount = ({ query, scopes, period, outcome }: TimelineFilters) =>
  !query && !scopes?.length && !period && !outcome

const unpicked = (picked: readonly string[] | undefined, value: string | null) =>
  !!picked?.length && (value === null || !picked.includes(value))

export function countMatches(count: ReceiptCount, filters: TimelineFilters) {
  const at = new Date(count.at * 1000)
  const day = calendarDay(at)
  return !(filters.messagesOnly && !isChannel(count.service))
    && !unpicked(filters.keepers, count.keeper) && !unpicked(filters.services, count.service)
    && (!filters.flow || filters.flow === receiptFlow(count.state))
    && (!filters.tool || filters.tool === 'receipt:' + count.kind)
    && (!filters.from || day >= filters.from) && (!filters.to || day <= filters.to)
    && (filters.hour === undefined || filters.hour === at.getHours())
}

export const receiptOutcomes: ReadonlySet<string> = new Set(Object.values(stateOutcome))

/** Whether these choices can show a record of this kind at all. */
export function canShow(kind: Gap['kind'], { flow, messagesOnly, tool, outcome }: TimelineFilters) {
  if (messagesOnly && kind !== 'receipt') return false
  const receiptTool = tool?.startsWith('receipt:')
  const decided = !!outcome && Object.hasOwn(decisionStates, outcome)
  switch (kind) {
    case 'receipt': return (!flow || flow === 'in' || flow === 'out') && (!tool || receiptTool === true)
      && (!outcome || receiptOutcomes.has(outcome))
    case 'tool': return (!flow || flow === 'tool') && !receiptTool && !decided
    case 'decision': return (!flow || flow === 'decision') && !receiptTool && (!outcome || decided)
  }
}

/** Whether these choices can show a webhook. A stretch of messages can be read
 *  without the webhooks around it. */
export const channelsOnly = ({ messagesOnly, services, tool }: TimelineFilters) => messagesOnly === true
  || (!!services?.length && !services.includes('webhook')) || (!!tool?.startsWith('receipt:') && !tool.startsWith('receipt:webhook_'))

/** The gaps that can hide a record these choices would show. */
export const gapsFor = (gaps: readonly Gap[], filters: TimelineFilters) => gaps.filter(gap =>
  canShow(gap.kind, filters) && !(gap.keeper !== undefined && unpicked(filters.keepers, gap.keeper))
    && (!filters.services?.length || !gap.services || filters.services.some(id => gap.services!.has(id))))
