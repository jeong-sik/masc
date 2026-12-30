/**
 * Shared Unified Document Authoring Components (`unified-doc-editor.ts`)
 *
 * 1. `SlashCommandMenu` & `EditorFormatBar` & `UploadQueuePanel` — shared by
 *    both Librarian Wiki CAS editor (`WikiTab`) and Collaborative Artifact Draft
 *    editor (`ArtifactsTab`).
 * 2. `ArtifactDraftEditor` — block-by-block collaborative Markdown editor over
 *    `/api/v1/artifact-drafts`:
 *    - Live `Artifact_draft` SSE invalidation -> `since` delta sync preserving
 *      dirty local edits with a non-overwriting remote-edit banner
 *    - `edit-conflict` 3-way diff hunk resolver (Ours/Theirs/Both/Base) preserving
 *      server auto-merged blocks (`merged`) across retries
 *    - Multi-file media/document upload queue promoting attachments on save
 *    - Right-hand block-anchored Comment & Proposal rail with derived `anchor_state`,
 *      Accept gated strictly on `anchored`, `@Keeper` mention trigger, and honest
 *      per-Keeper mention delivery status badges
 *    - Integrated `Publish` bar with `publication_moved` and idempotent `base_uncertain` retry.
 *
 * 100% OKLCH semantic tokens, 0 raw hex, 0 inline styles, ZERO Yjs / browser Office libs.
 */

import { html } from '../../lib/html'
import { tCommon } from '../../lib/copy'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import { useEagerState } from '../../lib/eager-state'
import {
  artifactSaveInFlight,
  beginArtifactSave,
  rebaseOnSave,
  releaseSettledSave,
  settleSaveAfterLeaving,
  takeSettledSaves,
  withoutSaved,
  type SettledDraftSave,
} from './artifact-unsaved-edits'
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type SyntheticEvent,
} from 'react'
import { tryUuidV7 } from '../../lib/uuid'
import {
  DRAFT_EXPORT_FORMATS,
  applyDraftDelta,
  blockKindLabel,
  exportArtifactDraft,
  fetchArtifactDraft,
  isArtifactDraftInvalidation,
  openArtifactDraft,
  publishArtifactDraft,
  renderDraftBlockAnchorSource,
  renderDraftBlockToMarkdown,
  saveArtifactDraft,
  sendArtifactDiscussion,
  validateAndBuildAuthorBodyPayload,
  type DraftAuthorOp,
  type DraftBlock,
  type DraftBlockBody,
  type DraftBlockConflict,
  type DraftExportFormat,
  type DraftExportReceipt,
  type DraftFullView,
  type DraftMentionReceipt,
  type DraftPublicationRecovery,
  type DraftThread,
  type MentionDeliveryStatus,
} from '../../api/artifact-drafts'
import {
  DOCUMENT_FORMAT_EXTENSIONS,
  DOCUMENT_FORMAT_LABELS,
  DOCUMENT_FORMAT_WIRE_MIME,
  DOCUMENT_RENDERER_MISSING_MESSAGE,
  DOCUMENT_RENDERER_SETUP_COMMAND,
  downloadAttachment,
} from '../../api/attachments'
import { copyToClipboard } from '../../components/common/copyable-code'
import { KeeperBadge } from '../../components/keeper-badge'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { ConfirmButton } from '../../components/primitives/confirm-button'
import { PopoverMenu } from '../../components/primitives/popover-menu'
import { subscribeObserverFrames } from '../../core/observer'
import { formatRelativeTime } from '../../lib/format-time'
import { attachmentUrlForId } from '../../lib/keeper-media'
import {
  WORKSPACE_DOCUMENT_MEDIA_ACCEPT,
  useWorkspaceMediaComposer,
  type UploadQueueItem,
  type UploadQueueItemStatus,
} from '../../lib/use-workspace-media-composer'
import { pushShellToast } from '../../shell/shell-state'
import { resolveDiff3Hunks, type HunkChoice } from './wiki-diff'

// ── 1. Slash Command Menu & Shared Formatting Toolbar ────────────────────

export interface SlashCommandOption {
  readonly id: string
  readonly label: string
  readonly hint: string
  readonly snippet: string
  readonly blockBody: Record<string, unknown>
}

export const SLASH_COMMANDS: readonly SlashCommandOption[] = [
  {
    id: 'h1',
    label: '제목 1 (H1)',
    hint: '# 제목',
    snippet: '# 제목\n',
    blockBody: { kind: 'heading', level: 'h1', text: '새 제목' },
  },
  {
    id: 'h2',
    label: '제목 2 (H2)',
    hint: '## 소제목',
    snippet: '## 소제목\n',
    blockBody: { kind: 'heading', level: 'h2', text: '새 소제목' },
  },
  {
    id: 'h3',
    label: '제목 3 (H3)',
    hint: '### 항목',
    snippet: '### 항목\n',
    blockBody: { kind: 'heading', level: 'h3', text: '새 항목' },
  },
  {
    id: 'paragraph',
    label: '문단 (Paragraph)',
    hint: '일반 본문',
    snippet: '\n내용을 입력하세요.\n',
    blockBody: { kind: 'paragraph', text: '내용을 입력하세요.' },
  },
  {
    id: 'bullets',
    label: '글머리 목록',
    hint: '- 항목',
    snippet: '- 항목 1\n- 항목 2\n',
    blockBody: { kind: 'bullets', items: ['항목 1', '항목 2'] },
  },
  {
    id: 'checklist',
    label: '체크리스트',
    hint: '- [ ] 할 일',
    snippet: '- [ ] 할 일 1\n- [ ] 할 일 2\n',
    blockBody: {
      kind: 'checklist',
      items: [
        { checked: false, text: '할 일 1' },
        { checked: false, text: '할 일 2' },
      ],
    },
  },
  {
    id: 'table',
    label: '표 (Table)',
    hint: '| 열 1 | 열 2 |',
    snippet: '| 항목 | 값 |\n| --- | --- |\n| 예시 | 1 |\n',
    blockBody: { kind: 'table', header: ['항목', '값'], rows: [['예시', '1']] },
  },
  {
    id: 'callout-note',
    label: '콜아웃 (Note)',
    hint: '> [!NOTE]',
    snippet: '> [!NOTE]\n> 참고 내용을 작성하세요.\n',
    blockBody: { kind: 'callout', tone: 'note', text: '참고 내용을 작성하세요.' },
  },
  {
    id: 'callout-decision',
    label: '결정 콜아웃 (Decision)',
    hint: '> [!DECISION]',
    snippet: '> [!DECISION]\n> 결정 사항을 기록하세요.\n',
    blockBody: { kind: 'callout', tone: 'decision', text: '결정 사항을 기록하세요.' },
  },
  {
    id: 'toggle',
    label: '토글 접기 (Toggle)',
    hint: ':::toggle 요약',
    snippet: ':::toggle 세부 내용\n접을 내용을 입력하세요.\n:::\n',
    blockBody: { kind: 'toggle', summary: '세부 내용' },
  },
  {
    id: 'code',
    label: '코드 블록',
    hint: '```text',
    snippet: '```text\ncode\n```\n',
    blockBody: { kind: 'code', language: 'text', text: 'code' },
  },
  {
    id: 'math',
    label: '수식 블록 (Math)',
    hint: '```math',
    snippet: '```math\nE = mc^2\n```\n',
    blockBody: { kind: 'math', text: 'E = mc^2' },
  },
  {
    id: 'divider',
    label: '구분선',
    hint: '---',
    snippet: '\n---\n',
    blockBody: { kind: 'divider' },
  },
] as const

export interface SlashCommandMenuProps {
  readonly query: string
  readonly activeIndex: number
  readonly onSelect: (cmd: SlashCommandOption) => void
  readonly onClose: () => void
}

export function filterSlashCommands(query: string): readonly SlashCommandOption[] {
  const q = query.trim().toLowerCase()
  if (!q) return SLASH_COMMANDS
  return SLASH_COMMANDS.filter(
    (c) => c.id.includes(q) || c.label.toLowerCase().includes(q) || c.hint.toLowerCase().includes(q),
  )
}

export function SlashCommandMenu({ query, activeIndex, onSelect, onClose }: SlashCommandMenuProps) {
  const matches = useMemo(() => filterSlashCommands(query), [query])

  return html`
    <div
      className="kn-slash-menu"
      role="listbox"
      aria-label="슬래시 블록 명령 메뉴"
      data-testid="slash-command-menu"
    >
      <div className="kn-slash-menu-head">
        <span>/ 블록 삽입${query ? `: "${query}"` : ''}</span>
        <button type="button" className="btn-ghost kn-btn-compact" onClick=${onClose} aria-label="슬래시 메뉴 닫기">
          ESC
        </button>
      </div>
      ${matches.length === 0
        ? html`<div className="kn-slash-empty">일치하는 블록 명령이 없습니다.</div>`
        : matches.map((cmd, idx) => html`
            <button
              key=${cmd.id}
              type="button"
              role="option"
              aria-selected=${idx === activeIndex ? 'true' : 'false'}
              className=${`kn-slash-item${idx === activeIndex ? ' kn-slash-item--active' : ''}`}
              data-testid=${`slash-cmd-${cmd.id}`}
              onMouseDown=${(e: ReactMouseEvent) => {
                e.preventDefault()
                onSelect(cmd)
              }}
              onClick=${() => onSelect(cmd)}
            >
              <span className="kn-slash-label">${cmd.label}</span>
              <span className="kn-slash-hint mono">${cmd.hint}</span>
            </button>
          `)}
    </div>
  `
}

export interface EditorFormatBarProps {
  readonly disabled?: boolean
  readonly onInsertSnippet: (snippet: string) => void
  readonly onToggleSlashMenu?: () => void
}

export function EditorFormatBar({ disabled = false, onInsertSnippet, onToggleSlashMenu }: EditorFormatBarProps) {
  const buttons: readonly { id: string; label: string; title: string; snippet: string }[] = [
    { id: 'bold', label: 'B', title: '굵게', snippet: '**텍스트**' },
    { id: 'italic', label: 'I', title: '기울임', snippet: '*텍스트*' },
    { id: 'code', label: '</>', title: '인라인 코드', snippet: '`code`' },
    { id: 'h2', label: 'H2', title: '소제목', snippet: '\n## 소제목\n' },
    { id: 'list', label: '• 목록', title: '글머리 목록', snippet: '\n- 항목\n' },
    { id: 'check', label: '☑ 체크', title: '체크리스트', snippet: '\n- [ ] 할 일\n' },
    { id: 'table', label: '표', title: '표 삽입', snippet: '\n| 항목 | 값 |\n| --- | --- |\n| 예시 | 1 |\n' },
    { id: 'callout', label: '콜아웃', title: 'Note 콜아웃', snippet: '\n> [!NOTE]\n> 참고 내용\n' },
  ]
  return html`
    <div className="kn-format-bar" role="toolbar" aria-label="서식 도구모음" data-testid="editor-format-bar">
      ${buttons.map((b) => html`
        <button
          key=${b.id}
          type="button"
          className="btn-ghost kn-btn-compact"
          disabled=${disabled}
          title=${b.title}
          data-testid=${`fmt-${b.id}`}
          onClick=${() => onInsertSnippet(b.snippet)}
        >
          ${b.label}
        </button>
      `)}
      ${onToggleSlashMenu && html`
        <button
          type="button"
          className="btn-ghost kn-btn-compact mono"
          disabled=${disabled}
          title="슬래시 블록 삽입 메뉴"
          data-testid="fmt-slash-trigger"
          onClick=${onToggleSlashMenu}
        >
          / 블록
        </button>
      `}
    </div>
  `
}

const uploadStates = {
  pending: ['대기', ''],
  uploading: ['업로드 중', 'kn-badge--info'],
  inserting: ['본문에 저장 중', 'kn-badge--info'],
  done: ['완료', 'kn-badge--ok'],
  error: ['업로드 미확인', 'kn-badge--err'],
  rejected: ['업로드 거절', 'kn-badge--err'],
  storage_unknown: ['저장 확인 필요', 'kn-badge--err'],
  insertion_unknown: ['본문 확인 필요', 'kn-badge--err'],
  not_sent: ['전송 안 함', ''],
  interrupted: ['중단됨', ''],
} satisfies Record<UploadQueueItemStatus, readonly [string, string]>

export function UploadQueuePanel({
  items,
  uploading,
  onCancel,
  onRetryFailed,
  onClear,
}: {
  readonly items: readonly UploadQueueItem[]
  readonly uploading: boolean
  readonly onCancel: () => void
  readonly onRetryFailed: () => void
  readonly onClear: () => void
}) {
  if (items.length === 0) return null
  const hasErrors = items.some((i) => i.status === 'error')
  return html`
    <section className="kn-upload-queue" aria-label="파일 업로드 대기열" data-testid="upload-queue">
      <div className="kn-upload-queue-head">
        <span className="kn-field-label">업로드 대기열 (${items.length})</span>
        <div className="kn-actions">
          ${uploading && html`
            <button type="button" className="btn-ghost kn-btn-compact" onClick=${onCancel}>중단</button>
          `}
          ${!uploading && hasErrors && html`
            <button type="button" className="btn-ghost kn-btn-compact" data-testid="upload-queue-retry" onClick=${onRetryFailed}>
              실패 재시도
            </button>
          `}
          ${!uploading && html`
            <button type="button" className="btn-ghost kn-btn-compact" data-testid="upload-queue-clear" onClick=${onClear}>
              닫기
            </button>
          `}
        </div>
      </div>
      <div className="kn-upload-queue-list" role="list">
        ${items.map((item) => html`
          <div key=${item.id} className="kn-upload-queue-row" role="listitem" data-status=${item.status}>
            <span className="kn-upload-queue-name">${item.filename}</span>
            <span className=${`kn-badge ${uploadStates[item.status][1]}`}>
              ${uploadStates[item.status][0]}
            </span>
            ${item.error && html`<span className="kn-upload-queue-err">${item.error}</span>`}
          </div>
        `)}
      </div>
    </section>
  `
}

// ── 2. Mention Delivery & Anchor Badges ───────────────────────────────────

function mentionDeliveryBadge(delivery: MentionDeliveryStatus | null): { readonly label: string; readonly cls: string } {
  if (!delivery) return { label: '전달 확인 불가', cls: 'kn-badge--warn' }
  switch (delivery.kind) {
    case 'accepted':
    case 'already_accepted':
      return { label: '전달 수락됨', cls: 'kn-badge--ok' }
    case 'pending':
      return { label: '전달 대기', cls: 'kn-badge--info' }
    case 'passive':
      return { label: '기록됨', cls: '' }
    case 'deferred':
      return { label: `지연됨${delivery.reason ? ` (${delivery.reason})` : ''}`, cls: 'kn-badge--warn' }
    case 'rejected':
      return { label: `거절됨${delivery.reason ? ` (${delivery.reason})` : ''}`, cls: 'kn-badge--err' }
    case 'not_recorded':
      return { label: '전달 기록 없음', cls: 'kn-badge--warn' }
    case 'lookup_unavailable':
      return { label: '전달 확인 불가', cls: 'kn-badge--err' }
  }
}

function anchorStateBadge(thread: DraftThread): { readonly label: string; readonly cls: string; readonly canAccept: boolean } {
  switch (thread.anchor_state.state) {
    case 'anchored':
      return { label: '위치 고정됨', cls: 'kn-badge--ok', canAccept: true }
    case 'anchor_lost':
      return { label: '원문 변경됨 (Anchor lost)', cls: 'kn-badge--warn', canAccept: false }
    case 'anchor_ambiguous':
      return { label: `중복 일치 (${thread.anchor_state.matches}건)`, cls: 'kn-badge--warn', canAccept: false }
    case 'block_gone':
      return { label: '블록 삭제됨', cls: 'kn-badge--err', canAccept: false }
  }
}

// ── 3. Collaborative Block-Based Artifact Draft Editor ────────────────────

export interface DraftDirtyBlockEntry {
  readonly text: string
  readonly baseRev: number
  readonly originalBody?: DraftBlockBody
}

export type DraftDirtyBlockMap = Readonly<Record<string, DraftDirtyBlockEntry>>

export interface ArtifactDraftEditorProps {
  readonly artifactId: string
  readonly artifactTitle: string
  readonly artifactRevision: number
  readonly initialDraft?: DraftFullView
  readonly onInitialDraftConsumed?: (artifactId: string) => void
  readonly initialDirtyBlocks?: DraftDirtyBlockMap
  readonly onDirtyBlocksChange?: (dirtyBlocks: DraftDirtyBlockMap, artifactId: string) => void
  readonly onDirtyChange?: (dirty: boolean) => void
  readonly onRefreshPublishedList?: () => void
  readonly onPublished?: (newRevision: number) => void
  readonly onClose: () => void
  readonly onNavigate: (path: string) => void
}

const DRAFT_EXPORT_MENU_META: Readonly<Record<DraftExportFormat, { readonly label: string; readonly description: string }>> = {
  docx: { label: 'DOCX', description: 'Word 문서 (pandoc)' },
  pptx: { label: 'PPTX', description: 'H1 기준 슬라이드' },
  pdf: { label: 'PDF', description: 'DOCX → PDF 변환' },
  xlsx: { label: 'XLSX', description: '표 블록 → 시트' },
  hwpx: { label: 'HWPX', description: '한글 문서 (rhwp)' },
  hwp: { label: 'HWP', description: '이전 형식의 한글 문서 (rhwp)' },
}

type ExportNoticeState =
  | null
  | { readonly kind: 'no_table'; readonly message: string }
  | { readonly kind: 'unsupported_hwpx_export'; readonly message: string }
  | { readonly kind: 'image_missing'; readonly message: string; readonly setupCommand: string }
  | { readonly kind: 'error'; readonly message: string }

function sanitizeExportBaseName(title: string, fallbackId: string): string {
  const cleaned = title
    .replace(/[\r\n/\\:*?"<>|]+/g, ' ')
    .trim()
    .slice(0, 80)
  return cleaned || fallbackId
}

interface SavedRefresh {
  readonly receipt: SettledDraftSave
  readonly finish: () => void
}

function showsSave(view: DraftFullView | null, save: SettledDraftSave): boolean {
  if (!view || view.target.generation !== save.generation || view.rev < save.rev) return false
  const revisions = new Map(view.blocks.map(block => [block.id, block.rev]))
  // A peer can subsequently delete a block. A missing block at the
  // committed revision itself is not a valid confirmation.
  return save.deleted.every(id => !revisions.has(id)) && save.changed.every(id => {
    const revision = revisions.get(id)
    return revision === undefined ? view.rev > save.rev : revision >= save.rev
  })
}

interface PendingConflictState {
  readonly currentRev: number
  readonly conflicts: readonly DraftBlockConflict[]
  readonly mergedBlocks: readonly DraftBlock[]
  readonly originalOps: readonly DraftAuthorOp[]
  readonly choicesByBlock: Readonly<Record<string, Readonly<Record<number, HunkChoice>>>>
  /** Submitted dirty text snapshot per conflicting block (or last applied hunk choice). */
  readonly baseDirtyTextByBlock: Readonly<Record<string, string>>
}

export function ArtifactDraftEditor({
  artifactId,
  artifactTitle,
  artifactRevision,
  initialDraft,
  onInitialDraftConsumed,
  initialDirtyBlocks,
  onDirtyBlocksChange,
  onDirtyChange,
  onRefreshPublishedList,
  onPublished,
  onClose,
  onNavigate,
}: ArtifactDraftEditorProps) {
  // Capture one-shot initial seed at mount so later prop updates (e.g.
  // artifactRevision advancing after Publish) never revert live state back to rev=0.
  const initialSeedRef = useRef<DraftFullView | null>(
    initialDraft && initialDraft.target.artifact_id === artifactId ? initialDraft : null,
  )
  const consumedSeedRef = useRef(false)
  const onInitialDraftConsumedRef = useRef(onInitialDraftConsumed)
  onInitialDraftConsumedRef.current = onInitialDraftConsumed
  const [draft, setDraft] = useState<DraftFullView | null>(() => initialSeedRef.current)
  const [loading, setLoading] = useState(() => initialSeedRef.current === null)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [viewMode, setViewMode] = useState<'write' | 'split' | 'preview'>('split')
  const editorTabs = useManualTabs(viewMode)

  // Local dirty text edits keyed by block id with the draft revision at which
  // each block first became dirty — NEVER bumped by remote SSE deltas so saving
  // after a concurrent edit always passes the true pre-SSE `expected` rev to
  // trigger server 3-way diff3 instead of silently overwriting remote commits.
  // The unsaved edits. Saving reads `dirtyRef` on the line after it changes them, so the
  // setter applies each change at once and `dirtyRef` holds the newest map before React renders it.
  const [dirtyTextByBlock, setDirtyTextByBlock, dirtyRef] = useEagerState<DraftDirtyBlockMap>(() =>
    initialDirtyBlocks ? { ...initialDirtyBlocks } : {},
  )
  const [remoteChangedDirtyIds, setRemoteChangedDirtyIds] = useState<readonly string[]>([])
  const [awaitingView, setAwaitingView, awaitingRef] = useEagerState<SavedRefresh | null>(null)
  const saving = artifactSaveInFlight(artifactId) || awaitingView !== null
  const [saveError, setSaveError] = useState<string | null>(null)
  const draftId = useCallback(() => {
    const id = tryUuidV7()
    if (id === null) setSaveError('편집 요청 ID를 만들 수 없어 문서 변경을 전송하지 않았습니다. 입력한 내용은 유지됩니다.')
    return id
  }, [])
  const [syncError, setSyncError] = useState<string | null>(null)
  const [conflictState, setConflictState] = useState<PendingConflictState | null>(null)

  // Block slash inserter
  const [slashAfterBlockId, setSlashAfterBlockId] = useState<string | null>(null)

  // Comments rail
  const [commentFilter, setCommentFilter] = useState<'open' | 'all'>('open')
  const [commentTargetBlockId, setCommentTargetBlockId] = useState<string | null>(null)
  const [commentQuote, setCommentQuote] = useState('')
  const [commentBody, setCommentBody] = useState('')
  const [commentProposal, setCommentProposal] = useState('')
  const [replyDraftByThread, setReplyDraftByThread] = useState<Readonly<Record<string, string>>>({})
  const discussionInFlight = useRef(false)
  const [lastMentionDeliveries, setLastMentionDeliveries] = useState<readonly DraftMentionReceipt[]>([])
  const [discussing, setDiscussing] = useState(false)

  // Publish state
  const [publishing, setPublishing] = useState(false)
  const publishInFlight = useRef(false)
  const [publishNotice, setPublishNotice] = useState<
    | null
    | { readonly kind: 'moved'; readonly latest: number; readonly message: string }
    | { readonly kind: 'base_uncertain'; readonly recovery: DraftPublicationRecovery; readonly message: string }
    | { readonly kind: 'error'; readonly message: string }
  >(null)

  // Export state (DOCX / PPTX / PDF / XLSX / HWPX / HWP)
  const [exportingFormat, setExportingFormat] = useState<DraftExportFormat | null>(null)
  const [exportNotice, setExportNotice] = useState<ExportNoticeState>(null)
  const [downloadingExportId, setDownloadingExportId] = useState<string | null>(null)
  const [copiedSetupCmd, setCopiedSetupCmd] = useState(false)
  const exportInFlight = useRef(false)

  const mountedRef = useRef(true)
  const draftRef = useRef<DraftFullView | null>(null)
  draftRef.current = draft
  const savingRef = useRef(saving)
  savingRef.current = saving
  const onDirtyChangeRef = useRef(onDirtyChange)
  onDirtyChangeRef.current = onDirtyChange
  const onDirtyBlocksChangeRef = useRef(onDirtyBlocksChange)
  onDirtyBlocksChangeRef.current = onDirtyBlocksChange
  const commentDraftRef = useRef({
    targetBlockId: commentTargetBlockId,
    quote: commentQuote,
    body: commentBody,
    proposal: commentProposal,
  })
  commentDraftRef.current = {
    targetBlockId: commentTargetBlockId,
    quote: commentQuote,
    body: commentBody,
    proposal: commentProposal,
  }
  const syncInFlightRef = useRef(false)
  const syncRequestedRef = useRef(false)

  const applyDraftView = useCallback((next: DraftFullView) => {
    // Reads can be answered out of order. An older one would show text that was saved over.
    const cur = draftRef.current
    const sameDraft = cur?.target.artifact_id === next.target.artifact_id
      && cur.target.generation === next.target.generation
    if (cur && sameDraft && cur.rev > next.rev) return
    // Exports append to the ledger without advancing the draft revision.
    let view = cur && sameDraft && cur.exports && cur.exports.length > (next.exports?.length ?? 0)
      ? { ...next, exports: cur.exports }
      : next
    if (cur && sameDraft && cur.base_publication > view.base_publication) {
      view = { ...view, base_publication: cur.base_publication, base_sha256: cur.base_sha256 }
    }
    draftRef.current = view
    setDraft(view)
  }, [])

  const hasDirty = Object.keys(dirtyTextByBlock).length > 0

  useEffect(() => {
    onDirtyChangeRef.current?.(hasDirty)
  }, [hasDirty])

  useEffect(() => {
    onDirtyBlocksChangeRef.current?.(dirtyTextByBlock, artifactId)
  }, [dirtyTextByBlock, artifactId])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  // Open or resume shared draft on mount
  const loadOrOpen = useCallback(async (signal?: AbortSignal) => {
    setLoading(true)
    setLoadError(null)
    const res = await openArtifactDraft(artifactId, artifactRevision, signal)
    if (!mountedRef.current || signal?.aborted) return
    setLoading(false)
    if (!res.ok) {
      setLoadError(res.error.message)
      return
    }
    applyDraftView(res.value)
  }, [artifactId, artifactRevision, applyDraftView])

  useEffect(() => {
    if (!consumedSeedRef.current && initialSeedRef.current && initialSeedRef.current.target.artifact_id === artifactId) {
      const seed = initialSeedRef.current
      consumedSeedRef.current = true
      initialSeedRef.current = null
      applyDraftView(seed)
      setLoading(false)
      setLoadError(null)
      onInitialDraftConsumedRef.current?.(artifactId)
      return undefined
    }
    const cur = draftRef.current
    if (cur && cur.target.artifact_id === artifactId && cur.base_publication >= artifactRevision) {
      return undefined
    }
    const ctrl = new AbortController()
    void loadOrOpen(ctrl.signal)
    return () => ctrl.abort()
  }, [artifactId, artifactRevision, loadOrOpen, applyDraftView])

  const readChanges = useCallback(async (cur: DraftFullView) => {
    const ownsRead = () => mountedRef.current && draftRef.current?.target.artifact_id === artifactId
      && draftRef.current.target.generation === cur.target.generation
    const refreshSaved = awaitingRef.current !== null
    const res = await fetchArtifactDraft(artifactId, refreshSaved ? undefined : {
      generation: cur.target.generation,
      since: cur.rev,
    })
    if (!ownsRead()) return
    if (!res.ok && (refreshSaved || res.error.kind !== 'decode')) {
      setSyncError(res.error.message)
      return
    }
    let next: DraftFullView | null = res.ok
      ? res.value.mode === 'full' ? res.value : applyDraftDelta(cur, res.value)
      : null
    if (!next) {
      // Never infer deletions from an incomplete block order. Recover once from a full read.
      const full = await fetchArtifactDraft(artifactId)
      if (!ownsRead()) return
      if (!full.ok || full.value.mode !== 'full') {
        setSyncError(full.ok ? '문서 전체를 불러오지 못했습니다.' : full.error.message)
        return
      }
      next = full.value
    }
    if (next.target.generation === cur.target.generation && next.rev < cur.rev) {
      setSyncError('현재 편집 중인 버전보다 이전 문서가 도착했습니다.')
      return
    }
    const latest = draftRef.current
    if (!latest || (latest.target.generation === next.target.generation && latest.rev > next.rev)) return
    setSyncError(null)
    const dirtyNow = dirtyRef.current
    const prevById = new Map(latest.blocks.map((b) => [b.id, b]))
    const newlyConflicting: string[] = []
    for (const b of next.blocks) {
      const prev = prevById.get(b.id)
      if (dirtyNow[b.id] !== undefined && (!prev || prev.rev !== b.rev)) newlyConflicting.push(b.id)
    }
    if (newlyConflicting.length > 0) {
      setRemoteChangedDirtyIds((prev) => Array.from(new Set([...prev, ...newlyConflicting])))
    }
    applyDraftView(next)
  }, [artifactId, applyDraftView])

  // Any invalidations while reading need one more read from the newly applied revision.
  const syncFromServer = useCallback(async () => {
    syncRequestedRef.current = true
    if (syncInFlightRef.current) return
    syncInFlightRef.current = true
    try {
      while (syncRequestedRef.current && mountedRef.current) {
        const cur = draftRef.current
        if (!cur || cur.target.artifact_id !== artifactId) return
        syncRequestedRef.current = false
        await readChanges(cur)
      }
    } finally {
      syncInFlightRef.current = false
    }
  }, [artifactId, readChanges])

  useEffect(() => {
    if (draft && syncRequestedRef.current && !syncInFlightRef.current) void syncFromServer()
  }, [draft, syncFromServer])

  useEffect(() => {
    return subscribeObserverFrames((frame) => {
      if (isArtifactDraftInvalidation(frame, artifactId)) {
        void syncFromServer()
      }
    })
  }, [artifactId, syncFromServer])

  // A committed change must not be submitted again while the editor is
  // waiting for its blocks. Keep the local text until a read can replace it.
  const finishWhenVisible = useCallback((save: SavedRefresh): boolean => {
    if (!isEpochCurrent(save.receipt.sessionEpoch)) {
      setAwaitingView(null)
      return false
    }
    const current = draftRef.current
    if (current && current.target.generation !== save.receipt.generation) {
      releaseSettledSave(artifactId, save.receipt)
      setAwaitingView(null)
      setSaveError('초안 세대가 바뀌었습니다. 이전 저장 결과를 현재 편집에 적용하지 않았습니다.')
      return false
    }
    if (!showsSave(current, save.receipt)) {
      setAwaitingView(save)
      return false
    }
    releaseSettledSave(artifactId, save.receipt)
    setAwaitingView(null)
    save.finish()
    return true
  }, [artifactId, setAwaitingView])

  useEffect(() => {
    const waiting = awaitingRef.current
    if (waiting && draft) finishWhenVisible(waiting)
  }, [draft, awaitingRef, finishWhenVisible])

  const takeEarlierSave = useCallback(async (save: SettledDraftSave) => {
    if (!isEpochCurrent(save.sessionEpoch)) return
    const waiting: SavedRefresh = {
      receipt: save,
      finish() {
        setDirtyTextByBlock(prev => {
          const next = { ...withoutSaved(rebaseOnSave(prev, save), save) }
          for (const id of save.deleted) {
            if (next[id] === save.deletedEdits[id]) delete next[id]
          }
          return next
        })
        const left = dirtyRef.current
        const ownSaveIsNewest = (id: string) => save.text[id] !== undefined && !save.merged.includes(id)
          && draftRef.current?.blocks.find((block) => block.id === id)?.rev === save.rev
        setRemoteChangedDirtyIds((prev) => Array.from(new Set([...prev, ...save.merged]))
          .filter((id) => left[id] !== undefined && !ownSaveIsNewest(id)))
      },
    }
    if (finishWhenVisible(waiting) || awaitingRef.current !== waiting) return
    const refreshed = await fetchArtifactDraft(artifactId)
    if (!mountedRef.current || awaitingRef.current !== waiting || !isEpochCurrent(save.sessionEpoch)) return
    if (refreshed.ok && refreshed.value.mode === 'full' && showsSave(refreshed.value, save)
      && (draftRef.current?.rev ?? -1) <= refreshed.value.rev) {
      applyDraftView(refreshed.value)
      finishWhenVisible(waiting)
    }
  }, [artifactId, applyDraftView, awaitingRef, finishWhenVisible])

  useEffect(() => {
    const release = takeSettledSaves(artifactId, takeEarlierSave)
    return () => {
      release()
      const waiting = awaitingRef.current
      if (waiting) void settleSaveAfterLeaving(artifactId, waiting.receipt)
    }
  }, [artifactId, takeEarlierSave, awaitingRef])

  const submitOps = useCallback(async (
    ops: readonly DraftAuthorOp[],
    expectedRev: number,
    opts?: {
      readonly answering?: string | null
      readonly submittedDirtyTextByBlock?: Readonly<Record<string, string>>
      readonly confirmsInsertion?: (blocks: readonly DraftBlock[]) => boolean
      readonly afterRefresh?: () => void
    },
  ): Promise<'saved' | 'conflict' | 'error'> => {
    const cur = draftRef.current
    if (!cur || cur.target.artifact_id !== artifactId || cur.target.generation !== draft?.target.generation
      || ops.length === 0 || awaitingRef.current || artifactSaveInFlight(artifactId)) return 'error'
    const sessionEpoch = currentSessionEpoch()
    const request = draftId()
    if (request === null) return 'error'
    const startedEdits = dirtyRef.current
    const saveAnswered = beginArtifactSave(artifactId)
    setSaveError(null)
    try {
      const res = await saveArtifactDraft(artifactId, {
        target: cur.target,
        expected: expectedRev,
        request,
        ops,
        answering: opts?.answering ?? null,
      })
      if (!isEpochCurrent(sessionEpoch)) return 'error'
      const submittedMap = opts?.submittedDirtyTextByBlock
      const receipt = res.ok ? res.value : null
      const saved: SettledDraftSave | null = receipt?.status === 'saved' ? {
        sessionEpoch,
        generation: cur.target.generation,
        rev: receipt.rev,
        merged: receipt.merged,
        text: submittedMap ?? {},
        changed: receipt.blocks.map(block => block.id),
        deleted: ops.filter(op => op.op === 'delete').map(op => op.id),
        deletedEdits: Object.fromEntries(ops.filter(op => op.op === 'delete' && startedEdits[op.id])
          .map(op => [op.id, startedEdits[op.id]!])),
      } : null
      if (receipt?.status === 'saved' && opts?.confirmsInsertion && (
        receipt.rev <= expectedRev || !opts.confirmsInsertion(receipt.blocks)
      )) return 'error'
      const refreshed = mountedRef.current && saved ? await fetchArtifactDraft(artifactId) : null
      if (!isEpochCurrent(sessionEpoch)) return 'error'
      if (!mountedRef.current) {
        if (saved) await settleSaveAfterLeaving(artifactId, saved)
        return 'error'
      }
      if (draftRef.current?.target.artifact_id !== artifactId
        || draftRef.current.target.generation !== cur.target.generation) return 'error'
      if (!res.ok) {
        setSaveError(res.error.message)
        return 'error'
      }
      const outcome = res.value
      switch (outcome.status) {
        case 'saved': {
          if (!saved) return 'error'
          if (refreshed?.ok && refreshed.value.mode === 'full' && showsSave(refreshed.value, saved)) {
            applyDraftView(refreshed.value)
          }
          const visible = finishWhenVisible({
            receipt: saved,
            finish() {
              setDirtyTextByBlock(prev => {
                const next = { ...withoutSaved(rebaseOnSave(prev, saved), saved) }
                for (const op of ops) {
                  const current = next[op.id]
                  if (!current) continue
                  if (op.op === 'move' && current.baseRev === expectedRev) {
                    // A move commits no text. Keep typing based on the new position.
                    next[op.id] = { ...current, baseRev: saved.rev }
                  }
                  if (op.op === 'delete' && current === startedEdits[op.id]) {
                    // Later typing stays available as an orphan after deletion.
                    delete next[op.id]
                  }
                }
                return next
              })
              const left = dirtyRef.current
              setRemoteChangedDirtyIds(prev => Array.from(new Set([...prev, ...saved.merged]))
                .filter(id => left[id] !== undefined))
              setConflictState(null)
              opts?.afterRefresh?.()
            },
          })
          if (!visible) return 'error'
          if (opts?.confirmsInsertion) {
            return opts.confirmsInsertion(draftRef.current.blocks) ? 'saved' : 'error'
          }
          pushShellToast(
            outcome.merged.length > 0
              ? `저장됨 (rev ${outcome.rev}, 자동 병합 ${outcome.merged.length}개 블록)`
              : `저장됨 (rev ${outcome.rev})`,
            'success',
          )
          return 'saved'
        }
        case 'conflict': {
          // Carry forward server auto-merged blocks at `outcome.current_rev` ONLY
          // when the user has not typed newer keystrokes on top of the pre-merge
          // text while the save was in flight. Blocks edited further during save
          // stay dirty at their original pre-peer baseRev and are excluded from the
          // current_rev retry batch so peer edits are never overwritten without diff3.
          const carriedMergedBlocks: DraftBlock[] = []
          const skippedMergedIds: string[] = []
          if (outcome.merged.length > 0) {
            const currentDirtyBefore = dirtyRef.current
            const patch: Record<string, DraftDirtyBlockEntry> = {}
            for (const mb of outcome.merged) {
              const currentEntry = currentDirtyBefore[mb.id]
              const submittedText = submittedMap?.[mb.id]
              if (
                currentEntry !== undefined
                && submittedText !== undefined
                && currentEntry.text !== submittedText
              ) {
                skippedMergedIds.push(mb.id)
              } else {
                carriedMergedBlocks.push(mb)
                patch[mb.id] = {
                  text: renderDraftBlockToMarkdown(mb.body),
                  baseRev: outcome.current_rev,
                  originalBody: mb.body,
                }
              }
            }
            if (Object.keys(patch).length > 0) {
              setDirtyTextByBlock((prev) => {
                const next: Record<string, DraftDirtyBlockEntry> = { ...prev, ...patch }
                return next
              })
            }
          }
          const initialChoices: Record<string, Record<number, HunkChoice>> = {}
          const baseDirtyTextByBlock: Record<string, string> = {}
          const moveConflictDirtyIds: string[] = []
          const currentDirtyNow = dirtyRef.current
          for (const c of outcome.conflicts) {
            // Seed baseDirty from submittedMap first so keystrokes typed while the
            // save was in flight are detected as manual edits immediately.
            const submittedText = submittedMap?.[c.block]
            if (submittedText !== undefined) {
              baseDirtyTextByBlock[c.block] = submittedText
            } else if (currentDirtyNow[c.block] !== undefined) {
              baseDirtyTextByBlock[c.block] = currentDirtyNow[c.block]!.text
            }
            const origOp = ops.find((o) => o.id === c.block)
            if (origOp?.op === 'move' && currentDirtyNow[c.block] !== undefined) {
              moveConflictDirtyIds.push(c.block)
            }
            if (c.reason.kind === 'overlap') {
              const map: Record<number, HunkChoice> = {}
              c.reason.hunks.forEach((h, idx) => {
                if (h.kind === 'changed') map[idx] = 'ours'
              })
              initialChoices[c.block] = map
            }
          }
          const notifyRemoteIds = [...skippedMergedIds, ...moveConflictDirtyIds]
          if (notifyRemoteIds.length > 0) {
            setRemoteChangedDirtyIds((prev) => Array.from(new Set([...prev, ...notifyRemoteIds])))
          }
          // Fetch latest server blocks first so server state and retry button are ready together
          const latest = await fetchArtifactDraft(artifactId)
          if (!mountedRef.current) return 'conflict'
          if (latest.ok && latest.value.mode === 'full') {
            applyDraftView(latest.value)
          }
          setConflictState({
            currentRev: outcome.current_rev,
            conflicts: outcome.conflicts,
            mergedBlocks: carriedMergedBlocks,
            originalOps: ops,
            choicesByBlock: initialChoices,
            baseDirtyTextByBlock,
          })
          return 'conflict'
        }
        case 'generation_changed':
          setSaveError('초안 세대가 바뀌었습니다. 최신 초안을 다시 불러옵니다.')
          await loadOrOpen()
          return 'error'
        case 'invalid':
        case 'unavailable':
          setSaveError(outcome.message)
          return 'error'
        case 'commit_uncertain':
          setSaveError('저장이 반영되었는지 불확실합니다. 최신 초안을 새로고침해 확인하세요.')
          await syncFromServer()
          return 'error'
      }
    } finally {
      saveAnswered()
    }
  }, [artifactId, draft?.target.generation, applyDraftView, finishWhenVisible, loadOrOpen, syncFromServer, awaitingRef, draftId])

  // Keep the queue across saves, but never append the next file to a new generation.
  const mediaUpload = useWorkspaceMediaComposer({
    value: '',
    onChange: () => {},
    draftKey: `artifact-draft:${artifactId}:${draft?.target.generation ?? ''}`,
    disabled: !draft,
    acceptDocuments: true,
    onUploadedAttachment: async (att, file) => {
      const cur = draftRef.current
      if (!cur || cur.target.artifact_id !== artifactId || cur.target.generation !== draft?.target.generation) {
        return 'error'
      }
      const lastTopBlock = [...cur.blocks].reverse().find((b) => b.parent === null) ?? null
      const newBlockId = draftId()
      if (newBlockId === null) return 'error'
      const caption = file.name || att.filename || 'attachment'
      return submitOps(
        [
          {
            op: 'insert',
            id: newBlockId,
            at: { parent: null, after: lastTopBlock?.id ?? null },
            body: { kind: 'media', attachment: att.id, caption },
          },
        ],
        cur.rev,
        {
          confirmsInsertion(blocks) {
            const matches = blocks.filter((entry) => entry.id === newBlockId)
            const body = matches[0]?.body
            return matches.length === 1 && body?.kind === 'media' && body.attachment === att.id
          },
        },
      )
    },
  })

  const saveDirtyBlocks = useCallback(async () => {
    const cur = draftRef.current
    if (!cur) return
    setSaveError(null)
    const groupsByRev = new Map<number, { ops: DraftAuthorOp[]; submitted: Record<string, string> }>()
    let liveCount = 0
    for (const [blockId, entry] of Object.entries(dirtyRef.current)) {
      const orig = cur.blocks.find((b) => b.id === blockId)
      if (!orig) continue
      liveCount++
      const built = validateAndBuildAuthorBodyPayload(orig.body, entry.text)
      if (!built.ok) {
        setSaveError(built.error)
        return
      }
      const op: DraftAuthorOp = {
        op: 'update',
        id: blockId,
        body: built.value,
      }
      const group = groupsByRev.get(entry.baseRev) ?? { ops: [], submitted: {} }
      group.ops.push(op)
      group.submitted[blockId] = entry.text
      groupsByRev.set(entry.baseRev, group)
    }
    if (liveCount === 0) {
      if (Object.keys(dirtyRef.current).length > 0) {
        setSaveError('원격에서 삭제된 블록의 미저장 편집을 먼저 다시 넣거나 버려 주세요.')
      }
      return
    }
    const orderedGroups = Array.from(groupsByRev.entries()).sort((a, b) => a[0] - b[0])
    for (const [baseRev, group] of orderedGroups) {
      const outcome = await submitOps(group.ops, baseRev, {
        submittedDirtyTextByBlock: group.submitted,
      })
      if (outcome !== 'saved') break
    }
  }, [submitOps])

  const discardOrphanedDirtyBlock = useCallback((blockId: string) => {
    setDirtyTextByBlock((prev) => {
      if (prev[blockId] === undefined) return prev
      const next = { ...prev }
      delete next[blockId]
      return next
    })
    setRemoteChangedDirtyIds((prev) => prev.filter((id) => id !== blockId))
    setSaveError(null)
  }, [])

  const reinsertOrphanedDirtyBlock = useCallback(async (
    blockId: string,
    text: string,
    originalBody?: DraftBlockBody,
  ) => {
    const cur = draftRef.current
    if (!cur) return
    setSaveError(null)
    let bodyPayload: Record<string, unknown> = { kind: 'paragraph', text }
    if (originalBody) {
      const built = validateAndBuildAuthorBodyPayload(originalBody, text)
      if (!built.ok) {
        setSaveError(built.error)
        return
      }
      bodyPayload = built.value
    }
    const lastTop = [...cur.blocks].reverse().find((b) => b.parent === null) ?? null
    const id = draftId()
    if (id === null) return
    await submitOps(
      [
        {
          op: 'insert',
          id,
          at: { parent: null, after: lastTop?.id ?? null },
          body: bodyPayload,
        },
      ],
      cur.rev,
      {
        afterRefresh() {
          if (dirtyRef.current[blockId]?.text === text) discardOrphanedDirtyBlock(blockId)
        },
      },
    )
  }, [discardOrphanedDirtyBlock, submitOps, draftId])

  const applyConflictResolution = useCallback(async () => {
    const cur = draftRef.current
    if (!cur || !conflictState) return
    setSaveError(null)
    const dirtySnapshot = dirtyRef.current
    const ops: DraftAuthorOp[] = []
    const submitted: Record<string, string> = {}
    const handled = new Set<string>()
    // 1. Preserve every auto-merged block carried at currentRev
    for (const mb of conflictState.mergedBlocks) {
      handled.add(mb.id)
      const currentEntry = dirtySnapshot[mb.id]
      if (currentEntry !== undefined && currentEntry.baseRev < conflictState.currentRev) {
        // Pre-peer dirty entry was never merged against currentRev: keep for normal diff3 save
        continue
      }
      const text = currentEntry?.text ?? renderDraftBlockToMarkdown(mb.body)
      const built = validateAndBuildAuthorBodyPayload(mb.body, text)
      if (!built.ok) {
        setSaveError(built.error)
        return
      }
      if (currentEntry !== undefined) submitted[mb.id] = currentEntry.text
      ops.push({
        op: 'update',
        id: mb.id,
        body: built.value,
      })
    }
    // 2. Apply resolutions respecting the original op kind:
    //    - Move/Delete/Insert conflicts NEVER auto-send a dirty body `update` at
    //      current_rev (which would clobber peer edits without diff3).
    //    - Overlap conflicts preserve manual edits typed during save or while
    //      the conflict panel is open.
    for (const c of conflictState.conflicts) {
      handled.add(c.block)
      const originalOp = conflictState.originalOps.find((o) => o.id === c.block)
      const latestBlock = cur.blocks.find((b) => b.id === c.block)
      if (!latestBlock) continue
      const currentEntry = dirtySnapshot[c.block]
      if (originalOp && originalOp.op !== 'update') {
        if (originalOp.op === 'move' && c.reason.kind === 'changed_meanwhile') {
          ops.push(originalOp)
        }
        continue
      }
      if (c.reason.kind === 'overlap') {
        const baseDirty = conflictState.baseDirtyTextByBlock[c.block]
        const useManualEdit =
          currentEntry !== undefined
          && baseDirty !== undefined
          && currentEntry.text !== baseDirty
        const resolvedText = useManualEdit
          ? currentEntry.text
          : resolveDiff3Hunks(
              c.reason.hunks,
              conflictState.choicesByBlock[c.block] ?? {},
            )
        const built = validateAndBuildAuthorBodyPayload(latestBlock.body, resolvedText)
        if (!built.ok) {
          setSaveError(built.error)
          return
        }
        if (currentEntry !== undefined) submitted[c.block] = currentEntry.text
        ops.push({
          op: 'update',
          id: c.block,
          body: built.value,
        })
      } else if (c.reason.kind === 'kind_changed' && currentEntry !== undefined) {
        const built = validateAndBuildAuthorBodyPayload(latestBlock.body, currentEntry.text)
        if (!built.ok) {
          setSaveError(built.error)
          return
        }
        submitted[c.block] = currentEntry.text
        ops.push({
          op: 'update',
          id: c.block,
          body: built.value,
        })
      }
    }
    // 3. Include remaining dirty non-conflicting blocks ONLY if already based on
    //    currentRev; blocks with baseRev < currentRev stay dirty at their original
    //    baseRev so saving them runs server 3-way diff3 against peer edits.
    for (const [blockId, entry] of Object.entries(dirtySnapshot)) {
      if (handled.has(blockId)) continue
      if (entry.baseRev < conflictState.currentRev) continue
      const orig = cur.blocks.find((b) => b.id === blockId)
      if (!orig) continue
      const built = validateAndBuildAuthorBodyPayload(orig.body, entry.text)
      if (!built.ok) {
        setSaveError(built.error)
        return
      }
      submitted[blockId] = entry.text
      ops.push({
        op: 'update',
        id: blockId,
        body: built.value,
      })
    }
    if (ops.length === 0) {
      setConflictState(null)
      return
    }
    await submitOps(ops, conflictState.currentRev, {
      submittedDirtyTextByBlock: submitted,
    })
  }, [conflictState, submitOps])

  const insertBlockAfter = useCallback(async (afterBlock: DraftBlock | null, blockBody: Record<string, unknown>) => {
    const cur = draftRef.current
    if (!cur) return
    const id = draftId()
    if (id === null) return
    setSlashAfterBlockId(null)
    await submitOps(
      [
        {
          op: 'insert',
          id,
          at: { parent: afterBlock?.parent ?? null, after: afterBlock?.id ?? null },
          body: blockBody,
        },
      ],
      cur.rev,
    )
  }, [submitOps, draftId])

  const moveBlock = useCallback(async (block: DraftBlock, direction: 'up' | 'down') => {
    const cur = draftRef.current
    if (!cur) return
    const siblings = cur.blocks.filter((b) => b.parent === block.parent)
    const idx = siblings.findIndex((b) => b.id === block.id)
    if (idx === -1) return
    const targetIdx = direction === 'up' ? idx - 1 : idx + 1
    if (targetIdx < 0 || targetIdx >= siblings.length) return
    const afterId =
      direction === 'up'
        ? (targetIdx === 0 ? null : siblings[targetIdx - 1]!.id)
        : siblings[targetIdx]!.id
    const expectedRev = dirtyRef.current[block.id]?.baseRev ?? cur.rev
    await submitOps(
      [{ op: 'move', id: block.id, at: { parent: block.parent, after: afterId } }],
      expectedRev,
    )
  }, [submitOps])

  const deleteBlock = useCallback(async (blockId: string) => {
    const cur = draftRef.current
    if (!cur) return
    await submitOps([{ op: 'delete', id: blockId }], cur.rev)
  }, [submitOps])

  const runDiscussion = useCallback(async (
    command: Parameters<typeof sendArtifactDiscussion>[1]['request']['command'],
  ): Promise<boolean> => {
    const cur = draftRef.current
    if (!cur || cur.target.artifact_id !== artifactId || cur.target.generation !== draft?.target.generation
      || discussionInFlight.current) return false
    const id = tryUuidV7()
    if (id === null) {
      pushShellToast('토론 요청 ID를 만들 수 없어 전송하지 않았습니다.', 'error')
      return false
    }
    discussionInFlight.current = true
    setLastMentionDeliveries([])
    setDiscussing(true)
    try {
      const res = await sendArtifactDiscussion(artifactId, {
        target: cur.target,
        request: { id, command },
      })
      const latest = draftRef.current
      if (!mountedRef.current || latest?.target.artifact_id !== artifactId
        || latest.target.generation !== cur.target.generation) return false
      if (!res.ok) {
        pushShellToast(res.error.message, 'error')
        return false
      }
      // Comments and replies can advance without a text revision. If another
      // view arrived mid-write, read the current thread instead of replacing it.
      if (latest !== cur || latest.rev > res.value.view.rev) await syncFromServer()
      else applyDraftView(res.value.view)
      if (!mountedRef.current || draftRef.current?.target.generation !== cur.target.generation) return false
      setLastMentionDeliveries(res.value.mention_deliveries)
      return true
    } catch (err) {
      if (mountedRef.current) {
        pushShellToast(err instanceof Error ? err.message : String(err), 'error')
      }
      return false
    } finally {
      discussionInFlight.current = false
      if (mountedRef.current) setDiscussing(false)
    }
  }, [artifactId, draft?.target.generation, applyDraftView, syncFromServer])

  const submitNewComment = useCallback(async () => {
    if (!commentTargetBlockId || !commentQuote.trim() || !commentBody.trim()) return
    const submittedTarget = commentTargetBlockId
    const submittedQuote = commentQuote
    const submittedBody = commentBody
    const submittedProposal = commentProposal
    const block = draft?.blocks.find((b) => b.id === submittedTarget)
    const src = block ? renderDraftBlockAnchorSource(block.body) : ''
    const idx = src.indexOf(submittedQuote)
    const prefix = idx > 0 ? src.slice(Math.max(0, idx - 24), idx) : ''
    const suffix = idx >= 0 ? src.slice(idx + submittedQuote.length, idx + submittedQuote.length + 24) : ''
    const ok = await runDiscussion({
      kind: 'comment',
      anchor: { block: submittedTarget, quote: submittedQuote, prefix, suffix },
      body: submittedBody.trim(),
      ...(submittedProposal.trim() !== '' ? { proposal: submittedProposal } : {}),
    })
    if (!ok || !mountedRef.current) return
    const cur = commentDraftRef.current
    if (
      cur.targetBlockId === submittedTarget
      && cur.quote === submittedQuote
      && cur.body === submittedBody
      && cur.proposal === submittedProposal
    ) {
      setCommentBody('')
      setCommentProposal('')
      setCommentQuote('')
      setCommentTargetBlockId(null)
    }
  }, [commentTargetBlockId, commentQuote, commentBody, commentProposal, draft, runDiscussion])

  const handlePublish = useCallback(async (recovery?: DraftPublicationRecovery) => {
    const cur = draftRef.current
    if (!cur || cur.target.artifact_id !== artifactId || publishInFlight.current || savingRef.current
      || mediaUpload.uploading || Object.keys(dirtyRef.current).length > 0) return
    if (recovery && (recovery.target.artifact_id !== artifactId
      || recovery.target.generation !== cur.target.generation)) {
      setPublishNotice({ kind: 'error', message: '초안 세대가 바뀌어 이전 발행 기록의 복구를 중단했습니다.' })
      return
    }
    publishInFlight.current = true
    setPublishing(true)
    setPublishNotice(null)
    try {
      const res = await publishArtifactDraft(artifactId, recovery ?? {
        target: cur.target, draft_revision: cur.rev,
      })
      // The catalog belongs to the session, even if the reader has already
      // closed this editor. Only a live editor can sync or switch revisions.
      if (res.ok && (res.value.status === 'published' || res.value.status === 'base_uncertain')) {
        onRefreshPublishedList?.()
      }
      const latest = draftRef.current
      if (!mountedRef.current || latest?.target.artifact_id !== artifactId
        || latest.target.generation !== cur.target.generation) return
      if (!res.ok) {
        setPublishNotice({ kind: 'error', message: res.error.message })
        return
      }
      const outcome = res.value
      switch (outcome.status) {
        case 'published':
          // A peer may have edited since the rendered snapshot. Only a read
          // supplies the newer blocks, so sync from the revision on screen.
          applyDraftView({
            ...latest,
            base_publication: outcome.base_publication,
            base_sha256: outcome.base_sha256,
            next_request_id: outcome.next_request_id,
          })
          pushShellToast(
            outcome.already_current
              ? `이미 최신 리비전(r${outcome.base_publication})과 동일합니다.`
              : `산출물 리비전 r${outcome.base_publication} 발행 완료`,
            'success',
          )
          await syncFromServer()
          if (mountedRef.current && draftRef.current?.target.generation === cur.target.generation
            && draftRef.current.target.artifact_id === artifactId
            && draftRef.current.base_publication === outcome.base_publication) {
            onPublished?.(outcome.base_publication)
          }
          break
        case 'publication_moved':
          setPublishNotice({ kind: 'moved', latest: outcome.latest, message: outcome.message })
          break
        case 'base_uncertain':
          setPublishNotice({ kind: 'base_uncertain', recovery: outcome.recovery, message: outcome.message })
          break
        case 'generation_changed':
          setPublishNotice({ kind: 'error', message: outcome.message })
          await loadOrOpen()
          break
      }
    } finally {
      publishInFlight.current = false
      if (mountedRef.current) setPublishing(false)
    }
  }, [artifactId, applyDraftView, loadOrOpen, mediaUpload.uploading, onPublished, onRefreshPublishedList, syncFromServer])

  const handleExport = useCallback(async (format: DraftExportFormat) => {
    const cur = draftRef.current
    if (!cur || cur.target.artifact_id !== artifactId || exportInFlight.current || savingRef.current
      || Object.keys(dirtyRef.current).length > 0) return
    exportInFlight.current = true
    setExportingFormat(format)
    setExportNotice(null)
    setCopiedSetupCmd(false)
    try {
      const res = await exportArtifactDraft(artifactId, {
        target: cur.target,
        format,
        draft_revision: cur.rev,
      })
      const latest = draftRef.current
      if (!mountedRef.current || !latest || latest.target.artifact_id !== artifactId
        || latest.target.generation !== cur.target.generation) return
      if (!res.ok) {
        setExportNotice({ kind: 'error', message: res.error.message })
        pushShellToast(res.error.message, 'error')
        return
      }
      const outcome = res.value
      switch (outcome.status) {
        case 'exported': {
          applyDraftView({ ...latest, exports: outcome.exports })
          pushShellToast(
            `${DOCUMENT_FORMAT_LABELS[outcome.format]} 내보내기 완료 (draft r${outcome.draft_revision})`,
            'success',
          )
          break
        }
        case 'no_table':
          setExportNotice({ kind: 'no_table', message: outcome.message })
          pushShellToast(outcome.message, 'warning')
          break
        case 'unsupported_hwpx_export':
          setExportNotice({ kind: 'unsupported_hwpx_export', message: outcome.message })
          pushShellToast(outcome.message, 'warning')
          break
        case 'image_missing':
          setExportNotice({
            kind: 'image_missing',
            message: outcome.message || DOCUMENT_RENDERER_MISSING_MESSAGE,
            setupCommand: outcome.setup_command || DOCUMENT_RENDERER_SETUP_COMMAND,
          })
          pushShellToast(`${DOCUMENT_RENDERER_MISSING_MESSAGE} (${outcome.setup_command || DOCUMENT_RENDERER_SETUP_COMMAND})`, 'warning')
          break
        case 'document_refused':
        case 'renderer_unavailable':
          setExportNotice({ kind: 'error', message: outcome.message })
          pushShellToast(outcome.message, 'error')
          break
        case 'draft_generation_changed':
          setExportNotice({ kind: 'error', message: outcome.message })
          pushShellToast(outcome.message, 'warning')
          await loadOrOpen()
          break
      }
    } finally {
      exportInFlight.current = false
      if (mountedRef.current) setExportingFormat(null)
    }
  }, [artifactId, applyDraftView, loadOrOpen])

  const handleDownloadExportReceipt = useCallback(async (receipt: DraftExportReceipt) => {
    // Deduplicated content can still carry another upload's original filename.
    const targetRef = {
      id: receipt.attachment,
      url: attachmentUrlForId(receipt.attachment),
      mime_type: DOCUMENT_FORMAT_WIRE_MIME[receipt.format],
      filename: `${sanitizeExportBaseName(artifactTitle, artifactId)}-r${receipt.draft_revision}${DOCUMENT_FORMAT_EXTENSIONS[receipt.format]}`,
    }
    setDownloadingExportId(receipt.attachment)
    try {
      const res = await downloadAttachment(targetRef)
      if (!mountedRef.current) return
      if (!res.ok) {
        pushShellToast(res.error.message, 'error')
      }
    } finally {
      if (mountedRef.current) setDownloadingExportId(null)
    }
  }, [artifactId, artifactTitle])

  const exportSaveGateActive = hasDirty || saving
  const exportTriggerTitle = saving
    ? '변경 사항을 저장하는 중입니다'
    : hasDirty
      ? '먼저 미저장 블록을 저장하세요'
      : '현재 저장된 초안 리비전을 문서 형식으로 내보내기'

  const exportMenuItems = useMemo(
    () =>
      DRAFT_EXPORT_FORMATS.map((format) => ({
        id: `export-${format}`,
        testId: `draft-export-${format}`,
        label: DRAFT_EXPORT_MENU_META[format].label,
        description: DRAFT_EXPORT_MENU_META[format].description,
        disabled: exportingFormat !== null || exportSaveGateActive,
        onSelect: () => void handleExport(format),
      })),
    [exportingFormat, exportSaveGateActive, handleExport],
  )

  const draftExports = draft?.exports ?? []

  const renderedPreviewMarkdown = useMemo(() => {
    if (!draft) return ''
    return draft.blocks
      .map((b) => dirtyTextByBlock[b.id]?.text ?? renderDraftBlockToMarkdown(b.body))
      .join('\n\n')
  }, [draft, dirtyTextByBlock])

  const orphanedDirtyBlocks = useMemo(() => {
    if (!draft) {
      return [] as readonly {
        readonly id: string
        readonly text: string
        readonly baseRev: number
        readonly originalBody?: DraftBlockBody
      }[]
    }
    const liveIds = new Set(draft.blocks.map((b) => b.id))
    return Object.entries(dirtyTextByBlock)
      .filter(([id]) => !liveIds.has(id))
      .map(([id, entry]) => ({
        id,
        text: entry.text,
        baseRev: entry.baseRev,
        originalBody: entry.originalBody,
      }))
  }, [draft, dirtyTextByBlock])

  const visibleThreads = useMemo(() => {
    if (!draft) return [] as readonly DraftThread[]
    if (commentFilter === 'all') return draft.threads
    return draft.threads.filter((t) => t.status === 'open')
  }, [draft, commentFilter])

  if (loading) {
    return html`<div className="kn-detail-pad" data-testid="artifact-draft-loading"><span className="dtable-absent">공동 편집 초안 여는 중…</span></div>`
  }

  if (loadError || !draft) {
    return html`
      <div className="kn-detail-pad" data-testid="artifact-draft-error">
        <div className="kn-notice kn-notice--err" role="alert">${loadError ?? '초안을 열 수 없습니다.'}</div>
        <div className="kn-actions">
          <button type="button" className="btn-ghost" onClick=${() => void loadOrOpen()}>다시 시도</button>
          <button type="button" className="btn-ghost" onClick=${onClose}>읽기 보기로 돌아가기</button>
        </div>
      </div>
    `
  }

  return html`
    <div className="kn-draft-shell" data-testid="artifact-draft-editor">
      <div className="kn-section-head">
        <div className="kn-min-w-0">
          <div className="kn-row-meta">
            <span className="kn-badge kn-badge--info">공동 편집 Draft</span>
            <span className="mono tnum" data-testid="artifact-draft-rev">draft rev ${draft.rev}</span>
            <span className="mono tnum">base r${draft.base_publication}</span>
            ${hasDirty && html`<span className="kn-badge kn-badge--warn">미저장 ${Object.keys(dirtyTextByBlock).length}개 블록</span>`}
          </div>
          <h2 className="kn-heading">${artifactTitle}</h2>
        </div>
        <div className="kn-actions">
          <div className="kn-chips" ...${editorTabs.list} aria-label="초안 편집 보기 모드">
            <button type="button" ...${editorTabs.tab('write')} className="btn-ghost btn-sm" onClick=${() => setViewMode('write')}>편집</button>
            <button type="button" ...${editorTabs.tab('split')} className="btn-ghost btn-sm" onClick=${() => setViewMode('split')}>분할</button>
            <button type="button" ...${editorTabs.tab('preview')} className="btn-ghost btn-sm" onClick=${() => setViewMode('preview')}>미리보기</button>
          </div>
          <input
            ref=${mediaUpload.fileInputRef}
            type="file"
            accept=${WORKSPACE_DOCUMENT_MEDIA_ACCEPT}
            multiple
            className="kn-editor-file-input"
            tabIndex=${-1}
            aria-hidden="true"
            data-testid="artifact-draft-file-input"
            onChange=${mediaUpload.handleFileInputChange}
          />
          <button
            type="button"
            className="btn-ghost kn-btn-compact"
            disabled=${saving || mediaUpload.uploading}
            onClick=${mediaUpload.openFilePicker}
            data-testid="artifact-draft-upload-btn"
          >
            파일·이미지 첨부
          </button>
          <button
            type="button"
            className="btn-primary kn-btn-compact"
            disabled=${saving || !hasDirty}
            onClick=${() => void saveDirtyBlocks()}
            data-testid="artifact-draft-save-btn"
          >
            ${saving ? '저장 중…' : '변경 저장'}
          </button>
          ${exportSaveGateActive
            ? html`
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  disabled
                  title=${exportTriggerTitle}
                  aria-label="문서 형식으로 내보내기"
                  data-testid="artifact-draft-export-trigger"
                >
                  ${exportingFormat ? `${DOCUMENT_FORMAT_LABELS[exportingFormat]} 내보내는 중…` : '내보내기'}
                </button>
              `
            : html`
                <${PopoverMenu}
                  align="right"
                  triggerLabel=${exportingFormat ? `${DOCUMENT_FORMAT_LABELS[exportingFormat]} 내보내는 중…` : '내보내기'}
                  triggerClassName="btn-ghost kn-btn-compact"
                  triggerTestId="artifact-draft-export-trigger"
                  triggerTitle=${exportTriggerTitle}
                  popoverTestId="artifact-draft-export-menu"
                  ariaLabel="문서 형식으로 내보내기"
                  items=${exportMenuItems}
                />
              `}
          <button
            type="button"
            className="btn-primary kn-btn-compact"
            disabled=${publishing || hasDirty || saving || mediaUpload.uploading || publishNotice?.kind === 'base_uncertain'}
            title=${publishNotice?.kind === 'base_uncertain'
              ? '기존 발행 기록을 먼저 확인하세요.'
              : hasDirty ? '먼저 미저장 블록을 저장하세요' : '현재 초안 리비전을 산출물로 발행'}
            onClick=${() => void handlePublish()}
            data-testid="artifact-draft-publish-btn"
          >
            ${publishing ? '발행 중…' : '발행 (Publish)'}
          </button>
          <button type="button" className="btn-ghost kn-btn-compact" onClick=${onClose}>닫기</button>
        </div>
      </div>

      ${saveError && html`<div className="kn-notice kn-notice--err" role="alert" data-testid="artifact-draft-save-error">${saveError}</div>`}
      ${awaitingView && html`
        <div className="kn-notice kn-notice--warn" role="status" data-testid="draft-awaiting-saved-view">
          초안 r${awaitingView.receipt.rev}에 저장했습니다. 본문을 확인할 때까지 입력을 보관합니다.
          <button type="button" className="btn-ghost" data-testid="draft-read-saved" onClick=${() => void syncFromServer()}>
            저장된 본문 다시 읽기
          </button>
        </div>
      `}
      ${syncError && html`
        <div className="kn-notice kn-notice--err" role="alert" data-testid="draft-sync-error">
          변경 내역을 확인하지 못했습니다. ${syncError}
          <button type="button" className="btn-ghost" data-testid="draft-sync-retry" onClick=${() => void syncFromServer()}>다시 읽기</button>
        </div>
      `}

      ${exportNotice && html`
        <div
          className=${`kn-notice ${exportNotice.kind === 'error' ? 'kn-notice--err' : 'kn-notice--warn'} kn-draft-export-notice`}
          data-testid="artifact-draft-export-notice"
          data-export-error-kind=${exportNotice.kind}
        >
          <div className="kn-draft-export-notice-body">
            <span role=${exportNotice.kind === 'error' ? 'alert' : 'status'}>${exportNotice.message}</span>
            ${exportNotice.kind === 'image_missing' && html`
              <div className="kn-draft-export-cmd-row">
                <code className="kn-draft-export-cmd" data-testid="draft-export-setup-command">${exportNotice.setupCommand}</code>
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  data-testid="draft-export-copy-setup-cmd"
                  onClick=${() => {
                    void copyToClipboard(exportNotice.setupCommand).then((copied) => {
                      if (!mountedRef.current) return
                      if (copied) {
                        setCopiedSetupCmd(true)
                        pushShellToast('설치 명령을 복사했습니다.', 'success')
                      } else {
                        pushShellToast(tCommon('clipboardUnsupported'), 'warning')
                      }
                    })
                  }}
                >
                  ${copiedSetupCmd ? '복사됨' : '명령 복사'}
                </button>
              </div>
            `}
          </div>
          <button
            type="button"
            className="btn-ghost kn-btn-compact"
            aria-label="내보내기 안내 닫기"
            onClick=${() => setExportNotice(null)}
          >
            닫기
          </button>
        </div>
      `}

      ${draftExports.length > 0 && html`
        <section
          className="kn-draft-exports-bar"
          role="region"
          aria-label="내보낸 파일 기록"
          data-testid="draft-exports-bar"
        >
          <span className="kn-field-label">내보낸 파일 (${draftExports.length})</span>
          <div className="kn-draft-exports-list" role="list">
            ${draftExports.map((receipt, idx) => html`
              <div
                key=${`${receipt.attachment}-${receipt.format}-${receipt.draft_revision}-${idx}`}
                className="kn-draft-export-item"
                role="listitem"
                data-testid=${`draft-export-receipt-${receipt.format}-${idx}`}
              >
                <span className="kn-badge kn-badge--ok">${DOCUMENT_FORMAT_LABELS[receipt.format]}</span>
                <span className="mono tnum">r${receipt.draft_revision}</span>
                <span className="kn-draft-export-meta">${receipt.actor} · ${formatRelativeTime(receipt.at)}</span>
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  disabled=${downloadingExportId === receipt.attachment}
                  data-testid=${`draft-export-download-${receipt.format}-${idx}`}
                  onClick=${() => void handleDownloadExportReceipt(receipt)}
                >
                  ${downloadingExportId === receipt.attachment ? '받는 중…' : '다운로드'}
                </button>
              </div>
            `)}
          </div>
        </section>
      `}

      ${publishNotice && html`
        <div
          className=${`kn-notice ${publishNotice.kind === 'error' ? 'kn-notice--err' : 'kn-notice--warn'} kn-section-head`}
          data-testid="artifact-draft-publish-notice"
        >
          <span role="alert">${publishNotice.message}</span>
          ${publishNotice.kind === 'base_uncertain' && html`
            <button
              type="button"
              className="btn-primary kn-btn-compact"
              data-testid="artifact-draft-publish-retry"
              disabled=${publishing || hasDirty || saving || mediaUpload.uploading}
              onClick=${() => void handlePublish(publishNotice.recovery)}
            >
              발행 r${publishNotice.recovery.recover_publication} 기록 복구
            </button>
          `}
        </div>
      `}

      <${UploadQueuePanel}
        items=${mediaUpload.uploadQueue}
        uploading=${mediaUpload.uploading}
        onCancel=${mediaUpload.cancelUpload}
        onRetryFailed=${() => void mediaUpload.retryFailedUploads()}
        onClear=${mediaUpload.clearUploadQueue}
      />

      ${orphanedDirtyBlocks.length > 0 && html`
        <section className="kn-draft-conflict" role="region" aria-label="원격에서 삭제된 미저장 블록" data-testid="orphaned-dirty-blocks">
          <div className="kn-section-head">
            <strong>원격에서 삭제된 블록에 미저장 편집 ${orphanedDirtyBlocks.length}건이 남아 있습니다</strong>
          </div>
          ${orphanedDirtyBlocks.map((item) => html`
            <div key=${item.id} className="kn-draft-conflict-card" data-testid=${`orphaned-dirty-block-${item.id}`}>
              <div className="kn-row-meta">
                <span className="mono">${item.id}</span>
                <span className="kn-badge kn-badge--warn">원격 삭제됨</span>
              </div>
              <pre className="kn-diff-pre" tabIndex=${0} aria-label="원격 삭제된 미저장 본문" data-testid=${`orphaned-dirty-text-${item.id}`}>${item.text}</pre>
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  data-testid=${`orphaned-copy-btn-${item.id}`}
                  onClick=${() => {
                    void copyToClipboard(item.text).then((ok) => {
                      pushShellToast(ok ? '미저장 본문을 복사했습니다.' : tCommon('clipboardUnsupported'), ok ? 'success' : 'warning')
                    })
                  }}
                >
                  본문 복사
                </button>
                <button
                  type="button"
                  className="btn-primary kn-btn-compact"
                  disabled=${saving}
                  data-testid=${`orphaned-reinsert-btn-${item.id}`}
                  onClick=${() => void reinsertOrphanedDirtyBlock(item.id, item.text, item.originalBody)}
                >
                  끝에 새 블록으로 다시 넣기
                </button>
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  disabled=${saving}
                  data-testid=${`orphaned-discard-btn-${item.id}`}
                  onClick=${() => discardOrphanedDirtyBlock(item.id)}
                >
                  편집 버리기
                </button>
              </div>
            </div>
          `)}
        </section>
      `}

      ${conflictState && html`
        <section className="kn-draft-conflict" role="region" aria-label="3-Way 충돌 병합 해결기" data-testid="edit-conflict">
          <div className="kn-section-head">
            <div>
              <strong>충돌 해결 필요 (서버 rev ${conflictState.currentRev})</strong>
              ${conflictState.mergedBlocks.length > 0 && html`
                <span className="kn-badge kn-badge--ok" data-testid="conflict-merged-count">
                  자동 병합 유지: ${conflictState.mergedBlocks.length}개 블록
                </span>
              `}
            </div>
            <div className="kn-actions">
              <button
                type="button"
                className="btn-primary kn-btn-compact"
                data-testid="conflict-resolve-retry-btn"
                disabled=${saving}
                onClick=${() => void applyConflictResolution()}
              >
                선택 반영 후 재전송
              </button>
              <button type="button" className="btn-ghost kn-btn-compact" onClick=${() => setConflictState(null)}>취소</button>
            </div>
          </div>

          ${conflictState.conflicts.map((conflict) => {
            const currentDirty = dirtyTextByBlock[conflict.block]
            const baseDirty = conflictState.baseDirtyTextByBlock[conflict.block]
            const hasManualEdit =
              conflict.reason.kind === 'overlap'
              && currentDirty !== undefined
              && baseDirty !== undefined
              && currentDirty.text !== baseDirty
            return html`
            <div key=${conflict.block} className="kn-draft-conflict-card" data-testid=${`conflict-block-${conflict.block}`}>
              <div className="kn-row-meta">
                <span className="mono">${conflict.block}</span>
                <span className="kn-badge kn-badge--err">${conflict.reason.kind}</span>
              </div>
              ${hasManualEdit && html`
                <div className="kn-notice kn-notice--info" role="status" data-testid=${`conflict-manual-edit-notice-${conflict.block}`}>
                  직접 편집한 본문이 감지되었습니다 — 재전송 시 직접 편집한 본문이 저장됩니다. 3-Way 선택을 누르면 해당 선택으로 전환됩니다.
                </div>
              `}
              ${conflict.reason.kind === 'overlap'
                ? conflict.reason.hunks.map((hunk, hIdx) => {
                    if (hunk.kind === 'same') {
                      return html`<pre key=${hIdx} className="kn-diff-hunk kn-diff-hunk--same">${hunk.lines.join('\n')}</pre>`
                    }
                    const currentChoice = conflictState.choicesByBlock[conflict.block]?.[hIdx] ?? 'ours'
                    const overlapHunks = conflict.reason.kind === 'overlap' ? conflict.reason.hunks : []
                    const setChoice = (choice: HunkChoice) => {
                      const nextBlockChoices: Readonly<Record<number, HunkChoice>> = {
                        ...(conflictState.choicesByBlock[conflict.block] ?? {}),
                        [hIdx]: choice,
                      }
                      const resolvedText = resolveDiff3Hunks(overlapHunks, nextBlockChoices)
                      setConflictState((prev) => {
                        if (!prev) return prev
                        return {
                          ...prev,
                          choicesByBlock: {
                            ...prev.choicesByBlock,
                            [conflict.block]: nextBlockChoices,
                          },
                          baseDirtyTextByBlock: {
                            ...prev.baseDirtyTextByBlock,
                            [conflict.block]: resolvedText,
                          },
                        }
                      })
                      setDirtyTextByBlock((prev) => {
                        const existing = prev[conflict.block]
                        const updated = {
                          ...prev,
                          [conflict.block]: {
                            ...existing,
                            text: resolvedText,
                            baseRev: existing?.baseRev ?? conflictState.currentRev,
                          },
                        }
                        return updated
                      })
                    }
                    return html`
                      <div key=${hIdx} className="kn-diff-hunk kn-diff-hunk--changed" data-testid=${`conflict-hunk-${hIdx}`}>
                        <div className="kn-chips" role="group" aria-label="충돌 선택">
                          <button type="button" className="btn-ghost btn-sm" aria-pressed=${currentChoice === 'ours'} data-testid=${`hunk-${hIdx}-ours`} onClick=${() => setChoice('ours')}>내 변경</button>
                          <button type="button" className="btn-ghost btn-sm" aria-pressed=${currentChoice === 'theirs'} data-testid=${`hunk-${hIdx}-theirs`} onClick=${() => setChoice('theirs')}>상대 변경</button>
                          <button type="button" className="btn-ghost btn-sm" aria-pressed=${currentChoice === 'both'} data-testid=${`hunk-${hIdx}-both`} onClick=${() => setChoice('both')}>둘 다</button>
                          <button type="button" className="btn-ghost btn-sm" aria-pressed=${currentChoice === 'base'} data-testid=${`hunk-${hIdx}-base`} onClick=${() => setChoice('base')}>원본</button>
                        </div>
                        <div className="kn-diff-3way-grid">
                          <div className="kn-diff-col">
                            <span className="kn-field-label">내 변경 (Ours)</span>
                            <pre className="kn-diff-pre" tabIndex=${0} aria-label="내 변경 본문">${hunk.ours.join('\n')}</pre>
                          </div>
                          <div className="kn-diff-col">
                            <span className="kn-field-label">상대 변경 (Theirs)</span>
                            <pre className="kn-diff-pre" tabIndex=${0} aria-label="상대 변경 본문">${hunk.theirs.join('\n')}</pre>
                          </div>
                        </div>
                      </div>
                    `
                  })
                : conflictState.originalOps.some((o) => o.id === conflict.block && o.op === 'move')
                  ? html`<p className="kn-subcopy">이동 충돌(${conflict.reason.kind}) — 재전송 시 위치 이동만 다시 시도하며, 미저장 본문은 원래 리비전 기준으로 유지되어 일반 저장 시 3-Way 병합됩니다.</p>`
                  : html`<p className="kn-subcopy">구조/상태 충돌(${conflict.reason.kind}) — 최신 초안 내용을 확인한 뒤 다시 저장하세요.</p>`}
            </div>
          `
          })}
        </section>
      `}

      <div className="kn-draft-layout">
        <div ...${editorTabs.panel} className=${viewMode === 'split' ? 'kn-editor-workspace kn-editor-workspace--split' : 'kn-editor-workspace'}>
          ${viewMode !== 'preview' && html`
            <div className="kn-draft-blocks" role="list" aria-label="초안 블록 목록" data-testid="draft-blocks-list">
              ${draft.blocks.map((block) => {
                const serverText = renderDraftBlockToMarkdown(block.body)
                const anchorSource = renderDraftBlockAnchorSource(block.body)
                const value = dirtyTextByBlock[block.id]?.text ?? serverText
                const isDirty = dirtyTextByBlock[block.id] !== undefined
                // A text that was cleared here and not saved is still on the server.
                const isEmpty = block.body.kind === 'divider' || (value.trim() === '' && serverText.trim() === '')
                const hasRemoteBanner = remoteChangedDirtyIds.includes(block.id)
                const isNested = block.parent !== null
                return html`
                  <div
                    key=${block.id}
                    role="listitem"
                    className=${`kn-draft-block${isNested ? ' kn-draft-block--nested' : ''}${isDirty ? ' kn-draft-block--dirty' : ''}`}
                    data-testid=${`draft-block-${block.id}`}
                  >
                    <div className="kn-draft-block-head">
                      <div className="kn-row-meta">
                        <span className="kn-badge">${blockKindLabel(block.body)}</span>
                        <${KeeperBadge} id=${block.edited_by} />
                        <span className="mono tnum">r${block.rev}</span>
                        <span>${formatRelativeTime(block.edited_at)}</span>
                      </div>
                      <div className="kn-actions">
                        <button type="button" className="btn-ghost kn-btn-compact" aria-label="위로 이동" onClick=${() => void moveBlock(block, 'up')}>↑</button>
                        <button type="button" className="btn-ghost kn-btn-compact" aria-label="아래로 이동" onClick=${() => void moveBlock(block, 'down')}>↓</button>
                        <button
                          type="button"
                          className="btn-ghost kn-btn-compact"
                          data-testid=${`block-comment-btn-${block.id}`}
                          onClick=${() => {
                            setCommentTargetBlockId(block.id)
                            setCommentQuote(anchorSource.slice(0, Math.min(24, anchorSource.length)))
                          }}
                        >
                          💬 댓글
                        </button>
                        <button
                          type="button"
                          className="btn-ghost kn-btn-compact"
                          data-testid=${`block-insert-after-${block.id}`}
                          onClick=${() => setSlashAfterBlockId((prev) => (prev === block.id ? null : block.id))}
                        >
                          + 블록
                        </button>
                        <${ConfirmButton}
                          label="블록 삭제"
                          question=${isEmpty ? null : '지우면 되돌릴 수 없습니다.'}
                          className="btn-ghost kn-btn-compact"
                          onConfirm=${() => void deleteBlock(block.id)}
                        >삭제<//>
                      </div>
                    </div>

                    ${hasRemoteBanner && html`
                      <div className="kn-notice kn-notice--warn" role="status" data-testid=${`remote-edit-banner-${block.id}`}>
                        다른 쪽이 이 블록을 고쳤습니다 — 내 편집은 그대로 유지됩니다. 저장하면 3-Way 병합이 실행됩니다.
                      </div>
                    `}

                    ${block.body.kind === 'divider'
                      ? html`<hr className="kn-draft-hr" />`
                      : html`
                          <textarea
                            className="kn-textarea kn-draft-block-input"
                            value=${value}
                            data-testid=${`draft-block-input-${block.id}`}
                            aria-label=${`${blockKindLabel(block.body)} 블록 편집`}
                            onInput=${(e: SyntheticEvent) => {
                              const next = (e.target as HTMLTextAreaElement).value
                              setDirtyTextByBlock((prev) => {
                                const updated = {
                                  ...prev,
                                  [block.id]: {
                                    text: next,
                                    baseRev: prev[block.id]?.baseRev ?? draft.rev,
                                    originalBody: prev[block.id]?.originalBody ?? block.body,
                                  },
                                }
                                return updated
                              })
                            }}
                          />
                        `}

                    ${slashAfterBlockId === block.id && html`
                      <${SlashCommandMenu}
                        query=""
                        activeIndex=${0}
                        onSelect=${(cmd: SlashCommandOption) => void insertBlockAfter(block, cmd.blockBody)}
                        onClose=${() => setSlashAfterBlockId(null)}
                      />
                    `}
                  </div>
                `
              })}

              <div className="kn-draft-add-root">
                <button
                  type="button"
                  className="btn-ghost kn-btn-compact"
                  data-testid="draft-add-block-end"
                  onClick=${() => {
                    const lastTop = [...draft.blocks].reverse().find((b) => b.parent === null) ?? null
                    void insertBlockAfter(lastTop, { kind: 'paragraph', text: '새 문단' })
                  }}
                >
                  + 끝에 문단 추가
                </button>
              </div>
            </div>
          `}

          ${viewMode !== 'write' && html`
            <article className="kn-md-panel kn-editor-preview-pane" data-testid="artifact-draft-preview" aria-label="초안 미리보기">
              <div className="kn-editor-preview-head">
                <span>미리보기</span>
                <span className="mono">${draft.blocks.length}개 블록</span>
              </div>
              <${MarkdownContent} text=${renderedPreviewMarkdown} document onNavigate=${onNavigate} />
            </article>
          `}
        </div>

        <aside className="kn-draft-comments" aria-label="댓글 및 수정 제안" data-testid="draft-comment-rail">
          <div className="kn-section-head">
            <h3 className="kn-section-title">댓글 · 제안 (${draft.threads.length})</h3>
            <div className="kn-chips" role="group" aria-label="댓글 필터">
              <button type="button" className="btn-ghost btn-sm" aria-pressed=${commentFilter === 'open'} onClick=${() => setCommentFilter('open')}>열림</button>
              <button type="button" className="btn-ghost btn-sm" aria-pressed=${commentFilter === 'all'} onClick=${() => setCommentFilter('all')}>전체</button>
            </div>
          </div>

          ${lastMentionDeliveries.length > 0 && html`
            <div className="kn-notice kn-notice--info" role="status" data-testid="mention-delivery-receipts">
              ${lastMentionDeliveries.map((m) => {
                const badge = mentionDeliveryBadge(m.delivery)
                return html`
                  <span key=${m.request_id} className="kn-mention-receipt">
                    <${KeeperBadge} id=${m.keeper} />
                    <span className=${`kn-badge ${badge.cls}`}>${badge.label}</span>
                  </span>
                `
              })}
            </div>
          `}

          ${commentTargetBlockId && html`
            <div className="kn-draft-comment-form" data-testid="new-comment-form">
              <span className="kn-field-label">새 댓글 · 수정 제안 (블록 ${commentTargetBlockId.slice(0, 8)})</span>
              <input
                type="text"
                className="kn-input"
                aria-label="인용할 원문"
                placeholder="인용할 원문 (quote)"
                value=${commentQuote}
                data-testid="new-comment-quote"
                onInput=${(e: SyntheticEvent) => setCommentQuote((e.target as HTMLInputElement).value)}
              />
              <textarea
                className="kn-textarea"
                aria-label="댓글 내용"
                placeholder="댓글 내용 (@keeper 이름으로 호출 가능)"
                value=${commentBody}
                data-testid="new-comment-body"
                onInput=${(e: SyntheticEvent) => setCommentBody((e.target as HTMLTextAreaElement).value)}
              />
              <input
                type="text"
                className="kn-input"
                aria-label="대체 텍스트 제안"
                placeholder="선택: 대체 텍스트 제안 (proposal)"
                value=${commentProposal}
                data-testid="new-comment-proposal"
                onInput=${(e: SyntheticEvent) => setCommentProposal((e.target as HTMLInputElement).value)}
              />
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-primary kn-btn-compact"
                  disabled=${discussing || !commentQuote.trim() || !commentBody.trim()}
                  data-testid="new-comment-submit"
                  onClick=${() => void submitNewComment()}
                >
                  등록
                </button>
                <button type="button" className="btn-ghost kn-btn-compact" onClick=${() => setCommentTargetBlockId(null)}>취소</button>
              </div>
            </div>
          `}

          <div className="kn-draft-thread-list" role="list">
            ${visibleThreads.length === 0
              ? html`<span className="dtable-absent">표시할 댓글 스레드가 없습니다.</span>`
              : visibleThreads.map((thread) => {
                  const anchorBadge = anchorStateBadge(thread)
                  const replyText = replyDraftByThread[thread.id] ?? ''
                  return html`
                    <div key=${thread.id} className="kn-draft-thread" role="listitem" data-testid=${`draft-thread-${thread.id}`}>
                      <div className="kn-row-meta">
                        <${KeeperBadge} id=${thread.author} />
                        <span className=${`kn-badge ${anchorBadge.cls}`} data-testid=${`thread-anchor-${thread.id}`}>
                          ${anchorBadge.label}
                        </span>
                        <span className="kn-badge">${thread.status === 'resolved' ? '해결됨' : '열림'}</span>
                      </div>
                      <blockquote className="kn-draft-quote">"${thread.anchor.quote}"</blockquote>
                      <p className="kn-draft-comment-text">${thread.body_text}</p>

                      ${thread.mentions.length > 0 && html`
                        <div className="kn-row-meta" data-testid=${`thread-mentions-${thread.id}`}>
                          ${thread.mentions.map((m) => {
                            const badge = mentionDeliveryBadge(m.delivery)
                            return html`
                              <span key=${m.request_id} className="kn-mention-receipt">
                                <${KeeperBadge} id=${m.keeper} />
                                <span className=${`kn-badge ${badge.cls}`}>${badge.label}</span>
                              </span>
                            `
                          })}
                        </div>
                      `}

                      ${thread.proposal !== null && html`
                        <div className="kn-draft-proposal">
                          <span className="kn-field-label">제안 (${thread.proposal_status})</span>
                          <pre className="kn-diff-pre" tabIndex=${0} aria-label="제안 본문">${thread.proposal}</pre>
                          ${thread.proposal_status === 'pending' && html`
                            <div className="kn-actions">
                              <button
                                type="button"
                                className="btn-primary kn-btn-compact"
                                disabled=${discussing || !anchorBadge.canAccept}
                                title=${anchorBadge.canAccept ? '제안을 본문에 적용' : '앵커가 고정(anchored)된 상태에서만 적용할 수 있습니다'}
                                data-testid=${`thread-accept-${thread.id}`}
                                onClick=${() => void runDiscussion({ kind: 'accept', thread_id: thread.id })}
                              >
                                제안 적용
                              </button>
                              <button
                                type="button"
                                className="btn-ghost kn-btn-compact"
                                disabled=${discussing}
                                onClick=${() => void runDiscussion({ kind: 'reject', thread_id: thread.id })}
                              >
                                거절
                              </button>
                            </div>
                          `}
                        </div>
                      `}

                      ${thread.replies.map((r) => html`
                        <div key=${r.id} className="kn-draft-reply">
                          <div className="kn-row-meta">
                            <${KeeperBadge} id=${r.actor} />
                            <span>${formatRelativeTime(r.at)}</span>
                          </div>
                          <p className="kn-draft-comment-text">${r.body_text}</p>
                        </div>
                      `)}

                      <div className="kn-actions">
                        <input
                          type="text"
                          className="kn-input"
                          aria-label="답글 입력"
                          placeholder="답글 입력 (@keeper 가능)…"
                          data-testid=${`thread-reply-input-${thread.id}`}
                          value=${replyText}
                          onInput=${(e: SyntheticEvent) => {
                            const next = (e.target as HTMLInputElement).value
                            setReplyDraftByThread((prev) => ({ ...prev, [thread.id]: next }))
                          }}
                        />
                        <button
                          type="button"
                          className="btn-ghost kn-btn-compact"
                          data-testid=${`thread-reply-submit-${thread.id}`}
                          disabled=${discussing || !replyText.trim()}
                          onClick=${async () => {
                            const submittedReply = replyText
                            const ok = await runDiscussion({
                              kind: 'reply',
                              thread_id: thread.id,
                              body: submittedReply.trim(),
                            })
                            if (!ok || !mountedRef.current) return
                            setReplyDraftByThread((prev) => {
                              if ((prev[thread.id] ?? '') !== submittedReply) return prev
                              return { ...prev, [thread.id]: '' }
                            })
                          }}
                        >
                          답글
                        </button>
                        ${thread.status === 'open'
                          ? html`
                              <button
                                type="button"
                                className="btn-ghost kn-btn-compact"
                                disabled=${discussing}
                                onClick=${() => void runDiscussion({ kind: 'resolve', thread_id: thread.id })}
                              >
                                해결
                              </button>
                            `
                          : html`
                              <button
                                type="button"
                                className="btn-ghost kn-btn-compact"
                                disabled=${discussing}
                                onClick=${() => void runDiscussion({ kind: 'reopen', thread_id: thread.id })}
                              >
                                다시 열기
                              </button>
                            `}
                      </div>
                    </div>
                  `
                })}
          </div>
        </aside>
      </div>
    </div>
  `
}
