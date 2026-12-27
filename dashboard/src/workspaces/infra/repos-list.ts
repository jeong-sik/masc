/**
 * Infra > Repos: the repository table and the add form.
 */

import { html } from '../../lib/html'
import { useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { ReposList_reading$key } from '../../__generated__/ReposList_reading.graphql'
import type {
  ReposList_repositories$data,
  ReposList_repositories$key,
  RepositoryStatus,
} from '../../__generated__/ReposList_repositories.graphql'
import { apiMutate, authSession, currentSessionEpoch, isEpochCurrent } from '../../core'
import { decodeRepositoryRegistration, type RegisteredRepository } from '../../api/repositories'
import { formatTimestampKo } from '../../lib/format-time'
import { DataTable, type DataTableColumn } from '../../components/primitives'
import {
  formatCount,
  lastSyncFact,
  repoStatusFact,
  repoStatusKey,
  type RepoSyncClock,
} from './repos-model'
import { PullAttention } from './repos-pulls'
import { canAdminRepos } from './repos-reads'
import { Chip, StateWord, useNowSec } from './repos-sections'
import { findSameValueColumns } from './same-value-columns'

const repositoriesFragment = graphql`
  fragment ReposList_repositories on Repository @relay(plural: true) {
    repositoryId
    name
    status
    autoSync
    updatedAt
    pulls {
      __typename
      ... on PullsNotRead {
        __typename
      }
      ... on PullsNotGithub {
        __typename
      }
      ... on PullsRead {
        undecodable
        pulls {
          draft
          checks
          review
          mergeable
          headReview
          headApproved
        }
      }
    }
  }
`

const readingFragment = graphql`
  fragment ReposList_reading on RepositoryPulls {
    repositoriesError
  }
`

type RepoRow = ReposList_repositories$data[number]

const TABLE_SCROLL_AFTER = 8
const TABLE_SCROLL_HEIGHT = 340
const STATUS_COLUMN = 'status'

export function RepoStateWord(props: { readonly status: RepositoryStatus }) {
  return html`<${StateWord} fact=${repoStatusFact(props.status)} />`
}

/** The status cell of a repository row. `repoStatusKey` names what it draws. */
function RepoStatusCell(props: { readonly repo: RepoSyncClock }) {
  return html`
    <span className="rp-chips">
      <${RepoStateWord} status=${props.repo.status} />
      ${!props.repo.autoSync && html`<${Chip}>자동 동기화 꺼짐<//>`}
    </span>
  `
}

function LastSync(props: { readonly repo: RepoSyncClock }) {
  const fact = lastSyncFact(props.repo, useNowSec())
  const at = props.repo.updatedAt
  return html`
    <span className="rp-toned rp-nowrap" data-tone=${fact.tone} title=${at != null ? formatTimestampKo(at) : undefined}>
      ${fact.text}
    </span>
  `
}

/** Sort key of the open pull request column. A repository whose count is not
 *  known sorts below one that has none. */
const COUNT_NOT_KNOWN = -1

function openPullCount(pulls: RepoRow['pulls']): number {
  return pulls.__typename === 'PullsRead' ? pulls.pulls.length : COUNT_NOT_KNOWN
}

function RepoPullsCell(props: { readonly pulls: RepoRow['pulls']; readonly listFailed: boolean }) {
  const { pulls } = props
  if (props.listFailed) return html`<span className="rp-toned" data-tone="bad">조회 실패</span>`
  switch (pulls.__typename) {
    case 'PullsNotRead': return html`<span className="rp-plain">읽지 않음</span>`
    case 'PullsNotGithub': return html`<span className="rp-plain">GitHub 아님</span>`
    case 'PullsRead': return html`<${PullAttention} pulls=${pulls.pulls} unreadable=${pulls.undecodable} />`
    default: return html`<${Chip} tone="bad">조회 실패<//>`
  }
}

export function RepoTable(props: {
  readonly repos: ReposList_repositories$key
  readonly reading: ReposList_reading$key
  readonly selectedId: string | null
  readonly onSelect: (repoId: string) => void
}) {
  const { selectedId, onSelect } = props
  const repos = useFragment(repositoriesFragment, props.repos)
  const listFailed = useFragment(readingFragment, props.reading).repositoriesError != null
  const columns = useMemo<readonly DataTableColumn<RepoRow>[]>(() => [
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
          aria-pressed=${repo.repositoryId === selectedId}
          onClick=${(event: SyntheticEvent) => {
            event.stopPropagation()
            onSelect(repo.repositoryId)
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
      sortValue: (repo) => repoStatusFact(repo.status).rank,
      cell: (repo) => html`<${RepoStatusCell} repo=${repo} />`,
    },
    {
      id: 'synced',
      header: '마지막 동기화',
      sortable: true,
      sortValue: (repo) => repo.updatedAt ?? 0,
      cell: (repo) => html`<${LastSync} repo=${repo} />`,
    },
    {
      id: 'pulls',
      header: '열린 PR',
      sortable: true,
      sortValue: (repo) => openPullCount(repo.pulls),
      cell: (repo) => html`<${RepoPullsCell} pulls=${repo.pulls} listFailed=${listFailed} />`,
    },
  ], [listFailed, selectedId, onSelect])

  // A status every row shares is said once above the table instead of in a
  // column. The table stays when the column comes or goes; a sort on the
  // status column goes back to the name order when the column leaves.
  const [first] = repos
  const statusShared = findSameValueColumns(repos, [
    { id: STATUS_COLUMN, key: repoStatusKey },
  ]).has(STATUS_COLUMN)
  const shown = useMemo(
    () => (statusShared ? columns.filter((column) => column.id !== STATUS_COLUMN) : columns),
    [columns, statusShared],
  )
  const count = formatCount(repos.length)

  return html`
    ${statusShared && first !== undefined && html`
      <p className="rp-same" data-testid="infra-repos-same-status">
        <span>상태</span> <${RepoStatusCell} repo=${first} /> <span>${count}/${count}</span>
      </p>
    `}
    <${DataTable}
      data=${repos}
      columns=${shown}
      getRowId=${(repo: RepoRow) => repo.repositoryId}
      selectedRowId=${selectedId}
      onRowClick=${(repo: RepoRow) => onSelect(repo.repositoryId)}
      initialSort=${{ id: 'name' }}
      maxHeight=${repos.length > TABLE_SCROLL_AFTER ? TABLE_SCROLL_HEIGHT : undefined}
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
      const sent = { name: repoName, url: repoUrl, auto_sync: true }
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
      <button type="submit" className="btn-primary" disabled=${busy}>${busy ? '등록 중…' : '등록'}</button>
      <p className="rp-plain rp-form-wide">등록하면 서버가 저장소를 받아 두고, 새 커밋도 주기적으로 가져옵니다.</p>
      ${error !== null && html`<div className="rp-notice rp-form-wide" data-tone="bad" role="alert">${error}</div>`}
    </form>
  `
}
