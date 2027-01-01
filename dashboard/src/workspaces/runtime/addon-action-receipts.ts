import { useEffect } from 'react'
import { signal } from '@preact/signals-react'
import { apiReadOnce, apiMutate, authSession, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core'
import { canWriteWorkspaceContent, resolveWorkspaceUrl, workspaceTargets } from '../../core/auth'
import { html } from '../../lib/html'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { randomUuid } from '../../lib/uuid'
import { configurationOf } from './addon-rack'
import { sameAction } from './addon-workshop-contract'
import { actionResponse, admissionDenied, workerInputRefusal } from './lane-action-response'
import type { LaneAddonInstanceRow } from './types'

const path = '/api/v1/lane-addons/actions'
type Input = Record<string, unknown>
interface Address {
  instance_id: string
  expected_incarnation: string
  request_id: string
}
type State = 'queued' | 'running' | 'confirmed' | 'failed_before_effect' | 'outcome_unknown'
type Receipt = Input & { state: State; action: Input }
export type ActionResult =
  | { readonly kind: 'accepted'; readonly requestId: string; readonly receipt: unknown; readonly recovered?: boolean }
  | { readonly kind: 'refused'; readonly reason: string }
  | { readonly kind: 'unconfirmed'; readonly requestId: string; readonly reason?: string }
  | { readonly kind: 'dropped' }

export async function postAction(address: Address, action: Input): Promise<ActionResult> {
  const result = await apiMutate<unknown>('POST', path, { ...address, action }, { decode: actionResponse })
  if (result.ok) return { kind: 'accepted', requestId: address.request_id, receipt: result.value }
  if (admissionDenied(result.error)) {
    return { kind: 'refused', reason: result.error.message }
  }
  const { status, message } = result.error
  return { kind: 'unconfirmed', requestId: address.request_id,
    ...(status !== null && { reason: `HTTP ${status} · ${message}` }) }
}

/** The status route checks the binding *after* the receipt lookup. A generic
 * 400, a missing worker or an unreadable store never proves non-admission. */
function notRecorded(status: number | null, body: unknown, address: Address): boolean {
  return status === 404 && isRecord(body) && isNonBlank(body.error)
    && body.code === 'lane_action_not_recorded'
    && body.instance_id === address.instance_id
    && body.incarnation === address.expected_incarnation
    && body.request_id === address.request_id
    && !('state' in body || 'result' in body || 'action' in body || 'ok' in body || 'success' in body)
}

interface Ticket {
  address: Address
  fingerprint: string | null
  action?: Input
  receipt?: Receipt
  busy: boolean
  state?: State
  admissionIssue?: string
  issue?: string
}
const finished = (t: Ticket) => t.state === 'confirmed' || t.state === 'failed_before_effect'
const inProgress = (t: Ticket) => t.state === 'queued' || t.state === 'running'
const belongsTo = (ticket: Ticket, instance: LaneAddonInstanceRow) =>
  ticket.address.instance_id === instance.instance_id && ticket.address.expected_incarnation === instance.incarnation

// Only opaque coordinates, a digest and the pending state survive a reload. A row and
// the JSON editor can describe the same action with different key order.
async function fingerprint(id: string, action: Input): Promise<string | null> {
  if (!globalThis.crypto?.subtle) return null
  const json = JSON.stringify([id, action], (_, value: unknown) =>
    isRecord(value) ? Object.fromEntries(Object.keys(value).sort().map(key => [key, value[key]])) : value)
  try {
    const data = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(json))
    return Array.from(new Uint8Array(data), byte => byte.toString(16).padStart(2, '0')).join('')
  } catch {
    return null
  }
}

function restore(key: string): Ticket[] {
  try {
    const text = sessionStorage.getItem(key)
    if (!text) return []
    const raw: unknown = JSON.parse(text)
    if (!Array.isArray(raw)) return []
    return raw.flatMap((item: unknown): Ticket[] => {
      if (!isRecord(item) || !isRecord(item.address)) return []
      const { instance_id, expected_incarnation, request_id } = item.address
      if (!isNonBlank(instance_id) || !isNonBlank(expected_incarnation) || !isNonBlank(request_id)
        || (item.fingerprint !== null && !isNonBlank(item.fingerprint))) return []
      const state = item.state === 'queued' || item.state === 'running' || item.state === 'outcome_unknown' ? item.state : undefined
      return [{ address: { instance_id, expected_incarnation, request_id }, fingerprint: item.fingerprint, busy: false, state }]
    })
  } catch {
    // Storage may be disabled. Tab navigation still keeps the in-memory tickets.
    return []
  }
}

function keep(key: string, items: readonly Ticket[]) {
  try {
    const pending = items.filter(t => !finished(t)).map(({ address, fingerprint, state }) => ({ address, fingerprint, state }))
    if (pending.length) sessionStorage.setItem(key, JSON.stringify(pending))
    else sessionStorage.removeItem(key)
  } catch {
    // Nothing from the action or result is written to another storage tier.
  }
}

async function readReceipt(ticket: Ticket, value: unknown): Promise<Receipt | undefined> {
  const { instance_id, request_id, expected_incarnation } = ticket.address
  if (!isRecord(value) || value.instance_id !== instance_id || value.request_id !== request_id
    || value.incarnation !== expected_incarnation || !isRecord(value.action)) return
  if (ticket.action && !sameAction(value.action, ticket.action)) return
  if (!ticket.action && (!ticket.fingerprint || await fingerprint(request_id, value.action) !== ticket.fingerprint)) return
  const { state, action, result } = value
  if (result != null && (!isRecord(result) || ('request_id' in result && result.request_id !== request_id
    && !workerInputRefusal(state, result)))) return
  if (ticket.state === 'outcome_unknown' && state !== 'confirmed' && state !== 'outcome_unknown') return
  switch (state) {
    // The package defines its own result. Confirmation establishes execution
    // only. Applications such as Study must still check their domain result.
    case 'confirmed': return isRecord(result) ? { ...value, state, action } : undefined
    case 'failed_before_effect':
      if (isRecord(result) && (result.success === true || result.ok === true)) return
      return { ...value, state, action }
    case 'outcome_unknown': return { ...value, state, action }
    case 'queued': case 'running': return result == null ? { ...value, state, action } : undefined
    default: return
  }
}

const books = new Map<string, ReturnType<typeof makeBook>>()
let endpoint = resolveWorkspaceUrl(path)
sessionEpoch.subscribe(() => books.clear())
workspaceTargets.subscribe(() => {
  const next = resolveWorkspaceUrl(path)
  if (next !== endpoint) books.clear()
  endpoint = next
})

export function actionBook(instance: LaneAddonInstanceRow) {
  const session = authSession.peek()
  if (session.kind !== 'signed_in' || !canWriteWorkspaceContent(session)) return null
  const owner = configurationOf(instance)
  const target = owner ? ['installation', owner.id] : ['instance', instance.instance_id]
  const key = 'masc.lane.requests.' + JSON.stringify([resolveWorkspaceUrl(path), session.workspaceId, session.accountId, target])
  const previous = books.get(key)
  if (previous) return previous
  const book = makeBook(key)
  books.set(key, book)
  return book
}

function makeBook(key: string) {
  const epoch = currentSessionEpoch()
  const entries = signal<readonly Ticket[]>(restore(key))
  const current = () => isEpochCurrent(epoch) && books.get(key)?.entries === entries && canWriteWorkspaceContent(authSession.peek())
  const put = (ticket: Ticket, remove = false) => {
    const rest = entries.peek().filter(item => item.address !== ticket.address && (!finished(ticket) || !finished(item)))
    entries.value = remove ? rest : [ticket, ...rest]
    keep(key, entries.peek())
  }
  const available = (ticket: Ticket) => current() && entries.peek().includes(ticket) && !ticket.busy
  function dismiss(ticket: Ticket) {
    if (!available(ticket)) return
    if (window.confirm(`요청 ${ticket.address.request_id}의 추적을 끝낼까요? 이미 접수된 작업은 취소되지 않습니다. 같은 작업을 다시 실행하면 중복될 수 있습니다.`)) {
      put(ticket, true)
    }
  }
  async function answer(ticket: Ticket, raw: unknown, reason?: string): Promise<ActionResult> {
    const receipt = await readReceipt(ticket, raw)
    if (!current()) return { kind: 'dropped' }
    const requestId = ticket.address.request_id
    if (!receipt) {
      put({ ...ticket, busy: false, issue: reason ?? '요청과 일치하는 영수증을 확인하지 못했습니다.' })
      return { kind: 'unconfirmed', requestId }
    }
    put({ ...ticket, action: receipt.action, receipt, state: receipt.state, busy: false, issue: undefined,
      admissionIssue: receipt.state === 'outcome_unknown' ? ticket.admissionIssue : undefined })
    return { kind: 'accepted', requestId, receipt }
  }
  async function submit(ticket: Ticket, action: Input, retry: boolean): Promise<ActionResult> {
    const result = await postAction(ticket.address, action)
    if (!current()) return { kind: 'dropped' }
    if (result.kind === 'refused') {
      // Refusal of a second POST cannot settle the first attempt.
      put({ ...ticket, busy: false, issue: result.reason }, !retry)
      return result
    }
    if (result.kind === 'unconfirmed' && result.reason) {
      // A lookup can explain absence without explaining the original error.
      // Keep the server's words in this view only, never in sessionStorage.
      put({ ...ticket, busy: false, admissionIssue: ticket.admissionIssue ?? result.reason,
        issue: ticket.admissionIssue && ticket.admissionIssue !== result.reason ? result.reason : undefined })
      return result
    }
    return result.kind === 'accepted'
      ? answer(ticket, result.receipt)
      : answer(ticket, null, '접수 응답을 받지 못했습니다.')
  }
  async function check(ticket: Ticket, retry?: { action: Input; allowed: () => boolean }): Promise<ActionResult> {
    if (!available(ticket)) return { kind: 'dropped' }
    put({ ...ticket, busy: true })
    const { instance_id, request_id } = ticket.address
    const query = new URLSearchParams({ instance_id, request_id })
    const result = await apiReadOnce<unknown>({
      method: 'GET', path: `${path}?${query}`, cache: 'no-store', uniqueJson: true,
    }, { decode: actionResponse })
    if (result.ok) {
      const reply = await answer(ticket, result.value)
      return reply.kind === 'accepted' ? { ...reply, recovered: true } : reply
    }
    // A repeat submission is explicit. An earlier POST can still arrive,
    // so admission must arbitrate both requests under the original id.
    if (retry && !ticket.state && notRecorded(result.error.status, result.error.body, ticket.address)
      && current() && retry.allowed()) {
      return submit(ticket, retry.action, true)
    }
    const prefix = result.error.status ? `HTTP ${result.error.status} · ` : ''
    return answer(ticket, null, prefix + result.error.message)
  }
  function refresh(instance: LaneAddonInstanceRow) {
    if (instance.runtime_presence !== 'live') return
    for (const ticket of entries.peek()) {
      if (inProgress(ticket) && !ticket.busy && belongsTo(ticket, instance)) void check(ticket)
    }
  }
  let preparing = false
  async function send(instance: LaneAddonInstanceRow, action: Input, allowed: () => boolean): Promise<ActionResult> {
    if (!current() || !allowed()) return { kind: 'dropped' }
    const waiting = { kind: 'refused', reason: '이전 요청을 확인하는 중이라 새 요청을 보내지 않았습니다. 작업 요청 기록을 확인하세요.' } as const
    if (preparing) return waiting
    preparing = true
    try {
      for (const item of entries.peek()) {
        if (finished(item)) continue
        const digest = item.action ? null : await fingerprint(item.address.request_id, action)
        if (!item.action && (!item.fingerprint || !digest)) {
          return { kind: 'refused', reason: '이전 요청과 비교할 수 없습니다. 작업 요청 기록에서 결과를 조회하거나 추적을 종료하세요.' }
        }
        if (item.action ? !sameAction(item.action, action) : item.fingerprint !== digest) continue
        if (item.busy) return waiting
        if (item.state === 'outcome_unknown') {
          return { kind: 'refused', reason: '이전 실행 결과가 불명확합니다. 중복 실행 위험을 확인한 뒤 작업 요청 기록에서 추적을 종료하세요.' }
        }
        const sameWorker = belongsTo(item, instance)
        const result = await check(item, sameWorker ? { action, allowed } : undefined)
        if (result.kind !== 'accepted' || !sameWorker || !inProgress(item)) return result
        // The first submission was acknowledged. A later click is a new
        // intent only once the previous action is known to have settled.
        if (isRecord(result.receipt) && (result.receipt.state === 'confirmed' || result.receipt.state === 'failed_before_effect')) break
        return { kind: 'refused', reason: '이전 요청이 아직 해결되지 않아 새 요청을 보내지 않았습니다. 작업 요청 기록을 확인하세요.' }
      }
      const request_id = `req-${randomUuid()}`
      const address = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation, request_id }
      const ticket = { address, action, fingerprint: await fingerprint(request_id, action), busy: true }
      if (!current() || !allowed()) return { kind: 'dropped' }
      put(ticket)
      return submit(ticket, action, false)
    } finally {
      preparing = false
    }
  }
  return { entries, check, send, dismiss, refresh }
}

const labels: Record<State, string> = {
  queued: '실행 대기', running: '실행 중', confirmed: '실행 완료',
  failed_before_effect: '실행 전 실패', outcome_unknown: '실행 결과 불명',
}

export function ActionReceipts({ instance, inspect }: {
  instance: LaneAddonInstanceRow
  inspect: (requestId: string, receipt: Receipt) => void
}) {
  const book = actionBook(instance)
  useEffect(() => { book?.refresh(instance) }, [book, instance])
  if (!book || !book.entries.value.length) return null
  return html`<section className="ap-card" aria-label="작업 요청 기록">
    <h3 className="ap-card-title">작업 요청 기록</h3>
    ${book.entries.value.map(ticket => html`<div className="la-toolbar" key=${ticket.address.request_id}>
      <span role="status">${ticket.busy ? '확인 중…' : ticket.issue || !ticket.state ? '결과 미확인' : labels[ticket.state]}</span>
      ${ticket.admissionIssue && html`<span>접수 응답 · ${ticket.admissionIssue}</span>`}
      ${ticket.issue && html`<span>${ticket.issue}</span>`}
      ${ticket.state === 'failed_before_effect' && isRecord(ticket.receipt?.result)
        && isNonBlank(ticket.receipt.result.reason) && html`<span>${ticket.receipt.result.reason}</span>`}
      ${!belongsTo(ticket, instance) && html`<span>교체 전 워커</span>`}
      ${inProgress(ticket) && !belongsTo(ticket, instance) && html`<span>이전 요청은 결과 조회로 확인하세요.</span>`}
      <code style=${{ overflowWrap: 'anywhere' }}>${ticket.address.request_id}</code>
      ${!finished(ticket) && html`<button type="button" className="btn-ghost" disabled=${ticket.busy}
        onClick=${() => void book.check(ticket)}>결과 조회</button>`}
      ${!finished(ticket) && (!inProgress(ticket) || ticket.issue) && html`<button type="button" className="btn-ghost" disabled=${ticket.busy}
        onClick=${() => book.dismiss(ticket)}>추적 종료</button>`}
      ${ticket.receipt && html`<button type="button" className="btn-ghost"
        onClick=${() => inspect(ticket.address.request_id, ticket.receipt!)}>영수증 보기</button>`}
    </div>`)}
    ${book.entries.value.some(t => !finished(t)) && html`<p className="la-instructions">
      같은 내용을 다시 보내면 이전 결과를 먼저 확인합니다. 서버가 해당 워커에 요청 기록이 없다고 확인해야 기존 ID로 다시 접수합니다.</p>`}
  </section>`
}
