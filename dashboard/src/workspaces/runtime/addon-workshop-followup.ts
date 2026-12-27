import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { signal } from '@preact/signals-react'
import { apiGet, apiMutate, authSession, isEpochCurrent, sessionEpoch } from '../../core'
import { canWriteWorkspaceContent, resolveWorkspaceUrl, workspaceTargets } from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { randomUuid } from '../../lib/uuid'
import { followKind, sameAction, type Controls, type Operation } from './addon-workshop-contract'
import { costNote, type WorkshopOffer } from './addon-workshop-model'
import { requestKey, type QuestionTarget } from './addon-workshop-request'

const actions = '/api/v1/lane-addons/actions'
const labels = { show_plans: '기획안 다시 열기', revise: '수정 요청', resume: '이어서 제작', reopen: '공개 여부 다시 선택', stop: '작업 중단' }
const impact = {
  show_plans: '이미 작성한 기획안의 선택 창을 다시 엽니다. 아직 제작하지 않습니다.',
  revise: '기존 작업에서 새 판을 만듭니다. 이전 판의 공개 질문은 닫히고, 새 판이 검수를 통과하면 공개 여부를 다시 묻습니다.',
  resume: '같은 작업에서 가능한 단계부터 이어갑니다. 남겨 둔 결과를 사용할 수 없으면 처음부터 제작할 수 있습니다.',
  reopen: '보관한 통과본의 공개 질문을 다시 엽니다. 지금은 새로 제작하거나 공개하지 않습니다.',
  stop: '진행 중인 작업을 중단합니다. 이미 보낸 기록은 남고 사용한 모델 비용은 취소되지 않습니다.',
}
const producing = (op: Operation) => op === 'revise' || op === 'resume'
interface Request {
  instance_id: string
  expected_incarnation: string
  request_id: string
  action: {
    kind: typeof followKind
    run: string
    expected_seq: number
    operation: Operation
    note?: string
    confirm: WorkshopOffer['scope'] | 'confirm_action'
  }
}
type State = 'sending' | 'queued' | 'running' | 'unverified' | 'unknown' | 'confirmed' | 'rejected'
interface Ticket { owner: string; request: Request; state: State; askKey: string | undefined }
const receipts = signal<ReadonlyMap<string, Ticket>>(new Map())
const reset = () => { receipts.value = new Map() }
sessionEpoch.subscribe(reset)
let endpoint = resolveWorkspaceUrl(actions)
workspaceTargets.subscribe(() => {
  const next = resolveWorkspaceUrl(actions)
  if (next !== endpoint) { endpoint = next; reset() }
})

function receipt(raw: unknown, request: Request): State {
  if (!isRecord(raw) || raw.instance_id !== request.instance_id || raw.incarnation !== request.expected_incarnation
    || raw.request_id !== request.request_id || !sameAction(raw.action, request.action)) return 'unverified'
  switch (raw.state) {
    case 'queued': case 'running': return raw.state
    case 'failed_before_effect': return 'rejected'
    case 'outcome_unknown': return 'unknown'
    case 'confirmed': return isRecord(raw.result) && raw.result.run === request.action.run ? 'confirmed' : 'unverified'
    default: return 'unverified'
  }
}

const messages: Record<State, string> = {
  sending: '요청을 보내고 있습니다.',
  queued: '접수됐습니다. 담당자의 확인을 기다립니다.',
  running: '플러그인이 요청을 확인하고 있습니다.',
  unverified: '접수 여부를 확인하지 못했습니다. 다시 보내지 않고 결과만 조회할 수 있습니다.',
  unknown: '처리 결과가 불확실합니다. 작업 기록과 요청 번호를 확인해 주세요.',
  confirmed: '요청이 반영됐습니다. 최신 작업 기록을 불러옵니다.',
  rejected: '요청을 실행하지 않았습니다. 최신 상태와 요청 내용을 확인하세요.',
}
interface Props {
  target: QuestionTarget
  run: string
  askKey?: string
  controls: Controls
  sameScope: boolean
  proposal?: { text: string } | null
  consume?: () => void
}
type Address = Pick<QuestionTarget, 'instance' | 'epoch' | 'offer'>
const ticketId = (target: Address, run: string, seq: number) => JSON.stringify([requestKey(target), run, seq])
export function hasFollowUpReceipt(target: Address, run: string, seq: number) {
  return receipts.value.has(ticketId(target, run, seq))
}
export function followUpPending(target: Address, run: string, seq: number) {
  const ticket = receipts.value.get(ticketId(target, run, seq))
  return !!ticket && ticket.state !== 'rejected'
}
/** The shell can reopen the same question while the workshop is unmounted. */
export function decisionPending(askKey: string): boolean {
  for (const ticket of receipts.value.values()) {
    if (ticket.askKey === askKey && ticket.state !== 'rejected') return true
  }
  return false
}
export function WorkshopFollowUp(props: Props) {
  const { run, controls, target } = props
  const identity = requestKey(target)
  // A newer observation supersedes the ticket, even on another tab within this dashboard.
  useEffect(() => {
    const current = receipts.peek()
    const old = [...current].filter(([, ticket]) => ticket.owner === identity && ticket.request.action.run === run
      && ticket.request.action.expected_seq < controls.sequence)
    if (!old.length) return
    const map = new Map(current)
    for (const [key] of old) map.delete(key)
    receipts.value = map
  }, [identity, run, controls.sequence])
  if (!props.target.offer.controls || !props.controls.operations.length) return null
  const id = ticketId(props.target, props.run, props.controls.sequence)
  return html`<${Actions} ...${props} id=${id} key=${JSON.stringify([identity, run])} />`
}

function Actions({ target, run, askKey, controls, sameScope, id, proposal, consume }: Props & { id: string }) {
  const operations = controls.operations.filter(op => sameScope || !producing(op))
  const [editing, edit] = useState<{ operation: Operation; sequence: number } | null>(null)
  const choice = editing && editing.sequence === controls.sequence && operations.includes(editing.operation)
    ? editing.operation : null
  const choose = (op: Operation | null) => edit(op && { operation: op, sequence: controls.sequence })
  const [note, write] = useState('')
  const keepDraft = editing && producing(editing.operation) && note.trim().length > 0
  const editor = useRef<HTMLTextAreaElement>(null)
  const [focus, focusNext] = useState(false)
  const [read, again] = useState(0)
  const ticket = receipts.value.get(id)
  const { epoch, instance, offer, enabled } = target
  const seq = instance.observation_seq
  useEffect(() => {
    if (!proposal) return
    const change = operations.find(producing)
    if (!ticket && enabled && change) {
      choose(change)
      write(value => keepDraft ? value + '\n' + proposal.text : proposal.text)
      focusNext(true)
    }
    consume?.()
  }, [proposal])
  useEffect(() => {
    if (focus) { editor.current?.focus(); focusNext(false) }
  }, [focus])
  const refresh = useRef(target.refresh)
  useEffect(() => { refresh.current = target.refresh })
  const base = resolveWorkspaceUrl(actions)
  const allowed = () => enabled && isEpochCurrent(epoch) && canWriteWorkspaceContent(authSession.peek())
    && resolveWorkspaceUrl(actions) === base
  function set(request: Request, state: State) {
    if (!isEpochCurrent(epoch) || resolveWorkspaceUrl(actions) !== base) return
    if (state !== 'sending' && receipts.peek().get(id)?.request !== request) return
    const map = new Map(receipts.peek())
    const original = map.get(id)
    map.set(id, { owner: requestKey(target), request, state, askKey: original ? original.askKey : askKey })
    receipts.value = map
  }
  async function invoke(op: Operation) {
    if (!allowed() || op !== choice || !operations.includes(op) || receipts.peek().has(id)
      || (op === 'revise' && !note.trim()) || note.length > controls.noteLimit) return
    const request: Request = {
      instance_id: instance.instance_id, expected_incarnation: instance.incarnation, request_id: 'follow-' + randomUuid(),
      action: { kind: followKind, operation: op, run, expected_seq: controls.sequence,
        ...(op !== 'reopen' && op !== 'show_plans' && note.trim() && { note: note.trim() }),
        confirm: producing(op) ? offer.scope : 'confirm_action' },
    }
    set(request, 'sending')
    choose(null)
    write('')
    const outcome = await apiMutate<unknown>('POST', actions, request, { timeoutMs: DEFAULT_POST_TIMEOUT_MS })
    const state = outcome.ok ? receipt(outcome.value, request)
      : ['unauthorized', 'forbidden', 'csrf_rejected', 'validation'].includes(outcome.error.kind) ? 'rejected' : 'unverified'
    set(request, state)
    if (isEpochCurrent(epoch) && resolveWorkspaceUrl(actions) === base) refresh.current()
  }
  const request = ticket?.request, state = ticket?.state
  useEffect(() => {
    if (!request || !isEpochCurrent(epoch) || (state !== 'queued' && state !== 'running' && state !== 'unverified')) return
    const control = new AbortController()
    const query = new URLSearchParams({ instance_id: request.instance_id, request_id: request.request_id })
    void apiGet<unknown>(actions + '?' + query, {
      signal: control.signal, cache: 'no-store', timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    }).then(res => {
      if (!res.ok || control.signal.aborted || !isEpochCurrent(epoch) || resolveWorkspaceUrl(actions) !== base) return
      const value = receipt(res.value, request)
      if (value === 'unverified' || value === state || receipts.peek().get(id)?.state !== state) return
      set(request, value)
      if (value === 'confirmed' || value === 'unknown') refresh.current()
    })
    return () => control.abort()
  }, [id, base, epoch, read, request, state, seq])
  if (ticket) return html`<div className="lw-action">
    <b>${labels[ticket.request.action.operation]}</b>
    <p role="status">${messages[ticket.state]}</p>
    ${ticket.state !== 'sending' && html`
      <button type="button" className="btn-ghost" onClick=${() => { again(n => n + 1); target.refresh() }}>결과만 다시 조회</button>
      <details><summary>요청 번호</summary><code>${ticket.request.request_id}</code></details>`}
    ${ticket.state === 'rejected' && html`<button type="button" className="lw-link" onClick=${() => {
      const map = new Map(receipts.peek())
      if (map.get(id)?.request !== ticket.request) return
      map.delete(id)
      receipts.value = map
      choose(null)
    }}>닫기</button>`}
  </div>`
  if (!choice) return html`
    ${!sameScope && controls.operations.some(producing) && html`<p className="lw-warning">
      의뢰할 때와 제출 설정이 달라 수정하거나 이어서 제작할 수 없습니다.
    </p>`}
    ${keepDraft && operations.some(producing) && html`<p role="status">
      작업 기록이 바뀌었습니다. 쓰던 내용을 남겨 뒀어요. 다시 열어 확인해 주세요.
    </p>`}
    <div className="lw-row lw-ops">
      ${operations.map(op => html`<button type="button" key=${op} className=${op === 'stop' ? 'lw-link' : 'btn-ghost'}
        disabled=${!enabled} onClick=${() => {
          if (!keepDraft || !producing(op)) write('')
          choose(op)
        }}>${labels[op]}</button>`)}
    </div>`
  return html`<section className="lw-action" aria-label=${labels[choice]}>
    <h3>${labels[choice]}</h3>
    <p>${impact[choice]}</p>
    ${choice !== 'reopen' && choice !== 'show_plans' && html`<label>
      ${choice === 'revise' ? '무엇을 바꿀까요?' : choice === 'resume' ? '추가로 고칠 점 (선택)' : '중단 사유 (선택)'}
      <textarea ref=${editor} rows=${3} value=${note} required=${choice === 'revise'} maxLength=${controls.noteLimit}
        onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => write(e.currentTarget.value)} />
    </label>`}
    ${note.length > controls.noteLimit && html`<p role="alert">요청을 ${note.length - controls.noteLimit}자 줄여 주세요.</p>`}
    ${producing(choice) && html`<p>${costNote}</p>
      <p>${offer.scope === 'external_review_and_submit'
        ? '서버에 제작 상태와 실패 기록이 남을 수 있습니다. 통과한 새 판은 공개를 선택한 뒤 전송합니다.'
        : '이 작업의 서버 제출은 꺼져 있습니다.'}</p>`}
    ${controls.inConversation && choice !== 'reopen' && html`<p>원래 대화에 진행 상황이 전달될 수 있습니다.</p>`}
    <div className="lw-row">
      <button type="button" className="btn-ghost" onClick=${() => choose(null)}>취소</button>
      <button type="button" className="btn-primary" disabled=${!enabled || (choice === 'revise' && !note.trim()) || note.length > controls.noteLimit}
        onClick=${() => void invoke(choice)}>${producing(choice)
          ? offer.scope === 'external_review_and_submit' ? '비용·제출 범위 확인하고 진행' : '비용 확인하고 진행'
          : choice === 'stop' ? '중단 확인' : choice === 'show_plans' ? '기획안 열기' : '공개 질문 열기'}</button>
    </div>
  </section>`
}
