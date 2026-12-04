import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { readKeeperTrace, type TracePage, type TraceTurn } from '../../api/keeper-runtime-trace'
import { isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'

type Props = TraceTurn & { readonly epoch: number }

export function KeeperRuntimeTrace(props: Props) {
  return html`<${TraceHistory} key=${JSON.stringify([props.epoch, props.keeper, props.trace, props.turn])} ...${props} />`
}

function TraceHistory({ keeper, trace, turn, epoch }: Props) {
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
    <section class="kp-card" aria-label="턴 실행 기록">
      <div class="kp-card-head">
        <h3>실행 기록 · 턴 #${turn}</h3>
        <div class="kp-pill-row">
          <button type="button" class="btn-ghost" disabled=${!page?.older}
            onClick=${() => { if (page?.older) setTrail([...trail, page.older]) }}>이전 기록</button>
          <button type="button" class="btn-ghost" disabled=${trail.length === 1 || error?.status === 409}
            onClick=${() => setTrail(trail.slice(0, -1))}>다음 기록</button>
        </div>
      </div>
      ${error ? html`<div class="ap-error" role="alert">
        ${error.status === 409 ? '보관 파일이 바뀌어 이전 위치가 만료되었습니다.' : error.message}
        <button type="button" class="btn-ghost" onClick=${error.status === 409 ? restart : () => {
          setSettled(null)
          setAttempt(n => n + 1)
        }}>${error.status === 409 ? '최신 기록 열기' : '다시 시도'}</button>
      </div>` : !page ? html`<div class="kp-empty" role="status">실행 기록을 불러오는 중…</div>`
        : page.events.length === 0 ? html`<div class="kp-empty" role="status">
          ${page.older ? '이 구간에는 선택한 턴의 이벤트가 없습니다. 이전 기록을 확인할 수 있습니다.'
            : page.health === 'empty' ? '선택한 턴의 실행 이벤트가 없습니다.'
            : '이 구간에서 선택한 턴의 실행 이벤트를 확인할 수 없습니다.'}
        </div>` : html`<ol>${page.events.map(row => html`
          <li><time class="kp-roster-sub">${row.ts}</time> · ${row.event} · ${row.status}</li>`)}
        </ol>`}
    </section>`
}
