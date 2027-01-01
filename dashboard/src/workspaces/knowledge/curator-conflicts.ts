import '../../styles/features/knowledge-prose.css'
import { useEffect, useRef, useState, type ChangeEvent, type SyntheticEvent } from 'react'
import { graphql } from 'relay-runtime'
import type { CuratorConflictsQuery } from '../../__generated__/CuratorConflictsQuery.graphql'
import { authSession, canAccessMemberWorkspace, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { followReads } from '../../core/observer-notice'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { useLatestRead } from '../../lib/use-request'
import { isMemorySource } from './memory-source-state'

const query = graphql`
  query CuratorConflictsQuery {
    workspaceMemoryLedger {
      status
      conflicts {
        id
        text
        members {
          sourceState
          currentClaim
        }
      }
    }
  }
`

interface Conflict {
  readonly id: string
  readonly text: string
  readonly present: readonly string[]
  readonly absent: number
  readonly unavailable: number
}

type Reading =
  | { readonly kind: 'opening' | 'changed' }
  | { readonly kind: 'missing' }
  | { readonly kind: 'available'; readonly conflicts: readonly Conflict[] }
  | { readonly kind: 'failed'; readonly detail: string }

function readLedger(value: CuratorConflictsQuery['response']['workspaceMemoryLedger']): Reading {
  const invalid = { kind: 'failed', detail: '정리 모델의 충돌 기록을 확인할 수 없습니다.' } as const
  if (!isRecord(value) || !Array.isArray(value.conflicts as unknown)) return invalid
  switch (value.status) {
    case 'MISSING': return value.conflicts.length === 0 ? { kind: 'missing' } : invalid
    case 'AVAILABLE': {
      const ids = new Set<string>()
      const conflicts: Conflict[] = []
      for (const entry of value.conflicts) {
        if (!isRecord(entry) || !isNonBlank(entry.id) || ids.has(entry.id) || !isNonBlank(entry.text)) return invalid
        if (!Array.isArray(entry.members as unknown) || !entry.members.length) return invalid
        ids.add(entry.id)
        const present: string[] = []
        let absent = 0
        let unavailable = 0
        for (const member of entry.members) {
          if (!isMemorySource(member)) return invalid
          switch (member.sourceState) {
            case 'PRESENT':
              present.push(member.currentClaim)
              break
            case 'ABSENT':
              absent++
              break
            case 'UNAVAILABLE':
              unavailable++
              break
          }
        }
        conflicts.push({ id: entry.id, text: entry.text, present, absent, unavailable })
      }
      return { kind: 'available', conflicts }
    }
    default: return invalid
  }
}

function Classifications({ entries, loading }: { entries: readonly Conflict[]; loading: boolean }) {
  const [filter, setFilter] = useState('all')
  const [expanded, setExpanded] = useState<ReadonlySet<string>>(() => new Set())
  const selectRef = useRef<HTMLSelectElement>(null)
  // Keep only view choices in the mounted component. Never leave the
  // previous sources on screen while reading their visibility again.
  if (loading) return null
  function remember(id: string, open: boolean) {
    setExpanded(previous => {
      if (previous.has(id) === open) return previous
      const next = new Set(previous)
      if (open) next.add(id)
      else next.delete(id)
      return next
    })
  }
  const canCompare = (entry: Conflict) => entry.present.length >= 2
  const comparable = entries.filter(canCompare).length
  const shown = filter === 'all' ? entries : entries.filter(entry => canCompare(entry) === (filter === 'compare'))
  return html`
    <p role="status">마지막으로 읽은 분류에서 충돌 ${entries.length}건 · 원문을 대조할 수 있는 분류 ${comparable}건</p>
    ${entries.length > 0 && html`
      <label className="kn-row-meta">확인 가능한 원문
        <select ref=${selectRef} value=${filter} onChange=${(event: ChangeEvent<HTMLSelectElement>) => setFilter(event.currentTarget.value)}>
          <option value="all">모든 분류</option>
          <option value="compare">원문 2건 이상 · ${comparable}개</option>
          <option value="incomplete">원문 1건 이하 · ${entries.length - comparable}개</option>
        </select>
      </label>
      ${!shown.length && html`
        <div className="kn-row-meta" style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <p style=${{ margin: 0 }}>조건에 맞는 분류가 없습니다.</p>
          <button
            type="button"
            className="btn-ghost btn-sm"
            onClick=${() => {
              setFilter('all')
              if (selectRef.current?.isConnected) selectRef.current.focus()
            }}
          >모든 분류 보기</button>
        </div>
      `}
    `}
    ${shown.map(entry => html`
      <article className="kn-conflict-card" key=${entry.id}>
        <div className="kn-row-meta mono">${entry.id}</div>
        <p className="kn-pre-wrap">${entry.text}</p>
        <div className="kn-row-meta">
          ${!canCompare(entry) && html`<span>확인된 원문만으로는 두 주장을 대조할 수 없습니다. </span>`}
          ${entry.absent > 0 && html`<span>저장소에 없는 원문 ${entry.absent}건 </span>`}
          ${entry.unavailable > 0 && html`<span>저장소를 읽지 못한 원문 ${entry.unavailable}건</span>`}
        </div>
        ${entry.present.length > 0 && html`
          <details open=${expanded.has(entry.id)}
            onToggle=${(event: SyntheticEvent<HTMLDetailsElement>) => remember(entry.id, event.currentTarget.open)}>
            <summary>확인된 원문 ${entry.present.length}건 보기</summary>
            <ol>${entry.present.map((claim, i) => html`<li key=${i} className="kn-pre-wrap">${claim}</li>`)}</ol>
          </details>
        `}
      </article>
    `)}
  `
}

// This separate read can open each Keeper's store on the server. Only ask
// for it on demand, and keep its classification out of the public graph.
export function CuratorConflicts() {
  const epoch = sessionEpoch.value
  const read = useLatestRead()
  const [seen, setSeen] = useState<{ epoch: number; reading: Reading } | null>(null)
  // Source writes, a different policy or a gap in the stream can
  // invalidate a comparison. Retire the in-flight read as well.
  // Opening each Keeper's store again still requires an explicit click.
  const { drop } = read
  useEffect(() => followReads(['memory_sources'], () => {
    drop()
    setSeen(previous => previous?.epoch === epoch && previous.reading.kind !== 'changed'
      ? { epoch, reading: { kind: 'changed' } } : previous)
  }), [drop, epoch])
  const reading = seen?.epoch === epoch ? seen.reading : null
  if (!canAccessMemberWorkspace(authSession.value)) return null
  const load = () => {
    if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    setSeen({ epoch, reading: { kind: 'opening' } })
    void read.run(async (signal, wanted) => {
      const result = await fetchRelaySnapshot<CuratorConflictsQuery>(query, {}, { signal, noStore: true })
      if (!wanted() || !canAccessMemberWorkspace(authSession.peek())) return
      setSeen({ epoch, reading: result.ok ? readLedger(result.value.workspaceMemoryLedger)
        : { kind: 'failed', detail: result.error.message } })
    })
  }
  return html`
    <section className="kn-section" aria-label="정리 모델의 충돌 기록">
      <div className="kn-section-head">
        <h3>정리 모델이 찾은 충돌</h3>
        <button type="button" className="btn-ghost btn-sm" disabled=${read.loading}
          onClick=${load}>${reading && reading.kind !== 'changed' ? '분류 다시 읽기' : '분류 읽기'}</button>
      </div>
      <p className="kn-row-meta">Keeper들의 기억을 정리한 분류와 지금 읽을 수 있는 원문입니다.
        볼 권한이 없는 기억을 포함한 분류는 목록에서 제외합니다.
        같은 분류에 속하는 주장도 서로 일치할 수 있습니다.
        세계 해설에는 현재 기억과 해당 출처의 분류가 포함됩니다. 이 목록의 원문과 분류 설명은 보내지 않습니다.</p>
      ${read.loading ? html`<p role="status">분류를 읽고 있습니다.</p>` : html`
        ${reading?.kind === 'failed' && html`<p className="kn-notice kn-notice--err" role="alert">${reading.detail}</p>`}
        ${reading?.kind === 'changed' && html`<p role="status">분류나 원문이 바뀌었을 수 있습니다. 분류를 다시 읽어 주세요.</p>`}
        ${reading?.kind === 'missing' && html`<p role="status">저장된 분류 기록이 없습니다.</p>`}
      `}
      <${Classifications} key=${epoch} entries=${reading?.kind === 'available' ? reading.conflicts : []}
        loading=${read.loading || reading?.kind !== 'available'} />
    </section>
  `
}
