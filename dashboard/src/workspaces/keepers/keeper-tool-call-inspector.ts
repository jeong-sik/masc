/**
 * Read-Only Tool Call Inspector rendered inside the shell `QuickPeekDrawer`.
 *
 * Wired from both `Work & Sandbox` (`KeeperWorkSandboxTab`) and `Debug Companion`
 * (`KeeperDebugCompanion`) tool-call rows. Shares the exact same multi-page
 * `/api/v1/keepers/:name/tool-result` accumulator as `KeeperChatTab`.
 */

import { html } from '../../lib/html'
import { asRecord } from '../../lib/json-coerce'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { canAccessKeeperPrivateContent, keeperOwnershipKey } from './keeper-access'
import { prettyFormatPayload, toolResultMarkdownPreview } from './chat-blocks'
import { StructuredPreview } from './connector-structured-preview'
import { ConnectorOutput } from './connector-result-cards'
import { CallInput, callInputFields } from './connector-call-input'
import type { ReadTimelinePage } from './connector-timeline-read'
import { connectorPresentation } from './connector-recorded'
import { connectorTemplate } from './connector-results'
import { recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import { fetchKeeperToolResultApi } from './keeper-tool-result-read'
import { StepRunView, useWholeAnswer } from './step-run-view'
import { mayBeToolRun, toolRun } from './tool-run'
import {
  TOOL_RESULT_MAX_PAGES_PER_BURST,
  TOOL_RESULT_PAGE_BYTES,
  applyToolResultError,
  applyToolResultPage,
  copyTextToClipboard,
  fetchToolResultContinuation,
  formatByteSize,
  formatToolResultProgress,
  readStoredOriginal,
  storedResultLabel,
  type ToolResultState,
} from './tool-result-state'
import type { KeeperOwnership, KeeperToolCallEntry } from './types'

export interface KeeperToolCallInspectorProps {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
  readonly entry: KeeperToolCallEntry
  readonly timelineRead?: ReadTimelinePage
}

function formatEntryPayload(value: unknown): string {
  if (value === undefined || value === null) return ''
  return prettyFormatPayload(value)
}

const UTF8_ENCODER = new TextEncoder()

// The longest empty JSON text is `null`. Some room is left for inner spaces
// such as `{ }`; anything longer is not parsed at all, so a long result that
// was loaded page by page costs no parse on each render.
const EMPTY_ANSWER_MAX_CHARS = 8

// A tool that changes something, such as adding a reaction, often answers a
// success with nothing in it. Parse rather than compare text, so `{ }` reads
// as empty and the string `"{}"` does not.
function isEmptyAnswer(text: string): boolean {
  const trimmed = text.trim()
  if (trimmed.length > EMPTY_ANSWER_MAX_CHARS) return false
  let value: unknown
  try {
    value = JSON.parse(trimmed)
  } catch {
    return false
  }
  if (value === null || value === '') return true
  return typeof value === 'object' && Object.keys(value).length === 0
}

function isPreviewTruncated(entry: KeeperToolCallEntry): boolean {
  if (entry.truncated_to !== undefined) return true
  if (entry.result_bytes === undefined) return false
  if (typeof entry.output === 'string') {
    return entry.result_bytes > UTF8_ENCODER.encode(entry.output).length
  }
  return false
}

export function toolDurationLabel(ms: number | null): string {
  if (ms === null) return '미측정'
  return ms > 0 && ms < 1 ? '<1ms' : `${Math.round(ms)}ms`
}

export function KeeperToolCallInspector(props: KeeperToolCallInspectorProps) {
  const { keeperName, ownership, entry, timelineRead } = props
  const ownershipKey = keeperOwnershipKey(ownership)
  const session = authSession.value
  const identified = entry.keeper === keeperName && entry.record_kind === 'tool_call'
  const canInspectResult = identified && canAccessKeeperPrivateContent(ownership, session)
  const executionId = identified ? entry.execution_id?.trim() || '' : ''

  const [resultState, setResultState] = useState<ToolResultState | null>(() =>
    executionId && canInspectResult ? { status: 'loading' } : null,
  )
  const [outputExpanded, setOutputExpanded] = useState(false)
  const [showRawJson, setShowRawJson] = useState(false)
  const [copiedTarget, setCopiedTarget] = useState<'input' | 'output' | 'raw' | null>(null)

  const mountedRef = useRef(true)
  const activeControllerRef = useRef<AbortController | null>(null)
  const resultStateRef = useRef<ToolResultState | null>(resultState)
  resultStateRef.current = resultState
  const targetRef = useRef({ keeperName, executionId })
  targetRef.current = { keeperName, executionId }
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const abortActive = useCallback(() => {
    activeControllerRef.current?.abort()
    activeControllerRef.current = null
  }, [])

  const triggerCopy = useCallback(async (target: 'input' | 'output' | 'raw', text: string) => {
    const ok = await copyTextToClipboard(text)
    if (!ok || !mountedRef.current) return
    setCopiedTarget(target)
    if (copyTimerRef.current) clearTimeout(copyTimerRef.current)
    copyTimerRef.current = setTimeout(() => {
      copyTimerRef.current = null
      if (mountedRef.current) setCopiedTarget(null)
    }, 1500)
  }, [])

  const loadInitialPage = useCallback(async (force = false) => {
    const cur = authSession.peek()
    if (!executionId || !canAccessKeeperPrivateContent(ownership, cur) || (timelineRead && !canAccessAdmin(cur))) {
      setResultState(null)
      return
    }
    if (activeControllerRef.current && !force) return
    abortActive()
    const ctrl = new AbortController()
    activeControllerRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const targetKeeper = keeperName
    const targetExec = executionId
    const isCurrent = () =>
      mountedRef.current
      && isEpochCurrent(startEpoch)
      && activeControllerRef.current === ctrl
      && !ctrl.signal.aborted
      && targetRef.current.keeperName === targetKeeper
      && targetRef.current.executionId === targetExec
    setResultState({ status: 'loading' })
    try {
      const res = await (timelineRead ?? fetchKeeperToolResultApi)(
        targetKeeper,
        targetExec,
        TOOL_RESULT_PAGE_BYTES,
        ctrl.signal,
      )
      if (!isCurrent()) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setResultState(applyToolResultError(undefined, res.error))
        return
      }
      const recorded = applyToolResultPage(undefined, res.value)
      // The operator route holds the artifact a stored reference names.
      const next = canAccessAdmin(cur)
        ? await readStoredOriginal({
          read: timelineRead ?? fetchKeeperToolResultApi,
          keeperName: targetKeeper, executionId: targetExec, recorded, signal: ctrl.signal,
        })
        : recorded
      if (!isCurrent()) return
      setResultState(next)
    } finally {
      if (activeControllerRef.current === ctrl) {
        activeControllerRef.current = null
      }
    }
  }, [abortActive, executionId, keeperName, ownershipKey, timelineRead])

  const loadMorePages = useCallback(async (maxPages: number) => {
    const curSession = authSession.peek()
    if (!canAccessKeeperPrivateContent(ownership, curSession)) return
    const cur = resultStateRef.current
    if (!executionId || !cur || cur.status !== 'loaded' || cur.eof || cur.isBinary) return
    if (activeControllerRef.current) return
    const ctrl = new AbortController()
    activeControllerRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const targetKeeper = keeperName
    const targetExec = executionId
    const isCurrent = () =>
      mountedRef.current
      && isEpochCurrent(startEpoch)
      && activeControllerRef.current === ctrl
      && !ctrl.signal.aborted
      && targetRef.current.keeperName === targetKeeper
      && targetRef.current.executionId === targetExec
    try {
      await fetchToolResultContinuation({
        keeperName: targetKeeper,
        executionId: targetExec,
        initialState: cur,
        maxPages,
        signal: ctrl.signal,
        isCurrent,
        onUpdate: (next) => {
          if (isCurrent()) setResultState(next)
        },
      })
    } finally {
      if (activeControllerRef.current === ctrl) {
        activeControllerRef.current = null
      }
    }
  }, [executionId, keeperName, ownershipKey])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      abortActive()
      if (copyTimerRef.current) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [abortActive])

  useEffect(() => {
    let lastEpoch = currentSessionEpoch()
    return sessionEpoch.subscribe((ep) => {
      if (ep !== lastEpoch) {
        lastEpoch = ep
        abortActive()
        if (mountedRef.current) {
          void loadInitialPage()
        }
      }
    })
  }, [abortActive, loadInitialPage])

  useEffect(() => {
    setOutputExpanded(false)
    setShowRawJson(false)
    setCopiedTarget(null)
    if (executionId) {
      void loadInitialPage(true)
    } else {
      abortActive()
      setResultState(null)
    }
  }, [keeperName, executionId, entry.ts, entry.tool, loadInitialPage, abortActive])

  const formattedInput = useMemo(() => timelineRead ? '' : formatEntryPayload(entry.input), [entry.input, timelineRead])
  // Only an acknowledged pending or unavailable execution can fall back to
  // its log in the timeline. Refusals and mismatched originals stay closed.
  const logPreview = !executionId || resultState?.status === 'pending' || resultState?.status === 'unavailable'
  const showPreview = !timelineRead || logPreview
  const previewOutput = useMemo(() => showPreview ? formatEntryPayload(entry.output) : '', [showPreview, entry.output])
  const rawEntryJson = useMemo(() => timelineRead ? '' : JSON.stringify(entry, null, 2), [entry, timelineRead])

  const hydratedLoaded = resultState?.status === 'loaded'
  const effectiveOutput = hydratedLoaded
    ? (resultState.displayContent ?? '')
    : previewOutput
  const outcomeTone = recordedToolOutcomeTone(entry.outcome, hydratedLoaded && resultState.isError)
  const progressText = formatToolResultProgress(resultState ?? undefined)
  const previewTruncated = isPreviewTruncated(entry)
  const completeOutput = hydratedLoaded ? resultState.eof && !resultState.isBinary : !previewTruncated
  const reference = useMemo(() => {
    if (hydratedLoaded) return completeOutput ? storedResultLabel(effectiveOutput) : undefined
    return showPreview ? storedResultLabel(entry.output) : undefined
  }, [hydratedLoaded, completeOutput, effectiveOutput, showPreview, entry.output])
  const allowCards = canInspectResult && entry.record_kind === 'tool_call' && outcomeTone === 'ok'
    && completeOutput && (hydratedLoaded || (!timelineRead && !executionId))
  // Keep an original object distinct from a textual projection, even
  // when the latter looks like a serialized SDK envelope.
  const cardOutput = hydratedLoaded ? effectiveOutput : asRecord(entry.output) ?? effectiveOutput
  const epoch = sessionEpoch.value
  const presentation = useMemo(() => allowCards
    ? connectorPresentation(entry.tool, entry.input, cardOutput, resultState ?? undefined,
      keeperName, executionId, epoch, canAccessAdmin(session))
    : undefined, [allowCards, entry.tool, entry.input, cardOutput, resultState, keeperName, executionId, epoch, session])
  const answer = completeOutput ? (hydratedLoaded ? resultState.rawContent : entry.output) : undefined
  const run = useMemo(() => timelineRead ? null : toolRun(entry.tool, entry.input, answer),
    [timelineRead, entry.tool, entry.input, answer])
  const mayBeRun = useMemo(() => !timelineRead && mayBeToolRun(entry.tool, entry.input),
    [timelineRead, entry.tool, entry.input])
  useWholeAnswer(resultState, mayBeRun, maxPages => void loadMorePages(maxPages))
  const markdown = !timelineRead && completeOutput ? toolResultMarkdownPreview(effectiveOutput) : null
  const rawOutput = html`
    <${StructuredPayloadView}
      value=${effectiveOutput}
      defaultCollapsed=${false}
      defaultMode="raw"
      testId="tool-call-inspector-output-view"
      bodyTestId="tool-call-inspector-output"
      emptyText="출력 결과 없음"
    />
  `
  const canLoadMore = Boolean(
    executionId
    && hydratedLoaded
    && !resultState.eof
    && !resultState.isBinary,
  )

  if (timelineRead) {
    if (!canInspectResult || !canAccessAdmin(session) || entry.keeper !== keeperName) return null
    // Only a whole, successful stored answer is called empty. A failed or
    // partial one keeps its box, and so does any log preview, with or without
    // an execution to load the original from. An empty answer says nothing
    // even when it matched its output schema, so it shows what the call sent,
    // unless a card, images or an app have something to show.
    const emptyAnswer = hydratedLoaded && completeOutput && outcomeTone === 'ok' && isEmptyAnswer(effectiveOutput)
      && !presentation?.result && !presentation?.gallery && !presentation?.view?.appResource
    const sentFields = emptyAnswer ? callInputFields(entry.input) : []
    if (presentation && !emptyAnswer) {
      return html`<${ConnectorOutput} inTimeline=${true} ...${presentation} originalLabel=${reference}>${rawOutput}<//>`
    }
    // An unavailable original stays unavailable: its reason is final, so
    // only a pending turn or a failed read is worth asking again.
    const gone = resultState?.status === 'unavailable'
    const failed = resultState?.status === 'error' || gone
    const pending = resultState?.status === 'pending'
    const loading = resultState?.status === 'loading'
    return html`<div className="ct-original">
      ${loading && html`<span>저장된 결과 불러오는 중…</span>`}
      ${(failed || pending) && html`<div className="ct-log-status">
        <span>${pending ? '이 호출이 속한 턴이 끝나면 원문이 보입니다.'
          : gone ? resultState.detail : '저장된 원본을 확인할 수 없습니다.'}</span>
        ${entry.result_bytes !== undefined && html`<span className="ct-record-size">
          ${formatByteSize(entry.result_bytes)}${previewTruncated ? ' · 로그 일부' : ''}
        </span>`}
        ${!gone && html`<button type="button" className="btn-ghost" onClick=${() => void loadInitialPage(true)}>다시 확인</button>`}
      </div>`}
      ${hydratedLoaded && resultState.isError && html`<span>오류로 기록된 결과입니다.</span>`}
      ${hydratedLoaded && resultState.storedError && html`<span role="alert">${resultState.storedError}</span>`}
      ${canLoadMore && html`
        <span>일부만 불러왔습니다. ${progressText}</span>
        ${resultState?.loadMoreError && html`<span role="alert">${resultState.loadMoreError}</span>`}
        ${resultState?.loadMoreConflict
          ? html`<button type="button" className="btn-ghost" onClick=${() => void loadInitialPage(true)}>처음부터 다시 불러오기</button>`
          : html`<button type="button" className="btn-ghost" disabled=${resultState?.loadingMore}
              onClick=${() => void loadMorePages(TOOL_RESULT_MAX_PAGES_PER_BURST)}>${resultState?.loadingMore ? '불러오는 중…' : '이어서 불러오기'}</button>`}
      `}
      ${allowCards && hydratedLoaded && !reference && !connectorTemplate(entry.tool)
        && resultState.presentation === undefined && !resultState.loadMoreConflict
        && resultState.rawContent && html`<${StructuredPreview} content=${resultState.rawContent} />`}
      ${emptyAnswer ? html`<div className="ct-empty-answer">
        <span>빈 응답 <code>${effectiveOutput.trim()}</code>${sentFields.length > 0 && ' · 보낸 값'}</span>
        ${sentFields.length > 0 && html`<${CallInput} fields=${sentFields} tool=${entry.tool} />`}
      </div>`
      : effectiveOutput ? html`
        <${ConnectorOutput} key=${logPreview ? 'log' : 'result'} inTimeline=${true} result=${null}
          originalLabel=${reference ?? (logPreview ? '호출 기록 미리보기' : completeOutput ? '결과 원문' : '결과 미리보기')}>
          ${rawOutput}
        <//>
      ` : !failed && !pending && !loading && html`<span>기록된 출력이 없습니다.</span>`}
    </div>`
  }

  const secondaryMetaSummary: string[] = []
  if (entry.turn !== undefined) secondaryMetaSummary.push(`Turn #${entry.turn}`)
  if (entry.record_kind === 'lifecycle_event') secondaryMetaSummary.push(entry.record_kind)
  if (entry.model) secondaryMetaSummary.push(entry.model)
  if (executionId) secondaryMetaSummary.push(`exec: ${executionId.slice(0, 12)}${executionId.length > 12 ? '…' : ''}`)
  const hasSecondaryMeta = secondaryMetaSummary.length > 0

  return html`
    <div className="kp-inspector" data-testid="tool-call-inspector">
      <div className="kp-pill-row" data-testid="tool-call-inspector-meta">
        <span className="kp-pill" data-tone="info">${entry.tool}</span>
        <span className="kp-pill" data-tone=${outcomeTone}>
          ${entry.outcome}
        </span>
        <span className="kp-pill">${toolDurationLabel(entry.duration_ms)}</span>
        ${entry.keeper === null && html`<span className="kp-pill" data-tone="warn">출처 미확인</span>`}
        ${entry.record_kind === 'unknown' && html`<span className="kp-pill" data-tone="warn">종류 미확인</span>`}
        ${entry.ts === null && html`<span className="kp-pill">시각 미보고</span>`}
        ${entry.failure_class && html`
          <span className="kp-pill" data-tone="bad">${entry.failure_class}</span>
        `}
        ${!reference && (hydratedLoaded && progressText
          ? html`
              <span className="kp-pill" data-tone=${resultState.eof === false ? 'warn' : 'ok'}>
                ${progressText}${resultState.isBinary ? ' · 바이너리' : ''}${resultState.eof === false ? ' · 일부 표시' : ' · 전체'}
              </span>
            `
          : entry.result_bytes !== undefined && html`
              <span className="kp-pill" data-tone=${previewTruncated ? 'warn' : 'default'}>
                ${formatByteSize(entry.result_bytes)}${previewTruncated ? ' · 잘림' : ''}
              </span>
            `)}
      </div>

      ${hasSecondaryMeta && html`
        <details className="ap-disclosure" data-testid="tool-call-inspector-secondary-meta">
          <summary className="ap-disclosure-trigger">
            <span>실행 메타데이터 (${secondaryMetaSummary.join(' · ')})</span>
          </summary>
          <div className="ap-disclosure-body">
            <div className="kp-pill-row">
              ${entry.turn !== undefined && html`
                <span className="kp-pill">Turn #${entry.turn}</span>
              `}
              ${entry.record_kind === 'lifecycle_event' && html`
                <span className="kp-pill">${entry.record_kind}</span>
              `}
              ${entry.model && html`
                <span className="kp-pill">${entry.model}</span>
              `}
              ${executionId && html`
                <span className="kp-pill">exec: ${executionId}</span>
              `}
            </div>
          </div>
        </details>
      `}

      ${run && (run.answered || run.steps.length > 0) && html`
        <section className="kp-inspector-section" aria-label=${run.name}>
          <${StepRunView} run=${run} workspaceEpoch=${epoch} />
        </section>
      `}

      <!-- Input (Args) -->
      <section className="kp-inspector-section" aria-label="입력 (Args)">
        ${formattedInput
          ? html`
              <${StructuredPayloadView}
                value=${entry.input}
                label="Input (Args)"
                defaultMode="tree"
                collapseThresholdChars=${600}
                collapseThresholdLines=${8}
                testId="tool-call-inspector-input-view"
                bodyTestId="tool-call-inspector-input"
                emptyText="입력 인자 없음"
              />
            `
          : html`
              <div className="kp-block-subbar">
                <span className="kp-block-sublabel">Input (Args)</span>
              </div>
              <div className="kp-block-status">입력 인자 없음</div>
            `}
      </section>

      <!-- Output (Result) -->
      <section className="kp-inspector-section" aria-label="출력 (Result)">
        <div className="kp-block-subbar">
          <div className="kp-pill-row">
            <span className="kp-block-sublabel">${reference ?? 'Output (Result)'}</span>
            ${!reference && (hydratedLoaded
              ? html`<span className="kp-pill" data-tone="ok">원본 결과</span>`
              : executionId
                ? html`<span className="kp-pill" data-tone="info">미리보기</span>`
                : null)}
            ${progressText && !reference && html`<span className="kp-pill">${progressText}</span>`}
          </div>
          <div className="kp-block-subactions">
            ${effectiveOutput && html`
              <button
                type="button"
                className="btn-ghost kp-toggle-btn"
                onClick=${() => void triggerCopy('output', effectiveOutput)}
              >
                ${copiedTarget === 'output' ? '복사됨' : '복사'}
              </button>
            `}
          </div>
        </div>

        ${resultState?.status === 'loading' && html`
          <div className="kp-block-status" data-testid="tool-call-inspector-loading">
            원본 전체 결과 불러오는 중…
          </div>
        `}

        ${resultState?.status === 'pending' && html`
          <div className="kp-block-status">
            도구 실행 중 — 결과 준비 대기 중…
            ${' '}
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              onClick=${() => void loadInitialPage(true)}
            >
              다시 확인
            </button>
          </div>
        `}

        ${resultState?.status === 'unavailable' && html`
          <div className="kp-block-status">
            ${resultState.detail} 로그 미리보기를 보여 줍니다.
          </div>
        `}

        ${hydratedLoaded && resultState.storedError && html`
          <div className="kp-block-status" role="alert">${resultState.storedError}</div>
        `}

        ${resultState?.status === 'error' && html`
          <div className="kp-tool-result-error">
            <span role="alert">원본 결과 조회 실패 (${resultState.detail ?? 'error'})</span>
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              onClick=${() => void loadInitialPage(true)}
            >
              ${resultState.sourceChanged ? '처음부터 다시 불러오기' : '다시 시도'}
            </button>
          </div>
        `}

        ${presentation ? html`
          <${ConnectorOutput} ...${presentation} template=${connectorTemplate(entry.tool)} originalLabel=${reference}>${rawOutput}<//>
        ` : effectiveOutput
          ? markdown === null ? rawOutput : html`
              <${MarkdownContent} text=${markdown} />
              <details open=${outputExpanded || undefined}>
                <summary>저장 참조</summary>
                ${rawOutput}
              </details>
            `
          : hydratedLoaded
            ? html`<div className="kp-block-status">(빈 출력 · 0 B)</div>`
            : html`<div className="kp-block-status">출력 결과 없음</div>`}

        ${canLoadMore && html`
          <div className="kp-tool-result-pager" data-testid="tool-call-inspector-pager">
            <span className="kp-pill" data-tone="warn">
              ${resultState?.loadingMore
                ? `불러오는 중… (${progressText ?? ''})`
                : `표시 중 ${progressText ?? ''}`}
            </span>
            <div className="kp-block-subactions">
              <button
                type="button"
                className="btn-ghost kp-toggle-btn"
                disabled=${resultState?.loadingMore === true}
                onClick=${() => void loadMorePages(1)}
              >
                더 불러오기 (+16KB)
              </button>
              <button
                type="button"
                className="btn-ghost kp-toggle-btn"
                disabled=${resultState?.loadingMore === true}
                onClick=${() => void loadMorePages(TOOL_RESULT_MAX_PAGES_PER_BURST)}
              >
                끝까지 불러오기
              </button>
            </div>
          </div>
        `}

        ${hydratedLoaded && resultState.loadMoreError && html`
          <div className="kp-tool-result-error" data-testid="tool-call-inspector-load-more-error">
            <span role="alert">${resultState.loadMoreError}</span>
            <div className="kp-block-subactions">
              ${resultState.loadMoreConflict
                ? html`
                    <button
                      type="button"
                      className="btn-ghost kp-toggle-btn"
                      onClick=${() => void loadInitialPage(true)}
                    >
                      처음부터 다시 불러오기
                    </button>
                  `
                : html`
                    <button
                      type="button"
                      className="btn-ghost kp-toggle-btn"
                      onClick=${() => void loadMorePages(1)}
                    >
                      다시 시도
                    </button>
                    <button
                      type="button"
                      className="btn-ghost kp-toggle-btn"
                      onClick=${() => void loadInitialPage(true)}
                    >
                      처음부터 다시 불러오기
                    </button>
                  `}
            </div>
          </div>
        `}
      </section>

      <!-- Raw JSON Toggle -->
      <div className="kp-inspector-section">
        <div className="kp-block-subbar">
          <button
            type="button"
            className="btn-ghost kp-toggle-btn"
            data-testid="tool-call-raw-toggle"
            aria-pressed=${showRawJson ? 'true' : 'false'}
            onClick=${() => setShowRawJson((v) => !v)}
          >
            ${showRawJson ? '원본 JSON 숨기기' : '원본 JSON 보기'}
          </button>
          ${showRawJson && html`
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              onClick=${() => void triggerCopy('raw', rawEntryJson)}
            >
              ${copiedTarget === 'raw' ? '복사됨' : 'JSON 복사'}
            </button>
          `}
        </div>
        ${showRawJson && html`
          <${StructuredPayloadView}
            value=${entry}
            defaultCollapsed=${false}
            defaultMode="tree"
            testId="tool-call-inspector-raw-view"
            bodyTestId="tool-call-inspector-raw"
          />
        `}
      </div>
    </div>
  `
}
