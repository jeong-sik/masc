import { turnNumber } from '../../lib/turn-ref'
import type { TimeWindow } from './connector-timeline-windows'
import { newestFirst, type TimelineCall, type TimelineReceipt, type TimelineRow } from './connector-timeline-model'

// One Keeper turn often calls the same connectors several times within a few
// seconds; a schedule then repeats the same turn every few minutes. On
// 2026-12-19 the connector calls of that day came from about a quarter as
// many turns, and over a third of them repeated the call the same Keeper had
// made in its previous turn. A turn is the unit the operator reads.

type Calls = [TimelineCall, ...TimelineCall[]]

export interface TurnGroup {
  readonly kind: 'turn'
  readonly id: string
  readonly keeper: string
  readonly turn: number
  /** The turn's calls this list shows, in its order: a turn can have more. */
  readonly rows: Readonly<Calls>
}

export type ChatReceiptRow = TimelineReceipt & {
  readonly receipt: Exclude<TimelineReceipt['receipt'], { readonly service: 'webhook' }>
}

export interface ChatGroup {
  readonly kind: 'chat'
  readonly id: string
  readonly scope: 'conversation' | 'thread'
  readonly rows: [ChatReceiptRow, ...ChatReceiptRow[]]
}

type DecisionRow = Extract<TimelineRow, { flow: 'decision' }>
export interface ApprovalGroup {
  readonly kind: 'approvals'
  readonly id: string
  readonly rows: [DecisionRow, ...DecisionRow[]]
}

type WebhookRow = TimelineReceipt & {
  readonly receipt: Extract<TimelineReceipt['receipt'], { kind: 'webhook_in' }>
}

export interface WebhookGroup {
  readonly kind: 'webhooks'
  readonly id: string
  readonly rows: [WebhookRow, ...WebhookRow[]]
}

export type StreamGroup = TurnGroup | ChatGroup | ApprovalGroup | WebhookGroup
export type StreamItem = { readonly kind: 'row'; readonly row: TimelineRow } | StreamGroup

export function streamItemId(item: StreamItem) {
  return item.kind === 'row' ? item.row.id : item.id
}

export function leadingRow(item: StreamItem) {
  return item.kind === 'row' ? item.row : item.rows[0]
}

// A live receipt can become the first row of an existing conversation.
// Paging can turn a single row into a group. In both cases the selected
// row still belongs to exactly one displayed item.
export function itemForRow(items: readonly StreamItem[], id: string) {
  return items.findIndex(item => item.kind === 'row'
    ? item.row.id === id
    : item.rows.some(row => row.id === id))
}

const conversationKey = (row: TimelineReceipt) => 'chat:' + row.id

// A turn can contain an already expanded call. An adjacent conversation
// can contain several previously open runs. A named thread has its own ID.
export function expansionKeys(group: StreamGroup | TimeWindow): string[] {
  // A line being read stays in sight when its stretch folds around it.
  if (group.kind === 'window') return [group.id, ...group.rows.map(row => row.id),
    ...group.items.flatMap(item => item.kind === 'row' ? [] : expansionKeys(item))]
  if (group.kind === 'webhooks') return [group.id]
  if (group.kind === 'turn') return [group.id, ...group.rows.map(row => row.id)]
  if (group.kind === 'approvals') return [group.id, ...group.rows.map(row => 'approvals:' + row.id)]
  return group.scope === 'thread' ? [group.id] : group.rows.map(conversationKey)
}

// Establish adjacency on loaded activity before applying search, the service
// picker or paging. Filtering out a refusal must never join two approval runs.
export function approvalRuns(rows: readonly TimelineRow[]) {
  const runs = new Map<string, string>()
  if (!rows.some(row => row.flow === 'decision' && row.outcome === 'approved')) return runs
  let last: { key: string; id: string } | undefined
  for (const row of [...rows].sort(newestFirst)) {
    if (row.flow !== 'decision' || !row.instant || row.outcome !== 'approved'
      || row.decision.kind !== 'resolved' || row.decision.item.decision_source !== 'auto_judge') {
      last = undefined
      continue
    }
    const { item, identity } = row.decision
    if ((item.exact_attempt.state === 'bound' && item.exact_attempt.status !== 'completed')
      || (item.tool_name === 'identity_call' && !identity)) {
      last = undefined
      continue
    }
    const key = JSON.stringify([row.day, row.keeper, item.tool_name, identity?.provider, identity?.name,
      item.task_id, item.goal_id])
    if (last?.key !== key) last = { key, id: 'approvals:' + row.id }
    runs.set(row.id, last.id)
  }
  return runs
}

// Context is issued for one Keeper, tenant and channel on the server.
// A named thread can survive intervening events. For unthreaded channels,
// keep unrelated events in timeline order and group only adjacent receipts.
function chatGroups(rows: readonly TimelineRow[]) {
  const groups = new Map<string, ChatGroup>()
  const membership = new Map<string, ChatGroup>()
  let last: string | undefined
  for (const row of rows) {
    if ((row.flow !== 'in' && row.flow !== 'out') || row.receipt.service === 'webhook'
      || row.receipt.message?.status !== 'shown' || !row.receipt.message.context) {
      last = undefined
      continue
    }
    const { context } = row.receipt.message
    const chatRow: ChatReceiptRow = { ...row, receipt: row.receipt }
    const key = JSON.stringify([chatRow.day, chatRow.receipt.keeper, chatRow.receipt.service,
      chatRow.receipt.tenantId, context.kind, context.id])
    const found = context.kind === 'thread' || last === key ? groups.get(key) : undefined
    const group: ChatGroup = found ?? {
      kind: 'chat', id: context.kind === 'thread' ? 'chat:' + key : conversationKey(chatRow),
      scope: context.kind, rows: [chatRow],
    }
    if (found) found.rows.push(chatRow)
    groups.set(key, group)
    membership.set(chatRow.id, group)
    last = key
  }
  return membership
}

interface TurnCall {
  readonly call: TimelineCall
  readonly turn: number
  /** A turn number counts within one Keeper's life. The whole reference tells
   *  apart a Keeper recreated under the same name, which counts from 1 again. */
  readonly key: string
}

function turnOf(row: TimelineRow): TurnCall | undefined {
  if (row.flow !== 'tool' || row.summary) return undefined
  const ref = row.entry.turn_ref
  return ref === undefined ? undefined
    : { call: row, turn: turnNumber(ref), key: JSON.stringify([row.entry.keeper, ref]) }
}

function byTurn(rows: readonly TimelineRow[]) {
  const turns = new Map<string, { turn: number; calls: Calls }>()
  for (const row of rows) {
    const found = turnOf(row)
    if (!found) continue
    const seen = turns.get(found.key)
    if (seen) seen.calls.push(found.call)
    else turns.set(found.key, { turn: found.turn, calls: [found.call] })
  }
  return turns
}

// Count receipts, not deliveries. A binding belongs to an installation.
// Never combine a kept receipt with a forwarded one, different event
// sources or kinds, or an exception with ordinary incoming activity.
function webhookGroups(rows: readonly TimelineRow[]) {
  const bindings = new Map<string, WebhookGroup>()
  const membership = new Map<string, WebhookGroup>()
  for (const row of rows) {
    if (row.flow !== 'in' || !row.instant || row.receipt.kind !== 'webhook_in') continue
    const receipt = row.receipt
    const { delivery, label } = receipt
    if (!label || receipt.detail !== null || (delivery && delivery.count !== 1)) continue
    const cloud = delivery?.cloudEvent
    if (cloud?.type === null || delivery?.githubEvent === null) continue
    const id = 'webhooks:' + JSON.stringify([row.day, receipt.keeper, receipt.installation, label, !!receipt.kept,
      cloud?.sourceKey, cloud?.type, delivery?.githubEvent])
    const found = bindings.get(id)
    const member: WebhookRow = { ...row, receipt }
    const group: WebhookGroup = found ?? { kind: 'webhooks', id, rows: [member] }
    if (found) found.rows.push(member)
    else bindings.set(id, group)
    membership.set(row.id, group)
  }
  return membership
}

/** Group visible members only. Turns and threads can span intervening
 *  activity. Automatic approvals must be consecutive in the original stream. */
export function streamItems(rows: readonly TimelineRow[], groupReceipts = true, runs = approvalRuns(rows)): StreamItem[] {
  const turns = byTurn(rows)
  const chats = groupReceipts ? chatGroups(rows) : undefined
  const webhooks = groupReceipts ? webhookGroups(rows) : undefined
  const placed = new Set<string>()
  const items: StreamItem[] = []
  for (const row of rows) {
    const run = runs.get(row.id)
    if (run && row.flow === 'decision') {
      const last = items.at(-1)
      if (last?.kind === 'approvals' && last.id === run) {
        last.rows.push(row)
        continue
      }
      if (last?.kind === 'row' && last.row.flow === 'decision' && runs.get(last.row.id) === run) {
        items[items.length - 1] = { kind: 'approvals', id: run, rows: [last.row, row] }
        continue
      }
    }
    const receipts = chats?.get(row.id) ?? webhooks?.get(row.id)
    if (receipts && receipts.rows.length > 1) {
      if (receipts.rows[0].id === row.id) items.push(receipts)
      continue
    }
    const found = turnOf(row)
    const group = found && turns.get(found.key)
    if (!found || !group || group.calls.length < 2) {
      items.push({ kind: 'row', row })
      continue
    }
    if (placed.has(found.key)) continue
    placed.add(found.key)
    items.push({ kind: 'turn', id: 'turn:' + found.key, keeper: found.call.source.name, turn: group.turn, rows: group.calls })
  }
  return items
}

/** Rows that make the same call, the same tool with the same recorded input
 *  fingerprint, as the same Keeper's turn shown just before, in time order.
 *  The fingerprint is the server's sha256 of the input, so equal inputs
 *  compare equal and nothing is guessed from the text. Maps each repeating
 *  row id to the number of the turn it repeats. */
export function repeatedCalls(rows: readonly TimelineRow[]): ReadonlyMap<string, number> {
  const byKeeper = new Map<string, { readonly turn: number; readonly calls: Calls; readonly at: number }[]>()
  for (const { turn, calls } of byTurn(rows).values()) {
    const keeper = calls[0].source.name
    const at = calls.reduce((first, call) => Math.min(first, call.entry.ts), Infinity)
    const seen = byKeeper.get(keeper)
    if (seen) seen.push({ turn, calls, at })
    else byKeeper.set(keeper, [{ turn, calls, at }])
  }
  const repeated = new Map<string, number>()
  const signature = (call: TimelineCall) => call.entry.input_fingerprint === undefined ? undefined
    : JSON.stringify([call.entry.tool, call.entry.input_fingerprint])
  for (const turns of byKeeper.values()) {
    const order = [...turns].sort((a, b) => a.at - b.at)
    for (let i = 1; i < order.length; i++) {
      const previous = order[i - 1]!
      const before = new Set(previous.calls.map(signature))
      for (const call of order[i]!.calls) {
        const mine = signature(call)
        if (mine !== undefined && before.has(mine)) repeated.set(call.id, previous.turn)
      }
    }
  }
  return repeated
}
