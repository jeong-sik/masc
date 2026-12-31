import { html } from '../../lib/html'
import { useEffect, useRef, useState } from 'react'
import { readKeeperTrace, type TracePage, type TraceTurn } from '../../api/keeper-runtime-trace'
import { isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import type { WorkspaceInspectPayload } from '../types'
import { KeeperRuntimeLensPanel } from './keeper-runtime-lens-panel'
import type { DebugCompanionTab } from './types'

type Props = TraceTurn & {
  readonly epoch: number
  readonly onInspect?: (payload: WorkspaceInspectPayload) => void
  readonly onSelectTab?: (tab: DebugCompanionTab) => void
}

export function KeeperRuntimeTrace(props: Props) {
  return html`<${TraceHistory} key=${JSON.stringify([props.epoch, props.keeper, props.trace, props.turn])} ...${props} />`
}

function TraceHistory({ keeper, trace, turn, epoch, onInspect, onSelectTab }: Props) {
  const [trail, setTrail] = useState<readonly (string | null)[]>([null])
  const [attempt, setAttempt] = useState(0)
  const pages = useRef(new Map<string | null, TracePage>())
  const [settled, setSettled] = useState<{ cursor: string | null; error: ApiError | null } | null>(null)
  const cursor = trail[trail.length - 1] ?? null
  const page = pages.current.get(cursor)
  const error = settled?.cursor === cursor ? settled.error : null

  useEffect(() => {
    if (pages.current.has(cursor)) return
    const request = new AbortController()
    void readKeeperTrace({ keeper, trace, turn }, cursor, request.signal).then(result => {
      if (request.signal.aborted || !isEpochCurrent(epoch)) return
      if (result.ok) pages.current.set(cursor, result.value)
      setSettled({ cursor, error: result.ok ? null : result.error })
    })
    return () => request.abort()
  }, [keeper, trace, turn, epoch, cursor, attempt])

  function restart() {
    pages.current.clear()
    setSettled(null)
    setTrail([null])
    setAttempt(n => n + 1)
  }

  return html`
    <section className="kp-card" aria-label="턴 실행 기록">
      <div className="kp-card-head">
        <h3>실행 기록 · 턴 #${turn}</h3>
        <div className="kp-pill-row">
          <button type="button" className="btn-ghost" disabled=${!page?.older}
            onClick=${() => { if (page?.older) setTrail([...trail, page.older]) }}>이전 기록</button>
          <button type="button" className="btn-ghost" disabled=${trail.length === 1 || error?.status === 409}
            onClick=${() => setTrail(trail.slice(0, -1))}>다음 기록</button>
        </div>
      </div>
      ${error ? html`<div className="ap-error">
        <span role="alert">${error.status === 409 ? '보관 파일이 바뀌어 이전 위치가 만료되었습니다.' : error.message}</span>
        <button type="button" className="btn-ghost" onClick=${error.status === 409 ? restart : () => {
          setSettled(null)
          setAttempt(n => n + 1)
        }}>${error.status === 409 ? '최신 기록 열기' : '다시 시도'}</button>
      </div>` : !page ? html`<div className="kp-empty" role="status">실행 기록을 불러오는 중…</div>`
        : html`
          ${page.runtimeLens !== null && html`
            <${KeeperRuntimeLensPanel}
              keeper=${keeper}
              turn=${turn}
              rowsRead=${page.events.length}
              rowsExact=${page.rowsExact}
              health=${page.health}
              staleReason=${page.staleReason}
              runtimeLens=${page.runtimeLens}
              linkedArtifacts=${page.linkedArtifacts}
              sourceOutcomes=${page.sourceOutcomes}
              eventBus=${page.eventBus}
              onInspect=${onInspect}
              onSelectTab=${onSelectTab}
            />
          `}
          ${page.events.length === 0 ? html`<div className="kp-empty" role="status">
            ${page.older ? '이 구간에는 선택한 턴의 이벤트가 없습니다. 이전 기록을 확인할 수 있습니다.'
              : page.health.kind === 'known' && page.health.code === 'empty' ? '선택한 턴의 실행 이벤트가 없습니다.'
              : '이 구간에서 선택한 턴의 실행 이벤트를 확인할 수 없습니다.'}
          </div>` : html`<ol>${page.events.map((row, index) => html`
            <li key=${index}><time className="kp-roster-sub">${row.ts}</time> · ${row.event} · ${row.status}</li>`)}
          </ol>`}
        `}
    </section>`
}
