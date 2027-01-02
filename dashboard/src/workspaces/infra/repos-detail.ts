/**
 * Infra > Repos: one repository. Its local clone (branch, distance from the
 * remote, uncommitted files), its open GitHub pull requests, and the files
 * Keepers wrote in the last 24 hours.
 *
 * Mounted with the repository id as its key, so the pull request filter and
 * every opened row start over when another repository is selected.
 */

import { html } from '../../lib/html'
import { canRestoreFocus, deepestActiveElement } from '../../lib/focus-scope'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { useCallback, useEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { graphql, useFragment } from 'react-relay'
import { createTwoFilesPatch } from 'diff'
import type { ReposDetail_repository$key } from '../../__generated__/ReposDetail_repository.graphql'
import type { ReposPulls_reading$key } from '../../__generated__/ReposPulls_reading.graphql'
import { KeeperBadge } from '../../components/keeper-badge'
import { authSession, resourceCache } from '../../core'
import { formatTimestampKo } from '../../lib/format-time'
import { canAccessKeeperPrivateContent } from '../keepers/keeper-access'
import { loadKeeperRoster, readKeeperRosterSources } from '../keepers/keeper-roster-read'
import { RepoStateWord } from './repos-list'
import type { RepoGitState } from './repos-git-model'
import { formatCount, groupWritesByFile, type Fact } from './repos-model'
import { PullsSection } from './repos-pulls'
import { activityKey, gitKey, loadActivity, loadGit, useRefetchWhenStale } from './repos-reads'
import { Ago, Chip, SummaryRow } from './repos-sections'
import { CausalWaterfallLink, DiffLines, KeeperFilesSection } from './repos-writes'
import type { RepoActivityChange, RepoActivityData, WorkspaceViewProps } from './types'

const repositoryFragment = graphql`
  fragment ReposDetail_repository on Repository {
    repositoryId
    name
    resolvedLocalPath
    status
    errorMessage
    updatedAt
    slug
    ...ReposPulls_repository
  }
`

const INSPECT_DIFF_MAX_LINES = 500
const HEAD_HEIGHT_VAR = '--rp-head-h'
/** The Sync button's label while a sync is in flight. The button is laid out
 *  as wide as this label from the start (`infra.css`), so it holds its width. */
const SYNCING_LABEL = '가져오는 중…'

/** A manual sync that left the working tree alone, or failed: what the server
 *  said, and when. One that did what was asked leaves none. */
export interface UnfinishedSync {
  readonly fact: Fact
  readonly atSec: number
}

function buildUnifiedChangeDiff({ path, change }: RepoActivityChange): string {
  const patch = (before: string, after: string) =>
    createTwoFilesPatch(`a/${path}`, `b/${path}`, before, after, 'before', 'after', { context: 3 })
  switch (change.kind) {
    case 'edit':
      return patch(change.before, change.after)
    case 'write':
      return patch('', change.content)
    case 'insert': {
      const lines = change.text.split('\n')
      return [`@@ -${change.line},0 +${change.line},${lines.length} @@`, ...lines.map((line) => `+${line}`)].join('\n')
    }
    case 'from_host':
      return patch('', '[received from host]')
    case 'materialize':
      return patch('', `[materialized content sha256=${change.sha256}]`)
  }
}

/** The pull request table header sticks just below the repository head, so the
 *  card carries that head's height, which changes when the head wraps. The
 *  height is rounded down: a header half a pixel lower leaves a seam that the
 *  rows scrolling under it show through. */
function useHeadHeight() {
  const card = useRef<HTMLElement>(null)
  const head = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const cardEl = card.current
    const headEl = head.current
    if (cardEl === null || headEl === null || typeof ResizeObserver === 'undefined') return undefined
    const apply = () => {
      cardEl.style.setProperty(HEAD_HEIGHT_VAR, `${Math.floor(headEl.getBoundingClientRect().height)}px`)
    }
    apply()
    const observer = new ResizeObserver(apply)
    observer.observe(headEl)
    return () => observer.disconnect()
  }, [])
  return { card, head }
}

/** Where the clone is on the server. The head carries only a button; the
 *  path itself opens in the drawer. */
function ClonePathButton(props: {
  readonly repoName: string
  readonly path: string
  readonly onInspect: WorkspaceViewProps['onInspect']
}) {
  const open = () => props.onInspect({
    title: '로컬 클론 경로',
    subtitle: props.repoName,
    kind: 'repo_clone_path',
    data: { local_path: props.path },
  })
  return html`<button type="button" className="rp-textbtn" onClick=${open}>로컬 클론 경로</button>`
}

export function RepoDetail(props: {
  readonly repo: ReposDetail_repository$key
  readonly reading: ReposPulls_reading$key
  /** Whether this session may sync the repository and read the Keeper write
   *  record. Without it the record is not requested. */
  readonly canAdmin: boolean
  readonly syncing: boolean
  readonly removing: boolean
  readonly unfinishedSync: UnfinishedSync | undefined
  readonly onSync: () => void
  readonly onRemove: () => void
  readonly onInspect: WorkspaceViewProps['onInspect']
}) {
  const { unfinishedSync } = props
  const repo = useFragment(repositoryFragment, props.repo)
  const repoId = repo.repositoryId
  const gitObs = resourceCache.observe<RepoGitState>(gitKey(repoId)).value
  const activityObs = resourceCache.observe<RepoActivityData>(activityKey(repoId)).value
  const [confirmRemove, setConfirmRemove] = useState(false)
  const removeBtnRef = useRef<HTMLButtonElement>(null)
  const confirmWrapRef = useRef<HTMLSpanElement>(null)
  const restoreRemoveFocusRef = useRef(false)
  const { card, head } = useHeadHeight()

  const cancelRemove = () => {
    const active = deepestActiveElement()
    restoreRemoveFocusRef.current =
      canRestoreFocus(removeBtnRef.current) || (confirmWrapRef.current?.contains(active) ?? false)
    setConfirmRemove(false)
  }

  useEffect(() => {
    if (confirmRemove || !restoreRemoveFocusRef.current) return
    restoreRemoveFocusRef.current = false
    if (removeBtnRef.current?.isConnected && canRestoreFocus(removeBtnRef.current)) {
      removeBtnRef.current.focus()
    }
  }, [confirmRemove])

  // `loadActivity` sends nothing for a session that may not read the record.
  useEffect(() => {
    void loadGit(repoId, 'mount')
    void loadActivity(repoId, 'mount')
  }, [props.canAdmin])

  // A sync or a finished clone rewrites the row; what was read about the clone
  // before that is out of date, including a "no clone yet" answer.
  const rowStamp = `${repo.status}:${repo.updatedAt}`
  const readAtStamp = useRef(rowStamp)
  useEffect(() => {
    if (readAtStamp.current === rowStamp) return
    readAtStamp.current = rowStamp
    void loadGit(repoId, 'manual')
    void loadActivity(repoId, 'manual')
  }, [rowStamp])

  useRefetchWhenStale(gitObs, () => void loadGit(repoId, 'mount'))
  useRefetchWhenStale(activityObs, () => void loadActivity(repoId, 'mount'))

  const files = useMemo(
    () => (activityObs.kind === 'value'
      ? groupWritesByFile(activityObs.data.changes, (write) => write.path)
      : []),
    [activityObs],
  )

  const { roster } = readKeeperRosterSources()
  const session = authSession.value
  const hasTurnRefs = activityObs.kind === 'value'
    && activityObs.data.changes.some((write) => write.turn_ref !== null)

  useEffect(() => {
    if (!props.canAdmin || !hasTurnRefs || roster.kind !== 'unreported') return
    void loadKeeperRoster('mount')
  }, [props.canAdmin, hasTurnRefs, roster.kind])

  const accessibleCausalKeepers = useMemo(() => {
    const allowed = new Set<string>()
    if (roster.kind !== 'value') return allowed
    for (const row of roster.data.rows) {
      if (canAccessKeeperPrivateContent(row.ownership, session)) {
        allowed.add(row.name)
      }
    }
    return allowed
  }, [roster, session])

  const canOpenCausalWaterfall = useCallback(
    (keeperName: string) => accessibleCausalKeepers.has(keeperName),
    [accessibleCausalKeepers],
  )

  const handleInspectDiff = (change: RepoActivityChange) => {
    const patch = buildUnifiedChangeDiff(change)
    const canLinkWaterfall = change.turn_ref !== null && canOpenCausalWaterfall(change.keeper)
    props.onInspect({
      title: change.path,
      subtitle: `${change.keeper} · ${formatTimestampKo(change.at)}${change.task_id ? ` · ${change.task_id}` : ''}`,
      kind: 'repo_diff',
      data: change,
      render: () => html`
        <div className="rp-section">
          <div className="rp-chips">
            <${KeeperBadge} id=${change.keeper} />
            <${Chip} tone=${change.succeeded ? 'ok' : 'bad'}>${change.succeeded ? '적용 성공' : '실패'}<//>
            ${change.turn !== null && html`<span className="rp-section-note">turn #${change.turn}</span>`}
            ${canLinkWaterfall && change.turn_ref !== null && html`
              <${CausalWaterfallLink} keeper=${change.keeper} turnRef=${change.turn_ref} />
            `}
          </div>
          <${DiffLines} patch=${patch} path=${change.path} maxLines=${INSPECT_DIFF_MAX_LINES} />
        </div>
      `,
    })
  }

  const writeCount = activityObs.kind === 'value' ? activityObs.data.changes.length : 0

  return html`
    <section className="rp-detail" ref=${card} aria-label=${`${repo.name} 상세`}>
      <div className="rp-head" ref=${head}>
        <div className="rp-head-main">
          <div className="rp-head-title">
            <h2>${repo.name}</h2>
            ${repo.status !== 'ACTIVE' && html`<${RepoStateWord} status=${repo.status} />`}
          </div>
          <div className="rp-head-sub">
            ${repo.slug && html`
              <a className="rp-link" href=${`https://github.com/${repo.slug}`} target="_blank" rel="noreferrer">${repo.slug}</a>
            `}
            ${repo.resolvedLocalPath !== '' && html`
              <${ClonePathButton} repoName=${repo.name} path=${repo.resolvedLocalPath} onInspect=${props.onInspect} />
            `}
          </div>
        </div>
        ${props.canAdmin && html`
          <div className="rp-head-actions">
            <button type="button" className="btn-primary" data-wide-label=${SYNCING_LABEL} disabled=${props.syncing || props.removing} onClick=${props.onSync}>
              <span>${props.syncing ? SYNCING_LABEL : '동기화'}</span>
            </button>
            ${confirmRemove
              ? html`
                  <span
                    ref=${confirmWrapRef}
                    style=${{ display: 'inline-flex', flexWrap: 'wrap', alignItems: 'center', gap: 'var(--sp-2)' }}
                    onKeyDown=${(e: ReactKeyboardEvent) => {
                      if (!isDismissEscape(e)) return
                      e.preventDefault()
                      e.stopPropagation()
                      e.nativeEvent.stopPropagation()
                      if (props.removing) return
                      cancelRemove()
                    }}
                  >
                    <button
                      type="button"
                      className="btn-danger"
                      disabled=${props.removing}
                      aria-busy=${props.removing}
                      onKeyDown=${preventRepeatedEnter}
                      onClick=${() => {
                        props.onRemove()
                      }}
                    >
                      ${props.removing ? '해제 중…' : '해제 확인'}
                    </button>
                    <button type="button" className="btn-ghost" disabled=${props.removing} onClick=${cancelRemove}>
                      취소
                    </button>
                  </span>
                `
              : html`
                  <button ref=${removeBtnRef} type="button" className="btn-ghost" disabled=${props.removing} onClick=${() => setConfirmRemove(true)}>
                    등록 해제
                  </button>
                `}
          </div>
        `}
      </div>

      <div className="rp-body">
        ${repo.status === 'ERROR' && html`
          <div className="rp-notice" data-tone="bad" role="alert">
            ${repo.errorMessage
              ? `오류: ${repo.errorMessage}`
              : '마지막 동기화가 실패했습니다. 서버가 이유를 남기지 않았습니다.'}
          </div>
        `}
        ${unfinishedSync && html`
          <div className="rp-notice" data-tone=${unfinishedSync.fact.tone}>
            <span role=${unfinishedSync.fact.tone === 'bad' ? 'alert' : 'status'}>${unfinishedSync.fact.text}</span>
            <${Ago} atSec=${unfinishedSync.atSec} what="동기화" />
          </div>
        `}

        <${SummaryRow}
          git=${gitObs}
          activity=${props.canAdmin ? activityObs : null}
          fileCount=${files.length}
          onRetryGit=${() => void loadGit(repoId, 'manual')}
          onRetryActivity=${() => void loadActivity(repoId, 'manual')}
        />

        <${PullsSection} repo=${repo} reading=${props.reading} />

        <section className="rp-section" aria-label="Keeper가 쓴 파일">
          <div className="rp-section-h">
            <h3>최근 24시간 Keeper가 쓴 파일${props.canAdmin && activityObs.kind === 'value' ? ` ${formatCount(files.length)}` : ''}</h3>
            ${props.canAdmin && files.length > 0 && html`
              <span className="rp-section-note">쓰기 ${formatCount(writeCount)}회 · 최근에 쓴 순</span>
            `}
          </div>
          ${props.canAdmin
            ? html`
                <${KeeperFilesSection}
                  activity=${activityObs}
                  files=${files}
                  patchOf=${buildUnifiedChangeDiff}
                  onInspect=${handleInspectDiff}
                  onRetry=${() => void loadActivity(repoId, 'manual')}
                  canOpenCausalWaterfall=${canOpenCausalWaterfall}
                />
              `
            : html`
                <div className="rp-empty" data-testid="infra-repo-activity-admin-locked" role="status">
                  Keeper가 쓴 파일 기록과 저장소 등록·동기화는 관리자 전용입니다.
                </div>
              `}
        </section>
      </div>
    </section>
  `
}
