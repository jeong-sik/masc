/**
 * Infra > Repos: the repository table and the add form.
 */

import { html } from '../../lib/html'
import { useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { apiMutate, authSession, currentSessionEpoch, isEpochCurrent, type Observed } from '../../core'
import { decodeRepositoryRegistration, type RegisteredRepository } from '../../api/repositories'
import { formatTimestampKo } from '../../lib/format-time'
import { DataTable, type DataTableColumn } from '../../components/primitives'
import {
  REPO_STATUS_RANK,
  formatCount,
  lastSyncFact,
  repoStatusKey,
  repoStatusLabel,
  type RepoSyncClock,
} from './repos-model'
import type { PullsSnapshot } from './repos-pulls-model'
import { PullAttention } from './repos-pulls'
import { canAdminRepos } from './repos-reads'
import { Chip, StateWord, useNowSec } from './repos-sections'
import { findSameValueColumns } from './same-value-columns'
import type { InfraRepository } from './types'

const TABLE_SCROLL_AFTER = 8
const TABLE_SCROLL_HEIGHT = 340
const STATUS_COLUMN = 'status'

export function RepoStateWord(props: { readonly repo: RepoSyncClock }) {
  return html`<${StateWord} fact=${repoStatusLabel(props.repo.status)} />`
}

/** The status cell of a repository row. `repoStatusKey` names what it draws. */
function RepoStatusCell(props: { readonly repo: RepoSyncClock }) {
  return html`
    <span className="rp-chips">
      <${RepoStateWord} repo=${props.repo} />
      ${props.repo.auto_sync === false && html`<${Chip}>자동 동기화 꺼짐<//>`}
    </span>
  `
}

function LastSync(props: { readonly repo: RepoSyncClock }) {
  const fact = lastSyncFact(props.repo, useNowSec())
  const at = props.repo.updated_at
  return html`
    <span className="rp-toned rp-nowrap" data-tone=${fact.tone} title=${at !== null ? formatTimestampKo(at) : undefined}>
      ${fact.text}
    </span>
  `
}

/** Sort key of the open pull request column. A repository whose count is not
 *  known sorts below one that has none. */
const COUNT_NOT_KNOWN = -1

function openPullCount(pulls: Observed<PullsSnapshot>, repoId: string): number {
  if (pulls.kind !== 'value') return COUNT_NOT_KNOWN
  const entry = pulls.data.byRepo.get(repoId)
  return entry?.pulls.kind === 'read' ? entry.pulls.pulls.length : COUNT_NOT_KNOWN
}

function RepoPullsCell(props: { readonly pulls: Observed<PullsSnapshot>; readonly repoId: string }) {
  const { pulls } = props
  if (pulls.kind === 'loading') return html`<span className="rp-plain">확인 중…</span>`
  if (pulls.kind === 'failed') return html`<span className="rp-toned" data-tone="bad">조회 실패</span>`
  if (pulls.kind !== 'value') return html`<span className="rp-plain">미보고</span>`
  if (pulls.data.repositoriesError !== null) return html`<span className="rp-toned" data-tone="bad">조회 실패</span>`
  const entry = pulls.data.byRepo.get(props.repoId)
  if (!entry || entry.pulls.kind === 'not_read') return html`<span className="rp-plain">읽지 않음</span>`
  if (entry.pulls.kind === 'not_github') return html`<span className="rp-plain">GitHub 아님</span>`
  if (entry.pulls.kind === 'failed') return html`<${Chip} tone="bad">조회 실패<//>`
  return html`<${PullAttention} pulls=${entry.pulls.pulls} unreadable=${entry.pulls.unreadable} />`
}

export function RepoTable(props: {
  readonly repos: readonly InfraRepository[]
  readonly pulls: Observed<PullsSnapshot>
  readonly selectedId: string | null
  readonly onSelect: (repoId: string) => void
}) {
  const { pulls, selectedId, onSelect } = props
  const columns = useMemo<readonly DataTableColumn<InfraRepository>[]>(() => [
    {
      id: 'name',
      header: '저장소',
      sortable: true,
      sortValue: (repo) => repo.name.toLowerCase(),
      // The row is clickable but not focusable, so the name is the keyboard
      // target. Its click stays here, or the row would select a second time.
      cell: (repo) => html`
        <button
          type="button"
          className="rp-repo-btn"
          aria-pressed=${repo.id === selectedId}
          onClick=${(event: SyntheticEvent) => {
            event.stopPropagation()
            onSelect(repo.id)
          }}
        >
          ${repo.name}
        </button>
      `,
    },
    {
      id: STATUS_COLUMN,
      header: '상태',
      sortable: true,
      sortValue: (repo) => REPO_STATUS_RANK[repo.status.kind],
      cell: (repo) => html`<${RepoStatusCell} repo=${repo} />`,
    },
    {
      id: 'synced',
      header: '마지막 동기화',
      sortable: true,
      sortValue: (repo) => repo.updated_at ?? 0,
      cell: (repo) => html`<${LastSync} repo=${repo} />`,
    },
    {
      id: 'pulls',
      header: '열린 PR',
      sortable: true,
      sortValue: (repo) => openPullCount(pulls, repo.id),
      cell: (repo) => html`<${RepoPullsCell} pulls=${pulls} repoId=${repo.id} />`,
    },
  ], [pulls, selectedId, onSelect])

  // A status every row shares is said once above the table instead of in a
  // column. The table stays when the column comes or goes; a sort on the
  // status column goes back to the name order when the column leaves.
  const [first] = props.repos
  const statusShared = findSameValueColumns(props.repos, [
    { id: STATUS_COLUMN, key: repoStatusKey },
  ]).has(STATUS_COLUMN)
  const shown = useMemo(
    () => (statusShared ? columns.filter((column) => column.id !== STATUS_COLUMN) : columns),
    [columns, statusShared],
  )
  const count = formatCount(props.repos.length)

  return html`
    ${statusShared && first !== undefined && html`
      <p className="rp-same" data-testid="infra-repos-same-status">
        <span>상태</span> <${RepoStatusCell} repo=${first} /> <span>${count}/${count}</span>
      </p>
    `}
    <${DataTable}
      data=${props.repos}
      columns=${shown}
      getRowId=${(repo: InfraRepository) => repo.id}
      selectedRowId=${selectedId}
      onRowClick=${(repo: InfraRepository) => onSelect(repo.id)}
      initialSort=${{ id: 'name' }}
      maxHeight=${props.repos.length > TABLE_SCROLL_AFTER ? TABLE_SCROLL_HEIGHT : undefined}
      caption="등록된 저장소"
      className=${statusShared ? 'rp-repos rp-repos-status-above' : 'rp-repos'}
    />
  `
}

export function RepoAddForm(props: {
  readonly onAdded: (repo: RegisteredRepository) => void
  readonly onUnconfirmed: () => void
}) {
  const [name, setName] = useState('')
  const [url, setUrl] = useState('')
  const [branch, setBranch] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const busyRef = useRef(false)

  const submit = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (busyRef.current || !canAdminRepos(authSession.peek())) return
    const repoName = name.trim()
    const repoUrl = url.trim()
    // `required` lets a field of spaces through.
    if (!repoName || !repoUrl) {
      setError('이름과 Git URL(또는 로컬 경로)을 입력해 주세요.')
      return
    }
    const startEpoch = currentSessionEpoch()
    busyRef.current = true
    setBusy(true)
    setError(null)
    try {
      const sent = {
        name: repoName,
        url: repoUrl,
        ...(branch.trim() ? { default_branch: branch.trim() } : {}),
        auto_sync: true,
      }
      const res = await apiMutate('POST', '/api/v1/repositories', sent, {
        decode: (raw: unknown) => decodeRepositoryRegistration(raw, sent),
      })
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        const { status } = res.error
        if (status !== null && status >= 400 && status < 500 && status !== 408) {
          setError(`저장소 등록 실패 · ${res.error.message}`)
        } else {
          setError('등록 결과를 확인하지 못했습니다. 다시 제출하기 전에 저장소 목록을 확인하세요.')
          props.onUnconfirmed()
        }
        return
      }
      props.onAdded(res.value)
    } finally {
      busyRef.current = false
      if (mountedRef.current) setBusy(false)
    }
  }

  const field = (label: string, placeholder: string, value: string, set: (next: string) => void, required: boolean) => html`
    <label className="rp-field">
      <span>${label}</span>
      <input
        type="text"
        placeholder=${placeholder}
        value=${value}
        required=${required}
        disabled=${busy}
        onInput=${(e: SyntheticEvent) => set((e.target as HTMLInputElement).value)}
      />
    </label>
  `

  return html`
    <form className="rp-form" onSubmit=${submit}>
      ${field('이름', 'masc', name, setName, true)}
      ${field('Git URL 또는 로컬 경로', 'https://github.com/owner/repo.git', url, setUrl, true)}
      ${field('기본 브랜치', '서버 기본값', branch, setBranch, false)}
      <button type="submit" className="btn-primary" disabled=${busy}>${busy ? '등록 중…' : '등록'}</button>
      <p className="rp-plain rp-form-wide">등록하면 서버가 저장소를 받아 두고, 새 커밋도 주기적으로 가져옵니다.</p>
      ${error !== null && html`<div className="rp-notice rp-form-wide" data-tone="bad" role="alert">${error}</div>`}
    </form>
  `
}
