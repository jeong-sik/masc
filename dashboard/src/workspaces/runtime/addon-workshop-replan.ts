import { createContext, useContext, useEffect, useId, useLayoutEffect, useRef, useState, type SyntheticEvent } from 'react'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { html } from '../../lib/html'
import { actionReply, refusalResult } from './lane-action-response'
import { isRecord } from '../../lib/type-guards'
import { currentAdmin, operatorResult } from './addon-operator'
import { replanKind, replanSchema } from './addon-workshop-contract'
import type { FollowUpRequest, FollowUpState } from './addon-workshop-receipts'
import { readPlanOpinion } from './addon-workshop-journal'
import type { QuestionTarget } from './addon-workshop-request'

/** A lost confirmation can only be looked up by ID. Neither the original
 * opinion nor the edited copy goes through the shared action log. */
export async function replanOperation(epoch: number, request: FollowUpRequest, operation: 'request' | 'receipt',
  signal = new AbortController().signal): Promise<FollowUpState> {
  const { instance_id, expected_incarnation, request_id, action } = request
  if (action.kind !== replanKind) return 'unverified'
  const { run, expected_seq, note, confirm } = action
  const result = await operatorResult(epoch, signal, { instance_id, expected_incarnation }, {
    mode: 'invoke', arguments: { tool: replanKind, arguments: {
      operation, request_id, run, expected_seq, ...(operation === 'request' && { note, confirm }),
    } },
  }, DEFAULT_POST_TIMEOUT_MS)
  if (!result) return 'unverified'
  if (!result.ok) {
    const { status } = result.error
    return operation === 'request' && (status === 400 || status === 401 || status === 403 || status === 413)
      ? 'rejected' : 'unverified'
  }
  const response = result.value
  if (!actionReply(response)) return 'unverified'
  const r = response.result
  if (!isRecord(r) || r.schema !== replanSchema || r.run !== run
    || r.expected_seq !== expected_seq || r.request_id !== request_id) return 'unverified'
  if (response.status === 'confirmed' && actionReply(r) && !('refused' in r) && r.stage === 'brief') return 'confirmed'
  if (operation === 'request' && response.status === 'failed_before_effect'
    && refusalResult(r, { schema: replanSchema, run, request_id, expected_seq })) return 'rejected'
  return response.status === 'outcome_unknown' ? 'unknown' : 'unverified'
}

export const HoldRunOrder = createContext<(() => () => void) | null>(null)

interface Props {
  target: QuestionTarget
  run: string
  sequence: number
  subject: string
  limit: number
  restored?: string
  cancel: () => void
  confirm: (note: string) => void
}

/** Only the opened editor reads the opinion. Its owner keys it by worker,
 * session, run and sequence, so fresh observations cannot overwrite an edit. */
export function ReplanEditor({ target, run, sequence, subject, limit, restored, cancel, confirm }: Props) {
  // Capture the current list only once. New data for the same run still
  // renders, but a sibling refresh cannot move the editor to another parent.
  const hold = useContext(HoldRunOrder)
  const [atOpen] = useState(() => hold)
  useLayoutEffect(() => atOpen?.(), [atOpen])
  const id = useId()
  const field = useRef<HTMLTextAreaElement>(null)
  const [note, change] = useState<string | undefined>(restored)
  const [error, fail] = useState<string>()
  const loaded = note !== undefined
  useEffect(() => {
    if (restored !== undefined) return
    const controller = new AbortController()
    const { signal } = controller
    void readPlanOpinion({ target, run, sequence }, signal).then(reply => {
      if (signal.aborted || !currentAdmin(target.epoch)) return
      if (reply.opinion !== undefined) change(reply.opinion)
      else fail(reply.error)
    }, () => { if (!signal.aborted) fail('의견을 읽을 수 없습니다. 작업 기록을 다시 확인해 주세요.') })
    return () => controller.abort()
  }, [target.epoch, target.instance.instance_id, target.instance.incarnation, target.instance.run_id, run, sequence, restored])
  useLayoutEffect(() => {
    if (loaded) field.current?.focus()
  }, [loaded])
  const tooLong = loaded && note.length > limit
  const ready = loaded && !tooLong && !!note.trim() && target.enabled
  return html`<section className="lw-action" aria-labelledby=${id + '-title'}>
    <div className="lw-editor-head">
      <h3 id=${id + '-title'}>이 의견으로 다시 기획</h3>
      <span id=${id + '-subject'} title=${subject}>${subject}</span>
      ${loaded && html`<small id=${id} data-over=${tooLong || undefined}>${note.length} / ${limit}자</small>`}
    </div>
    ${error ? html`<p role="alert">${error}</p>` : !loaded
      ? html`<p role="status">저장한 의견을 불러오고 있습니다.</p>`
      : html`
        <label htmlFor=${id + '-opinion'}>기획 담당자에게 전할 의견</label>
        <textarea ref=${field} id=${id + '-opinion'} rows=${3} required value=${note}
          aria-describedby=${id + '-subject ' + id} aria-invalid=${tooLong}
          onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => change(e.currentTarget.value)} />
        ${tooLong && html`<p className="lw-warning" role="alert">의견을 ${note.length - limit}자 줄여 주세요.</p>`}
        <dl id=${id + '-terms'} className="lw-terms">
          <div><dt>기획 비용</dt><dd>기존 질문과 두 안, 위 의견을 외부 모델에 보내 새 기획 두 안을 받습니다. 모델 사용료가 발생할 수 있습니다.</dd></div>
          <div><dt>제작과 공개</dt><dd>직접 고른 뒤에만 제작합니다. 지금은 작품을 제출하거나 대화에 알리지 않습니다.</dd></div>
        </dl>`}
    <div className="lw-row">
      <button type="button" className="btn-ghost" onClick=${cancel}>취소</button>
      ${error && html`<button type="button" className="btn-ghost" onClick=${() => { cancel(); target.refresh() }}>진행 상황 다시 읽기</button>`}
      ${loaded && html`<button type="button" className="btn-primary" aria-describedby=${id + '-terms'}
        disabled=${!ready} onClick=${() => { if (ready && currentAdmin(target.epoch)) confirm(note.trim()) }}>
        기획 비용에 동의하고 두 안 요청</button>`}
    </div>
  </section>`
}
