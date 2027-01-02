/**
 * The history of a file in the Files tab: its commits, and what one of them
 * changed. The reads are in keeper-file-history-api.ts.
 */

import { html } from '../../lib/html'
import type { DiffAnchor, DiffIdeMemo } from '../../lib/ide-memo'
import { TimeAgo } from '../../components/common/time-ago'
import { UnifiedDiffView, type DiffLineSelection } from '../../components/common/unified-diff'
import { languageTagOfPath } from '../../components/common/source-payload'
import type { Observed } from '../../core'
import {
  FILE_HISTORY_LIMIT,
  fallbackDiffAnchor,
  gitReadFailureText,
  sameComparison,
  type FileChange,
  type FileCommit,
  type FileComparison,
  type WholeFileChange,
} from './keeper-file-history-api'
import { fileFailureText } from './keeper-files-api'
import './keeper-file-history.css'

const UNCOMMITTED: FileComparison = { kind: 'uncommitted' }

function Note(props: { readonly testId: string; readonly text: string }) {
  return html`<p className="kp-history-note" data-testid=${props.testId}>${props.text}</p>`
}

function Failure(props: { readonly testId: string; readonly text: string; readonly onRetry: () => void }) {
  return html`
    <div className="kp-history-note" data-testid=${props.testId}>
      <span role="alert">${props.text}</span>
      <button type="button" className="rich-code-btn" onClick=${props.onRetry}>다시</button>
    </div>
  `
}

export function FileHistoryPanel(props: {
  readonly observed: Observed<readonly FileCommit[]>
  readonly picked: FileComparison | null
  readonly onPick: (comparison: FileComparison) => void
  readonly onRetry: () => void
}) {
  const { observed, picked, onPick } = props
  switch (observed.kind) {
    case 'loading':
      return html`<p className="kp-history-note" role="status">이력을 읽는 중…</p>`
    case 'absent':
      return html`<${Note} testId="files-history-no-repository" text="이 파일은 git 저장소 안에 있지 않습니다." />`
    case 'unreported':
      return html`<${Note} testId="files-history-unread" text=${observed.reason ?? '이력을 읽지 않았습니다.'} />`
    case 'failed':
      return html`<${Failure} testId="files-history-failed" text=${gitReadFailureText(observed.error)}
        onRetry=${props.onRetry} />`
    case 'value': {
      const commits = observed.data
      if (commits.length === 0) {
        return html`<${Note} testId="files-history-empty" text="아직 커밋한 적이 없는 파일입니다." />`
      }
      return html`
        <ol className="kp-history-list" data-testid="files-history-list">
          <li>
            <button
              type="button"
              className="kp-history-row"
              aria-pressed=${sameComparison(picked, UNCOMMITTED) ? 'true' : 'false'}
              data-comparison="uncommitted"
              onClick=${() => onPick(UNCOMMITTED)}
            >
              <span className="kp-history-subject">커밋하지 않은 변경</span>
            </button>
          </li>
          ${commits.map((commit) => {
            const comparison: FileComparison = { kind: 'commit', hash: commit.hash }
            return html`
              <li key=${commit.hash}>
                <button
                  type="button"
                  className="kp-history-row"
                  aria-pressed=${sameComparison(picked, comparison) ? 'true' : 'false'}
                  data-comparison=${commit.hash}
                  onClick=${() => onPick(comparison)}
                >
                  <span className="kp-history-subject">${commit.subject}</span>
                  <span className="kp-history-meta">
                    <span>${commit.author}</span>
                    <${TimeAgo} timestamp=${commit.authoredAt} />
                    <span className="mono">${commit.hash}</span>
                  </span>
                </button>
              </li>
            `
          })}
        </ol>
        ${commits.length >= FILE_HISTORY_LIMIT
          ? html`<${Note} testId="files-history-cut" text=${`최근 커밋 ${FILE_HISTORY_LIMIT}개까지 보입니다.`} />`
          : html`<${Note} testId="files-history-end" text="파일 이름을 바꿨다면 그 전 이력은 보이지 않습니다." />`}
      `
    }
  }
}

function wholeFileText(what: WholeFileChange): string {
  switch (what.kind) {
    case 'file_added':
      return '빈 파일을 새로 만들었습니다.'
    case 'file_deleted':
      return '빈 파일을 지웠습니다.'
    case 'binary':
      return '글자가 아닌 파일이라 줄로 비교하지 않습니다. 내용은 바뀌었습니다.'
    case 'mode_changed':
      return `내용은 그대로이고 파일 권한만 바뀌었습니다 (${what.oldMode} → ${what.newMode}).`
    case 'unnamed':
      return '바뀌었지만 보여 줄 줄이 없습니다.'
  }
}

function noChangeText(comparison: FileComparison): string {
  switch (comparison.kind) {
    case 'uncommitted':
      return '마지막 커밋과 내용이 같습니다.'
    case 'commit':
      return '이 커밋은 첫 부모와 견줘 이 파일을 바꾸지 않았습니다.'
    case 'since_fork':
      return '가지가 갈라진 때와 지금 내용이 같습니다.'
    case 'new_file':
      return '빈 파일입니다.'
  }
}

function comparisonScopeKey(comparison: FileComparison): string {
  switch (comparison.kind) {
    case 'commit':
      return `commit:${comparison.hash}`
    case 'since_fork':
      return `since:${comparison.fork}`
    case 'uncommitted':
    case 'new_file':
      return comparison.kind
  }
}

export function FileChangeView(props: {
  readonly observed: Observed<FileChange>
  readonly path: string
  readonly comparison: FileComparison
  readonly onRetry: () => void
  readonly ideMemos?: ReadonlyMap<number, DiffIdeMemo>
  readonly onMemoSteer?: (entry: DiffIdeMemo) => void
  readonly onLineSteer?: (selection: DiffLineSelection, anchor: DiffAnchor) => void
  readonly onBatchLinesSteer?: (selections: readonly DiffLineSelection[], anchor: DiffAnchor) => void
  readonly steerReadOnlyNotice?: string | null
}) {
  const { observed } = props
  switch (observed.kind) {
    case 'loading':
      return html`<p className="kp-history-note" role="status">바뀐 내용을 읽는 중…</p>`
    case 'absent':
    case 'unreported':
      return html`<${Failure} testId="files-change-failed" text=${observed.reason ?? '바뀐 내용을 읽지 못했습니다.'}
        onRetry=${props.onRetry} />`
    case 'failed':
      return html`<${Failure}
        testId="files-change-failed"
        text=${props.comparison.kind === 'new_file' ? fileFailureText(observed.error) : gitReadFailureText(observed.error)}
        onRetry=${props.onRetry}
      />`
    case 'value': {
      const change = observed.data
      switch (change.kind) {
        case 'none':
          return html`<${Note} testId="files-change-none" text=${noChangeText(props.comparison)} />`
        case 'whole':
          return html`<${Note} testId="files-change-whole" text=${wholeFileText(change.what)} />`
        case 'lines': {
          const anchor = change.anchor ?? fallbackDiffAnchor(props.comparison)
          return html`<${UnifiedDiffView}
            diffText=${change.diffText}
            scopeKey=${`${props.path}\0${comparisonScopeKey(props.comparison)}`}
            language=${languageTagOfPath(props.path) ?? undefined}
            allowSplit=${true}
            testId="files-change-lines"
            ideMemos=${props.ideMemos}
            onMemoSteer=${props.onMemoSteer}
            onLineSteer=${props.onLineSteer ? (sel: DiffLineSelection) => props.onLineSteer!(sel, anchor) : undefined}
            onBatchLinesSteer=${props.onBatchLinesSteer
              ? (sels: readonly DiffLineSelection[]) => props.onBatchLinesSteer!(sels, anchor)
              : undefined}
            steerReadOnlyNotice=${props.steerReadOnlyNotice}
          />`
        }
      }
    }
  }
}
