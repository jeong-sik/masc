import { useMemo, useState, type ReactNode, type SyntheticEvent } from 'react'
import type { ChatMark } from './use-chat-landmark'
import { AttachmentGallery } from '../../components/attachments'
import { authSession, currentSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { browserRun, mayBeBrowserRun } from './browser-run'
import { BrowserRunSummary, BrowserRunView, useWholeAnswer } from './browser-run-view'
import {
  extractDelegateCardInfo,
  formatElapsedCompact,
  prettyFormatPayload,
  summarizeCompact,
  summarizePayloadLine,
  toolStatusMeta,
  type ChatBlockPrefs,
  type DelegateCardInfo,
  type TranscriptDisplayItem,
} from './chat-blocks'
import { executionKey, needsOriginal, readOnOpen, toolCardKey, toolTemplate, type ToolReader } from './chat-tool-reading'
import type { ConnectorPresentation } from './connector-recorded'
import { ConnectorLabel, ConnectorOutput } from './connector-result-cards'
import { canAccessKeeperPrivateContent } from './keeper-access'
import type { TranscriptExpansion } from './keeper-chat-expansion'
import type { ToolResults } from './keeper-chat-tool-results'
import { ToolPayloadSection, ToolResultStatus } from './keeper-chat-tool-section'
import { formatToolResultProgress, storedResultLabel } from './tool-result-state'
import type { ChatToolBlock, KeeperRosterItem } from './types'

const DELEGATE_SOURCE_CHARS = 512
const SUMMARY_CHARS = 90

/** What every tool card of one conversation draws from and reads with. */
export interface ChatToolCards {
  readonly keeper: KeeperRosterItem
  readonly mode: ChatBlockPrefs['tools']
  readonly reader: ToolReader
  readonly expansion: TranscriptExpansion
  readonly results: ToolResults
  readonly connectors: ReadonlyMap<ChatToolBlock, ConnectorPresentation>
  readonly onSelectKeeper?: (name: string) => void
}

/** A group is open when the reader opened it, and otherwise when the mode, a
 *  running call or a service card opens it. */
export function isToolGroupOpen(
  { mode, expansion, connectors }: Pick<ChatToolCards, 'mode' | 'expansion' | 'connectors'>,
  groupKey: string,
  tools: readonly ChatToolBlock[],
): boolean {
  return expansion.cards[groupKey]
    ?? (mode === 'full' || expansion.isGroupAutoOpen(groupKey) || tools.some((tool) => connectors.has(tool)))
}

/** A `<details>` of the conversation whose open state the chat keeps. */
export function KeptDetails({ detailsKey, open, expansion, onToggled, className, testId, children }: {
  readonly detailsKey: string
  readonly open: boolean
  readonly expansion: Pick<TranscriptExpansion, 'noteDrawn' | 'toggledTo'>
  readonly onToggled: (open: boolean) => void
  readonly className: string
  readonly testId?: string
  readonly children?: ReactNode
}) {
  expansion.noteDrawn(detailsKey, open)
  return html`
    <details
      className=${className}
      data-testid=${testId}
      open=${open}
      onToggle=${(e: SyntheticEvent<HTMLDetailsElement>) => {
        const next = expansion.toggledTo(detailsKey, e)
        if (next !== null) onToggled(next)
      }}
    >
      ${children}
    </details>
  `
}

function KeeperJumpButtons({ targets, onSelectKeeper }: {
  readonly targets: readonly string[]
  readonly onSelectKeeper: (name: string) => void
}) {
  return html`
    <div className="kp-collapsible-actions">
      ${targets.map((target) => html`
        <button
          key=${target}
          type="button"
          className="btn-ghost kp-toggle-btn kp-delegate-jump"
          aria-label=${`${target} Keeper 대화로 이동`}
          onClick=${() => onSelectKeeper(target)}
        >
          @${target} ↗
        </button>
      `)}
    </div>
  `
}

function delegateTitle({ kind, targetKeeper, targetKeepers }: DelegateCardInfo): string {
  const action = kind === 'delegate' ? '위임' : kind === 'delegate_status' ? '위임 조회' : '위임 취소'
  if (targetKeepers.length > 1) return `${action} → @${targetKeepers[0]} 외 ${targetKeepers.length - 1}명`
  return targetKeeper ? `${action} → @${targetKeeper}` : action
}

function DelegateSummary({ info, tool, statusLabel, tone }: {
  readonly info: DelegateCardInfo
  readonly tool: ChatToolBlock
  readonly statusLabel: string
  readonly tone: ReturnType<typeof toolStatusMeta>['tone']
}) {
  const status = info.delegateState ?? tool.progressLabel ?? statusLabel
  const source = info.prompt
    ?? (info.operationCount > 1 ? `대상 ${info.operationCount}건` : null)
    ?? info.operationId
  const preview = source ? summarizeCompact(source.slice(0, DELEGATE_SOURCE_CHARS), SUMMARY_CHARS) : null
  return html`
    <summary className="kp-block-summary">
      <span className="kp-pill" data-tone="brass">${delegateTitle(info)}</span>
      <span className="kp-pill" data-tone=${tone}>
        ${status}${tool.duration ? ` · ${tool.duration}` : ''}
      </span>
      ${preview && html`<span className="kp-block-preview" title=${preview}>${preview}</span>`}
    </summary>
  `
}

function DelegateFacts({ info }: { readonly info: DelegateCardInfo }) {
  return html`
    ${info.prompt && html`
      <div className="kp-block-sublabel">위임 요청 내용</div>
      <div className="kp-delegate-prompt">${info.prompt}</div>
    `}
    <div className="kp-pill-row">
      ${info.operationCount > 1 && html`
        <span className="kp-pill">조회 대상 ${info.operationCount}건</span>
      `}
      ${info.operationId && html`
        <span className="kp-pill">op: ${info.operationId}</span>
      `}
      ${info.artifactCount > 0 && html`
        <span className="kp-pill">산출물 ${info.artifactCount}개</span>
      `}
      ${info.targetTurnAgeSec !== null && html`
        <span className="kp-pill" data-tone="warn">상대 턴 경과 ${formatElapsedCompact(info.targetTurnAgeSec)}</span>
      `}
    </div>
  `
}

/** One tool call: what was asked, what came back, and how it stands. */
function ToolCard({ tool, index, messageId, isGroupOpen, cards }: {
  readonly tool: ChatToolBlock
  readonly index: number
  readonly messageId: string
  /** A card in a closed group draws its original only, without the service card and files. */
  readonly isGroupOpen: boolean
  readonly cards: ChatToolCards
}) {
  const { keeper, reader, expansion, results, connectors, onSelectKeeper } = cards
  const { executionId } = tool
  const state = executionId ? results.byExecution[executionId] : undefined
  const loaded = state?.status === 'loaded' ? state : null
  const cardKey = toolCardKey(messageId, tool, index)
  const isOpen = expansion.cards[cardKey]
    ?? (executionId ? expansion.cards[executionKey(executionId)] : undefined)
    ?? (cards.mode === 'full' || connectors.has(tool))
  const args = tool.args ? (isOpen ? prettyFormatPayload(tool.args) : tool.args) : undefined
  const result = loaded ? loaded.displayContent : tool.result
  const status = loaded ? (loaded.isError ? 'error' : 'completed') : tool.status
  const statusMeta = toolStatusMeta(status, tool)
  const delegate = extractDelegateCardInfo({ ...tool, result: result ?? tool.result })
  const answer = loaded ? (loaded.eof && !loaded.isBinary ? loaded.rawContent : undefined) : tool.result
  const run = useMemo(() => tool.inferredName ? null : browserRun(tool.name, tool.args, answer),
    [tool.inferredName, tool.name, tool.args, answer])
  const mayBeRun = useMemo(() => !tool.inferredName && mayBeBrowserRun(tool.name, tool.args),
    [tool.inferredName, tool.name, tool.args])
  const isReadingOn = useWholeAnswer(state, isOpen && mayBeRun, (maxPages) => {
    if (executionId) void results.loadMore(executionId, maxPages)
  })
  // Text that says nothing of the run, such as a stored reference, is read as it is. Its
  // section stays open from then on: a person may be loading more of it.
  const [hasOpenedRaw, setHasOpenedRaw] = useState(false)
  const isUnread = isOpen && run !== null && !!result && !run.answered && !isReadingOn && state?.status !== 'loading'
  if (isUnread && !hasOpenedRaw) setHasOpenedRaw(true)
  const requestOriginal = (id: string) => void results.request(id, 'explicit')

  const onToggled = (open: boolean) => {
    expansion.setCard(cardKey, open, executionId)
    if (
      open
      && canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())
      && executionId
      && (needsOriginal(tool, reader) || readOnOpen(tool))
      && (!state || state.status === 'pending' || state.status === 'error')
    ) {
      requestOriginal(executionId)
    }
  }

  // Pages of a stored original keep the label of the reference they resolve.
  const reference = loaded?.original === 'artifact'
    ? loaded.storedLabel
    : loaded && !loaded.eof ? undefined : storedResultLabel(result)
  const sections = (resultLabel: string, resultReference?: string) => html`
    ${args && html`
      <${ToolPayloadSection}
        sectionKey=${`${cardKey}:args`}
        label="입력 (Args)"
        text=${args}
        keeperName=${keeper.name}
        expansion=${expansion}
        results=${results}
        canReadPrivate=${reader.canReadPrivate}
      />
    `}
    ${result && html`
      <${ToolPayloadSection}
        sectionKey=${`${cardKey}:result`}
        label=${resultLabel}
        text=${result}
        keeperName=${keeper.name}
        expansion=${expansion}
        original=${{ state, executionId, reference: resultReference }}
        results=${results}
        canReadPrivate=${reader.canReadPrivate}
      />
    `}
  `
  const statusLines = (loadingLabel: string, hasResult: boolean, hasSummary: boolean) => html`
    <${ToolResultStatus}
      tool=${tool}
      state=${state}
      status=${status}
      hasArgs=${!!args}
      hasResult=${hasResult}
      hasSummary=${hasSummary}
      loadingLabel=${loadingLabel}
      canReadPrivate=${reader.canReadPrivate}
      onRequest=${requestOriginal}
    />
  `

  if (delegate) {
    const rawKey = `${cardKey}:raw`
    return html`
      <div className="kp-collapsible-shell kp-block-card kp-block-card--delegate" data-testid="chat-delegate-card">
        <${KeptDetails}
          detailsKey=${cardKey} open=${isOpen} expansion=${expansion} onToggled=${onToggled}
          className="kp-collapsible-details"
        >
          <${DelegateSummary} info=${delegate} tool=${tool} statusLabel=${statusMeta.label} tone=${statusMeta.tone} />
          <div className="kp-block-content">
            <${DelegateFacts} info=${delegate} />
            ${(args || result) && html`
              <${KeptDetails}
                detailsKey=${rawKey} open=${expansion.cards[rawKey] === true} expansion=${expansion}
                onToggled=${(open: boolean) => expansion.setCard(rawKey, open)}
                className="kp-sub-details"
              >
                <summary className="kp-sub-summary">원본 입출력 (JSON)</summary>
                <div className="kp-block-content">${sections('결과 (Result)')}</div>
              <//>
            `}
            ${statusLines('위임 응답 불러오는 중…', !!result,
              Boolean(delegate.prompt || delegate.operationId || delegate.operationCount > 0))}
          </div>
        <//>
        ${delegate.targetKeepers.length > 0 && onSelectKeeper && html`
          <${KeeperJumpButtons} targets=${delegate.targetKeepers} onSelectKeeper=${onSelectKeeper} />
        `}
      </div>
    `
  }

  if (run) {
    const rawKey = `${cardKey}:raw`
    return html`
      <${KeptDetails}
        detailsKey=${cardKey} open=${isOpen} expansion=${expansion} onToggled=${onToggled}
        className="kp-block-card kp-block-card--tool"
        testId="chat-browser-run"
      >
        <${BrowserRunSummary}
          run=${run} tone=${statusMeta.tone} status=${tool.progressLabel ?? statusMeta.label} duration=${tool.duration}
        />
        <div className="kp-block-content">
          ${isOpen && isGroupOpen && html`<${BrowserRunView} run=${run} workspaceEpoch=${currentSessionEpoch()} />`}
          ${statusLines('실행 결과 불러오는 중…', run.answered || (loaded !== null && !!result), true)}
          ${isReadingOn && html`<div className="kp-block-status">실행 결과를 이어서 읽는 중… ${formatToolResultProgress(state)}</div>`}
          ${(args || result) && html`
            <${KeptDetails}
              detailsKey=${rawKey} open=${expansion.cards[rawKey] ?? hasOpenedRaw} expansion=${expansion}
              onToggled=${(open: boolean) => expansion.setCard(rawKey, open)}
              className="kp-sub-details"
            >
              <summary className="kp-sub-summary">원본 입출력 (JSON)</summary>
              <div className="kp-block-content">${sections('결과 (Result)', reference)}</div>
            <//>
          `}
        </div>
      <//>
    `
  }

  const template = toolTemplate(tool, reader)
  const isPreview = !!executionId && !loaded && (needsOriginal(tool, reader) || (isOpen && readOnOpen(tool)))
  const connector = isOpen ? connectors.get(tool) : undefined
  const original = sections(isPreview ? '결과 미리보기' : '결과 (Result)', reference)
  const hasOwnFiles = connector?.result?.kind !== 'attachments' && !!tool.attachments && tool.attachments.length > 0
  const preview = template
    ? tool.name
    : summarizePayloadLine(args ?? result ?? tool.progressLabel ?? statusMeta.label, SUMMARY_CHARS)
  return html`
    <${KeptDetails}
      detailsKey=${cardKey} open=${isOpen} expansion=${expansion} onToggled=${onToggled}
      className="kp-block-card kp-block-card--tool"
      testId="chat-tool-card"
    >
      <summary className="kp-block-summary">
        ${template
          ? html`<${ConnectorLabel} service=${template.service} operation=${template.operation} />`
          : html`<span className="kp-pill" data-tone=${statusMeta.tone}><span className="kp-tool-kind">도구 · </span>${tool.name}</span>`}
        <span className="kp-pill" data-tone=${statusMeta.tone}>
          ${tool.progressLabel ?? statusMeta.label}${tool.duration ? ` · ${tool.duration}` : ''}
        </span>
        <span className="kp-block-preview" title=${preview}>
          ${preview}
        </span>
      </summary>
      <div className="kp-block-content">
        ${isGroupOpen && connector
          ? html`<${ConnectorOutput} ...${connector} inChat=${true} originalLabel=${reference} attachments=${tool.attachments}>${original}<//>`
          : original}
        ${isGroupOpen && hasOwnFiles && html`
          <${AttachmentGallery}
            attachments=${tool.attachments}
            workspaceEpoch=${currentSessionEpoch()}
            compact=${true}
          />
        `}
        ${statusLines('결과 불러오는 중…', !isPreview && !!result, false)}
      </div>
    <//>
  `
}

export function ToolCardList({ tools, messageId, isGroupOpen = true, cards }: {
  readonly tools: readonly ChatToolBlock[]
  readonly messageId: string
  readonly isGroupOpen?: boolean
  readonly cards: ChatToolCards
}) {
  return html`
    ${tools.map((tool, index) => html`
      <${ToolCard}
        key=${toolCardKey(messageId, tool, index)}
        tool=${tool} index=${index} messageId=${messageId} isGroupOpen=${isGroupOpen} cards=${cards}
      />
    `)}
  `
}

/** A run of rows that hold nothing but tool calls. */
export function ToolActivityGroup({ item, cards, mark }: {
  readonly mark?: ChatMark
  readonly item: Extract<TranscriptDisplayItem, { readonly kind: 'tool_group' }>
  readonly cards: ChatToolCards
}) {
  const { expansion, onSelectKeeper } = cards
  if (item.toolBlocks.length === 1) {
    const { blocks, msg } = item.entries[0]!
    return html`
      <div ...${mark} className="kp-activity-single" data-testid="chat-tool-single">
        <${ToolCardList} tools=${blocks.toolBlocks} messageId=${msg.id} cards=${cards} />
      </div>
    `
  }
  const isOpen = isToolGroupOpen(cards, item.id, item.toolBlocks)
  return html`
    <div ...${mark} className="kp-collapsible-shell kp-activity-group" data-testid="chat-tool-group">
      <${KeptDetails}
        detailsKey=${item.id} open=${isOpen} expansion=${expansion}
        onToggled=${(open: boolean) => expansion.setCard(item.id, open)}
        className="kp-collapsible-details"
      >
        <summary className="kp-activity-group-summary">
          <span className="kp-pill" data-tone="info">도구 활동 · ${item.toolBlocks.length}건</span>
          <span className="kp-block-preview" title=${item.toolSummary}>${item.toolSummary}</span>
        </summary>
        <div className="kp-hierarchy-rail">
          ${item.entries.map(({ blocks, msg }) => html`
            <${ToolCardList} key=${msg.id} tools=${blocks.toolBlocks} messageId=${msg.id} isGroupOpen=${isOpen} cards=${cards} />
          `)}
        </div>
      <//>
      ${item.delegateTargets.length > 0 && onSelectKeeper && html`
        <${KeeperJumpButtons} targets=${item.delegateTargets} onSelectKeeper=${onSelectKeeper} />
      `}
    </div>
  `
}
