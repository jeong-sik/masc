/**
 * Entity Tab 4: `Work & Sandbox` (`/keepers/:name/work-sandbox`)
 *
 * - Linked tasks assigned to this Keeper
 * - Virtualized paginated `tool-calls?limit=50` `<DataTable>` & `tool-stats`
 * - What the operator says to the next turn (`KeeperNextTurnWords`)
 * - Keeper sandbox and attributed tool usage from Query.keeperSandbox
 */

import type { WorkspaceInspectPayload } from '../types'
import { parseTaskStatus } from '../work/types'
import { TASK_STATUS_COPY } from '../../lib/copy'
import { html } from '../../lib/html'
import {
  Fragment,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import {
  canAccessKeeperChat,
  canAccessKeeperPrivateContent,
  canAccessKeeperSandbox,
  canAdminOperatorKeeper,
  isOperatorKeeper,
  isPersonKeeper,
} from './keeper-access'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { KeeperBoardAttentionCard } from './keeper-board-attention-card'
import { KeeperForks } from './keeper-forks'
import { KeeperNextTurnWords } from './keeper-next-turn-words'
import { SandboxToolUsage } from './sandbox-tool-usage'
import { KeeperSandboxTerminal } from './keeper-sandbox-terminal'
import { KeeperToolCallInspector, toolDurationLabel } from './keeper-tool-call-inspector'
import { fetchKeeperSandbox } from '../../api/sandboxes-relay'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { sshInternetWord } from '../../lib/config-choice-words'
import { recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import { fetchKeeperLinkedTasksApi } from './keeper-linked-tasks-api'
import { fetchKeeperToolCallsApi, fetchKeeperToolStatsApi } from './keeper-turn-evidence-api'
import type { KeeperOwnership, KeeperRetainedProjection, KeeperToolCallEntry, KeeperToolSource } from './types'
import { InternetSwitch } from '../infra/internet-switch'
import { useInternetAccess } from '../infra/keeper-internet-access'
import type { Word } from '../infra/sandboxes-words'
import { ROUTE, keeperPath } from '../../routes/paths'
import { openScreenLabel } from '../../routes/screen-name'

export interface KeeperWorkSandboxTabProps {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
  readonly onNavigate: (path: string) => void
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
}

export function KeeperWorkSandboxTab(props: KeeperWorkSandboxTabProps) {
  return html`<${KeeperWorkSandboxView} key=${JSON.stringify([sessionEpoch.value, props.keeperName])} ...${props} />`
}

function observedCount(received: boolean, count: number | null | undefined, limited: boolean): string | number {
  if (!received || count == null) return '—'
  if (!limited) return count
  return count > 0 ? `관측 ${count}` : '—'
}

const tellInternet = ({ text }: Pick<Word, 'text'>) => html`<span className="kp-kv-v">${text}</span>`

function RetainedNotice({ observation }: { observation?: KeeperRetainedProjection | null }) {
  if (!observation) return null
  return html`<p className="kp-roster-sub" role="status">
    ${['마지막 성공 조회 표시 중', observation.lastSuccessAt, observation.reason].filter(Boolean).join(' · ')}
  </p>`
}

function toolSourceWarning(source: KeeperToolSource | null): string | null {
  if (!source) return null
  if (source.health === 'coverage_gap') {
    const reason = source.stale_reason ?? source.coverage_gaps?.at(-1)?.stale_reason
    return ['도구 기록 수집에 공백이 있습니다.', reason].filter(Boolean).join(' · ')
  }
  if (source.health === 'stale') return ['마지막 도구 기록이 오래되었습니다.', source.stale_reason].filter(Boolean).join(' · ')
  return null
}

function KeeperWorkSandboxView(props: KeeperWorkSandboxTabProps) {
  const { keeperName, ownership } = props
  const session = authSession.value
  const personOwned = isPersonKeeper(ownership)
  const operatorOwned = isOperatorKeeper(ownership)
  const canReadMember = canAccessMemberWorkspace(session)
  const canSandbox = canAccessKeeperSandbox(ownership, session)
  const canOperatorAdmin = canAdminOperatorKeeper(ownership, session)
  const canReadWork = canAccessKeeperChat(ownership, session)
  const tasksRead = useKeeperRead(
    useCallback((signal: AbortSignal) => fetchKeeperLinkedTasksApi(keeperName, signal), [keeperName]),
    false,
    canReadMember,
  )
  const sandboxRead = useKeeperRead(
    useCallback((signal: AbortSignal) => fetchKeeperSandbox(keeperName, { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS }), [keeperName]),
    false,
    canSandbox,
  )
  const { data: tasks } = tasksRead
  const { data: sandbox, refresh: refreshSandbox } = sandboxRead
  useEffect(() => {
    if (!canSandbox) return undefined
    const refresh = () => { void refreshSandbox() }
    const frames = subscribeObserverFrames(frame => {
      if (extractObserverTopics(frame).includes('infra_sandboxes')) refresh()
    })
    const reconnect = subscribeObserverReconnect(refresh)
    const resync = subscribeObserverResync(refresh)
    return () => { frames(); reconnect(); resync() }
  }, [canSandbox, refreshSandbox])
  const internet = useInternetAccess(refreshSandbox)
  const scope = tasks?.workspaceScope
  const sampled = scope != null && scope.shown < scope.total
  const limited = sampled || tasks?.retained != null
  const adminLocked = !canOperatorAdmin
  const hasActiveTask = tasks?.tasks.some((t) => {
    const status = parseTaskStatus(t.status)
    return status !== 'Done' && status !== 'Cancelled'
  }) ?? false
  const [terminalOpen, setTerminalOpen] = useState<boolean | null>(null)
  const initialTasksLatchedRef = useRef(false)
  useEffect(() => {
    if (!tasksRead.received || initialTasksLatchedRef.current) return
    initialTasksLatchedRef.current = true
    setTerminalOpen((cur) => (cur === null ? hasActiveTask : cur))
  }, [tasksRead.received, hasActiveTask])
  const isTerminalOpen = terminalOpen ?? false

  return html`
    <div className="kp-scroll-pane" data-keeper-tab="work-sandbox">
      <${KeeperForks} keeper=${keeperName} ownership=${ownership} />
      <div className="kp-grid-2">
        <!-- Linked Tasks -->
        <section className="kp-card" aria-label="연결된 작업">
          <div className="kp-card-head">
            <h3>연결된 Task (${observedCount(tasksRead.received, tasks?.tasks.length, limited)})</h3>
            ${canReadMember && html`
              <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workTasks)}>
                ${openScreenLabel(ROUTE.workTasks)} →
              </button>
            `}
          </div>
          ${!canReadMember
            ? html`
                <div className="kp-empty" data-testid="keeper-tasks-access-denied" role="status">
                  작업 공간 구성원(Admin/Worker)만 연결 작업을 조회할 수 있습니다.
                </div>
              `
            : html`
                <${KeeperReadNotice} label="연결 작업" read=${tasksRead} />
                <${RetainedNotice} observation=${tasks?.retained} />
                ${sampled && html`<p className="kp-roster-sub">작업 공간 전체 ${scope.total}건 중 ${scope.shown}건 조회</p>`}
                ${tasksRead.received && tasks?.tasks.length === 0 && html`<div className="kp-empty">
                  ${limited ? '이 조회 결과에서 담당 작업을 찾지 못했습니다.' : '조회된 담당 작업 없음'}
                </div>`}
                ${tasks?.tasks.map((t) => html`
                      <div key=${t.id} className="kp-kv-box">
                        <div className="kp-card-head">
                          <span className="kp-roster-name">${t.title}</span>
                          <span className="kp-pill" data-tone=${t.status === 'Done' ? 'ok' : t.status === 'AwaitingVerification' ? 'warn' : 'info'}>
                            ${(TASK_STATUS_COPY as Readonly<Record<string, { readonly ko: string }>>)[t.status]?.ko ?? t.status}
                          </span>
                        </div>
                        <span className="kp-roster-sub">${t.id}${t.goal_id ? ` · goal ${t.goal_id}` : ''}</span>
                      </div>
                    `)}
              `}
        </section>

        <!-- Keeper Sandbox Status -->
        <section className="kp-card" aria-label="Keeper 샌드박스 상태">
          <div className="kp-card-head">
            <h3>샌드박스 상태</h3>
            ${!adminLocked && html`
              <div className="kp-pill-row">
                <button
                  type="button"
                  className="btn-ghost"
                  data-testid="keeper-sandbox-config-btn"
                  onClick=${() => props.onNavigate(`${keeperPath(keeperName, 'config')}?section=sandbox`)}
                >
                  샌드박스 설정 →
                </button>
                <button
                  type="button"
                  className="btn-ghost"
                  data-testid="keeper-sandbox-infra-btn"
                  onClick=${() => props.onNavigate(ROUTE.infraSandboxes)}
                >
                  ${openScreenLabel(ROUTE.infraSandboxes)} →
                </button>
              </div>
            `}
          </div>
          ${!canSandbox
            ? html`
                <div className="kp-empty" data-testid="keeper-sandbox-access-denied" role="status">
                  ${personOwned
                    ? '개인 Keeper의 샌드박스 텔레메트리는 소유자 또는 관리자만 조회할 수 있습니다.'
                    : !operatorOwned
                      ? 'Keeper 소유권을 확인할 수 없어 샌드박스 상태 조회가 차단되었습니다.'
                      : '작업 공간 구성원(Admin/Worker)만 샌드박스 상태를 조회할 수 있습니다.'}
                </div>
              `
            : html`
                <${KeeperReadNotice} label="샌드박스" read=${sandboxRead} />
                ${sandbox === 'pending'
                  ? html`<p role="status">샌드박스 관측 대기 중</p>`
                  : sandbox ? html`
                      <div className="kp-grid-2">
                        <div className="kp-kv-box">
                          <span className="kp-kv-k">백엔드</span>
                          <span className="kp-kv-v">${sandbox.backend}</span>
                        </div>
                        <div className="kp-kv-box">
                          <span className="kp-kv-k">점검 상태</span>
                          <span className="kp-kv-v">${sandbox.probe_kind}</span>
                        </div>
                        ${sandbox.internet && html`
                          <div className="kp-kv-box" data-testid="keeper-internet">
                            <span className="kp-kv-k">인터넷 접근</span>
                            ${sandbox.internet.from === 'setting'
                              ? html`<${InternetSwitch}
                                  keeper=${keeperName}
                                  network=${sandbox.internet.network}
                                  backend=${sandbox.internet.backend}
                                  access=${adminLocked ? null : internet}
                                  tell=${tellInternet}
                                />`
                              : tellInternet({ text: sshInternetWord(sandbox.internet.from) })}
                          </div>
                        `}
                      </div>
                      <${SandboxToolUsage} observation=${sandbox.toolMetrics} />
                      <details className="ap-disclosure kst-sandbox-details" data-testid="keeper-sandbox-details-disclosure">
                        <summary className="ap-disclosure-trigger">
                          <span>샌드박스 세부 동작</span>
                        </summary>
                        <div className="ap-disclosure-body">
                          <div className="kp-pill-row">
                            <button
                              type="button"
                              className="btn-ghost"
                              onClick=${() => props.onInspect({
                                title: `샌드박스 · ${keeperName}`,
                                subtitle: sandbox.backend,
                                kind: 'sandbox',
                                data: sandbox.summary,
                              })}
                            >
                              샌드박스 원시 상태 보기
                            </button>
                            ${sandboxRead.received && html`<button
                              type="button" className="btn-ghost"
                              onClick=${() => void sandboxRead.refresh()}
                            >샌드박스 다시 불러오기</button>`}
                          </div>
                        </div>
                      </details>
                    `
                  : sandboxRead.received && html`<div className="kp-lifecycle-bar">
                      <span>현재 조회에서 샌드박스 텔레메트리 행을 찾지 못했습니다.</span>
                      <button type="button" className="btn-ghost" onClick=${() => void sandboxRead.refresh()}>샌드박스 다시 불러오기</button>
                    </div>`}
              `}
        </section>
      </div>

      ${canSandbox && html`
        <details
          className="ap-disclosure"
          data-testid="keeper-sandbox-terminal-disclosure"
          open=${isTerminalOpen}
          onToggle=${(e: SyntheticEvent) => {
            setTerminalOpen((e.currentTarget as HTMLDetailsElement).open)
          }}
        >
          <summary className="ap-disclosure-trigger">
            <span>샌드박스 터미널</span>
          </summary>
          <div className="ap-disclosure-body">
            <${KeeperSandboxTerminal}
              keeperName=${keeperName}
              ownership=${ownership}
              sandboxBackend=${sandbox && sandbox !== 'pending' ? sandbox.backend : null}
            />
          </div>
        </details>
      `}

      ${canReadWork
        ? html`<${KeeperLocalWork} keeperName=${keeperName} ownership=${ownership} onInspect=${props.onInspect} hasActiveTask=${hasActiveTask} tasksReceived=${tasksRead.received} />`
        : personOwned
          ? html`<p className="kp-card" data-testid="keeper-work-owner-only" role="status">이 화면에서는 다음 턴에 전할 말과 도구별 통계·개별 호출 내역을 개인 Keeper 소유자에게만 표시합니다. 관리자는 샌드박스 상태와 호출 합계도 볼 수 있습니다.</p>`
          : !operatorOwned
            ? html`<p className="kp-card" data-testid="keeper-work-ownership-unknown" role="status">Keeper 소유권을 확인할 수 없어 다음 턴에 전할 말과 도구 호출 통계·내역이 차단되었습니다.</p>`
            : html`<p className="kp-card">다음 턴에 전할 말과 도구 호출 통계·내역은 작업 공간 구성원 로그인 후 사용할 수 있습니다.</p>`}
    </div>
  `
}

function KeeperLocalWork(props: Pick<KeeperWorkSandboxTabProps, 'keeperName' | 'ownership' | 'onInspect'> & { readonly hasActiveTask: boolean; readonly tasksReceived: boolean }) {
  const { keeperName, ownership, hasActiveTask, tasksReceived } = props
  const [toolCallsOpen, setToolCallsOpen] = useState<boolean | null>(null)
  const toolCallsLatchedRef = useRef(false)
  useEffect(() => {
    if (!tasksReceived || toolCallsLatchedRef.current) return
    toolCallsLatchedRef.current = true
    setToolCallsOpen((cur) => (cur === null ? hasActiveTask : cur))
  }, [tasksReceived, hasActiveTask])
  const isToolCallsOpen = toolCallsOpen ?? false
  const canReadToolCalls = canAccessKeeperPrivateContent(ownership, authSession.value)
  const statsRead = useKeeperRead(useCallback(
    (signal: AbortSignal) => fetchKeeperToolStatsApi(keeperName, 24, signal), [keeperName],
  ))
  const { data: toolStats } = statsRead
  const statsWarning = toolSourceWarning(toolStats)
  const statsLimited = statsWarning !== null || toolStats?.retained != null

  return html`
    <${Fragment}>
      <${KeeperBoardAttentionCard} keeperName=${keeperName} ownership=${ownership} />
      <${KeeperNextTurnWords} keeperName=${keeperName} ownership=${ownership} />

      <!-- Tool Stats 24h Summary -->
      <section className="kp-card" aria-label="도구 호출 통계">
        <div className="kp-card-head">
          <h3>도구 호출 통계 (${toolStats?.window_hours ? `${toolStats.window_hours}시간` : '기간 미확인'} · ${observedCount(statsRead.received, toolStats?.total_entries, statsLimited)}회)</h3>
        </div>
        <${KeeperReadNotice} label="도구 호출 통계" read=${statsRead} />
        <${RetainedNotice} observation=${toolStats?.retained} />
        ${statsWarning && html`<p className="kp-roster-sub" role="status">${statsWarning}</p>`}
        ${statsRead.received && !statsLimited && toolStats?.total_entries === 0 && toolStats.tools.length === 0 && html`<div className="kp-empty">${toolStats.window_hours ? `${toolStats.window_hours}시간 동안 부른 도구가 없습니다` : '조회 결과에 기록된 도구가 없습니다'}</div>`}
        ${toolStats && toolStats.tools.length > 0 && html`
              <div className="kp-grid-4">
                ${toolStats.tools.slice(0, 8).map((st) => html`
                  <div key=${st.name} className="kp-kv-box">
                    <span className="kp-kv-k kst-tool-stat-key" title=${st.name}>${st.name}</span>
                    <span className="kp-kv-v">${st.call_count ?? '—'}회</span>
                    <span className="kp-roster-sub">
                      성공 ${st.success_count ?? '—'} · 보류 ${st.deferred_count ?? '—'} · 실패 ${st.failure_count ?? '—'} · 미확정 ${st.unknown_count ?? '—'}
                    </span>
                    <span className="kp-roster-sub">
                      p95 ${toolDurationLabel(st.p95_duration_ms)}
                    </span>
                  </div>
                `)}
              </div>
            `}
      </section>

      ${!canReadToolCalls
        ? html`
            <section className="kp-card" aria-label="도구 호출 내역">
              <div className="kp-card-head">
                <h3>도구 호출 내역</h3>
              </div>
              <div className="kp-empty" data-testid="keeper-tool-calls-admin-locked" role="status">
                도구 호출 상세 내역 조회는 관리자 전용입니다.
              </div>
            </section>
          `
        : html`
            <details
              className="ap-disclosure"
              data-testid="keeper-tool-calls-disclosure"
              open=${isToolCallsOpen}
              onToggle=${(e: SyntheticEvent) => {
                setToolCallsOpen((e.currentTarget as HTMLDetailsElement).open)
              }}
            >
              <summary className="ap-disclosure-trigger">
                <span>도구 호출 내역</span>
              </summary>
              <div className="ap-disclosure-body">
                <${KeeperLocalToolCalls} keeperName=${keeperName} ownership=${ownership} onInspect=${props.onInspect} />
              </div>
            </details>
          `}
    <//>
  `
}

function KeeperLocalToolCalls(props: Pick<KeeperWorkSandboxTabProps, 'keeperName' | 'ownership' | 'onInspect'>) {
  const { keeperName, ownership } = props
  const [toolLimit, setToolLimit] = useState(50)
  const callsRead = useKeeperRead(useCallback(
    (signal: AbortSignal) => fetchKeeperToolCallsApi(keeperName, toolLimit, signal), [keeperName, toolLimit],
  ))
  const { data: toolCalls } = callsRead

  const toolCallColumns = useMemo<readonly DataTableColumn<KeeperToolCallEntry>[]>(() => [
    { id: 'tool', header: '도구', width: '16rem', accessor: (r) => r.tool, sortable: true },
    { id: 'kind', header: '종류', width: '7rem', accessor: (r) => r.record_kind,
      cell: (r) => [r.record_kind === 'unknown' ? '종류 미확인' : r.record_kind, r.keeper === null ? '출처 미확인' : ''].filter(Boolean).join(' · ') },
    {
      id: 'outcome',
      header: '결과',
      width: '7rem',
      cell: (r) => html`
        <span className="kp-pill" data-tone=${recordedToolOutcomeTone(r.outcome)}>
          ${r.outcome}
        </span>
      `,
    },
    {
      id: 'duration',
      header: '걸린 시간 (ms)',
      width: '8rem',
      accessor: (r) => r.duration_ms,
      sortValue: (r) => r.duration_ms ?? undefined,
      sortUndefined: 'last',
      cell: (r) => toolDurationLabel(r.duration_ms),
      numeric: true,
      sortable: true,
    },
    { id: 'turn', header: '턴', width: '4.5rem', accessor: (r) => r.turn ?? null, numeric: true },
  ], [])

  const callsWarning = toolSourceWarning(toolCalls)
  const callsLimited = callsWarning !== null || toolCalls?.retained != null

  return html`
    <!-- Paginated Virtualized Tool Calls -->
    <section className="kp-card" aria-label="도구 호출 내역">
      <div className="kp-card-head">
        <h3>도구 호출 내역 (${observedCount(callsRead.received, toolCalls?.count, callsLimited)})</h3>
        <div className="kp-pill-row">
          <button
            type="button"
            className="btn-ghost"
            disabled=${!callsRead.received || toolLimit >= 200}
            onClick=${() => setToolLimit((n) => Math.min(200, n + 50))}
          >
            더 불러오기 (+50)
          </button>
        </div>
      </div>
      <${KeeperReadNotice} label="도구 호출 내역" read=${callsRead} />
      <${RetainedNotice} observation=${toolCalls?.retained} />
      ${callsWarning && html`<p className="kp-roster-sub" role="status">${callsWarning}</p>`}
      ${toolCalls && (toolCalls.entries.length > 0 || (callsRead.received && !callsLimited)) && html`
      <${DataTable}
        data=${toolCalls.entries}
        columns=${toolCallColumns}
        getRowId=${(r: KeeperToolCallEntry, idx: number) => r.execution_id ?? `${r.ts}-${idx}`}
        onRowClick=${(row: KeeperToolCallEntry) => props.onInspect({
          title: `Tool Call · ${row.tool}`,
          subtitle: `${keeperName} · ${toolDurationLabel(row.duration_ms)}`,
          kind: 'tool_call',
          data: row,
          render: () => html`
            <${KeeperToolCallInspector}
              key=${`${keeperName}:${row.execution_id ?? `${row.ts}-${row.tool}`}`}
              keeperName=${keeperName}
              ownership=${ownership}
              entry=${row}
            />
          `,
        })}
        maxHeight=${320}
        virtualizeThreshold=${30}
        emptyLabel="도구 호출 기록 없음"
        caption="Keeper Tool Calls"
      />`}
    </section>
  `
}
