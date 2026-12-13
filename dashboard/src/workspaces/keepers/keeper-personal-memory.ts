/**
 * Personal Memory of one Keeper: what it keeps for each Discord account and
 * conversation, and retraction of one fact by its exact id after the operator
 * confirms it.
 *
 * The section reads nothing until it is opened and drops what it read when it
 * is closed. A retraction already sent still reports its outcome. Claims come
 * from Discord senders and are shown as plain text, so a claim cannot make the
 * page load a remote image or link.
 */

import { memoryDateKey } from '../knowledge/memory-time'
import { signal, type Signal } from '@preact/signals-react'
import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { pendingRecovery, recoveryMessage, recoveryRead, retractionInFlight, startRetraction } from './keeper-retraction-recovery'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { activeWorkspaceId, authSession, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { pushShellToast } from '../../shell/shell-state'
import { canAccessKeeperPrivateContent } from './keeper-access'
import type { KeeperOwnership } from './types'
import { KeeperMemoryPostcards } from './keeper-memory-postcards'
import { FactDigest, FactSeen } from './keeper-memory-fact-cells'
import { fetchKeeperPersonalMemoryApi, personalMemoryIdPattern, type PersonalMemoryFact } from './keeper-personal-memory-api'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { postKeeperMemoryRetractions } from './keepers-api'

interface RetractionIdentity {
  readonly id: string
  readonly keeperName: string
  readonly epoch: number
}

type Retraction =
  | { readonly kind: 'pending' | 'unconfirmed'; readonly identity: RetractionIdentity }
  | { readonly kind: 'answered'; readonly identity: RetractionIdentity; readonly notified: boolean }
  | { readonly kind: 'refused'; readonly identity: RetractionIdentity; readonly message: string }

// The exact write survives leaving the Memory tab. Session changes drop its identity.
const retractions = signal<ReadonlyMap<string, Retraction>>(new Map())
sessionEpoch.subscribe(() => { retractions.value = new Map() })

function publishRetraction(retraction: Retraction) {
  const next = new Map(retractions.peek())
  next.set(retraction.identity.keeperName, retraction)
  retractions.value = next
}

function releaseRetraction(identity: RetractionIdentity): boolean {
  const current = retractions.peek()
  if (current.get(identity.keeperName)?.identity !== identity) return false
  const next = new Map(current)
  next.delete(identity.keeperName)
  retractions.value = next
  return true
}

function isPreWriteRefusal(error: ApiError): boolean {
  switch (error.kind) {
    case 'unauthorized':
    case 'forbidden':
    case 'csrf_rejected':
    case 'not_found':
      return true
    case 'validation':
      return error.code === 'invalid_request'
    case 'aborted':
    case 'epoch_stale':
    case 'timeout':
    case 'network':
    case 'conflict_cas':
    case 'server':
    case 'decode':
      return false
  }
}

export function KeeperPersonalMemory({ keeperName, ownership, initialPostcardId, postcardSelection, onRetracted }: {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
  readonly initialPostcardId?: string
  readonly postcardSelection?: Signal<string | null>
  readonly onRetracted: () => void
}) {
  const epoch = sessionEpoch.value
  const link = useRef(initialPostcardId)
  const [open, setOpen] = useState(initialPostcardId !== undefined)
  const opened = useRef(open)
  const ownerMounted = useRef(false)
  useEffect(() => {
    ownerMounted.current = true
    return () => {
      ownerMounted.current = false
      opened.current = false
    }
  }, [])

  const retract = async (id: string, reason: string) => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, cur)) return
    if (retractions.peek().has(keeperName)) return
    const finish = startRetraction(keeperName, 'personal')
    if (!finish) return

    const identity = { id, keeperName, epoch: currentSessionEpoch() }
    publishRetraction({ kind: 'pending', identity })
    const res = await postKeeperMemoryRetractions(keeperName, [{ memory_id: id, reason }])
    if (!finish(res.ok ? undefined : res.error.recovery)) return
    if (!isEpochCurrent(identity.epoch) || retractions.peek().get(keeperName)?.identity !== identity) return

    if (!res.ok && res.error.recovery) {
      releaseRetraction(identity)
      if (!opened.current) pushShellToast(res.error.message, 'info')
      return
    }
    if (!res.ok && isPreWriteRefusal(res.error)) {
      if (opened.current) {
        publishRetraction({ kind: 'refused', identity, message: res.error.message })
      } else {
        pushShellToast(res.error.message, 'error')
        releaseRetraction(identity)
      }
      return
    }
    const receipt = res.ok ? res.value.find((row) => row.memoryId === id) : undefined
    if (!receipt) {
      publishRetraction({ kind: 'unconfirmed', identity })
      if (!opened.current) {
        pushShellToast('개인 기억 철회 결과를 확인할 수 없습니다. 목록을 다시 열어 확인하세요.', 'info')
      }
      return
    }

    pushShellToast(
      receipt.outcome === 'retracted' ? '개인 기억을 철회했습니다.' : '이미 현재 메모리에 없는 개인 기억입니다.',
      receipt.outcome === 'retracted' ? 'success' : 'info',
    )
    const notified = ownerMounted.current
    publishRetraction({ kind: 'answered', identity, notified })
    if (notified) onRetracted()
  }

  const currentRetraction = retractions.value.get(keeperName) ?? null

  return html`
    <details
      className="ap-disclosure"
      data-testid="personal-memory-disclosure"
      open=${open}
      onToggle=${(e: SyntheticEvent) => {
        const next = (e.currentTarget as HTMLDetailsElement).open
        if (!next) {
          link.current = undefined
          const picked = postcardSelection?.peek()
          if (postcardSelection && picked && personalMemoryIdPattern.test(picked)) postcardSelection.value = null
        }
        opened.current = next
        setOpen(next)
      }}
    >
      <summary className="ap-disclosure-trigger">
        <span>개인 기억 · Discord 계정별</span>
        <span aria-hidden="true">${open ? '▾' : '▸'}</span>
      </summary>
      <div className="ap-disclosure-body">
        ${open && canAccessKeeperPrivateContent(ownership, authSession.value) && html`<${PersonalMemoryList}
          key=${JSON.stringify([epoch, keeperName])}
          keeperName=${keeperName}
          initialPostcardId=${link.current}
          selection=${postcardSelection}
          retraction=${currentRetraction}
          retract=${retract}
          onRetracted=${onRetracted}
        />`}
      </div>
    </details>
  `
}

/** A seen name beside the id; the id alone when no name was seen. */
function named(name: string | null, id: string): string {
  return name === null ? id : `${name} (${id})`
}

function accountLabel(fact: PersonalMemoryFact): string {
  return `Discord 사용자 ${named(fact.account_name, fact.account.user_id)}`
}

function conversationLabel(fact: PersonalMemoryFact): string {
  const { guild_id: guild, channel_id: channel } = fact.conversation
  const place = guild === null ? '길드 없음' : `길드 ${named(fact.server_name, guild)}`
  return `${place} · 채널 ${named(fact.channel_name, channel)}`
}

type RetractFeedback =
  | { readonly kind: 'still_present' }
  | { readonly kind: 'error'; readonly text: string }

/** The fact the operator picked, with the snapshot revision it was picked from. */
interface RetractTarget {
  readonly fact: PersonalMemoryFact
  readonly revision: number
}

function PersonalMemoryList({ keeperName, initialPostcardId, selection, retraction, retract, onRetracted }: {
  readonly keeperName: string
  readonly initialPostcardId?: string
  readonly selection?: Signal<string | null>
  readonly retraction: Retraction | null
  readonly retract: (id: string, reason: string) => Promise<void>
  readonly onRetracted: () => void
}) {
  const read = useKeeperRead(useCallback(
    (signal: AbortSignal) => fetchKeeperPersonalMemoryApi(keeperName, signal), [keeperName],
  ))
  const refresh = read.refresh
  const [target, setTarget] = useState<RetractTarget | null>(null)
  const postcardSelection = useMemo(() => selection ?? signal<string | null>(initialPostcardId ?? null), [selection, initialPostcardId])
  const pickedId = postcardSelection.value
  const postcardId = pickedId && personalMemoryIdPattern.test(pickedId) ? pickedId : null
  const [reason, setReason] = useState('')
  const [feedback, setFeedback] = useState<RetractFeedback | null>(null)
  const mounted = useRef(false)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  const reconcile = useCallback(async (identity: RetractionIdentity) => {
    if (!isEpochCurrent(identity.epoch)) return
    const result = await refresh()
    if (!mounted.current || !isEpochCurrent(identity.epoch) || result?.kind !== 'received' || result.data === null) return
    if (!releaseRetraction(identity)) return
    setTarget(null)
    if (result.data.present && result.data.facts.some((fact) => fact.memory_id === identity.id)) {
      setFeedback({ kind: 'still_present' })
      return
    }
    setFeedback(null)
    pushShellToast('다시 조회한 개인 기억 목록에 이 항목이 없습니다.', 'info')
    onRetracted()
  }, [refresh, onRetracted])

  useEffect(() => {
    if (!retraction || !isEpochCurrent(retraction.identity.epoch)) return
    switch (retraction.kind) {
      case 'pending':
        break
      case 'unconfirmed':
        void reconcile(retraction.identity)
        break
      case 'answered':
        setTarget(null)
        setFeedback(null)
        void refresh()
        if (releaseRetraction(retraction.identity) && !retraction.notified) onRetracted()
        break
      case 'refused':
        setFeedback({ kind: 'error', text: retraction.message })
        releaseRetraction(retraction.identity)
        break
    }
  }, [retraction, reconcile, refresh, onRetracted])

  const recovery = pendingRecovery(keeperName, 'personal')
  useEffect(() => {
    if (recovery) {
      setTarget(null)
      setReason('')
      setFeedback(null)
    }
  }, [recovery])
  const verifyRecovery = async () => {
    if (!recovery) return
    const result = await refresh()
    if (!mounted.current || result?.kind !== 'received' || !result.data?.present) return
    if (recoveryRead(keeperName, 'personal', recovery, result.data.revision)) onRetracted()
  }
  const data = recovery ? null : read.data
  const facts = data?.present ? data.facts : []
  const revision = data?.present ? data.revision : null
  const writing = retraction?.kind === 'pending'
  const locked = retraction !== null || recovery !== undefined || retractionInFlight(keeperName)
  const canSelect = read.received && !locked
  const postcard = canSelect ? facts.find(fact => fact.memory_id === postcardId) : null
  const onPostcardAccessLost = useCallback(() => {
    postcardSelection.value = null
    void refresh()
  }, [refresh, postcardSelection])

  const columns = useMemo<readonly DataTableColumn<PersonalMemoryFact>[]>(() => [
    {
      id: 'account',
      header: 'Account',
      width: '16%',
      accessor: (r) => r.account.user_id,
      cell: (r) => html`<span className="kp-wrap-text">${accountLabel(r)}</span>`,
      sortable: true,
    },
    {
      id: 'conversation',
      header: 'Conversation',
      width: '18%',
      cell: (r) => html`<span className="kp-wrap-text">${conversationLabel(r)}</span>`,
    },
    {
      id: 'claim',
      header: 'Claim',
      cell: (r) => html`<span className="kp-wrap-text">${r.claim}</span>`,
    },
    {
      id: 'evidence',
      header: 'Evidence messages',
      width: '12%',
      cell: (r) => html`<span className="kp-wrap-text">${r.evidence_message_ids.join(', ')}</span>`,
    },
    {
      id: 'last_seen',
      header: 'Last seen',
      width: '6.5rem',
      cell: (r) => html`<${FactSeen} seenAt=${r.last_seen} firstSeenAt=${r.first_seen} />`,
      sortable: true,
      sortValue: (r) => memoryDateKey(r.last_seen),
    },
    { id: 'memory_id', header: 'ID', width: '6rem', cell: (r) => html`<${FactDigest} digest=${r.memory_id} />` },
    {
      id: 'act',
      header: '작업',
      width: '7rem',
      cell: (r) => html`
        <button type="button" className="btn-ghost btn-compact" disabled=${!canSelect}
          onClick=${() => {
            setTarget(null)
            postcardSelection.value = r.memory_id
          }}>엽서</button>
        <button
          type="button"
          className="btn-ghost btn-compact"
          disabled=${!canSelect || revision === null}
          onClick=${() => {
            if (!canSelect || revision === null) return
            postcardSelection.value = null
            setTarget({ fact: r, revision })
            setReason('')
            setFeedback(null)
          }}
        >
          철회
        </button>
      `,
    },
  ], [revision, canSelect, postcardSelection])

  const confirmRetraction = () => {
    if (!canSelect || !target || revision !== target.revision) return
    const trimmed = reason.trim()
    if (!trimmed) {
      setFeedback({ kind: 'error', text: '철회 사유를 입력하세요.' })
      return
    }
    setFeedback(null)
    void retract(target.fact.memory_id, trimmed)
  }

  const refreshList = retraction?.kind === 'unconfirmed'
    ? () => reconcile(retraction.identity)
    : refresh

  return html`
    <section className="kp-card" aria-label="Personal Memory Facts">
      <div className="kp-card-head">
        <h3>Personal Facts</h3>
        ${read.received && data?.present && html`
          <span className="kp-pill" data-tone="info">rev ${data.revision} · ${data.facts.length} facts</span>
        `}
        ${!recovery && html`<${RefreshButton} targetLabel="개인 기억" onRefresh=${refreshList} />`}
      </div>
      ${recovery && html`
        <div role="alert">${recoveryMessage(recovery)}</div>
        <button type="button" className="btn-ghost" disabled=${read.loading} onClick=${() => void verifyRecovery()}>
          저널 확인 후 개인 기억 다시 읽기
        </button>
      `}
      ${retraction?.kind === 'unconfirmed'
        ? (read.error === null
          ? html`<p role="status">개인 기억 철회 결과를 다시 조회하는 중…</p>`
          : html`
              <p className="ap-error" role="alert">개인 기억 철회 결과를 확인할 수 없습니다. ${read.error}</p>
              <button type="button" className="btn-ghost" onClick=${() => void refreshList()}>
                철회 결과 다시 조회
              </button>
            `)
        : html`<${KeeperReadNotice} label="개인 기억" read=${read} />`}
      ${feedback?.kind === 'still_present' && html`
        <p role="status">최신 목록에 이 항목이 있습니다. 다시 철회하려면 목록에서 항목을 다시 선택하세요.</p>
      `}
      ${feedback?.kind === 'error' && html`<div className="ap-error" role="alert">${feedback.text}</div>`}
      ${data && (data.present
        ? html`
            <${DataTable}
              data=${facts}
              columns=${columns}
              getRowId=${(r: PersonalMemoryFact) => r.memory_id}
              initialSort=${{ id: 'last_seen', desc: true }}
              selectedRowId=${target?.fact.memory_id ?? postcard?.memory_id ?? null}
              estimateRowHeight=${96}
              maxHeight=${360}
              className="kp-mem-facts"
              emptyLabel="개인 fact 없음"
              caption="Keeper Personal Memory Facts"
            />
          `
        : html`<div className="kp-empty">Memory 스냅샷 없음 (present: false)</div>`)}
      ${!recovery && read.received && postcardId && !facts.some(fact => fact.memory_id === postcardId) && html`
        <p role="status">이 엽서에 연결된 기억을 현재 목록에서 찾을 수 없습니다.</p>
      `}
      ${postcard && html`<${KeeperMemoryPostcards}
        key=${postcard.memory_id}
        keeper=${keeperName}
        fact=${postcard}
        onClose=${() => { postcardSelection.value = null }}
        onAccessLost=${onPostcardAccessLost}
      />`}
      ${!recovery && target && html`
        <section className="kp-card" aria-label="개인 기억 철회 확인">
          <div className="kp-card-head"><h3>이 개인 기억을 철회합니다</h3></div>
          <p className="kp-wrap-text">${target.fact.claim}</p>
          <p className="kp-roster-sub kp-wrap-text">${accountLabel(target.fact)} · ${conversationLabel(target.fact)}</p>
          <${TargetLockedAction}
            target=${{
              workspaceId: activeWorkspaceId.value,
              keeper: keeperName,
              requestId: target.fact.memory_id,
              revision: target.revision,
            }}
            currentRevision=${revision ?? '없음'}
          >
            <input
              type="text"
              className="kp-input"
              placeholder="철회 사유 (필수)"
              aria-label="개인 기억 철회 사유"
              value=${reason}
              onInput=${(e: SyntheticEvent) => setReason((e.currentTarget as HTMLInputElement).value)}
            />
            <button
              type="button"
              className="kp-btn-danger"
              disabled=${!canSelect || revision !== target.revision}
              onClick=${confirmRetraction}
            >
              ${writing ? html`<${InlineSpinner} size="xs" /> 철회 요청 중…` : '철회 확정'}
            </button>
            <button
              type="button"
              className="btn-ghost"
              disabled=${locked}
              onClick=${() => {
                setTarget(null)
                setFeedback(null)
              }}
            >
              취소
            </button>
          <//>

        </section>
      `}
    </section>
  `
}
