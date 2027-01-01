import { useEffect, useId, useLayoutEffect, useRef, useState, type SyntheticEvent } from 'react'
import { apiMutate, authSession, isEpochCurrent } from '../../core'
import { canManageWorkspaceContent, canWriteWorkspaceContent, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { html } from '../../lib/html'
import { actionResponse, admissionDenied, matchesWorkshopReply } from './lane-action-response'
import { isRecord } from '../../lib/type-guards'
import { randomUuid } from '../../lib/uuid'
import { answerInFlight } from './study-session'
import { followKind, replanKind, replanScope, sameAction, type Controls, type Operation } from './addon-workshop-contract'
import { costNote } from './addon-workshop-model'
import { currentAdmin } from './addon-operator'
import { WorkshopJournal, type RevisionSource } from './addon-workshop-journal'
import { ReplanEditor, replanOperation } from './addon-workshop-replan'
import { fetchLaneAddonActionStatusRelay } from './lane-addons-relay'
import { isServingWorker } from './types'
import {
  receipts, workshopActions as actions,
  type FollowUpRequest, type FollowUpState, type Ticket,
} from './addon-workshop-receipts'
import { requestKey, type QuestionTarget } from './addon-workshop-request'

type Command = Operation | 'replan'
const command = (action: FollowUpRequest['action']): Command => action.kind === replanKind ? 'replan' : action.operation
const actionLabels = { replan: '이 의견으로 다시 기획', show_plans: '기획안 다시 열기', revise: '수정 요청', resume: '이어서 제작', reopen: '공개 여부 다시 선택', stop: '작업 중단' }
const impact = {
  show_plans: '이미 작성한 기획안의 선택 창을 다시 엽니다. 아직 제작하지 않습니다.',
  revise: '새 판을 만들고 이전 판의 공개 질문은 닫습니다.',
  resume: '가능한 단계부터 이어갑니다. 이전 결과를 쓸 수 없으면 처음부터 제작합니다.',
  reopen: '보관한 통과본의 공개 질문을 다시 엽니다. 지금은 새로 제작하거나 공개하지 않습니다.',
  stop: '진행 중인 작업을 중단합니다. 이미 보낸 기록은 남고 사용한 모델 비용은 취소되지 않습니다.',
}
const producing = (op: Command) => op === 'revise' || op === 'resume'
interface Draft {
  operation: Command
  sequence: number
  note: string
  sources: readonly RevisionSource[]
}

function receipt(raw: unknown, request: FollowUpRequest): FollowUpState {
  if (!matchesWorkshopReply(raw, request)) return 'unverified'
  const result = raw.result
  const action = request.action
  if (isRecord(result) && (('run' in result && result.run !== action.run)
    || ('expected_seq' in result && result.expected_seq !== action.expected_seq)
    || ('operation' in result && (action.kind !== followKind || result.operation !== action.operation)))) {
    return 'unverified'
  }
  switch (raw.state) {
    case 'queued': case 'running': return raw.state
    case 'failed_before_effect': return 'rejected'
    case 'outcome_unknown': return 'unknown'
    case 'confirmed': return isRecord(raw.result) && raw.result.run === request.action.run ? 'confirmed' : 'unverified'
    default: return 'unverified'
  }
}

const messages: Record<FollowUpState, string> = {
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
  catalogRevision?: string
  sameScope: boolean
  journal?: number
  suggested?: boolean
  opinionSaved?: boolean
}
type Address = Pick<QuestionTarget, 'instance' | 'epoch' | 'offer'>
const ticketId = (target: Address, run: string, seq: number) => JSON.stringify([requestKey(target), run, seq])
// A newer sequence can arrive before or after the POST settles. Keep the
// original request for recovery without tying an uncertain outcome to the
// next decision. A known in-flight revision still owns its question.
function afterAdvance(ticket: Ticket): 'discard' | 'receipt' | 'pending' {
  const { action } = ticket.request
  if (action.kind !== replanKind && !producing(action.operation)) return 'discard'
  switch (ticket.state) {
    case 'sending': case 'queued': case 'running': return 'pending'
    case 'unverified': case 'unknown': return 'receipt'
    case 'rejected': return action.note ? 'receipt' : 'discard'
    case 'confirmed': return 'discard'
  }
}

function ticketForRun(tickets: ReadonlyMap<string, Ticket>, target: Address, run: string, seq: number) {
  const current = tickets.get(ticketId(target, run, seq))
  if (current) return current
  const owner = requestKey(target)
  for (const ticket of tickets.values()) {
    if (ticket.owner === owner && ticket.request.action.run === run && afterAdvance(ticket) !== 'discard') return ticket
  }
  return undefined
}

export function WorkshopFollowUp(props: Props) {
  const { run, controls, target } = props
  const identity = requestKey(target)
  const sequence = controls?.sequence
  const tickets = receipts.value
  useEffect(() => {
    if (sequence === undefined) return
    const current = receipts.peek()
    let updated: Map<string, Ticket> | undefined
    for (const [key, ticket] of current) {
      const action = ticket.request.action
      if (ticket.owner !== identity || action.run !== run || action.expected_seq >= sequence) continue
      const keep = afterAdvance(ticket)
      if (keep === 'pending' || (keep === 'receipt' && ticket.askKey === undefined)) continue
      updated ??= new Map(current)
      if (keep === 'discard') updated.delete(key)
      else updated.set(key, { ...ticket, askKey: undefined })
    }
    if (updated) receipts.value = updated
  }, [identity, run, sequence, tickets])
  if (!target.offer.controls || !controls) {
    return props.journal ? html`<${WorkshopJournal} target=${target} run=${run} sequence=${props.journal} suggested=${props.suggested} opinionSaved=${props.opinionSaved} />` : null
  }
  return html`<${Actions} ...${props} controls=${controls} key=${JSON.stringify([identity, run])} />`
}

function Actions({ target, run, askKey, subject, controls, sameScope, catalogRevision, journal, suggested, opinionSaved }: Props & { controls: Controls }) {
  const labels = controls.canCompare ? { ...actionLabels, reopen: '다른 방향·공개 여부 선택' } : actionLabels
  const ticket = ticketForRun(receipts.value, target, run, controls.sequence)
  const originalSequence = ticket?.request.action.expected_seq
  const previous = originalSequence !== undefined && originalSequence < controls.sequence
  const id = ticketId(target, run, originalSequence ?? controls.sequence)
  const { epoch, instance, offer, enabled } = target
  const admin = sessionEpoch.value === epoch && canManageWorkspaceContent(authSession.value) && currentAdmin(epoch)
  const permitted: Command[] = controls.operations.filter(op => sameScope || !producing(op))
  const replan = admin && isServingWorker(instance) && offer.planning && sameScope && !askKey && !journal
    && controls.replanRevision && controls.replanRevision === catalogRevision
  if (replan) permitted.unshift('replan')
  // A new stop is still available while an earlier paid request is being reconciled.
  const operations = ticket ? permitted.filter(op => previous && op === 'stop') : permitted
  // Opening a stop or publication decision must not replace a retained revision.
  const [revision, editRevision] = useState<Draft | null>(null)
  const [other, editOther] = useState<Draft | null>(null)
  const draft = other?.sequence === controls.sequence ? other : revision
  function edit(op: Command, next: Draft | null) {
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
  const triggers = useRef<Partial<Record<Command, HTMLButtonElement | null>>>({})
  const focus = useRef<'editor' | Command | null>(null)
  const noteId = useId()
  const [read, again] = useState(0)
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
  function set(request: FollowUpRequest, state: FollowUpState) {
    if (!isEpochCurrent(epoch) || resolveWorkspaceUrl(actions) !== base) return
    const key = ticketId(target, run, request.action.expected_seq)
    const saved = receipts.peek().get(key)
    if (state !== 'sending' && saved?.request !== request) return
    const map = new Map(receipts.peek())
    map.set(key, {
      owner: requestKey(target), request, state, sources: saved?.sources ?? draft?.sources ?? [],
      // Once the question is released, a late lookup must not claim it again.
      askKey: saved ? saved.askKey : askKey,
    })
    receipts.value = map
  }
  function available(op: Command) {
    if (!allowed() || !operations.includes(op) || (op === 'replan' && !currentAdmin(epoch))) return false
    const current = ticketForRun(receipts.peek(), target, run, controls.sequence)
    return !current || (op === 'stop' && current.request.action.expected_seq < controls.sequence)
  }
  async function invoke(op: Command, input = note) {
    if (op !== choice || answering() || !available(op)
      || ((op === 'revise' || op === 'replan') && !input.trim()) || input.length > controls.noteLimit
      || (op === 'replan' && !replan)) return
    const request: FollowUpRequest = {
      instance_id: instance.instance_id, expected_incarnation: instance.incarnation, request_id: 'follow-' + randomUuid(),
      action: op === 'replan'
        ? { kind: replanKind, run, expected_seq: controls.sequence, note: input.trim(), confirm: replanScope }
        : { kind: followKind, operation: op, run, expected_seq: controls.sequence,
          ...(op !== 'reopen' && op !== 'show_plans' && input.trim() && { note: input.trim() }),
          confirm: producing(op) ? offer.scope : 'confirm_action' },
    }
    set(request, 'sending')
    edit(op, null)
    if (request.action.kind === replanKind) {
      set(request, await replanOperation(epoch, request, 'request').catch(() => 'unverified' as const))
    } else {
      const outcome = await apiMutate<unknown>('POST', actions, request, { timeoutMs: DEFAULT_POST_TIMEOUT_MS, decode: actionResponse })
      const state = outcome.ok ? receipt(outcome.value, request)
        : admissionDenied(outcome.error) ? 'rejected' : 'unverified'
      set(request, state)
    }
    if (isEpochCurrent(epoch) && resolveWorkspaceUrl(actions) === base) refresh.current()
  }
  const request = ticket?.request, state = ticket?.state
  useEffect(() => {
    if (!request || !isEpochCurrent(epoch) || (state !== 'queued' && state !== 'running' && state !== 'unverified' && state !== 'unknown')) return
    const control = new AbortController()
    if (request.action.kind === replanKind) {
      void replanOperation(epoch, request, 'receipt', control.signal).then(value => {
        if (control.signal.aborted || receipts.peek().get(id)?.state !== state || !currentAdmin(epoch)) return
        if (value === 'confirmed' || value === 'unknown' && state !== 'unknown') {
          set(request, value)
          refresh.current()
        }
      }, () => { /* Keep the original request available for lookup. */ })
      return () => control.abort()
    }
    void fetchLaneAddonActionStatusRelay(
      { instanceId: request.instance_id, requestId: request.request_id },
      { signal: control.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
    ).then(res => {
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
  function open(op: Command, suggestion?: { source: RevisionSource; text: string }) {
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

  function canRestore(action: FollowUpRequest['action']) {
    if (action.kind === replanKind) return permitted.includes('replan') && action.expected_seq === controls.sequence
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
    const op = command(action)
    focus.current = restore ? 'editor' : op
    edit(op, restore ? {
      operation: op, sequence: controls.sequence, note: action.note ?? '',
      sources: refused.sources,
    } : null)
  }

  function receiptView(sent: Ticket) {
    const { action, request_id } = sent.request
    if (action.kind === replanKind && !admin) return null
    const rejected = sent.state === 'rejected'
    return html`<div className="lw-action">
      <div className="lw-editor-head">
        <h3>${labels[command(action)]}</h3>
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
      ${controls.replanRevision && admin && !ticket && offer.planning && catalogRevision !== controls.replanRevision
        && html`<p className="lw-warning">의뢰할 때와 현재 기획 설정이 다릅니다. 기존 기획안은 다시 볼 수 있습니다.</p>`}
      ${!sameScope && controls.operations.some(producing) && html`<p className="lw-warning">
        의뢰할 때와 제출 설정이 달라 수정하거나 이어서 제작할 수 없습니다.
      </p>`}
      ${kept && operations.some(producing) && html`<p role="status">
        작업 기록이 바뀌었습니다. 쓰던 내용을 남겨 두었습니다. 다시 열어 확인해 주세요.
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
      ${!charged && html`<p>${op === 'reopen' && controls.canCompare
        ? '원안의 선택지만 다시 엽니다. 다른 기획을 요청하거나 공개하기 전에 직접 고를 수 있습니다.' : impact[op]}</p>`}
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
            : op === 'stop' ? '중단 확인' : op === 'show_plans' ? '기획안 열기' : controls.canCompare ? '선택지 열기' : '공개 질문 열기'}</button>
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
    ${choice === 'replan' ? replan && html`<${ReplanEditor} key=${JSON.stringify([instance.run_id, controls.sequence])}
      target=${target} run=${run} sequence=${controls.sequence} subject=${subject}
      limit=${controls.noteLimit} restored=${draft?.note || undefined}
      cancel=${() => { focus.current = 'replan'; edit('replan', null) }}
      confirm=${(text: string) => void invoke('replan', text)} />`
      : choice && draft ? form(choice, draft) : (!ticket || previous) && buttons()}
    ${journal && html`<${WorkshopJournal} target=${target} run=${run} sequence=${journal} suggested=${suggested} opinionSaved=${opinionSaved}
      applied=${kept?.sources} suggest=${suggest} />`}
  `
}
