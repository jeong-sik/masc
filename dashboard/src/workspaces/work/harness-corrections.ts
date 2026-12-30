import { useEffect, useState, type SyntheticEvent } from 'react'
import { createPortal } from 'react-dom'
import { graphql } from 'react-relay'
import type { HarnessCorrectionsQuery } from '../../__generated__/HarnessCorrectionsQuery.graphql'
import { DialogOverlay } from '../../components/common/dialog'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, canManageWorkspaceContent, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { followReads } from '../../core/observer-notice'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { accessLost, apiMutate } from '../../core/transport'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { isRecord } from '../../lib/type-guards'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { SubmissionNote, useSubmissionNote } from './harness-submission'

const query = graphql`
  query HarnessCorrectionsQuery {
    harnessCorrections {
      unreadableRecordCount
      recent {
        verdict { taskId taskTitle agentName timestamp evaluatorRuntime decision reason notesHash }
        latestReadableLabel { decision timestamp sharesSubmittedNote }
      }
    }
  }
`

type History = HarnessCorrectionsQuery['response']['harnessCorrections']
type Decision = History['recent'][number]['verdict']['decision']
type Choice = 'approve' | 'reject'
type Submitted = { hash: string; choice: Choice; shared: boolean }
type FollowUp =
  | (Submitted & { kind: 'accepted'; followUp: 'completed' | 'unconfirmed' })
  | { kind: 'uncertain'; hash: string; reason: string }
  | { kind: 'refresh'; hash: string; reason: string }
type Panel =
  | { kind: 'reading'; after?: FollowUp }
  | { kind: 'failed'; after?: FollowUp }
  | { kind: 'denied'; accepted: boolean; after?: never }
  | { kind: 'ready'; history: History; selected: string; after?: FollowUp }

function decisionText(decision: Decision): string {
  if (decision === 'APPROVE') return '승인'
  if (decision === 'REJECT') return '반려'
  return '알 수 없는 판정'
}

function confirmation(value: unknown, sent: Submitted): FollowUp | null {
  if (!isRecord(value) || value.ok !== true || value.state !== 'recorded'
    || 'error' in value || 'error_code' in value || ('success' in value && value.success !== true)
    || value.notes_hash !== sent.hash || value.verdict !== sent.choice
    || value.shares_submitted_note !== sent.shared
    || (value.follow_up !== 'completed' && value.follow_up !== 'unconfirmed')) return null
  return { kind: 'accepted', ...sent, followUp: value.follow_up }
}

// Saving appends a row. It can move a verdict out of the window or race
// with a later correction, so a successful write and the next read differ.
function receiptText(panel: Panel, saved: FollowUp): string | null {
  if (saved.kind === 'refresh') {
    if (panel.kind !== 'ready') return null
    return panel.selected
      ? '최근 판정을 다시 읽었습니다. 기록할 판정을 선택하세요.'
      : '선택한 제출이 최근 목록에서 빠졌습니다.'
  }
  if (saved.kind === 'uncertain') {
    return panel.kind === 'ready' && !panel.selected
      ? '이 제출은 최근 목록에 없어 저장 결과를 확인할 수 없습니다.'
      : '저장 여부는 알 수 없습니다. 최근 관리자 판정을 확인하세요.'
  }
  const expected = saved.choice === 'approve' ? 'APPROVE' : 'REJECT'
  const prefix = `${decisionText(expected)} 판정을 기록했습니다.`
    + (saved.followUp === 'unconfirmed' ? ' 후속 처리 결과는 확인되지 않았습니다.' : '')
  if (panel.kind !== 'ready') return prefix
  const label = panel.history.recent.find(row => row.verdict.notesHash === saved.hash)?.latestReadableLabel
  if (!label) return `${prefix} 지금 보이는 기록에서는 이 제출의 판정을 확인할 수 없습니다.`
  if (label.decision !== expected) return `${prefix} 최근에 읽은 판정은 다릅니다.`
  if (label.sharesSubmittedNote !== saved.shared) return `${prefix} 다시 읽은 제출문 공유 선택은 다릅니다.`
  return `${prefix} 다시 읽은 판정과 일치합니다.`
}

export function HarnessCorrections() {
  if (!canManageWorkspaceContent(authSession.value)) return null
  const epoch = sessionEpoch.value
  return html`<${CorrectionDialog} key=${epoch} epoch=${epoch} />`
}

function CorrectionDialog({ epoch }: { epoch: number }) {
  const read = useLatestRead()
  const note = useSubmissionNote()
  const write = useOneWrite<'save'>()
  const [panel, setPanel] = useState<Panel | null>(null)
  const [choice, setChoice] = useState<Choice | null>(null)
  const [reason, setReason] = useState('')
  const [failure, setFailure] = useState<'refused' | 'uncertain' | 'changed' | null>(null)
  const [changed, setChanged] = useState(false)
  const open = panel !== null
  useEffect(() => open
    ? followReads(['harness_corrections'], () => setChanged(true))
    : undefined, [open])
  const allowed = () => isEpochCurrent(epoch) && canManageWorkspaceContent(authSession.peek())
  const busy = write.running !== null

  function resetDraft() {
    note.clear()
    setChoice(null)
    setReason('')
    setFailure(null)
  }

  function close() {
    if (write.inFlight()) return
    read.drop()
    resetDraft()
    setPanel(null)
  }

  function load(after?: FollowUp) {
    if (!allowed()) return
    resetDraft()
    setChanged(false)
    setPanel({ kind: 'reading', after })
    void read.run(async (signal, wanted) => {
      const result = await fetchRelaySnapshot<HarnessCorrectionsQuery>(
        query, {}, { signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      if (!wanted() || !allowed()) return
      if (!result.ok) {
        setPanel(accessLost(result.error)
          ? { kind: 'denied', accepted: after?.kind === 'accepted' }
          : { kind: 'failed', after })
        return
      }
      const history = result.value.harnessCorrections
      const target = after
        ? history.recent.find(row => row.verdict.notesHash === after.hash)
        : history.recent[0]
      if (after && after.kind !== 'accepted' && target) setReason(after.reason)
      setPanel({ kind: 'ready', history, selected: target?.verdict.notesHash ?? '', after })
    })
  }

  const history = panel?.kind === 'ready' ? panel.history : null
  const receipt = panel?.after && receiptText(panel, panel.after)
  const selected = panel?.kind === 'ready' ? panel.selected : ''
  const row = history?.recent.find(item => item.verdict.notesHash === selected)
  const verdict = row?.verdict
  const label = row?.latestReadableLabel
  const needsRead = failure === 'uncertain' || failure === 'changed'

  function openNote() {
    if (!allowed() || !verdict || needsRead || write.inFlight()) return
    note.load(verdict.notesHash, () => {
      resetDraft()
      setPanel({ kind: 'denied', accepted: panel?.after?.kind === 'accepted' })
    })
  }

  function submit(event: SyntheticEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!allowed() || !verdict || !choice || !reason.trim() || needsRead || note.loading) return
    const excerpt = note.selected(verdict.notesHash)
    const sent: Submitted = { hash: verdict.notesHash, choice, shared: excerpt !== null }
    void write.run('save', async wanted => {
      setFailure(null)
      setPanel(state => state?.kind === 'ready' ? { ...state, after: undefined } : state)
      const result = await apiMutate<unknown>('POST', '/api/v1/dashboard/harness-label', {
        notes_hash: sent.hash, verdict: sent.choice, reason: reason.trim(),
        ...(excerpt === null ? {} : { shared_note: excerpt }),
      }, { timeoutMs: DEFAULT_POST_TIMEOUT_MS })
      if (!wanted() || !allowed()) return
      const saved = result.ok && confirmation(result.value, sent)
      if (saved) {
        load(saved)
      } else if (!result.ok && accessLost(result.error)) {
        resetDraft()
        setPanel({ kind: 'denied', accepted: false })
      } else if (!result.ok && result.error.kind === 'conflict_cas' && sent.shared) {
        note.clear()
        setFailure('changed')
      } else {
        const refused = !result.ok && (result.error.kind === 'validation' || result.error.kind === 'csrf_rejected')
        setFailure(refused ? 'refused' : 'uncertain')
      }
    })
  }

  function chooseTarget(event: SyntheticEvent<HTMLSelectElement>) {
    if (panel?.kind !== 'ready' || write.inFlight()) return
    resetDraft()
    setPanel({ kind: 'ready', history: panel.history, selected: event.currentTarget.value })
  }

  if (!allowed()) return null
  return html`
    <button type="button" className="btn-ghost self-start" aria-haspopup="dialog"
      onClick=${() => load()}>모델 판정 바로잡기</button>
    ${panel && createPortal(html`
      <${DialogOverlay} labelledBy="correction-title" onClose=${close}
        overlayClass="fixed inset-0 z-[var(--z-modal)] grid grid-cols-1 grid-rows-1 place-items-center bg-black/60 p-4"
        panelClass="min-h-0 max-h-full min-w-0 w-full max-w-xl overflow-auto rounded-[var(--r-2)] bg-[var(--dialog-panel-bg)] shadow-[var(--shadow-3)]">
        <form className="wk-form [overflow-wrap:anywhere]" onSubmit=${submit}>
          <div className="wk-actions justify-between">
            <h2 className="wk-heading" id="correction-title">모델 판정 바로잡기</h2>
            <button type="button" className="btn-ghost" onClick=${close} disabled=${busy}>닫기</button>
          </div>
          ${receipt && html`<p role="status" className="wk-notice wk-notice--info">${receipt}</p>`}
          ${panel.kind === 'reading' && html`<p role="status">최근 판정을 읽고 있습니다.</p>`}
          ${panel.kind === 'denied' && html`
            <p role="alert" className="wk-notice wk-notice--err">
              ${panel.accepted && '저장은 완료됐습니다. '}
              판정 기록에 접근할 수 없습니다. 관리자 권한을 확인하세요.
            </p>
          `}
          ${panel.kind === 'failed' && html`
            <p role="alert" className="wk-notice wk-notice--err">판정을 읽지 못했습니다. 연결 상태와 판정 폴더, 날짜별 파일 이름, 읽기 권한을 확인하세요.</p>
            <button type="button" className="btn-ghost" onClick=${() => load(panel.after)}>판정 다시 읽기</button>
          `}
          ${history && changed && !needsRead && !busy && html`
            <div className="wk-notice wk-notice--warn" role="status">
              판정 기록이 바뀌었을 수 있습니다. 다시 읽으면 같은 제출에 적은 이유가 남습니다.
              <button type="button" className="btn-ghost"
                onClick=${() => load(verdict && { kind: 'refresh', hash: verdict.notesHash, reason })}>판정 다시 읽기</button>
            </div>
          `}
          ${history && history.unreadableRecordCount > 0 && html`
            <p role="alert" className="wk-notice wk-notice--warn">
              기록 ${history.unreadableRecordCount}줄을 읽지 못해 다음 심사에 예시를 보내지 않습니다.
              아래 판정은 읽을 수 있는 기록만 반영합니다.
            </p>
          `}
          ${history && history.recent.length === 0 && html`<p>최근 기록에 읽을 수 있는 모델 판정이 없습니다.</p>`}
          ${history && history.recent.length > 0 && html`
            <div className="wk-field">
              <label htmlFor="correction-target">최근 모델 판정</label>
              <select id="correction-target" className="wk-select w-full" disabled=${busy || needsRead}
                value=${selected} onChange=${chooseTarget}>
                ${!selected && html`<option value="" disabled>다른 제출을 선택하세요</option>`}
                ${history.recent.map(({ verdict: item }) => html`
                  <option key=${item.notesHash} value=${item.notesHash}>
                    ${item.taskTitle} · ${item.taskId} · ${formatDateTimeKo(item.timestamp)}
                  </option>
                `)}
              </select>
            </div>
          `}
          ${verdict && html`
            <section className="wk-field" aria-label="선택한 제출">
              <strong>${verdict.taskTitle}</strong>
              <p className="wk-muted-sm">${verdict.taskId} · ${verdict.agentName} · ${formatDateTimeKo(verdict.timestamp)}</p>
              <details className="wk-muted-sm"><summary>제출 식별자</summary><code>${verdict.notesHash}</code></details>
              <p>모델 판정 · <strong>${decisionText(verdict.decision)}</strong> · ${verdict.evaluatorRuntime}</p>
              <p className="whitespace-pre-wrap">${verdict.reason || '모델이 이유를 남기지 않았습니다.'}</p>
              <p>마지막으로 읽은 관리자 판정 · ${label
                ? `${decisionText(label.decision)} · ${formatDateTimeKo(label.timestamp)}`
                : '최근 1,000줄에 읽을 수 있는 판정 없음'}</p>
            </section>
            <p className="wk-muted-sm">
              제출 식별자마다 마지막 판정을 씁니다. Task 상태는 바뀌지 않습니다.
            </p>
            <${SubmissionNote} note=${note} disabled=${busy || needsRead}
              previouslyShared=${label?.sharesSubmittedNote === true} onOpen=${openNote} />
            <fieldset disabled=${busy || needsRead} className="wk-actions">
              <legend className="wk-section-title">이 제출에 맞는 판정</legend>
              ${(['approve', 'reject'] as const).map(value => html`
                <label key=${value} className="inline-flex items-center gap-2 py-2">
                  <input type="radio" name="correction" required value=${value} checked=${choice === value}
                    onChange=${() => setChoice(value)} />
                  ${value === 'approve' ? '승인' : '반려'}
                </label>
              `)}
            </fieldset>
            <div className="wk-field">
              <label htmlFor="correction-reason">판정 이유 (필수)</label>
              <textarea id="correction-reason" className="wk-textarea" rows=${2} value=${reason}
                required disabled=${busy || needsRead}
                onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => setReason(event.currentTarget.value)} />
              <p className="wk-muted-sm">이유는 기록에 남고 심사 모델에는 보내지 않습니다.</p>
            </div>
            ${failure && html`<p role="alert" className="wk-notice wk-notice--err">${failure === 'changed'
              ? '선택한 글과 제출문이 일치하지 않아 기록하지 않았습니다. 판정을 다시 읽어 주세요.'
              : failure === 'uncertain' ? '저장 결과를 확인할 수 없습니다. 다시 보내기 전에 최근 판정을 확인하세요.'
              : '판정이 거절됐습니다. 입력 내용과 로그인 상태를 확인하세요.'}</p>`}
            <div className="wk-actions justify-end">
              ${needsRead ? html`
                <button type="button" className="btn-ghost"
                  onClick=${() => load({ kind: failure === 'changed' ? 'refresh' : 'uncertain', hash: verdict.notesHash, reason })}>판정 다시 읽기</button>
              ` : html`
                <button type="submit" className="btn-primary" onKeyDown=${preventRepeatedEnter}
                  disabled=${busy || note.loading || !choice || !reason.trim()}>${busy ? '기록 중…' : '판정 기록'}</button>
              `}
            </div>
          `}
        </form>
      <//>
    `, document.body)}
  `
}
