import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import type { WorldProposalQuery } from '../../../__generated__/WorldProposalQuery.graphql'
import { authSession, canAccessMemberWorkspace, isEpochCurrent, sessionEpoch } from '../../../core/auth'
import { followReads } from '../../../core/observer-notice'
import { fetchRelaySnapshot } from '../../../core/relay-environment'
import { html } from '../../../lib/html'
import { isNonBlank, isRecord } from '../../../lib/type-guards'
import { useLatestRead } from '../../../lib/use-request'
import { isMemorySource } from '../memory-source-state'
import type { RecordView } from './scene'

const query = graphql`
  query WorldProposalQuery($factId: String!, $revision: Int!) {
    workspaceMemoryLedger {
      status
      worldProposal(factId: $factId, revision: $revision) {
        factId
        revision
        commonClaim
        proposers {
          keeperId
          complete
          members {
            disposition { kind }
            sourceState
            currentClaim
          }
        }
      }
    }
  }
`

type Ledger = WorldProposalQuery['response']['workspaceMemoryLedger']
type Proposal = NonNullable<Ledger['worldProposal']>
type Reading = { proposal: Proposal } | { message: string }
interface Target { factId: string; revision: number }

const classes = { CLAIM: '주장', CONFLICT: '충돌 분류', EXCLUDED: '분류 제외' } as const

function inspect(ledger: Ledger, target: Target): Reading {
  const invalid = { message: '이 기억의 제안 자료를 확인할 수 없습니다.' }
  if (!isRecord(ledger)) return invalid
  const row = ledger.worldProposal
  if (row === null) return { message: '이 판을 더 이상 볼 수 없습니다. 세계 보기를 다시 읽어 주세요.' }
  if (!isRecord(row) || row.factId !== target.factId || row.revision !== target.revision) return invalid
  if (ledger.status === 'MISSING') return { message: '아직 저장된 정리 원장이 없습니다.' }
  if (ledger.status !== 'AVAILABLE' || !Array.isArray(row.proposers as unknown) || !row.proposers.length
    || (row.commonClaim !== null && !isNonBlank(row.commonClaim))) return invalid
  const keepers = new Set<string>()
  for (const author of row.proposers) {
    if (!isRecord(author) || !isNonBlank(author.keeperId) || keepers.has(author.keeperId)
      || typeof author.complete !== 'boolean' || !Array.isArray(author.members as unknown)
      || (author.complete && !author.members.length) || (!author.complete && row.commonClaim !== null)) return invalid
    keepers.add(author.keeperId)
    for (const member of author.members) {
      if (!isMemorySource(member) || !isRecord(member.disposition) || typeof member.disposition.kind !== 'string'
        || !Object.hasOwn(classes, member.disposition.kind)
        || (row.commonClaim !== null && member.disposition.kind !== 'CLAIM')) return invalid
    }
  }
  return { proposal: row }
}

function Comparison({ proposal }: { proposal: Proposal }) {
  return html`<div className="wl-proposal" aria-label="제안 출처" role="region">
    ${proposal.commonClaim === null
      ? html`<p>현재 볼 수 있는 분류에서 모든 출처가 같은 주장에 속하는지 확인되지 않습니다.</p>`
      : html`<small>모든 출처가 속한 정리 원장의 주장</small><p>${proposal.commonClaim}</p>`}
    ${proposal.proposers.map(author => html`<div key=${author.keeperId}>
      <b>${author.keeperId}</b>
      ${!author.complete && html`<p className="wl-warning">현재 분류에서 확인할 수 없는 출처가 있습니다.</p>`}
      ${author.members.map((member, i) => html`<div key=${i}>
        <small>${classes[member.disposition.kind as keyof typeof classes]}</small>
        <p>${member.sourceState === 'PRESENT' ? member.currentClaim
          : member.sourceState === 'ABSENT' ? '저장소에 이 원문이 없습니다.' : '원문 저장소를 읽지 못했습니다.'}</p>
      </div>`)}
    </div>`)}
    <small>마지막 조회 때의 분류와 원문입니다. 분류만으로 내용의 정확성을 판단할 수 없습니다.</small>
  </div>`
}

// Never put these Keeper statements in the scene or the guide's request.
function ReadSources({ factId, revision, open, toggle }: Target & { open: boolean; toggle: (value: boolean) => void }) {
  const { run, loading, drop } = useLatestRead()
  const trigger = useRef<HTMLButtonElement>(null)
  const [reading, setReading] = useState<Reading | null>(null)
  const load = useCallback(() => {
    const target = { factId, revision }
    setReading(null)
    void run(async (signal, wanted) => {
      const result = await fetchRelaySnapshot<WorldProposalQuery>(query, target, { signal, noStore: true })
      if (!wanted() || !canAccessMemberWorkspace(authSession.peek())) return
      setReading(result.ok ? inspect(result.value.workspaceMemoryLedger, target)
        : { message: '제안 출처를 읽지 못했습니다. 다시 시도해 주세요.' })
    })
  }, [run, factId, revision])
  // Reading the Curator ledger can open every Keeper store. Withdraw a
  // changed source immediately, including a request already in flight.
  // The World fact is still readable. Only a new click reopens the ledger.
  useLayoutEffect(() => {
    if (!open) return
    return followReads(['memory_sources'], () => {
      drop()
      setReading({ message: '출처가 바뀌었을 수 있습니다. 출처를 다시 읽어 주세요.' })
    })
  }, [open, drop])
  useEffect(() => { if (open) load() }, [open, load])
  const request = () => {
    if (loading) return
    if (open) load()
    else toggle(true)
  }
  const close = () => {
    drop()
    setReading(null)
    toggle(false)
    trigger.current?.focus()
  }
  return html`<div className="wl-sources">
    <div className="wl-actions">
      <button type="button" ref=${trigger} className="btn-ghost btn-sm" aria-expanded=${open}
        aria-disabled=${loading} onClick=${request}>
        ${loading ? '출처 읽는 중' : open ? '출처 다시 읽기' : '제안 출처 대조'}
      </button>
      ${open && html`<button type="button" className="btn-ghost btn-sm" onClick=${close}>출처 닫기</button>`}
      <small>볼 수 있는 Keeper 원문만 읽습니다. 해설에는 보내지 않습니다.</small>
    </div>
    ${open && reading && ('message' in reading ? html`<p role="status">${reading.message}</p>`
      : html`<${Comparison} proposal=${reading.proposal} />`)}
  </div>`
}

// Only the choice survives a temporary gap in the shared read. The
// component with the actual statements unmounts, cancels the request
// and must query the visible ledger again when this revision returns.
export function ProposalSources({ row }: { row: RecordView | null }) {
  const epoch = sessionEpoch.value
  const [wanted, setWanted] = useState<string | null>(null)
  const allowed = isEpochCurrent(epoch) && canAccessMemberWorkspace(authSession.value)
  const target = row?.place === 'memory' && 'fact_id' in row.address ? row.address : null
  const key = target && JSON.stringify([epoch, target.fact_id, target.revision])
  useLayoutEffect(() => {
    if (!allowed || (key && key !== wanted)) setWanted(null)
  }, [allowed, key, wanted])
  if (!target || !allowed) return null
  return html`<${ReadSources} key=${key} factId=${target.fact_id} revision=${target.revision}
    open=${wanted === key} toggle=${(open: boolean) => setWanted(open ? key : null)} />`
}
