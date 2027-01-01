import { useId, useState, type ChangeEvent } from 'react'
import { Check, CheckCircle2, ChevronRight, Send, X } from 'lucide-react'
import { html } from '../../lib/html'
import { drawnText } from '../../components/common/approval-payload-view'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { askReturnNote } from '../../lib/ask-return-note'
import { approvalPhaseView, decisionSourceBadge, KEEPER_ANSWER_LOCKED } from '../../lib/gate-approval-labels'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { entityPath, inboxItemPath, ROUTE } from '../../routes/paths'
import { ApprovalInputPreview, GateInputPreview } from '../work/approval-input-preview'
import { resolveOutsideTextEnvelope } from '../work/outside-text-question'
import { formatIdentityArguments } from './connector-identity-arguments'
import { RecordedAnswers } from './connector-recorded-answers'
import type { TimelineAsk } from './connector-questions'
import type { TimelineDecision } from './connector-decision-model'
import { settlementLabels } from './tool-approval-outcome'
import type { Answer, DecisionControls } from './connector-decision-read'
import { ConnectorInputPanel } from './connector-input-panel'
import './connector-decision-panel.css'

type Props = { row: TimelineDecision; controls: DecisionControls }
const format = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'medium' })
function when(seconds: number) {
  const time = new Date(seconds * 1000)
  return Number.isFinite(time.getTime()) ? format.format(time) : '시각 미기록'
}

function Question({ question: q, context, response, update, readonly }: {
  question: TimelineAsk['questions'][number]
  context?: TimelineAsk['context']
  response?: Answer
  update: (next?: Answer) => void
  readonly: boolean
}) {
  const inputId = useId()
  const chosen = response?.kind === 'chose' ? response.choice_ids : []
  const multiple = q.mode === 'MULTI'
  return html`<fieldset className="ct-question">
    <legend>${q.header} <small>${multiple ? '복수 선택' : '단일 선택'}</small></legend>
    ${context && html`<${MarkdownContent} class="ct-context" text=${context} />`}
    <${MarkdownContent} text=${q.prompt} class="ct-prose" />
    <div className="ct-answers">
      ${q.choices.map(c => {
        const active = chosen.includes(c.choiceId)
        const choose = () => {
          const next = active ? chosen.filter(id => id !== c.choiceId)
            : multiple ? [...chosen, c.choiceId] : [c.choiceId]
          update(next.length ? { kind: 'chose', choice_ids: next } : undefined)
        }
        return html`<div className="ct-answer" key=${c.choiceId} data-active=${active}>
          <button type="button" disabled=${readonly} aria-pressed=${active} onClick=${choose}>
            <span className="ct-check" data-multiple=${multiple}>${active && html`<${Check} size=${13} aria-hidden="true" />`}</span>
            <bdi>${c.label}</bdi>
          </button>
          ${c.description && html`<${MarkdownContent} text=${c.description} class="ct-choice-description" />`}
        </div>`
      })}
    </div>
    ${!readonly && html`<div className="ct-write">
      ${q.freeText.allowed && html`<label htmlFor=${inputId}>직접 입력
        <textarea id=${inputId} rows=${2} placeholder=${q.freeText.hint ?? '선택지 대신 보낼 답변'}
          value=${response?.kind === 'wrote' ? response.text : ''}
          onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => update(e.currentTarget.value
            ? { kind: 'wrote', text: e.currentTarget.value } : undefined)} />
      </label>`}
      <button className="ct-skip" type="button" aria-pressed=${response?.kind === 'skipped'}
        onClick=${() => update(response?.kind === 'skipped' ? undefined : { kind: 'skipped' })}>건너뛰기</button>
    </div>`}
  </fieldset>`
}

function Ask({ row, controls, ask }: Props & { ask: TimelineAsk }) {
  const [expanded, setExpanded] = useState(false)
  const draft = controls.drafts.get(row.id)
  const replies = draft?.at === ask.askedAt ? draft.replies : new Map<string, Answer>()
  const res = ask.resolution
  const writable = controls.canWrite(row)
  const answers = ask.questions.flatMap<{ question_id: string; response: Answer }>(q => {
    const response = replies.get(q.questionId)
    if (!response) return []
    if (response.kind === 'wrote') {
      if (!q.freeText.allowed || !response.text.trim()) return []
      return [{ question_id: q.questionId, response: { kind: 'wrote' as const, text: response.text.trim() } }]
    }
    if (response.kind === 'chose' && (!response.choice_ids.length || (!response.choice_ids.every(id =>
      q.choices.some(choice => choice.choiceId === id))) || (q.mode === 'SINGLE' && response.choice_ids.length !== 1))) return []
    return [{ question_id: q.questionId, response }]
  })
  const body = html`<div className="ct-questions">
    ${ask.questions.length > 1 && ask.context && html`<${MarkdownContent} class="ct-context" text=${ask.context} />`}
    ${ask.questions.map(q => html`<${Question} key=${q.questionId} question=${q} readonly=${!writable}
      context=${ask.questions.length === 1 ? ask.context : undefined}
      response=${res.__typename === 'KeeperAskOpen' ? replies.get(q.questionId) : undefined}
      update=${(next?: Answer) => controls.answer(row.id, ask.askedAt, q.questionId, next)} />`)}
  </div>`
  if (res.__typename !== 'KeeperAskOpen') {
    return html`<details className="ct-ask-record" onToggle=${(event: { currentTarget: HTMLDetailsElement }) => setExpanded(event.currentTarget.open)}>
      <summary>${when(ask.askedAt)} 요청 · ${res.__typename === 'KeeperAskAnswered'
        ? `${res.answeredQuestionIds.length}개 답변 기록 · 질문과 선택 보기` : '질문 철회 · 질문 보기'}</summary>
      ${expanded && html`<${RecordedAnswers} key=${JSON.stringify([ask.askId, ask.askedAt, row.ts])}
        ask=${ask} personal=${controls.personal} />`}
    </details>`
  }
  return html`<fieldset className="ct-decision-form" disabled=${!controls.fresh(row) || controls.sending !== null}>
    ${body}
    ${ask.viewerCanAnswer !== true && html`<p className="ct-notice">${ask.viewerCanAnswer === false
      ? KEEPER_ANSWER_LOCKED : '이 질문에 답할 권한을 확인하지 못했습니다.'}</p>`}
    ${writable && askReturnNote(ask.returnsTo) && html`<p className="ct-notice">${askReturnNote(ask.returnsTo)}</p>`}
    ${writable && html`<div className="ct-submit">
      <span>
        ${ask.questions.length > 1 && html`<progress className="ct-progress" aria-label="질문 응답 진행률"
          max=${ask.questions.length} value=${answers.length} />`}
        ${answers.length} / ${ask.questions.length} 응답
      </span>
      <button type="button" data-action="send" disabled=${answers.length !== ask.questions.length}
        onClick=${() => void controls.submit(row, { kind: 'ask', answers })}>
        <${Send} size=${14} aria-hidden="true" />${controls.sending === row.id ? '기록 중…' : '답변 보내기'}
      </button>
    </div>`}
  </fieldset>`
}

function Approval({ row, controls }: Props) {
  const { decision } = row
  if (decision.kind === 'ask' || decision.kind === 'input') return null
  if (decision.kind === 'settled') {
    return html`<div>
      <strong>${settlementLabels[decision.result][1]}</strong>
      <p>${when(decision.askedAt)} 요청 → ${row.ts && when(row.ts)} 처리</p>
      <small>도구 실행 결과는 해당 호출 기록에서 확인하세요.</small>
    </div>`
  }
  if (decision.kind === 'resolved') {
    const { decision_source, actor, decision_reason, summary_status } = decision.item
    return html`<div>
      <strong>${decisionSourceBadge(decision_source)?.label}</strong> ${actor && html`<bdi>${actor}</bdi>`}
      ${decision_reason && html`<${MarkdownContent} text=${decision_reason} class="ct-prose" />`}
      ${summary_status.status === 'available' && html`<details><summary>판정 근거</summary>
        <${MarkdownContent} text=${summary_status.summary.rationale} class="ct-prose" />
      </details>`}
    </div>`
  }
  const gate = decision.kind === 'gate' ? decision.item : null
  const reason = controls.gateReason(row)
  const tool = decision.kind === 'approval' ? decision.item : null
  const brief = gate?.summary_status.status === 'available' ? gate.summary_status.summary : null
  const input = decision.kind === 'gate' ? decision.inputSource : decision.item.args
  const preview = { label: '요청 인자', testId: 'ct-tool-args' }
  const gateEnvelope = decision.kind === 'gate' && !decision.identity
    ? resolveOutsideTextEnvelope(decision.item.tool_name, input, decision.item.original_input)
    : null
  const gateHeld = gateEnvelope?.held ?? null
  const gateFormatMasked = decision.kind === 'gate'
    ? (decision.identity
      ? formatIdentityArguments
      : decision.item.tool_name === 'identity_call'
        ? null
        : undefined)
    : undefined
  return html`<div className="ct-decision-form">
    ${gate && html`<strong>${gate.phase === 'queued' && row.outcome === 'waiting'
      ? '사람의 답을 기다립니다' : approvalPhaseView(gate.phase).detail}</strong>`}
    ${tool && html`<small>${tool.timeoutSec === null ? '응답 대기 중 (만료 없음)' : `응답 기한 · ${when(tool.askedAt + tool.timeoutSec)}`}</small>`}
    ${gateHeld && (gateHeld.tool || gateHeld.effect || gateHeld.sources.length > 0) && html`
      <dl className="ct-outside-text" data-testid="ct-outside-text">
        ${gateHeld.tool && html`<div><dt>실행할 도구</dt><dd><code>${drawnText(gateHeld.tool)}</code></dd></div>`}
        ${gateHeld.effect && html`<div><dt>하려는 일</dt><dd>${approvalRuleLabel(gateHeld.effect)}</dd></div>`}
        ${gateHeld.sources.length > 0 && html`<div><dt>이 대화에서 읽은 글</dt><dd>${gateHeld.sources.join(' · ')}</dd></div>`}
      </dl>
    `}
    ${[tool?.question, tool?.because, brief?.context_summary, ...brief?.key_questions ?? [], brief?.rationale]
      .map((text, i) => text && html`<${MarkdownContent} key=${i} text=${text} class="ct-prose" />`)}
    ${input && (decision.kind === 'gate'
      ? html`<${GateInputPreview} key=${row.id} ...${preview} input=${gateEnvelope?.input ?? input} inputMasked=${decision.item.input_masked === true}
          original=${gateEnvelope ? gateEnvelope.original : decision.item.original_input} whole=${gateEnvelope?.whole ?? null} formatMasked=${gateFormatMasked} />`
      : html`<${ApprovalInputPreview} key=${row.id} ...${preview} source=${input} />`)}
    ${input === null && html`<p>요청 인자 원문이 제공되지 않았습니다.</p>`}
    ${tool && !tool.viewerCanAnswer && html`<p className="ct-notice">${KEEPER_ANSWER_LOCKED}</p>`}
    ${controls.canWrite(row) && html`<fieldset className="ct-submit" disabled=${!controls.fresh(row) || controls.sending !== null}>
      ${gate && html`<label>거절 사유
        <input type="text" placeholder="거절 시 필수" value=${reason}
          onChange=${(e: ChangeEvent<HTMLInputElement>) => controls.setGateReason(row, e.currentTarget.value)} /></label>`}
      <div className="ct-approval-actions">
        <button type="button" data-action="deny" disabled=${!!gate && !reason.trim()}
          onClick=${() => void controls.submit(row, gate ? { kind: 'gate', decision: 'reject', reason: reason.trim() }
            : { kind: 'approval', decision: 'deny' })}><${X} size=${15} aria-hidden="true" />거절</button>
        <button type="button" data-action="allow"
          onClick=${() => void controls.submit(row, { kind: decision.kind, decision: 'approve' })}>
          <${CheckCircle2} size=${15} aria-hidden="true" />이번만 승인</button>
      </div>
    </fieldset>`}
  </div>`
}

export function DecisionPanel({ row, controls }: Props) {
  const { decision } = row
  if (decision.kind === 'input') {
    return html`<div className="ct-content ct-decision" data-state=${row.outcome}>
      <${ConnectorInputPanel} item=${decision.item} row=${row} controls=${controls} />
    </div>`
  }
  const taskId = row.scopes.find(scope => scope.group === 'task')?.label
  const goalId = row.scopes.find(scope => scope.group === 'goal')?.label
  const inbox = decision.kind === 'ask' ? inboxItemPath('keeper_ask', row.requestId, row.keeper) : ROUTE.workInbox
  return html`<div className="ct-content ct-decision" data-state=${row.outcome}>
    ${decision.kind === 'ask'
      ? html`<${Ask} row=${row} ask=${decision.item} controls=${controls} />`
      : html`<${Approval} row=${row} controls=${controls} />`}
    <div className="ct-decision-meta">
      ${row.outcome === 'waiting' && !controls.canWrite(row) && html`<span>읽기 전용</span>`}
      ${taskId && html`<a data-scope="task" href=${'#' + entityPath(ROUTE.workTasks, taskId)}>Task 열기</a>`}
      ${goalId && html`<a data-scope="goal" href=${'#' + entityPath(ROUTE.workGoals, goalId)}>Goal 열기</a>`}
      <code>${row.requestId}</code>
      ${row.outcome === 'waiting' && html`<a href=${'#' + inbox}>${resolveCopy(NAV_SUBTAB_COPY.inbox)} <${ChevronRight} size=${13} aria-hidden="true" /></a>`}
    </div>
  </div>`
}
