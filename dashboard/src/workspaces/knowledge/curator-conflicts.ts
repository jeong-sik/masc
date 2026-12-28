import { useState } from 'react'
import { graphql } from 'relay-runtime'
import type { CuratorConflictsQuery } from '../../__generated__/CuratorConflictsQuery.graphql'
import { authSession, canAccessMemberWorkspace, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { useLatestRead } from '../../lib/use-request'

const query = graphql`
  query CuratorConflictsQuery {
    workspaceMemoryLedger {
      status
      conflicts {
        id
        text
      }
    }
  }
`

type Reading =
  | { readonly kind: 'missing' }
  | { readonly kind: 'available'; readonly conflicts: readonly { readonly id: string; readonly text: string }[] }
  | { readonly kind: 'failed'; readonly detail: string }

function readLedger(value: CuratorConflictsQuery['response']['workspaceMemoryLedger']): Reading {
  const invalid = { kind: 'failed', detail: '정리 모델의 충돌 기록을 확인할 수 없습니다.' } as const
  if (!isRecord(value) || !Array.isArray(value.conflicts as unknown)) return invalid
  switch (value.status) {
    case 'MISSING': return value.conflicts.length === 0 ? { kind: 'missing' } : invalid
    case 'AVAILABLE': {
      const ids = new Set<string>()
      for (const entry of value.conflicts) {
        if (!isRecord(entry) || !isNonBlank(entry.id) || ids.has(entry.id) || !isNonBlank(entry.text)) return invalid
        ids.add(entry.id)
      }
      return { kind: 'available', conflicts: value.conflicts }
    }
    default: return invalid
  }
}

// This separate read can open each Keeper's store on the server. Only ask
// for it on demand, and keep its classification out of the public graph.
export function CuratorConflicts() {
  const epoch = sessionEpoch.value
  const read = useLatestRead()
  const [seen, setSeen] = useState<{ epoch: number; reading: Reading } | null>(null)
  const reading = seen?.epoch === epoch ? seen.reading : null
  if (!canAccessMemberWorkspace(authSession.value)) return null
  const load = () => {
    if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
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
          onClick=${load}>${reading ? '분류 다시 읽기' : '분류 읽기'}</button>
      </div>
      <p className="kn-row-meta">Keeper들의 기억을 모아 분류한 결과입니다. 어떤 내용이 맞는지는 따로 확인해야 합니다.</p>
      ${read.loading ? html`<p role="status">분류를 읽고 있습니다.</p>` : html`
        ${reading?.kind === 'failed' && html`<p className="kn-notice kn-notice--err" role="alert">${reading.detail}</p>`}
        ${reading?.kind === 'missing' && html`<p role="status">저장된 분류 기록이 없습니다.</p>`}
        ${reading?.kind === 'available' && html`
          <p role="status">마지막으로 읽은 분류에서 충돌 ${reading.conflicts.length}건</p>
          ${reading.conflicts.map(entry => html`
            <article className="kn-conflict-card" key=${entry.id}>
              <div className="kn-row-meta mono">${entry.id}</div>
              <p className="whitespace-pre-wrap break-keep [overflow-wrap:anywhere]">${entry.text}</p>
            </article>
          `)}
        `}
      `}
    </section>
  `
}
