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

import { html } from 'htm/preact'
import { useCallback, useEffect, useMemo, useRef, useState } from 'preact/hooks'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { activeWorkspaceId, authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { isAdminLockedForSession } from '../../routes/router'
import { pushShellToast } from '../../shell/shell-state'
import { FactDigest, FactSeen } from './keeper-memory-fact-cells'
import { fetchKeeperPersonalMemoryApi, type PersonalMemoryFact } from './keeper-personal-memory-api'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { postKeeperMemoryRetractions } from './keepers-api'

export function KeeperPersonalMemory(props: {
  readonly keeperName: string
  readonly onRetracted: () => void
}) {
  const [open, setOpen] = useState(false)
  return html`
    <details
      class="ap-disclosure"
      data-testid="personal-memory-disclosure"
      open=${open}
      onToggle=${(e: Event) => setOpen((e.currentTarget as HTMLDetailsElement).open)}
    >
      <summary class="ap-disclosure-trigger">
        <span>개인 기억 · Discord 계정별</span>
        <span aria-hidden="true">${open ? '▾' : '▸'}</span>
      </summary>
      <div class="ap-disclosure-body">
        ${open && html`<${PersonalMemoryList} ...${props} />`}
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
  | { readonly kind: 'pending' }
  | { readonly kind: 'error'; readonly text: string }

/** The fact the operator picked, with the snapshot revision it was picked from. */
interface RetractTarget {
  readonly fact: PersonalMemoryFact
  readonly revision: number
}

function PersonalMemoryList({ keeperName, onRetracted }: {
  readonly keeperName: string
  readonly onRetracted: () => void
}) {
  const read = useKeeperRead(useCallback(
    (signal: AbortSignal) => fetchKeeperPersonalMemoryApi(keeperName, signal), [keeperName],
  ))
  const [target, setTarget] = useState<RetractTarget | null>(null)
  const [reason, setReason] = useState('')
  const [feedback, setFeedback] = useState<RetractFeedback | null>(null)
  // A retraction in flight is not aborted when the section closes: the server
  // may already have committed it, so its outcome is still reported.
  const sending = useRef(false)
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  const { data } = read
  const facts = data?.present ? data.facts : []
  const revision = data?.present ? data.revision : null

  const columns = useMemo<readonly DataTableColumn<PersonalMemoryFact>[]>(() => [
    {
      id: 'account',
      header: 'Account',
      width: '14rem',
      accessor: (r) => r.account.user_id,
      cell: (r) => html`<span class="kp-wrap-text">${accountLabel(r)}</span>`,
      sortable: true,
    },
    {
      id: 'conversation',
      header: 'Conversation',
      width: '16rem',
      cell: (r) => html`<span class="kp-wrap-text">${conversationLabel(r)}</span>`,
    },
    {
      id: 'claim',
      header: 'Claim',
      cell: (r) => html`<span class="kp-wrap-text">${r.claim}</span>`,
    },
    {
      id: 'evidence',
      header: 'Evidence messages',
      width: '13rem',
      cell: (r) => html`<span class="kp-wrap-text">${r.evidence_message_ids.join(', ')}</span>`,
    },
    {
      id: 'last_seen',
      header: 'Last seen',
      width: '6.5rem',
      cell: (r) => html`<${FactSeen} seenAt=${r.last_seen} firstSeenAt=${r.first_seen} />`,
      sortable: true,
      sortValue: (r) => r.last_seen,
    },
    { id: 'memory_id', header: 'ID', width: '6rem', cell: (r) => html`<${FactDigest} digest=${r.memory_id} />` },
    {
      id: 'act',
      header: 'Cleanup',
      width: '6rem',
      cell: (r) => html`
        <button
          type="button"
          class="btn-ghost btn-compact"
          disabled=${revision === null}
          onClick=${() => {
            if (revision === null || sending.current) return
            setTarget({ fact: r, revision })
            setReason('')
            setFeedback(null)
          }}
        >
          철회
        </button>
      `,
    },
  ], [revision])

  const confirmRetraction = async () => {
    const cur = authSession.peek()
    if (cur.kind !== 'single_user_local' || isAdminLockedForSession('admin', cur)) return
    if (sending.current || !target) return
    const trimmed = reason.trim()
    if (!trimmed) {
      setFeedback({ kind: 'error', text: '철회 사유를 입력하세요.' })
      return
    }
    const id = target.fact.memory_id
    const epoch = currentSessionEpoch()
    sending.current = true
    setFeedback({ kind: 'pending' })
    const res = await postKeeperMemoryRetractions(keeperName, [{ memory_id: id, reason: trimmed }])
    sending.current = false
    if (!isEpochCurrent(epoch)) return
    const fail = (text: string) => {
      if (mounted.current) setFeedback({ kind: 'error', text })
      else pushShellToast(text, 'error')
    }
    if (!res.ok) {
      fail(res.error.message)
      return
    }
    const receipt = res.value.find((row) => row.memoryId === id)
    if (!receipt) {
      fail(`${id}의 철회 결과를 확인할 수 없습니다.`)
      return
    }
    pushShellToast(
      receipt.outcome === 'retracted' ? '개인 기억을 철회했습니다.' : '이미 현재 메모리에 없는 개인 기억입니다.',
      receipt.outcome === 'retracted' ? 'success' : 'info',
    )
    if (mounted.current) {
      setFeedback(null)
      setTarget(null)
      void read.refresh()
    }
    onRetracted()
  }

  return html`
    <section class="kp-card" aria-label="Personal Memory Facts">
      <div class="kp-card-head">
        <h3>Personal Facts</h3>
        ${read.received && data?.present && html`
          <span class="kp-pill" data-tone="info">rev ${data.revision} · ${data.facts.length} facts</span>
        `}
        <${RefreshButton} onRefresh=${read.refresh} />
      </div>
      <${KeeperReadNotice} label="개인 기억" read=${read} />
      ${data && (data.present
        ? html`
            <${DataTable}
              data=${facts}
              columns=${columns}
              getRowId=${(r: PersonalMemoryFact) => r.memory_id}
              initialSort=${{ id: 'last_seen', desc: true }}
              selectedRowId=${target?.fact.memory_id ?? null}
              estimateRowHeight=${96}
              maxHeight=${360}
              className="kp-mem-facts"
              emptyLabel="개인 fact 없음"
              caption="Keeper Personal Memory Facts"
            />
          `
        : html`<div class="kp-empty">Memory 스냅샷 없음 (present: false)</div>`)}
      ${target && html`
        <section class="kp-card" aria-label="개인 기억 철회 확인">
          <div class="kp-card-head"><h3>이 개인 기억을 철회합니다</h3></div>
          <p class="kp-wrap-text">${target.fact.claim}</p>
          <p class="kp-roster-sub kp-wrap-text">${accountLabel(target.fact)} · ${conversationLabel(target.fact)}</p>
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
              class="kp-input"
              placeholder="철회 사유 (필수)"
              aria-label="개인 기억 철회 사유"
              value=${reason}
              onInput=${(e: Event) => setReason((e.currentTarget as HTMLInputElement).value)}
            />
            <button
              type="button"
              class="kp-btn-danger"
              disabled=${feedback?.kind === 'pending'}
              onClick=${() => void confirmRetraction()}
            >
              ${feedback?.kind === 'pending' ? html`<${InlineSpinner} size="xs" /> 철회 요청 중…` : '철회 확정'}
            </button>
            <button
              type="button"
              class="btn-ghost"
              disabled=${feedback?.kind === 'pending'}
              onClick=${() => {
                setTarget(null)
                setFeedback(null)
              }}
            >
              취소
            </button>
          <//>
          ${feedback?.kind === 'error' && html`<div class="ap-error" role="alert">${feedback.text}</div>`}
        </section>
      `}
    </section>
  `
}
