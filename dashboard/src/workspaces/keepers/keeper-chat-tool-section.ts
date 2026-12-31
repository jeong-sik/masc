import { Suspense, type ReactNode } from 'react'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { decodeSourcePayload } from '../../components/common/source-payload'
import { shouldDefaultCollapse, StructuredPayloadView } from '../../components/primitives/structured-payload'
import { html } from '../../lib/html'
import { CodeLoadError, createPreloadableLazy } from '../../lib/lazy-component'
import { isMobileViewport } from '../../shell/shell-state'
import { summarizePayloadLine, toolResultMarkdownPreview } from './chat-blocks'
import type { TranscriptExpansion } from './keeper-chat-expansion'
import type { ToolResults } from './keeper-chat-tool-results'
import {
  TOOL_RESULT_MAX_PAGES_PER_BURST,
  formatByteSize,
  formatToolResultProgress,
  isLongToolOutput,
  type ToolResultState,
} from './tool-result-state'
import type { ChatToolBlock } from './types'

const lazyKeeperSourcePayload = createPreloadableLazy(
  async () => (await import('./keeper-code-outline')).KeeperSourcePayload,
)

const UTF8 = new TextEncoder()
const PREVIEW_CHARS = 120

function SmallButton({ onClick, children, testId, pressed, expanded, disabled }: {
  readonly onClick: () => void
  readonly children?: ReactNode
  readonly testId?: string
  readonly pressed?: boolean
  readonly expanded?: boolean
  readonly disabled?: boolean
}) {
  return html`
    <button
      type="button"
      className="btn-ghost kp-toggle-btn"
      data-testid=${testId}
      aria-pressed=${pressed === undefined ? undefined : pressed ? 'true' : 'false'}
      aria-expanded=${expanded === undefined ? undefined : expanded ? 'true' : 'false'}
      disabled=${disabled}
      onClick=${onClick}
    >
      ${children}
    </button>
  `
}

/** The recorded original behind a result section. */
interface SectionOriginal {
  /** What was read of it; undefined before the first read. */
  readonly state: ToolResultState | undefined
  readonly executionId: string | undefined
  /** The label of the stored reference that the text is, or stands for. */
  readonly reference?: string
}

function OriginalPager({ executionId, state, progress, results }: {
  readonly executionId: string
  readonly state: ToolResultState
  readonly progress: string | null
  readonly results: Pick<ToolResults, 'loadMore'>
}) {
  const isLoading = state.loadingMore === true
  return html`
    <div className="kp-tool-result-pager" data-testid="tool-result-pager">
      <span className="kp-pill" data-tone="warn">
        ${isLoading ? `불러오는 중… (${progress ?? ''})` : progress ?? '일부 표시'}
      </span>
      <div className="kp-block-subactions">
        <${SmallButton} disabled=${isLoading} onClick=${() => void results.loadMore(executionId, 1)}>
          더 불러오기 (+16KB)
        <//>
        <${SmallButton} disabled=${isLoading} onClick=${() => void results.loadMore(executionId, TOOL_RESULT_MAX_PAGES_PER_BURST)}>
          끝까지 불러오기
        <//>
      </div>
    </div>
  `
}

function OriginalPagerError({ executionId, message, isConflict, results }: {
  readonly executionId: string
  readonly message: string
  /** The original changed since its first page, so its next page would not continue it. */
  readonly isConflict: boolean
  readonly results: Pick<ToolResults, 'loadMore' | 'request'>
}) {
  return html`
    <div className="kp-tool-result-error" data-testid="tool-result-load-more-error">
      <span role="alert">${message}</span>
      <div className="kp-block-subactions">
        ${!isConflict && html`
          <${SmallButton} onClick=${() => void results.loadMore(executionId, 1)}>다시 시도<//>
        `}
        <${SmallButton} onClick=${() => void results.request(executionId, 'explicit')}>처음부터 다시 불러오기<//>
      </div>
    </div>
  `
}

/** The input or the result of one tool call, with its size, view and copy buttons. */
export function ToolPayloadSection({ sectionKey, label, text, keeperName, expansion, original, results, canReadPrivate }: {
  /** Keeps the reader's choices for this section. */
  readonly sectionKey: string
  readonly label: string
  readonly text: string
  readonly keeperName: string
  readonly expansion: Pick<TranscriptExpansion, 'sections' | 'setSection' | 'copiedSection' | 'copySection'>
  /** Given for a result; an input has no recorded original of its own. */
  readonly original?: SectionOriginal
  readonly results: Pick<ToolResults, 'loadMore' | 'request'>
  readonly canReadPrivate: boolean
}) {
  const mobile = isMobileViewport.value
  const view = expansion.sections[sectionKey] ?? {}
  const loaded = original?.state?.status === 'loaded' ? original.state : null
  // A whole section says its size once, in the size badge. Only one still
  // missing pages adds how much of its stored original has come; a recorded
  // reference's marker has no size of what it names, so it shows only that.
  const isPartial = original?.state?.eof === false
  const progress = isPartial ? formatToolResultProgress(original?.state) : null
  // A phone has no inner scroll for a section, so a long one starts folded
  // even after its pages load.
  const isFolded = view.folded ?? ((mobile || loaded === null) && shouldDefaultCollapse(text))
  const isFullHeight = view.fullHeight === true
  const trimmed = text.trim()
  const canTree = (trimmed.startsWith('{') && trimmed.endsWith('}')) || (trimmed.startsWith('[') && trimmed.endsWith(']'))
  const isTree = !mobile && canTree && view.tree === true
  const lineCount = text === '' ? 0 : text.split('\n').length
  const markdown = original && (loaded === null || (loaded.eof && !loaded.isBinary))
    ? toolResultMarkdownPreview(text) : null
  // A payload carrying a file's text (a Read result, a Write or Edit input)
  // shows that text as code in the file's language, after its other fields.
  const source = !isFolded && !isTree && markdown === null ? decodeSourcePayload(text) : null
  const shownSource = view.rawSource === true ? null : source
  const executionId = canReadPrivate ? original?.executionId : undefined

  const content = () => {
    if (isFolded) {
      return html`
        <button
          type="button"
          className="spv-collapsed-preview mono"
          data-testid="tool-section-preview"
          aria-expanded=${false}
          onClick=${() => expansion.setSection(sectionKey, { folded: false })}
          title="클릭하여 전체 내용 펼치기"
        >
          <span className="spv-preview-text">${summarizePayloadLine(text, PREVIEW_CHARS)}</span>
          <span className="spv-preview-hint" aria-hidden="true">▾</span>
        </button>
      `
    }
    const raw = html`<pre className=${isFullHeight ? 'kp-block-pre kp-block-pre--expanded' : 'kp-block-pre'}>${text}</pre>`
    if (markdown !== null) {
      return html`
        <${MarkdownContent} text=${markdown} />
        <details open=${isFullHeight || undefined}>
          <summary>저장 참조</summary>
          ${raw}
        </details>
      `
    }
    if (isTree) {
      return html`
        <${StructuredPayloadView}
          value=${text}
          defaultCollapsed=${false}
          defaultMode="tree"
          testId="tool-section-tree"
        />
      `
    }
    if (shownSource !== null) {
      return html`
        <${ErrorBoundary}
          label="코드 보기"
          severity="recoverable"
          resetKey=${sectionKey}
          fallback=${(error: Error, reset: () => void) => html`
            <div className="kp-tool-result-error" data-testid="tool-source-load-error">
              <span role="alert">
                ${error instanceof CodeLoadError
                  ? '코드 개요 모듈을 불러오지 못해 원문을 표시합니다.'
                  : error.message}
              </span>
              <div className="kp-block-subactions">
                <${SmallButton} onClick=${reset}>다시 시도<//>
              </div>
            </div>
            ${raw}
          `}
        >
          <${Suspense} fallback=${raw}>
            <${lazyKeeperSourcePayload.Component} keeper=${keeperName} payload=${shownSource} offerOutline=${original !== undefined} />
          <//>
        <//>
      `
    }
    return raw
  }

  // One box per section: a bar that sticks while its section is read stays in
  // that section, and never sits on the bar of the section before it.
  return html`
    <div className="kp-tool-section">
      <div className="kp-block-subbar" data-testid="tool-section-bar" data-folded=${isFolded ? 'true' : 'false'}>
        <div className="kp-pill-row">
          <span className="kp-block-sublabel">
            ${original?.reference ?? label}${loaded !== null && isPartial ? ' · 일부 표시' : ''}
          </span>
          ${!original?.reference && html`<span className="kp-pill tnum" data-testid="tool-section-meta">
            ${`${formatByteSize(UTF8.encode(text).length)} · ${lineCount.toLocaleString()}줄`}
          </span>`}
          ${progress && html`<span className="kp-pill" data-tone="warn">${progress}</span>`}
          ${loaded?.isBinary && html`
            <span className="kp-pill">바이너리 · ${formatByteSize(loaded.totalBytes ?? loaded.recordedBytes ?? 0)}</span>
          `}
        </div>
        <div className="kp-block-subactions">
          ${source !== null && html`
            <${SmallButton}
              testId="tool-section-source-toggle"
              pressed=${shownSource !== null}
              onClick=${() => expansion.setSection(sectionKey, { rawSource: shownSource !== null })}
            >
              ${shownSource !== null ? '원문' : '코드'}
            <//>
          `}
          ${!mobile && canTree && markdown === null && !isFolded && html`
            <${SmallButton}
              testId="tool-section-tree-toggle"
              pressed=${isTree}
              onClick=${() => expansion.setSection(sectionKey, { tree: !isTree })}
            >
              ${isTree ? '원문' : '트리'}
            <//>
          `}
          <${SmallButton} onClick=${() => void expansion.copySection(sectionKey, text)}>
            ${expansion.copiedSection === sectionKey ? '복사됨' : '복사'}
          <//>
          ${!mobile && !isFolded && !isTree && shownSource === null && isLongToolOutput(text) && html`
            <${SmallButton} onClick=${() => expansion.setSection(sectionKey, { fullHeight: !isFullHeight })}>
              ${isFullHeight ? '축소' : '전체 높이'}
            <//>
          `}
          <${SmallButton}
            testId="tool-section-fold-toggle"
            expanded=${!isFolded}
            onClick=${() => expansion.setSection(sectionKey, { folded: !isFolded })}
          >
            ${isFolded ? '펼치기' : '접기'}
          <//>
        </div>
      </div>
      ${content()}
      ${executionId && loaded !== null && !loaded.eof && !loaded.isBinary && html`
        <${OriginalPager} executionId=${executionId} state=${loaded} progress=${progress} results=${results} />
      `}
      ${executionId && loaded?.loadMoreError && html`
        <${OriginalPagerError}
          executionId=${executionId}
          message=${loaded.loadMoreError}
          isConflict=${loaded.loadMoreConflict === true}
          results=${results}
        />
      `}
    </div>
  `
}

function waitingWords(tool: ChatToolBlock, status: string | undefined): string {
  if (tool.progressLabel != null) return tool.progressLabel
  switch (status) {
    case 'running':
      return '도구 실행 중…'
    case 'awaiting_result':
      return '도구 호출 완료 — 결과 대기 중…'
    case 'awaiting_approval':
      return '운영자 승인 대기 중…'
    default:
      return '기록된 입력·결과가 없습니다.'
  }
}

/** Where a call's result stands while there is no text of it to show, and what went wrong with a stored original. */
export function ToolResultStatus({ tool, state, status, hasArgs, hasResult, hasSummary, loadingLabel, canReadPrivate, onRequest }: {
  readonly tool: ChatToolBlock
  readonly state: ToolResultState | undefined
  readonly status: string | undefined
  readonly hasArgs: boolean
  readonly hasResult: boolean
  /** The card already says what was asked, so an empty one needs no line. */
  readonly hasSummary: boolean
  readonly loadingLabel: string
  readonly canReadPrivate: boolean
  readonly onRequest: (executionId: string) => void
}) {
  const { executionId } = tool
  const askAgain = (label: string, testId?: string) => canReadPrivate && executionId && html`
    ${' '}
    <${SmallButton} testId=${testId} onClick=${() => onRequest(executionId)}>${label}<//>
  `
  return html`
    ${!hasResult && state?.status === 'loaded' && html`
      <div className="kp-block-status">(빈 출력 · 0 B)</div>
    `}
    ${!hasResult && state?.status === 'loading' && html`
      <div className="kp-block-status">${loadingLabel}</div>
    `}
    ${!hasResult && state?.status === 'pending' && html`
      <div className="kp-block-status">
        도구 실행 중 — 결과 준비 대기 중…
        ${askAgain('다시 확인')}
      </div>
    `}
    ${!hasResult && state?.status === 'unavailable' && html`
      <div className="kp-block-status">${state.detail}</div>
    `}
    ${!hasResult && state?.status === 'error' && html`
      <div className="kp-block-status">
        결과 조회 실패 (${state.detail ?? 'error'})
        ${askAgain(state.sourceChanged ? '처음부터 다시 불러오기' : '다시 시도')}
      </div>
    `}
    ${state?.status === 'loaded' && state.storedError && html`
      <div className="kp-block-status">
        <span role="alert">${state.storedError}</span>
        ${!state.storedFinal && askAgain('다시 시도', 'tool-result-stored-retry')}
      </div>
    `}
    ${!hasResult && !state && executionId && (canReadPrivate
      ? html`
          <div className="kp-block-status">
            <${SmallButton} onClick=${() => onRequest(executionId)}>실행 결과 불러오기<//>
          </div>
        `
      : html`
          <div className="kp-block-status" data-testid="chat-tool-result-admin-locked" role="status">
            도구 실행 상세 결과 조회는 관리자 전용입니다.
          </div>
        `)}
    ${!hasSummary && !hasArgs && !hasResult && !state && !executionId && html`
      <div className="kp-block-status">${waitingWords(tool, status)}</div>
    `}
  `
}
