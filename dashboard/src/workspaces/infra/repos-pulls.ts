/**
 * Infra > Repos: open GitHub pull requests of one repository.
 */

import { html } from '../../lib/html'
import { useMemo, useState } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { ReposPulls_reading$data, ReposPulls_reading$key } from '../../__generated__/ReposPulls_reading.graphql'
import type {
  ReposPulls_repository$data,
  ReposPulls_repository$key,
} from '../../__generated__/ReposPulls_repository.graphql'
import { DataTable, type DataTableColumn } from '../../components/primitives'
import { KeeperBadge } from '../../components/keeper-badge'
import { formatCount, type Tone } from './repos-model'
import {
  checksFact,
  filterPulls,
  mergeableFact,
  pullFailureSentence,
  pullReaderSentence,
  pullUrl,
  reviewFact,
  summarizePulls,
  unnamedAnswer,
  type PullFilter,
  type PullStates,
} from './repos-pulls-model'
import { Ago, Chip, StateWord } from './repos-sections'

const repositoryFragment = graphql`
  fragment ReposPulls_repository on Repository {
    slug
    pulls {
      __typename
      ... on PullsNotRead {
        __typename
      }
      ... on PullsNotGithub {
        __typename
      }
      ... on PullsRead {
        observedAt
        undecodable
        pulls {
          number
          draft
          checks
          review
          mergeable
          headReview
          headApproved
          author
          keeper
          title
        }
      }
      ... on PullsFailed {
        observedAt
        failure {
          __typename
          ... on PullsRepositoryNotVisible {
            __typename
          }
          ... on PullsTokenRejected {
            __typename
          }
          ... on PullsRateLimited {
            __typename
          }
          ... on PullsForbidden {
            status
          }
          ... on PullsHttpStatus {
            status
          }
          ... on PullsGraphqlErrors {
            messages
          }
          ... on PullsTransportFailed {
            message
          }
          ... on PullsResponseUnreadable {
            message
          }
        }
      }
    }
  }
`

const readingFragment = graphql`
  fragment ReposPulls_reading on RepositoryPulls {
    repositoriesError
    reader {
      __typename
      ... on PullsReaderReady {
        __typename
      }
      ... on PullsReaderNotDeclared {
        __typename
      }
      ... on PullsReaderDeclarationInvalid {
        reason
      }
      ... on PullsReaderTokenUnreadable {
        error
      }
    }
    keepers {
      __typename
      ... on PullsKeepersNotListed {
        __typename
      }
      ... on PullsKeepersListFailed {
        reason
      }
    }
  }
`

type RepoPulls = ReposPulls_repository$data['pulls']
type PullsRead = Extract<RepoPulls, { readonly __typename: 'PullsRead' }>
type RepoPull = PullsRead['pulls'][number]

/** Up to this many rows the table grows with the page and its header sticks
 *  under the repository head; beyond it the table scrolls inside itself. */
const PULLS_SCROLL_AFTER = 80
const PULLS_SCROLL_HEIGHT = 560

function pullColumns(slug: string | null | undefined): readonly DataTableColumn<RepoPull>[] {
  return [
    {
      // An identifier, not a quantity: it starts at the left edge like the
      // title beside it.
      id: 'number',
      header: '번호',
      sortable: true,
      sortValue: (pull) => pull.number,
      cell: (pull) => slug
        ? html`<a className="rp-link rp-nowrap mono" href=${pullUrl(slug, pull.number)} target="_blank" rel="noreferrer">#${pull.number}</a>`
        : html`<span className="rp-nowrap mono">#${pull.number}</span>`,
    },
    {
      id: 'title',
      header: '제목',
      sortable: true,
      sortValue: (pull) => (pull.title ?? '').toLowerCase(),
      // The cell shows two lines at most; the full title is one hover away.
      cell: (pull) => html`
        <span className="rp-pr-title" title=${pull.title ?? undefined}>
          ${pull.draft && html`<span className="rp-draft">Draft</span>`}${pull.title ?? '(제목 없음)'}
        </span>
      `,
    },
    {
      id: 'author',
      header: '작성',
      sortable: true,
      sortValue: (pull) => pull.keeper ?? pull.author ?? '',
      cell: (pull) => pull.keeper
        ? html`<${KeeperBadge} id=${pull.keeper} />`
        : html`<span className="rp-plain rp-nowrap">${pull.author ?? '미보고'}</span>`,
    },
    {
      id: 'checks',
      header: 'CI',
      sortable: true,
      sortValue: (pull) => checksFact(pull.checks).rank,
      cell: (pull) => html`<${StateWord} fact=${checksFact(pull.checks)} />`,
    },
    {
      id: 'review',
      header: '리뷰',
      sortable: true,
      sortValue: (pull) => reviewFact(pull.review).rank,
      cell: (pull) => html`
        <${StateWord} fact=${reviewFact(pull.review)} />
        ${pull.headReview === 'NOT_REVIEWED_ON_HEAD' && (pull.review === 'APPROVED' || pull.review === 'CHANGES_REQUESTED')
          && html`<div className="rp-fact-sub rp-nowrap">최신 커밋은 리뷰 전</div>`}
        ${pull.review === 'APPROVED' && pull.headReview !== 'NOT_REVIEWED_ON_HEAD' && html`
          <div className="rp-fact-sub rp-nowrap">
            ${pull.headApproved === true ? '최신 커밋 승인' : pull.headApproved === false ? '최신 커밋 승인 대기' : '최신 커밋 승인 미확인'}
          </div>
        `}
      `,
    },
    {
      id: 'mergeable',
      header: '병합',
      sortable: true,
      sortValue: (pull) => mergeableFact(pull.mergeable).rank,
      cell: (pull) => html`<${StateWord} fact=${mergeableFact(pull.mergeable)} />`,
    },
  ]
}

/** Counts of pull requests that need a hand. Each chip narrows the table to
 *  its rows and releases on a second press. */
function PullFilterChips(props: {
  readonly pulls: readonly RepoPull[]
  readonly filter: PullFilter
  readonly onFilter: (next: PullFilter) => void
}) {
  const summary = summarizePulls(props.pulls)
  const chip = (id: Exclude<PullFilter, 'all'>, label: string, n: number, tone: Tone) => n > 0 && html`
    <button
      type="button"
      className="rp-chip rp-chip-btn"
      data-tone=${tone}
      aria-pressed=${props.filter === id}
      onClick=${() => props.onFilter(props.filter === id ? 'all' : id)}
    >
      ${label} ${n}
    </button>
  `
  return html`
    <div className="rp-chips" role="group" aria-label="PR 걸러 보기">
      ${chip('conflicting', '충돌', summary.conflicting, 'bad')}
      ${chip('checksFailing', 'CI 실패', summary.checksFailing, 'bad')}
      ${chip('changesRequested', '변경 요청', summary.changesRequested, 'warn')}
      ${chip('ready', '병합 준비', summary.ready, 'ok')}
      ${props.filter !== 'all' && html`
        <span className="rp-section-note">${formatCount(filterPulls(props.pulls, props.filter).length)}건만 표시</span>
        <button type="button" className="rp-textbtn" onClick=${() => props.onFilter('all')}>전체 보기</button>
      `}
    </div>
  `
}

/** Read-only counts for the repository table, where a chip is not a control.
 *  `unreadable` pull requests are open but missing from the count beside them. */
export function PullAttention(props: { readonly pulls: readonly PullStates[]; readonly unreadable: number }) {
  const summary = summarizePulls(props.pulls)
  return html`
    <span className="rp-chips">
      <span className="rp-count">${summary.total}</span>
      ${props.unreadable > 0 && html`<${Chip} tone="warn">읽지 못함 ${formatCount(props.unreadable)}<//>`}
      ${summary.conflicting > 0 && html`<${Chip} tone="bad">충돌 ${summary.conflicting}<//>`}
      ${summary.checksFailing > 0 && html`<${Chip} tone="bad">CI 실패 ${summary.checksFailing}<//>`}
      ${summary.changesRequested > 0 && html`<${Chip} tone="warn">변경 요청 ${summary.changesRequested}<//>`}
      ${summary.ready > 0 && html`<${Chip} tone="ok">병합 준비 ${summary.ready}<//>`}
    </span>
  `
}

function PullsBody(props: {
  readonly slug: string | null | undefined
  readonly pulls: RepoPulls
  readonly reading: ReposPulls_reading$data
  readonly filter: PullFilter
}) {
  const { slug, pulls, reading } = props
  const columns = useMemo(() => pullColumns(slug), [slug])
  if (reading.repositoriesError != null) {
    return html`
      <div className="rp-notice" data-tone="bad" role="alert">
        저장소 목록을 읽지 못해 PR을 가져오지 못했습니다: ${reading.repositoriesError}
      </div>
    `
  }
  switch (pulls.__typename) {
    case 'PullsNotRead': {
      // Until a refresh returns the server does not know its reader yet.
      const readerProblem = reading.keepers.__typename === 'PullsKeepersNotListed'
        ? null
        : pullReaderSentence(reading.reader)
      if (readerProblem === null) {
        return html`<div className="rp-empty">아직 이 저장소의 PR을 읽지 않았습니다.</div>`
      }
      return html`
        <div className="rp-empty">
          <p>${readerProblem}</p>
          <p>고칠 때까지 Keeper에게 열린 PR 목록 도구를 주지 않습니다.</p>
        </div>
      `
    }
    case 'PullsNotGithub':
      return html`<div className="rp-empty">GitHub 저장소가 아니어서 PR을 읽지 않습니다.</div>`
    case 'PullsFailed':
      return html`<div className="rp-notice" data-tone="bad" role="alert">${pullFailureSentence(pulls.failure)}</div>`
    case 'PullsRead': {
      const shown = filterPulls(pulls.pulls, props.filter)
      const scrolls = shown.length > PULLS_SCROLL_AFTER
      return html`
        ${pulls.undecodable > 0 && html`
          <div className="rp-notice" data-tone="warn">PR ${formatCount(pulls.undecodable)}건은 응답을 읽지 못해 표에 없습니다.</div>
        `}
        ${pulls.pulls.length === 0
          ? html`<div className="rp-empty">열린 PR이 없습니다.</div>`
          : html`
              <${DataTable}
                data=${shown}
                columns=${columns}
                getRowId=${(pull: RepoPull) => String(pull.number)}
                initialSort=${{ id: 'number', desc: true }}
                maxHeight=${scrolls ? PULLS_SCROLL_HEIGHT : undefined}
                caption="열린 GitHub PR"
                className=${scrolls ? 'rp-pulls' : 'rp-pulls rp-pulls-flow'}
              />
            `}
        ${reading.keepers.__typename === 'PullsKeepersListFailed' && pulls.pulls.length > 0 && html`
          <p className="rp-section-note">
            Keeper 목록을 읽지 못해 작성자를 GitHub 계정 이름으로만 보여 줍니다: ${reading.keepers.reason}
          </p>
        `}
      `
    }
    default:
      return html`<div className="rp-notice" data-tone="bad" role="alert">${unnamedAnswer(pulls.__typename)}</div>`
  }
}

/** The open pull requests of the repository on screen. */
export function PullsSection(props: {
  readonly repo: ReposPulls_repository$key
  readonly reading: ReposPulls_reading$key
}) {
  const { slug, pulls } = useFragment(repositoryFragment, props.repo)
  const reading = useFragment(readingFragment, props.reading)
  const [filter, setFilter] = useState<PullFilter>('all')
  const read = pulls.__typename === 'PullsRead' ? pulls : null
  const observedAt = pulls.__typename === 'PullsRead' || pulls.__typename === 'PullsFailed' ? pulls.observedAt : null
  return html`
    <section className="rp-section" aria-label="열린 GitHub PR">
      <div className="rp-section-h">
        <div className="rp-section-title">
          <h3>열린 PR${read !== null ? ` ${formatCount(read.pulls.length)}` : ''}</h3>
          <${PullFilterChips} pulls=${read?.pulls ?? []} filter=${filter} onFilter=${setFilter} />
        </div>
        ${observedAt !== null && html`<${Ago} atSec=${observedAt} what="GitHub 확인" />`}
      </div>
      <${PullsBody} slug=${slug} pulls=${pulls} reading=${reading} filter=${filter} />
    </section>
  `
}
