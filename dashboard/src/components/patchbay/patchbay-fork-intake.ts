import { useCallback, useEffect, useId, useState } from 'react'
import { readParentForks, type ParentForks, type ForkIntake } from '../../api/keeper-fork-parent'
import { authSession, canAccessAdmin, sessionEpoch } from '../../core/auth'
import { observerSseInstanceId } from '../../core/observer'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import './patchbay-fork-intake.css'

const phases: Record<ForkIntake['phase'], string> = {
  waiting: '시작 대기', running: '실행 중', stopping: '중단 중',
  dispatching: '처리 중', ready: '결과 확정', joined: '큐 합류',
}
const outcomes: Record<NonNullable<ForkIntake['result']>, string> = {
  proposed: '제안', applied: '적용', failed: '실패', cancelled: '취소', uncertain: '결과 미확정',
}
type Target = {
  readonly keeper: string
  readonly parent: string
  readonly visit: (keeper: string, ref: string) => void
}

const clock = (at: number | null) => at === null ? '미확인' : formatDateTimeKo(at, true)

function interval(from: number | null, to: number | null) {
  if (from === null || to === null) return '미확인'
  return to < from ? '시각 역전' : (to - from).toLocaleString('ko-KR', { maximumFractionDigits: 3 }) + '초'
}

function Stages({ row, keeper, parent, visit }: Target & { row: ForkIntake }) {
  const opened = row.first_opening
  const receive = opened ? parent.slice(0, parent.lastIndexOf('#') + 1) + opened.turn : null
  const status = row.result ? outcomes[row.result] : phases[row.phase]
  return html`
    <li>
      <header><strong>분기 ${row.ticket} · ${status}</strong><span>시작 ${row.claim_count}회</span></header>
      <ol className="pb-fork-stages" aria-label=${'분기 ' + row.ticket + ' 진행 순서'}>
        <li><strong>요청</strong><span>${clock(row.created_at)}</span></li>
        <li><strong>${row.claim_count > 1 ? '마지막 시작' : '시작'}</strong><span>${clock(row.last_claim_at)}</span>
          <span>요청 후 ${interval(row.created_at, row.last_claim_at)}</span></li>
        <li><strong>결과 확정</strong><span>${clock(row.settled_at)}</span>
          <span>시작 후 ${interval(row.last_claim_at, row.settled_at)}</span></li>
        <li><strong>부모 큐 합류</strong><span>${clock(row.joined_at)}</span>
          <span>확정 후 ${interval(row.settled_at, row.joined_at)}</span></li>
        <li><strong>부모 턴 수신</strong>
          ${opened && receive ? html`
            <button className="pb-btn" type="button" title=${receive} onClick=${() => visit(keeper, receive)}>
              ${keeper} #${opened.turn} ↗
            </button>
            <span>${clock(opened.at)}</span>
            <span>합류 후 ${interval(row.joined_at, opened.at)}</span>
            ${row.observed_turns > 1 && html`<span>수신한 턴 ${row.observed_turns}개</span>`}
          ` : html`<span>수신 미확인</span>`}
        </li>
      </ol>
    </li>
  `
}

function ReadPage({ keeper, parent, visit, before, instance, pin, more }: Target & {
  before: string | null
  instance: string | null
  pin: (instance: string) => void
  more: (before: string) => void
}) {
  const [page, show] = useState<ParentForks | null>()
  const [requestedInstance] = useState(instance)
  useEffect(() => {
    const controller = new AbortController()
    void readParentForks(keeper, parent, before, requestedInstance, controller.signal).catch(() => null).then(result => {
      if (controller.signal.aborted) return
      if (result) pin(result.instance)
      show(result?.value ?? null)
    })
    return () => controller.abort()
  }, [keeper, parent, before, requestedInstance, pin])
  if (page === undefined) return html`<p role="status">분기 기록을 읽고 있습니다.</p>`
  if (!page) return html`<p role="alert">운영 Keeper 권한 또는 이 턴의 분기 기록을 확인할 수 없습니다.</p>`
  if (page.journal === 'absent') return html`<p role="note">분기 원장이 없습니다.</p>`
  if (!page.rows.length) return html`<p>이 턴에서 시작한 조사 분기를 찾지 못했습니다.</p>`
  return html`
    <p>같은 Keeper에서 나눈 조사 작업입니다. 같은 실행 이력과 분기 ID, 결과 영수증이 일치하는 수신 턴 중 확인된 첫 턴을 표시합니다.</p>
    ${page.turn_log === 'unavailable' && html`
      <p role="note">부모의 턴 기록을 읽지 못해 결과 수신 여부를 확인할 수 없습니다.</p>
    `}
    ${(page.turn_log === 'tail' || page.turn_log === 'partial') && html`
      <p role="note">확인할 수 있는 턴이 제한되어 더 이른 수신 기록이 빠질 수 있습니다.</p>
    `}
    <ol className="pb-fork-intakes" aria-label="부모 턴에서 시작한 조사 분기">
      ${page.rows.map(row => html`<${Stages} key=${row.ticket} row=${row} keeper=${keeper} parent=${parent} visit=${visit} />`)}
    </ol>
    <p>부모 턴이 결과를 받았어도 답변에 반영했는지는 확인되지 않습니다. 시작이 여러 번이면 마지막 시작 시각을 사용합니다.</p>
    ${page.next_before && html`<button type="button" className="pb-btn" onClick=${() => more(page.next_before!)}>이전 분기 보기</button>`}
  `
}

// Hold the first HTTP page's server instance for the cursor stack, even
// before the observer has received its first SSE frame.
function Browser({ target, instance, pin, release }: {
  target: Target; instance: string | null; pin: (instance: string) => void; release: () => void
}) {
  const [opened, toggle] = useState(false)
  const [cursors, setCursors] = useState<string[]>([])
  const [revision, reload] = useState(0)
  const id = useId()
  const before = cursors.at(-1) ?? null
  function resetPages() {
    setCursors([])
    release()
  }
  return html`
    <div className="pb-fork-intake">
      <header>
        <button className="pb-btn" type="button" aria-expanded=${opened} aria-controls=${opened ? id : undefined}
          onClick=${() => { toggle(!opened); resetPages() }}>운영 Keeper Fork ${opened ? '접기' : '보기'}</button>
        ${opened && html`<button className="pb-btn" type="button" onClick=${() => {
          resetPages(); reload(value => value + 1)
        }}>분기 새로고침</button>`}
        ${opened && before && html`<button className="pb-btn" type="button"
          onClick=${() => setCursors(cursors.slice(0, -1))}>더 최근 분기 보기</button>`}
      </header>
      ${opened && html`
        <section id=${id} aria-label="Fork 요청부터 수신까지">
          <${ReadPage} ...${target} key=${JSON.stringify([before, revision])}
            instance=${instance} pin=${pin} before=${before}
            more=${(cursor: string) => setCursors([...cursors, cursor])} />
        </section>
      `}
    </div>
  `
}

function Scope({ target }: { target: Target }) {
  const live = observerSseInstanceId.value
  const [scope, setScope] = useState({ instance: live, key: live })
  const pin = useCallback((instance: string) => {
    setScope(old => old.instance === null ? { ...old, instance } : old)
  }, [])
  const next = live !== null && live !== scope.instance ? { instance: live, key: live } : scope
  if (next !== scope) setScope(next)
  // An explicit fresh start discards every cursor. Before the first
  // stream frame it must also allow the first page to identify itself
  // again. A known stream identity still wins on every single read.
  function release() {
    if (live === null) setScope(old => old.key === null && old.instance !== null ? { ...old, instance: null } : old)
  }
  return html`<${Browser} key=${next.key} instance=${next.instance} pin=${pin} release=${release} target=${target} />`
}

export function ForkIntakeDetails(props: Target) {
  if (!canAccessAdmin(authSession.value)) return null
  return html`<${Scope} key=${JSON.stringify([sessionEpoch.value, props.keeper, props.parent])} target=${props} />`
}
