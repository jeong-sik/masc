import { useState, type SyntheticEvent } from 'react'
import { createPortal } from 'react-dom'
import { graphql } from 'react-relay'
import type { HarnessCorrectionsQuery } from '../../__generated__/HarnessCorrectionsQuery.graphql'
import { DialogOverlay } from '../../components/common/dialog'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, canManageWorkspaceContent, isEpochCurrent } from '../../core/auth'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { accessLost, apiMutate } from '../../core/transport'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { isRecord } from '../../lib/type-guards'
import { useLatestRead, useOneWrite } from '../../lib/use-request'

const query = graphql`
  query HarnessCorrectionsQuery {
    harnessCorrections {
      unreadableRecordCount
      recent {
        verdict { taskId taskTitle agentName timestamp evaluatorRuntime decision reason notesHash }
        latestReadableLabel { decision timestamp }
      }
    }
  }
`

type History = HarnessCorrectionsQuery['response']['harnessCorrections']
type Decision = History['recent'][number]['verdict']['decision']
type Choice = 'approve' | 'reject'
type FollowUp =
  | { kind: 'accepted'; hash: string; choice: Choice }
  | { kind: 'uncertain'; hash: string; reason: string }
type Panel =
  | { kind: 'reading'; after?: FollowUp }
  | { kind: 'failed'; denied: boolean; after?: FollowUp }
  | { kind: 'ready'; history: History; selected: string; after?: FollowUp }

function decisionText(decision: Decision): string {
  if (decision === 'APPROVE') return '승인'
  if (decision === 'REJECT') return '반려'
  return '알 수 없는 판정'
}

// Saving appends a row. It can move a verdict out of the window or race
// with a later correction, so a successful write and the next read differ.
function receiptText(panel: Panel, saved: FollowUp): string {
  if (saved.kind === 'uncertain') {
    return panel.kind === 'ready' && !panel.selected
      ? '이 제출은 최근 목록에 없어 저장 결과를 확인할 수 없습니다.'
      : '저장 여부는 알 수 없습니다. 최근 관리자 판정을 확인하세요.'
  }
  const expected = saved.choice === 'approve' ? 'APPROVE' : 'REJECT'
  const prefix = `${decisionText(expected)} 판정을 기록했습니다.`
  if (panel.kind !== 'ready') return prefix
  const label = panel.history.recent.find(row => row.verdict.notesHash === saved.hash)?.latestReadableLabel
  if (!label) return `${prefix} 지금 보이는 기록에서는 이 제출의 판정을 확인할 수 없습니다.`
  if (label.decision !== expected) return `${prefix} 최근에 읽은 판정은 다릅니다.`
  return `${prefix} 다시 읽은 판정과 일치합니다.`
}

export function HarnessCorrections({ epoch }: { epoch: number }) {
  const read = useLatestRead()
  const write = useOneWrite<'save'>()
  const [panel, setPanel] = useState<Panel | null>(null)
  const [choice, setChoice] = useState<Choice | null>(null)
  const [reason, setReason] = useState('')
  const [failure, setFailure] = useState<'refused' | 'uncertain' | null>(null)
  const allowed = () => isEpochCurrent(epoch) && canManageWorkspaceContent(authSession.peek())
  const busy = write.running !== null

  function resetDraft() {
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
    setPanel({ kind: 'reading', after })
    void read.run(async (signal, wanted) => {
      const result = await fetchRelaySnapshot<HarnessCorrectionsQuery>(
        query, {}, { signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      if (!wanted() || !allowed()) return
      if (!result.ok) {
        const denied = accessLost(result.error)
        setPanel({ kind: 'failed', denied, after: denied ? undefined : after })
        return
      }
      const history = result.value.harnessCorrections
      const target = after
        ? history.recent.find(row => row.verdict.notesHash === after.hash)
        : history.recent[0]
      if (after?.kind === 'uncertain' && target) setReason(after.reason)
      setPanel({ kind: 'ready', history, selected: target?.verdict.notesHash ?? '', after })
    })
  }

  const history = panel?.kind === 'ready' ? panel.history : null
  const selected = panel?.kind === 'ready' ? panel.selected : ''
  const row = history?.recent.find(item => item.verdict.notesHash === selected)
  const verdict = row?.verdict
  const label = row?.latestReadableLabel
  const uncertain = failure === 'uncertain'

  function submit(event: SyntheticEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!allowed() || !verdict || !choice || !reason.trim() || uncertain) return
    const saved: FollowUp = { kind: 'accepted', hash: verdict.notesHash, choice }
    void write.run('save', async wanted => {
      setFailure(null)
      setPanel(state => state?.kind === 'ready' ? { ...state, after: undefined } : state)
      const result = await apiMutate<unknown>('POST', '/api/v1/dashboard/harness-label', {
        notes_hash: saved.hash, verdict: saved.choice, reason: reason.trim(),
      }, { timeoutMs: DEFAULT_POST_TIMEOUT_MS })
      if (!wanted() || !allowed()) return
      if (result.ok && isRecord(result.value) && result.value.ok === true) {
        load(saved)
      } else if (!result.ok && accessLost(result.error)) {
        resetDraft()
        setPanel({ kind: 'failed', denied: true })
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
        overlayClass="fixed inset-0 z-[var(--z-modal)] grid place-items-center bg-black/60 p-4"
        panelClass="max-h-[90dvh] min-w-0 w-full max-w-xl overflow-auto rounded-[var(--r-2)] bg-[var(--dialog-panel-bg)] shadow-[var(--shadow-3)]">
        <form className="wk-form [overflow-wrap:anywhere]" onSubmit=${submit}>
          <div className="wk-actions justify-between">
            <h2 className="wk-heading" id="correction-title">모델 판정 바로잡기</h2>
            <button type="button" className="btn-ghost" onClick=${close} disabled=${busy}>닫기</button>
          </div>
          ${panel.after && html`<p role="status" className="wk-notice wk-notice--info">${receiptText(panel, panel.after)}</p>`}
          ${panel.kind === 'reading' && html`<p role="status">최근 판정을 읽고 있습니다.</p>`}
          ${panel.kind === 'failed' && html`
            <p role="alert" className="wk-notice wk-notice--err">${panel.denied
              ? '판정 기록에 접근할 수 없습니다. 관리자 권한을 확인하세요.'
              : '판정을 읽지 못했습니다. 연결 상태와 판정 폴더, 날짜별 파일 이름, 읽기 권한을 확인하세요.'}</p>
            <button type="button" className="btn-ghost" onClick=${() => load(panel.after)}>판정 다시 읽기</button>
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
              <select id="correction-target" className="wk-select w-full" disabled=${busy || uncertain}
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
              <p>관리자 판정 · ${label
                ? `${decisionText(label.decision)} · ${formatDateTimeKo(label.timestamp)}`
                : '최근 1,000줄에 읽을 수 있는 판정 없음'}</p>
            </section>
            <p className="wk-muted-sm">
              제목과 제출 내용이 같으면 다른 Task에도 마지막 판정을 함께 씁니다.
              Task 상태는 바뀌지 않습니다.
            </p>
            <fieldset disabled=${busy || uncertain} className="wk-actions">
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
                required disabled=${busy || uncertain}
                onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => setReason(event.currentTarget.value)} />
              <p className="wk-muted-sm">이유는 기록에 남고 심사 모델에는 보내지 않습니다.</p>
            </div>
            ${failure && html`<p role="alert" className="wk-notice wk-notice--err">${uncertain
              ? '저장 결과를 확인할 수 없습니다. 다시 보내기 전에 최근 판정을 확인하세요.'
              : '판정이 거절됐습니다. 입력 내용과 로그인 상태를 확인하세요.'}</p>`}
            <div className="wk-actions justify-end">
              ${uncertain ? html`
                <button type="button" className="btn-ghost"
                  onClick=${() => load({ kind: 'uncertain', hash: verdict.notesHash, reason })}>판정 다시 읽기</button>
              ` : html`
                <button type="submit" className="btn-primary" onKeyDown=${preventRepeatedEnter}
                  disabled=${busy || !choice || !reason.trim()}>${busy ? '기록 중…' : '판정 기록'}</button>
              `}
            </div>
          `}
        </form>
      <//>
    `, document.body)}
  `
}
