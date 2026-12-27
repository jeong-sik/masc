import { useEffect, useId, useLayoutEffect, useRef, useState, type SyntheticEvent } from 'react'
import { signal } from '@preact/signals-react'
import { apiGet, apiMutate, authSession, isEpochCurrent, sessionEpoch } from '../../core'
import { canWriteWorkspaceContent, resolveWorkspaceUrl, workspaceTargets } from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { randomUuid } from '../../lib/uuid'
import { answerInFlight } from './study-session'
import { followKind, sameAction, type Controls, type Operation } from './addon-workshop-contract'
import { costNote, type WorkshopOffer } from './addon-workshop-model'
import { currentAdmin } from './addon-operator'
import { WorkshopJournal, type RevisionSource } from './addon-workshop-journal'
import { requestKey, type QuestionTarget } from './addon-workshop-request'

const actions = '/api/v1/lane-addons/actions'
const labels = { show_plans: '기획안 다시 열기', revise: '수정 요청', resume: '이어서 제작', reopen: '공개 여부 다시 선택', stop: '작업 중단' }
const impact = {
  show_plans: '이미 작성한 기획안의 선택 창을 다시 엽니다. 아직 제작하지 않습니다.',
  revise: '새 판을 만들고 이전 판의 공개 질문은 닫습니다.',
  resume: '가능한 단계부터 이어갑니다. 이전 결과를 쓸 수 없으면 처음부터 제작합니다.',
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
interface Ticket { owner: string; request: Request; state: State; askKey: string | undefined; sources: readonly RevisionSource[] }
interface Draft {
  operation: Operation
  sequence: number
  note: string
  sources: readonly RevisionSource[]
}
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
  subject: string
  controls?: Controls
  sameScope: boolean
  journal?: number
  suggested?: boolean
}
type Address = Pick<QuestionTarget, 'instance' | 'epoch' | 'offer'>
const ticketId = (target: Address, run: string, seq: number) => JSON.stringify([requestKey(target), run, seq])
// The observation can advance before the POST settles. Keep its original key for
// lookups and late replies. Only an explicit edit creates a draft on a new sequence.
function keepAcrossObservations(ticket: Ticket) {
  const { operation, note } = ticket.request.action
  return producing(operation) && ticket.state !== 'confirmed' && (ticket.state !== 'rejected' || !!note)
}

function ticketForRun(tickets: ReadonlyMap<string, Ticket>, target: Address, run: string, seq: number) {
  const current = tickets.get(ticketId(target, run, seq))
  if (current) return current
  const owner = requestKey(target)
  for (const ticket of tickets.values()) {
    if (ticket.owner === owner && ticket.request.action.run === run && keepAcrossObservations(ticket)) return ticket
  }
  return undefined
}

export function followUpPending(target: Address, run: string, seq: number) {
  // Recovery for an older revision must not lock the question on this one.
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
  const sequence = controls?.sequence
  const tickets = receipts.value
  useEffect(() => {
    if (sequence === undefined) return
    const current = receipts.peek()
    const old = [...current].filter(([, ticket]) => ticket.owner === identity && ticket.request.action.run === run
      && ticket.request.action.expected_seq < sequence && !keepAcrossObservations(ticket))
    if (!old.length) return
    const map = new Map(current)
    for (const [key] of old) map.delete(key)
    receipts.value = map
  }, [identity, run, sequence, tickets])
  if (!target.offer.controls || !controls) {
    return props.journal ? html`<${WorkshopJournal} target=${target} run=${run} sequence=${props.journal} suggested=${props.suggested} />` : null
  }
  return html`<${Actions} ...${props} controls=${controls} key=${JSON.stringify([identity, run])} />`
}

function Actions({ target, run, askKey, subject, controls, sameScope, journal, suggested }: Props & { controls: Controls }) {
  const ticket = ticketForRun(receipts.value, target, run, controls.sequence)
  const originalSequence = ticket?.request.action.expected_seq
  const previous = originalSequence !== undefined && originalSequence < controls.sequence
  const id = ticketId(target, run, originalSequence ?? controls.sequence)
  const permitted = controls.operations.filter(op => sameScope || !producing(op))
  // A new stop is still available while an earlier paid request is being reconciled.
  const operations = ticket ? permitted.filter(op => previous && op === 'stop') : permitted
  // Opening a stop or publication decision must not replace a retained revision.
  const [revision, editRevision] = useState<Draft | null>(null)
  const [other, editOther] = useState<Draft | null>(null)
  const draft = other?.sequence === controls.sequence ? other : revision
  function edit(op: Operation, next: Draft | null) {
    if (producing(op)) {
      editOther(null)
      editRevision(next)
    } else editOther(next)
  }
  const choice = draft && draft.sequence === controls.sequence && operations.includes(draft.operation)
    ? draft.operation : null
  const note = draft?.note ?? ''
  const kept = revision?.note.trim() ? revision : null
  const editor = useRef<HTMLElement>(null)
  const triggers = useRef<Partial<Record<Operation, HTMLButtonElement | null>>>({})
  const focus = useRef<'editor' | Operation | null>(null)
  const noteId = useId()
  const [read, again] = useState(0)
  const { epoch, instance, offer, enabled } = target
  const seq = instance.observation_seq
  useLayoutEffect(() => {
    const next = focus.current
    focus.current = null
    if (!next) return
    if (next === 'editor') {
      const section = editor.current
      section?.scrollIntoView?.({ block: 'nearest' })
      const field = section?.querySelector('textarea') ?? section
      field?.focus()
    } else triggers.current[next]?.focus()
  })
  const refresh = useRef(target.refresh)
  useEffect(() => { refresh.current = target.refresh })
  const base = resolveWorkspaceUrl(actions)
  const answering = () => askKey !== undefined && answerInFlight(askKey)
  const allowed = () => enabled && isEpochCurrent(epoch) && canWriteWorkspaceContent(authSession.peek())
    && resolveWorkspaceUrl(actions) === base
  function set(request: Request, state: State) {
    if (!isEpochCurrent(epoch) || resolveWorkspaceUrl(actions) !== base) return
    const key = ticketId(target, run, request.action.expected_seq)
    const saved = receipts.peek().get(key)
    if (state !== 'sending' && saved?.request !== request) return
    const map = new Map(receipts.peek())
    map.set(key, {
      owner: requestKey(target), request, state, sources: saved?.sources ?? draft?.sources ?? [],
      askKey: saved ? saved.askKey : askKey,
    })
    receipts.value = map
  }
  function available(op: Operation) {
    if (!allowed() || !operations.includes(op)) return false
    const current = ticketForRun(receipts.peek(), target, run, controls.sequence)
    return !current || (op === 'stop' && current.request.action.expected_seq < controls.sequence)
  }
  async function invoke(op: Operation) {
    if (op !== choice || answering() || !available(op)
      || (op === 'revise' && !note.trim()) || note.length > controls.noteLimit) return
    const request: Request = {
      instance_id: instance.instance_id, expected_incarnation: instance.incarnation, request_id: 'follow-' + randomUuid(),
      action: { kind: followKind, operation: op, run, expected_seq: controls.sequence,
        ...(op !== 'reopen' && op !== 'show_plans' && note.trim() && { note: note.trim() }),
        confirm: producing(op) ? offer.scope : 'confirm_action' },
    }
    set(request, 'sending')
    edit(op, null)
    const outcome = await apiMutate<unknown>('POST', actions, request, { timeoutMs: DEFAULT_POST_TIMEOUT_MS })
    const state = outcome.ok ? receipt(outcome.value, request)
      : ['unauthorized', 'forbidden', 'csrf_rejected', 'validation'].includes(outcome.error.kind) ? 'rejected' : 'unverified'
    set(request, state)
    if (isEpochCurrent(epoch) && resolveWorkspaceUrl(actions) === base) refresh.current()
  }
  const request = ticket?.request, state = ticket?.state
  useEffect(() => {
    if (!request || !isEpochCurrent(epoch) || (state !== 'queued' && state !== 'running' && state !== 'unverified' && state !== 'unknown')) return
    const control = new AbortController()
    const query = new URLSearchParams({ instance_id: request.instance_id, request_id: request.request_id })
    void apiGet<unknown>(actions + '?' + query, {
      signal: control.signal, cache: 'no-store', timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    }).then(res => {
      if (!res.ok || control.signal.aborted || !isEpochCurrent(epoch) || resolveWorkspaceUrl(actions) !== base) return
      const value = receipt(res.value, request)
      if (value === 'unverified' || value === state || receipts.peek().get(id)?.state !== state) return
      // An ambiguous effect must never become permission to send a second request.
      if (state === 'unknown' && value !== 'confirmed') return
      set(request, value)
      if (value === 'confirmed' || value === 'unknown') refresh.current()
    })
    return () => control.abort()
  }, [id, base, epoch, read, request, state, seq])
  function open(op: Operation, suggestion?: { source: RevisionSource; text: string }) {
    if (!available(op)) return
    const prior = producing(op) ? kept : null
    const sources = prior?.sources ?? []
    const add = suggestion && !sources.some(item => sameAction(item, suggestion.source))
    focus.current = 'editor'
    edit(op, {
      operation: op, sequence: controls.sequence,
      note: add ? (prior ? prior.note + '\n' : '') + suggestion.text : prior?.note ?? '',
      sources: add ? [...sources, suggestion.source] : sources,
    })
  }

  function canRestore(action: Request['action']) {
    return action.note && producing(action.operation) && permitted.includes(action.operation)
      && action.expected_seq <= controls.sequence
  }

  function dismiss(refused: Ticket, restore: boolean) {
    const { action } = refused.request
    if (refused.state !== 'rejected' || receipts.peek().get(id) !== refused) return
    if (restore && (!allowed() || !canRestore(action))) return
    const map = new Map(receipts.peek())
    map.delete(id)
    receipts.value = map
    focus.current = restore ? 'editor' : action.operation
    edit(action.operation, restore ? {
      operation: action.operation, sequence: controls.sequence, note: action.note ?? '',
      sources: refused.sources,
    } : null)
  }

  function receiptView(sent: Ticket) {
    const { action, request_id } = sent.request
    const rejected = sent.state === 'rejected'
    return html`<div className="lw-action">
      <div className="lw-editor-head">
        <h3>${labels[action.operation]}</h3>
        <span title=${subject}>${subject}</span>
      </div>
      <p role="status">${messages[sent.state]}</p>
      ${previous && rejected && canRestore(action) && html`
        <p>작업 기록이 바뀌었습니다. 작성한 내용만 새 기록에서 다시 열 수 있습니다.</p>`}
      ${sent.state !== 'sending' && html`
        <details><summary>요청 번호${action.note && '와 보낸 내용'}</summary>
          <code>${request_id}</code>${action.note && html`<p className="lw-sent-note">${action.note}</p>`}
        </details>
        <div className="lw-row">
          ${rejected ? html`
            <button type="button" className="btn-ghost" onClick=${() => dismiss(sent, false)}>닫기</button>
            ${canRestore(action) && html`
              <button type="button" className="btn-ghost" disabled=${!enabled}
                onClick=${() => dismiss(sent, true)}>작성한 요청 다시 열기</button>`}
          ` : html`<button type="button" className="btn-ghost"
            onClick=${() => { again(n => n + 1); target.refresh() }}>결과만 다시 조회</button>`}
        </div>`}
    </div>`
  }

  function buttons() {
    return html`
      ${!sameScope && controls.operations.some(producing) && html`<p className="lw-warning">
        의뢰할 때와 제출 설정이 달라 수정하거나 이어서 제작할 수 없습니다.
      </p>`}
      ${kept && operations.some(producing) && html`<p role="status">
        작업 기록이 바뀌었습니다. 쓰던 내용을 남겨 뒀어요. 다시 열어 확인해 주세요.
      </p>`}
      ${operations.length > 0 && html`<div className="lw-row lw-ops">
        ${operations.map(op => html`<button type="button" key=${op} className=${op === 'stop' ? 'lw-link' : 'btn-ghost'}
          ref=${(el: HTMLButtonElement | null) => { triggers.current[op] = el }}
          disabled=${!enabled} onClick=${() => open(op)}>${labels[op]}</button>`)}
      </div>`}`
  }

  function form(op: Operation, current: Draft) {
    const withNote = op !== 'reopen' && op !== 'show_plans'
    const charged = producing(op)
    const submits = offer.scope === 'external_review_and_submit'
    const tooLong = note.length > controls.noteLimit
    const prompt = op === 'revise' ? '무엇을 바꿀까요?' : op === 'resume' ? '추가로 고칠 점 (선택)' : '중단 사유 (선택)'
    return html`<section ref=${editor} tabIndex=${-1} className="lw-action" aria-label=${labels[op]}>
      <div className="lw-editor-head">
        <h3>${labels[op]}</h3>
        <span id=${noteId + '-subject'} title=${subject}>${subject}</span>
        ${withNote && html`<small id=${noteId} data-over=${tooLong || undefined}>${note.length} / ${controls.noteLimit}자</small>`}
      </div>
      ${answering() && html`<p role="status">이 질문의 답을 저장하고 있습니다. 저장 여부를 확인한 뒤 다시 선택하세요.</p>`}
      ${!charged && html`<p>${impact[op]}</p>`}
      ${withNote && html`<textarea rows=${3} value=${note} required=${op === 'revise'}
        aria-label=${prompt} placeholder=${prompt} aria-describedby=${noteId + '-subject ' + noteId} aria-invalid=${tooLong}
        onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => {
          const value = e.currentTarget.value
          edit(op, { ...current, note: value, sources: value.trim() ? current.sources : [] })
        }} />`}
      ${tooLong && html`<p className="lw-warning" role="alert">요청을 ${note.length - controls.noteLimit}자 줄여 주세요.</p>`}
      ${charged && html`<dl id=${noteId + '-terms'} className="lw-terms">
        <div><dt>제작</dt><dd>${impact[op]}</dd></div>
        <div><dt>모델 비용</dt><dd>${costNote}</dd></div>
        <div><dt>서버 제출</dt><dd>${submits
          ? '제작 상태와 실패 기록이 남을 수 있습니다. 완성본은 검수 통과 후 공개를 선택해야 전송됩니다.'
          : '이 작업은 서버에 제출하지 않습니다.'}</dd></div>
        ${controls.inConversation && html`<div><dt>진행 알림</dt><dd>원래 대화에 진행 상황이 전달될 수 있습니다.</dd></div>`}
      </dl>`}
      ${!charged && controls.inConversation && op !== 'reopen' && html`<p>원래 대화에 진행 상황이 전달될 수 있습니다.</p>`}
      <div className="lw-row">
        <button type="button" className="btn-ghost" onClick=${() => { focus.current = op; edit(op, null) }}>취소</button>
        <button type="button" className="btn-primary" aria-describedby=${charged ? noteId + '-terms' : undefined}
          disabled=${!enabled || answering() || (op === 'revise' && !note.trim()) || tooLong}
          onClick=${() => void invoke(op)}>${charged
            ? (submits ? '비용·제출 동의하고 ' : '비용 동의하고 ') + labels[op]
            : op === 'stop' ? '중단 확인' : op === 'show_plans' ? '기획안 열기' : '공개 질문 열기'}</button>
      </div>
    </section>`
  }

  const change = choice === null ? operations.find(producing) : producing(choice) ? choice : undefined
  const suggest = change && enabled && !ticket && journal === controls.sequence
    ? (source: RevisionSource, text: string) => {
      if (currentAdmin(epoch)) open(change, { source, text })
    } : undefined
  return html`
    ${ticket && !choice && receiptView(ticket)}
    ${choice && draft ? form(choice, draft) : (!ticket || previous) && buttons()}
    ${journal && html`<${WorkshopJournal} target=${target} run=${run} sequence=${journal} suggested=${suggested}
      applied=${kept?.sources} suggest=${suggest} />`}
  `
}
