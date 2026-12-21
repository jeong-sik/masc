/**
 * `3 Knowledge > Board` Tab (`board-tab.ts`)
 *
 * - `MasterDetail` + `VirtualList` (zero eager 200-post DOM explosion).
 * - Signal-only default filter ON (matching TUI `#6`), toggleable to All.
 * - Workspace members read the feed (`Query.boardPosts`), hearths
 *   (`Query.boardHearths`), sub-boards (`Query.boardSubBoards`), and post
 *   detail / comment pagination (`Query.boardPost`) via GraphQL/Relay.
 * - Sub-boards & Hearths filter (`Query.boardHearths`, `Query.boardSubBoards`).
 * - Succession Chain folding (closed posts with `successor_id` fold into head thread).
 * - Zero-count emoji reactions collapsed behind a single `[+☺]` trigger (`#29` V2!).
 * - Member CRUD (Admin + Worker): create post, reply/comment, upvote/downvote, react.
 * - Admin moderation: pin, delete.
 */

import { html } from '../../lib/html'
import { useEagerState } from '../../lib/eager-state'
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
  type FocusEvent as ReactFocusEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import {
  AttachmentComposer,
  AttachmentGallery,
  hasFailedAttachments,
  hasUploadingAttachments,
  readyAttachmentsOf,
  revokeComposerPreviews,
  type ComposerAttachmentItem,
} from '../../components/attachments'
import { BoardTypedMediaList } from '../../components/attachments/board-typed-media'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import {
  authSession,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  canWriteWorkspaceContent,
  currentSessionEpoch,
  isEpochCurrent,
  type AuthSession,
} from '../../core/auth'
import {
  extractObserverTopics,
  markViewSynced,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import {
  dedupeAttachments,
  inferAttachmentKind,
  type AttachmentKind,
  type AttachmentOrigin,
  type AttachmentRef,
} from '../../api/attachments'
import { boardTypedMedia, normalizeBoardAttachments, type BoardTypedMedia } from '../../api/board'
import { graphql } from 'relay-runtime'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { apiMutate, type ApiError } from '../../core/transport'
import type { BoardTabHearthsQuery } from '../../__generated__/BoardTabHearthsQuery.graphql'
import type { BoardTabPostQuery } from '../../__generated__/BoardTabPostQuery.graphql'
import type {
  BoardAttachmentMediaKind,
  BoardAttachmentOrigin,
  BoardPostKind,
  BoardSortOrder,
  BoardTabPostsQuery,
  BoardVisibility,
  BoardVoteDirection,
} from '../../__generated__/BoardTabPostsQuery.graphql'
import type {
  BoardSubBoardAccess,
  BoardTabSubBoardsQuery,
} from '../../__generated__/BoardTabSubBoardsQuery.graphql'
import { formatRelativeTime } from '../../lib/format-time'
import { extractAttachmentIdFromPath, isWorkspaceMediaPath } from '../../lib/keeper-media'
import { err, ok } from '../../lib/result'
import { KeeperBadge } from '../../components/keeper-badge'
import { MasterDetail } from '../../components/primitives/master-detail'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { VirtualList, type VirtualListHandle } from '../../components/primitives/virtual-list'
import { isMobileViewport, isPhoneOnItsSide, pushShellToast } from '../../shell/shell-state'
import { createButtonFace, refreshIcon } from '../../components/common/list-head-buttons'
import {
  asFiniteNumber,
  asNonEmptyString,
  asSafeInt,
  asString,
  asStringArray,
  foldSuccessionChains,
  isRecord,
  partitionReactions,
  type BoardAudience,
  type BoardCommentItem,
  type BoardCommentPageInfo,
  type BoardHearthItem,
  type BoardPostCloseState,
  type BoardPostItem,
  type BoardReactionSummary,
  type FoldedBoardEntry,
  type SubBoardItem,
  type WorkspaceViewProps,
} from './types'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { scrollVlistIndexIntoView } from '../../lib/vlist-scroll'

const KBD_INTERACTIVE_ENTER_SELECTOR =
  'button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'
const KBD_NAV_CONTAINER_SELECTOR =
  '[role="tablist"], [role="menu"], [role="listbox"], [role="radiogroup"], [role="dialog"], dialog[open], [aria-modal="true"]'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'home' | 'end' | 'enter' | null {
  if (event.defaultPrevented || isImeComposing(event)) return null
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return null
  if (isEditableTarget(event.target)) return null
  if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"], dialog[open]')) {
    return null
  }
  if (event.target instanceof Element && event.target.closest(KBD_NAV_CONTAINER_SELECTOR)) return null
  const inVlist = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
  if (event.code === 'KeyJ' || event.key === 'j' || (!inVlist && event.key === 'ArrowDown')) return 1
  if (event.code === 'KeyK' || event.key === 'k' || (!inVlist && event.key === 'ArrowUp')) return -1
  if (!inVlist && event.key === 'Home') return 'home'
  if (!inVlist && event.key === 'End') return 'end'
  if (event.key === 'Enter') {
    if (event.target instanceof Element && event.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return null
    return 'enter'
  }
  return null
}

interface BoardBundle {
  readonly posts: readonly BoardPostItem[]
  readonly hearths: readonly BoardHearthItem[]
  readonly subBoards: readonly SubBoardItem[]
  readonly hasMore: boolean
  readonly filteredOutCount: number
  readonly signalScanTruncated: boolean
  readonly filterError: string | null
}

interface BoardDetailData {
  readonly post: BoardPostItem
  readonly comments: readonly BoardCommentItem[]
  readonly commentPage: BoardCommentPageInfo | null
  readonly focusedComment: BoardCommentItem | null
  readonly focusContext: readonly BoardCommentItem[]
}

function postedCommentId(ack: unknown, postId: string): string | null {
  if (!isRecord(ack) || ack.ok !== true || typeof ack.message !== 'string') return null
  try {
    const comment: unknown = JSON.parse(ack.message)
    return isRecord(comment) && comment.post_id === postId ? asNonEmptyString(comment.id) : null
  } catch {
    return null
  }
}

function firstLineTitleFallback(body: string): string {
  const nl = body.indexOf('\n')
  const firstLine = (nl === -1 ? body : body.slice(0, nl)).trim()
  return firstLine.length > 0 ? firstLine.slice(0, 80) : '제목 없음'
}

// Only the open post says where it came from. Nearly every post comes from a
// Keeper turn, so a badge on every row said again what the author's Keeper
// badge already says, and the row's single line cut the author's name to fit it.
function renderPostOrigin(post: BoardPostItem) {
  if (post.originatingTurn) {
    return html`<span className="kn-badge kn-badge--info" title=${post.originatingTurn}>Keeper 턴</span>`
  }
  return post.keeperAuthored ? html`<span className="kn-badge kn-badge--info">Keeper 작성</span>` : null
}

function renderAudienceBadges(audience: BoardAudience | null | undefined, compact = false) {
  if (!audience) return null
  if (audience.kind === 'targets' && audience.targets.length > 0) {
    if (compact && audience.targets.length > 1) {
      return html`
        <span
          className="kn-badge kn-badge--info"
          title=${audience.targets.map((t) => `@${t}`).join(', ')}
        >
          @${audience.targets[0]} +${audience.targets.length - 1}
        </span>
      `
    }
    return html`
      ${audience.targets.map((target) => html`
        <span key=${target} className="kn-badge kn-badge--info">@${target}</span>
      `)}
    `
  }
  if (audience.kind === 'broadcast') {
    return html`<span className="kn-badge kn-badge--info">@broadcast</span>`
  }
  return null
}

function ReactionBar(props: {
  readonly reactions: readonly BoardReactionSummary[]
  readonly supportedEmojis: readonly string[]
  readonly onToggle: (emoji: string) => void
  readonly disabled?: boolean
  /** A read-only view shows the counts and offers no way to add one. */
  readonly readOnly?: boolean
}) {
  const [pickerOpen, setPickerOpen] = useState(false)
  const wrapRef = useRef<HTMLDivElement>(null)
  const { active, collapsedZero } = useMemo(
    () => partitionReactions(props.reactions, props.supportedEmojis),
    [props.reactions, props.supportedEmojis],
  )
  const canAdd = !props.readOnly && collapsedZero.length > 0

  useEffect(() => {
    if (!pickerOpen) return
    const onOutside = (event: MouseEvent) => {
      if (wrapRef.current && !wrapRef.current.contains(event.target as Node)) {
        setPickerOpen(false)
      }
    }
    const onKey = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (event.key === 'Escape') {
        if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]')) {
          return
        }
        event.preventDefault()
        event.stopPropagation()
        setPickerOpen(false)
        const trigger = wrapRef.current?.querySelector<HTMLButtonElement>('button[aria-label="반응 추가"]')
        trigger?.focus()
      }
    }
    document.addEventListener('mousedown', onOutside)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onOutside)
      document.removeEventListener('keydown', onKey)
    }
  }, [pickerOpen])

  return html`
    <div ref=${wrapRef} className="kn-reactions">
      ${active.map((r) => html`
        <button
          key=${r.emoji}
          type="button"
          className="btn-ghost btn-sm"
          aria-pressed=${r.reacted}
          disabled=${props.disabled}
          onClick=${() => props.onToggle(r.emoji)}
        >
          <span>${r.emoji}</span>
          <span className="tnum">${r.count}</span>
        </button>
      `)}
      ${canAdd && html`
        <button
          type="button"
          className="btn-ghost btn-sm"
          aria-expanded=${pickerOpen}
          aria-label="반응 추가"
          disabled=${props.disabled}
          onClick=${() => setPickerOpen((v) => !v)}
        >
          +☺
        </button>
      `}
      ${pickerOpen && canAdd && html`
        <div className="kn-react-picker" role="group" aria-label="이모지 선택">
          ${collapsedZero.map((emoji) => html`
            <button
              key=${emoji}
              type="button"
              className="btn-ghost btn-sm"
              disabled=${props.disabled}
              onClick=${() => {
                setPickerOpen(false)
                props.onToggle(emoji)
              }}
            >
              ${emoji}
            </button>
          `)}
        </div>
      `}
    </div>
  `
}

const boardTabHearthsQuery = graphql`
  query BoardTabHearthsQuery {
    boardHearths {
      name
      count
    }
  }
`

const boardTabPostsQuery = graphql`
  query BoardTabPostsQuery(
    $sortBy: BoardSortOrder
    $limit: Int
    $signalOnly: Boolean
    $excludeSystem: Boolean
    $hearth: String
  ) {
    boardPosts(
      sortBy: $sortBy
      limit: $limit
      signalOnly: $signalOnly
      excludeSystem: $excludeSystem
      hearth: $hearth
    ) {
      hasMore
      filteredOutCount
      signalScanTruncated
      posts {
        postId
        author
        title
        body
        origin {
          turnRef
          source
        }
        hearth
        postKind
        visibility
        audience {
          __typename
          ... on BoardAudienceTargets {
            targets
          }
          ... on BoardAudienceBroadcast {
            broadcast
          }
          ... on BoardAudienceThreadParticipants {
            threadParticipants
          }
          ... on BoardAudienceDiscoverable {
            discoverable
          }
        }
        pinned
        votes
        currentVote
        replyCount
        createdAtIso
        updatedAtIso
        reactions {
          emoji
          count
          reacted
        }
        supportedReactionEmojis
        attachments {
          attachmentId
          sha256
          url
          mimeType
          kind
          bytes
          width
          height
          filename
          origin
          createdAtUnix
          retention
        }
        metaJson
        closed {
          closedBy
          closedAtIso
          successorId
          summary
        }
        isSignal
      }
    }
  }
`

const boardTabSubBoardsQuery = graphql`
  query BoardTabSubBoardsQuery {
    boardSubBoards {
      __typename
      ... on BoardSubBoardsReady {
        subBoards {
          subBoardId
          slug
          name
          description
          access
          postCount
        }
      }
      ... on BoardSubBoardsUnavailable {
        detail
      }
    }
  }
`

const boardTabPostQuery = graphql`
  query BoardTabPostQuery(
    $id: String!
    $commentLimit: Int
    $commentOffset: Int
    $commentFocus: String
    $includeContext: Boolean!
  ) {
    boardPost(
      id: $id
      commentLimit: $commentLimit
      commentOffset: $commentOffset
      commentFocus: $commentFocus
    ) {
      __typename
      ... on BoardPostFound {
        post {
          postId
          author
          title
          body
          origin {
            turnRef
            source
          }
          hearth
          postKind
          visibility
          audience {
            __typename
            ... on BoardAudienceTargets {
              targets
            }
            ... on BoardAudienceBroadcast {
              broadcast
            }
            ... on BoardAudienceThreadParticipants {
              threadParticipants
            }
            ... on BoardAudienceDiscoverable {
              discoverable
            }
          }
          pinned
          votes
          currentVote
          replyCount
          createdAtIso
          updatedAtIso
          reactions {
            emoji
            count
            reacted
          }
          supportedReactionEmojis
          attachments {
            attachmentId
            sha256
            url
            mimeType
            kind
            bytes
            width
            height
            filename
            origin
            createdAtUnix
            retention
          }
          metaJson
          closed {
            closedBy
            closedAtIso
            successorId
            summary
          }
          isSignal
        }
        comments {
          commentId
          postId
          parentId
          author
          content
          createdAtIso
          votes
          currentVote
          reactions {
            emoji
            count
            reacted
          }
          attachments {
            attachmentId
            sha256
            url
            mimeType
            kind
            bytes
            width
            height
            filename
            origin
            createdAtUnix
            retention
          }
          audience {
            __typename
            ... on BoardAudienceTargets {
              targets
            }
            ... on BoardAudienceBroadcast {
              broadcast
            }
            ... on BoardAudienceThreadParticipants {
              threadParticipants
            }
            ... on BoardAudienceDiscoverable {
              discoverable
            }
          }
        }
        commentPage {
          offset
          returned
          total
          nextOffset
        }
        commentContext @include(if: $includeContext) {
          comment {
            commentId
            postId
            parentId
            author
            content
            createdAtIso
            votes
            currentVote
            reactions {
              emoji
              count
              reacted
            }
            attachments {
              attachmentId
              sha256
              url
              mimeType
              kind
              bytes
              width
              height
              filename
              origin
              createdAtUnix
              retention
            }
            audience {
              __typename
              ... on BoardAudienceTargets {
                targets
              }
              ... on BoardAudienceBroadcast {
                broadcast
              }
              ... on BoardAudienceThreadParticipants {
                threadParticipants
              }
              ... on BoardAudienceDiscoverable {
                discoverable
              }
            }
          }
        }
      }
      ... on BoardPostNotFound {
        postId
      }
      ... on BoardPostInvalidPage {
        detail
      }
      ... on BoardPostUnavailable {
        detail
      }
    }
  }
`

type RelayBoardPost = BoardTabPostsQuery['response']['boardPosts']['posts'][number]
type RelayBoardPostFound = Extract<
  BoardTabPostQuery['response']['boardPost'],
  { readonly __typename: 'BoardPostFound' }
>
type RelayBoardComment = RelayBoardPostFound['comments'][number]
type RelayBoardAttachment = RelayBoardPost['attachments'][number]
type RelayBoardAudience = NonNullable<RelayBoardPost['audience']>
type RelayBoardReaction = RelayBoardPost['reactions'][number]
type RelayBoardCommentPage = RelayBoardPostFound['commentPage']

function mapRelayBoardSortOrder(
  sortBy: 'recent' | 'hot' | 'trending' | 'discussed',
): BoardSortOrder {
  switch (sortBy) {
    case 'recent':
      return 'RECENT'
    case 'hot':
      return 'HOT'
    case 'trending':
      return 'TRENDING'
    case 'discussed':
      return 'DISCUSSED'
  }
}

function mapRelayBoardPostKind(kind: BoardPostKind): BoardPostItem['postKind'] {
  switch (kind) {
    case 'HUMAN':
      return 'direct'
    case 'AUTOMATION':
      return 'automation'
    case 'SYSTEM':
      return 'system'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

function mapRelayBoardVisibility(visibility: BoardVisibility): string | null {
  switch (visibility) {
    case 'PUBLIC':
      return 'public'
    case 'UNLISTED':
      return 'unlisted'
    case 'INTERNAL':
      return 'internal'
    case 'DIRECT':
      return 'direct'
    default: {
      const unnamed: '%future added value' = visibility
      void unnamed
      return null
    }
  }
}

function mapRelayBoardVoteDirection(
  dir: BoardVoteDirection | null | undefined,
): 'up' | 'down' | null {
  if (dir == null) return null
  switch (dir) {
    case 'UP':
      return 'up'
    case 'DOWN':
      return 'down'
    default: {
      const unnamed: '%future added value' = dir
      void unnamed
      return null
    }
  }
}

function mapRelayBoardAudience(
  raw: RelayBoardAudience | null | undefined,
): BoardAudience | null {
  if (!raw) return null
  switch (raw.__typename) {
    case 'BoardAudienceTargets':
      return { kind: 'targets', targets: asStringArray(raw.targets) }
    case 'BoardAudienceBroadcast':
      return { kind: 'broadcast' }
    case 'BoardAudienceThreadParticipants':
      return { kind: 'thread_participants' }
    case 'BoardAudienceDiscoverable':
      return { kind: 'discoverable' }
    default: {
      const unnamed: '%other' = raw.__typename
      void unnamed
      return null
    }
  }
}

function mapRelayAttachmentKind(
  kind: BoardAttachmentMediaKind,
  mimeType: string,
): AttachmentKind {
  switch (kind) {
    case 'IMAGE':
      return 'image'
    case 'AUDIO':
      return 'audio'
    case 'VIDEO':
      return 'video'
    case 'DOCUMENT':
      return 'document'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return inferAttachmentKind(mimeType)
    }
  }
}

function mapRelayAttachmentOrigin(
  origin: BoardAttachmentOrigin,
): AttachmentOrigin | undefined {
  switch (origin) {
    case 'USER_UPLOAD':
      return 'user_upload'
    case 'TOOL_CAPTURE':
      return 'tool_capture'
    case 'MODEL_GENERATED':
      return 'model_generated'
    case 'CONNECTOR_INBOUND':
      return 'connector_inbound'
    default: {
      const unnamed: '%future added value' = origin
      void unnamed
      return undefined
    }
  }
}

function mapRelayBoardAttachments(
  rows: readonly RelayBoardAttachment[] | null | undefined,
): readonly AttachmentRef[] {
  if (!rows || !Array.isArray(rows)) return []
  const decoded: AttachmentRef[] = []
  for (const row of rows) {
    const url = asNonEmptyString(row.url)
    if (!url || !isWorkspaceMediaPath(url)) continue
    const attachmentId = asNonEmptyString(row.attachmentId) ?? extractAttachmentIdFromPath(url) ?? url
    const sha256FromId = attachmentId.startsWith('att_') ? attachmentId.slice(4) : ''
    const sha256 = asNonEmptyString(row.sha256) ?? sha256FromId
    const mimeType = asNonEmptyString(row.mimeType) ?? 'application/octet-stream'
    const kind = mapRelayAttachmentKind(row.kind, mimeType)
    const bytes = Math.max(0, Math.trunc(asFiniteNumber(row.bytes) ?? 0))
    const width = typeof row.width === 'number' && Number.isInteger(row.width) && row.width > 0
      ? row.width
      : null
    const height = typeof row.height === 'number' && Number.isInteger(row.height) && row.height > 0
      ? row.height
      : null
    const filename = asNonEmptyString(row.filename)
    const origin = mapRelayAttachmentOrigin(row.origin)
    const createdAtUnix = asFiniteNumber(row.createdAtUnix) ?? undefined
    const retention = asNonEmptyString(row.retention) ?? undefined
    decoded.push({
      id: attachmentId,
      attachment_id: attachmentId,
      sha256,
      url,
      mime_type: mimeType,
      kind,
      bytes,
      ...(width !== null ? { width } : {}),
      ...(height !== null ? { height } : {}),
      ...(filename !== null ? { filename } : {}),
      ...(origin !== undefined ? { origin } : {}),
      ...(createdAtUnix !== undefined ? { created_at_unix: createdAtUnix } : {}),
      ...(retention !== undefined ? { retention } : {}),
    })
  }
  return dedupeAttachments(decoded)
}

function parseRelayTypedMedia(metaJson: string | null | undefined): readonly BoardTypedMedia[] {
  if (typeof metaJson !== 'string' || metaJson.trim().length === 0) return []
  try {
    const parsed: unknown = JSON.parse(metaJson)
    return isRecord(parsed)
      ? boardTypedMedia(normalizeBoardAttachments(parsed.attachments))
      : []
  } catch {
    return []
  }
}

function mapRelayBoardReactions(
  rows: readonly RelayBoardReaction[] | null | undefined,
): readonly BoardReactionSummary[] {
  if (!rows || !Array.isArray(rows)) return []
  const reactions: BoardReactionSummary[] = []
  for (const r of rows) {
    const emoji = asNonEmptyString(r.emoji)
    if (!emoji) continue
    reactions.push({
      emoji,
      count: asFiniteNumber(r.count) ?? 0,
      reacted: r.reacted === true,
    })
  }
  return reactions
}

function mapRelayBoardPost(raw: RelayBoardPost | null | undefined): BoardPostItem | null {
  if (!raw) return null
  const id = asNonEmptyString(raw.postId)
  const author = asNonEmptyString(raw.author)
  if (!id || !author) return null
  const body = asString(raw.body, '')
  const title = asNonEmptyString(raw.title) ?? firstLineTitleFallback(body)
  const createdAt = asString(raw.createdAtIso, '')
  const updatedAt = asNonEmptyString(raw.updatedAtIso) ?? createdAt

  let closed: BoardPostCloseState | null = null
  if (raw.closed) {
    const closedBy = asNonEmptyString(raw.closed.closedBy)
    if (closedBy) {
      closed = {
        closedBy,
        closedAt: asString(raw.closed.closedAtIso, ''),
        successorId: asNonEmptyString(raw.closed.successorId),
        summary: asNonEmptyString(raw.closed.summary),
      }
    }
  }

  return {
    id,
    title,
    body,
    author,
    originatingTurn: asNonEmptyString(raw.origin?.turnRef),
    keeperAuthored: raw.origin?.source === 'masc_board_post',
    hearth: asNonEmptyString(raw.hearth),
    postKind: mapRelayBoardPostKind(raw.postKind),
    visibility: mapRelayBoardVisibility(raw.visibility),
    audience: mapRelayBoardAudience(raw.audience),
    pinned: raw.pinned === true,
    votes: asFiniteNumber(raw.votes) ?? 0,
    currentVote: mapRelayBoardVoteDirection(raw.currentVote),
    commentCount: asFiniteNumber(raw.replyCount) ?? 0,
    createdAt,
    updatedAt,
    tags: [],
    reactions: mapRelayBoardReactions(raw.reactions),
    supportedReactionEmojis: asStringArray(raw.supportedReactionEmojis),
    attachments: mapRelayBoardAttachments(raw.attachments),
    typedMedia: parseRelayTypedMedia(raw.metaJson),
    closed,
    isSignal: typeof raw.isSignal === 'boolean' ? raw.isSignal : null,
  }
}

function mapRelayBoardComment(
  raw: RelayBoardComment | null | undefined,
): BoardCommentItem | null {
  if (!raw) return null
  const id = asNonEmptyString(raw.commentId)
  const author = asNonEmptyString(raw.author)
  if (!id || !author) return null
  return {
    id,
    postId: asString(raw.postId, ''),
    parentId: asNonEmptyString(raw.parentId),
    author,
    content: asString(raw.content, ''),
    createdAt: asString(raw.createdAtIso, ''),
    votes: asFiniteNumber(raw.votes) ?? 0,
    currentVote: mapRelayBoardVoteDirection(raw.currentVote),
    reactions: mapRelayBoardReactions(raw.reactions),
    attachments: mapRelayBoardAttachments(raw.attachments),
    audience: mapRelayBoardAudience(raw.audience),
  }
}

function mapRelayCommentPageInfo(
  raw: RelayBoardCommentPage | null | undefined,
): BoardCommentPageInfo | null {
  if (!raw) return null
  const offset = asSafeInt(raw.offset)
  const returned = asSafeInt(raw.returned)
  const total = asSafeInt(raw.total)
  if (offset === null || returned === null || total === null) return null
  return {
    offset,
    returned,
    total,
    nextOffset: asSafeInt(raw.nextOffset),
  }
}

function mapRelaySubBoardAccess(access: BoardSubBoardAccess): SubBoardItem['access'] {
  switch (access) {
    case 'OPEN':
      return 'open'
    case 'MEMBERS_ONLY':
      return 'members_only'
    case 'OWNER_ONLY':
      return 'owner_only'
    default: {
      const unnamed: '%future added value' = access
      void unnamed
      return 'open'
    }
  }
}

const EMPTY_BOARD_BUNDLE: BoardBundle = {
  posts: [],
  hearths: [],
  subBoards: [],
  hasMore: false,
  filteredOutCount: 0,
  signalScanTruncated: false,
  filterError: null,
}

function boardActorForSession(session: AuthSession): string {
  return 'accountId' in session && session.accountId.trim().length > 0
    ? session.accountId
    : 'operator'
}

/** How many posts one feed read asks for. */
const BOARD_FEED_LIMIT = 200

function boardCacheKeyFor(
  sortBy: 'recent' | 'hot' | 'trending' | 'discussed',
  signalOnly: boolean,
  selectedHearth: string,
): { readonly sortOrder: BoardSortOrder; readonly cacheKey: string } {
  const params = new URLSearchParams({ sort_by: sortBy, limit: String(BOARD_FEED_LIMIT) })
  if (signalOnly) {
    params.set('signal_only', 'true')
    params.set('exclude_system', 'true')
  }
  if (selectedHearth) params.set('hearth', selectedHearth)
  return { sortOrder: mapRelayBoardSortOrder(sortBy), cacheKey: `kn:board:${params.toString()}` }
}

export function BoardTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const canReadBoard = canAccessMemberWorkspace(session)
  const canWriteBoard = canWriteWorkspaceContent(session)
  const canAdminBoard = canManageWorkspaceContent(session)
  // Hydrate synchronously from ResourceCache when revisiting Board so frame 1 paints without flicker.
  const initialCached = useMemo(() => {
    const { cacheKey } = boardCacheKeyFor('recent', true, '')
    const peeked = resourceCache.peek<BoardBundle>(cacheKey)
    return peeked?.kind === 'value' ? peeked.data : null
  }, [])
  const [bundle, setBundle] = useState<BoardBundle>(() => initialCached ?? EMPTY_BOARD_BUNDLE)
  const [loading, setLoading] = useState(() => initialCached === null)
  const [loadError, setLoadError] = useState<string | null>(null)

  // Filters: Signal-only ON by default per TUI `#6`
  const [signalOnly, setSignalOnly] = useState(true)
  const [sortBy, setSortBy] = useState<'recent' | 'hot' | 'trending' | 'discussed'>('recent')
  const [selectedHearth, setSelectedHearth] = useState<string>('')
  const [query, setQuery] = useState('')

  // Selection & Detail
  const [selectedPostId, setSelectedPostId] = useState<string | null>(
    () => props.entityId ?? initialCached?.posts[0]?.id ?? null,
  )
  const { route } = props
  const routedCommentId = route.workspace === 'knowledge' && route.subroute === 'board' && route.entityId === selectedPostId
    ? route.query.comment?.trim() || null
    : null
  // Loading more comments reads what its updater decided on the next line, so the updater runs at once.
  const [detail, setDetail] = useEagerState<BoardDetailData | null>(null)
  const [detailLoading, setDetailLoading] = useState(false)
  const [detailRefreshing, setDetailRefreshing] = useState(false)
  const [loadingMoreComments, setLoadingMoreComments] = useState(false)
  const [detailError, setDetailError] = useState<string | null>(null)
  const [missingPostId, setMissingPostId] = useState<string | null>(null)
  const [expandedChainHeads, setExpandedChainHeads] = useState<Record<string, boolean>>({})
  const [commentWindowStart, setCommentWindowStart] = useState(0)
  const detailAbortRef = useRef<AbortController | null>(null)
  const loadMoreAbortRef = useRef<AbortController | null>(null)
  const detailSeqRef = useRef(0)
  const detailRefreshingRef = useRef(false)
  const detailRef = useRef<BoardDetailData | null>(null)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])
  detailRef.current = detail
  const boardSeqRef = useRef(0)
  const selectedPostIdRef = useRef<string | null>(selectedPostId)
  selectedPostIdRef.current = selectedPostId
  const [kbdCursorIndex, setKbdCursorIndex] = useState<number | null>(null)
  const kbdCursorRef = useRef<number | null>(null)
  kbdCursorRef.current = kbdCursorIndex
  const foldedFeedRef = useRef<readonly FoldedBoardEntry[]>([])
  const boardMasterRef = useRef<HTMLDivElement>(null)
  const boardListRef = useRef<VirtualListHandle | null>(null)
  useShortcutSearchTarget(boardMasterRef)

  const COMMENT_PAGE_LIMIT = 40
  const MAX_RENDERED_COMMENTS = 40

  // CRUD Forms
  const [showCreate, setShowCreate] = useState(false)
  const [newTitle, setNewTitle] = useState('')
  const [newBody, setNewBody] = useState('')
  const [newHearth, setNewHearth] = useState('')
  const [postAttachments, setPostAttachments] = useState<readonly ComposerAttachmentItem[]>([])
  const [replyText, setReplyText] = useState('')
  const [replyParentId, setReplyParentId] = useState<string | null>(null)
  const [replyAttachments, setReplyAttachments] = useState<readonly ComposerAttachmentItem[]>([])
  const [busy, setBusy] = useState(false)
  // Deleting a post cannot be undone, so the button only asks first. The
  // question belongs to the post it was asked about and goes with it.
  const [deleteAskedFor, setDeleteAskedFor] = useState<string | null>(null)
  const deleteButtonRef = useRef<HTMLButtonElement>(null)
  const postAttachmentsRef = useRef(postAttachments)
  postAttachmentsRef.current = postAttachments
  const replyAttachmentsRef = useRef(replyAttachments)
  replyAttachmentsRef.current = replyAttachments
  useEffect(() => () => {
    revokeComposerPreviews(postAttachmentsRef.current)
    revokeComposerPreviews(replyAttachmentsRef.current)
  }, [])
  const [feedback, setFeedback] = useState<{ kind: 'err'; message: string } | null>(null)
  const replyTextareaRef = useRef<HTMLTextAreaElement>(null)
  const commentsEndRef = useRef<HTMLDivElement>(null)
  const focusedCommentRef = useRef<HTMLDivElement>(null)
  const replyViewRef = useRef<{ postId: string; commentId: string | null; scroll: boolean } | null>(null)

  const loadBoard = useCallback(async (reason: 'mount' | 'manual' | 'sse' = 'mount') => {
    const seq = ++boardSeqRef.current
    if (!canAccessMemberWorkspace(authSession.peek())) {
      setBundle(EMPTY_BOARD_BUNDLE)
      setLoading(false)
      setLoadError(null)
      return
    }
    if (reason !== 'sse') setLoading(true)
    setLoadError(null)
    const { sortOrder, cacheKey } = boardCacheKeyFor(sortBy, signalOnly, selectedHearth)

    const obs = await resourceCache.fetch<BoardBundle>(
      cacheKey,
      async (signal) => {
        const [postsRes, hearthsRes, subBoardsRes] = await Promise.all([
          fetchRelayQuery<BoardTabPostsQuery>(
            boardTabPostsQuery,
            {
              sortBy: sortOrder,
              limit: BOARD_FEED_LIMIT,
              signalOnly,
              excludeSystem: signalOnly,
              hearth: selectedHearth || null,
            },
            { signal },
          ),
          fetchRelayQuery<BoardTabHearthsQuery>(boardTabHearthsQuery, {}, { signal }),
          fetchRelayQuery<BoardTabSubBoardsQuery>(boardTabSubBoardsQuery, {}, { signal }),
        ])
        if (!postsRes.ok) return postsRes

        const boardPosts = postsRes.value?.boardPosts
        if (!boardPosts || !Array.isArray(boardPosts.posts as unknown)) {
          return err({
            kind: 'decode',
            status: 200,
            code: 'decode_failed',
            message: 'Board 목록 응답 형식이 잘못되었습니다.',
            retryable: false,
          })
        }
        const posts: BoardPostItem[] = []
        for (const raw of boardPosts.posts) {
          const p = mapRelayBoardPost(raw)
          if (p) posts.push(p)
        }

        const hearths: BoardHearthItem[] = []
        const filterFailures: string[] = []
        const rawHearths = hearthsRes.ok ? hearthsRes.value?.boardHearths : undefined
        if (rawHearths && Array.isArray(rawHearths as unknown)) {
          for (const h of rawHearths) {
            const name = asNonEmptyString(h.name)
            if (name) hearths.push({ name, count: asSafeInt(h.count) ?? 0 })
          }
        } else {
          filterFailures.push(
            `Hearth 목록 조회 실패: ${hearthsRes.ok ? '응답 형식이 예상과 다릅니다' : hearthsRes.error.message}`,
          )
        }

        const subBoards: SubBoardItem[] = []
        if (!subBoardsRes.ok) {
          filterFailures.push(`Sub-board 목록 조회 실패: ${subBoardsRes.error.message}`)
        } else {
          const sbResult = subBoardsRes.value?.boardSubBoards
          if (!sbResult) {
            filterFailures.push('Sub-board 목록 조회 실패: 응답 형식이 예상과 다릅니다')
          } else {
            switch (sbResult.__typename) {
              case 'BoardSubBoardsReady': {
                const rows = sbResult.subBoards
                if (Array.isArray(rows as unknown)) {
                  for (const sb of rows) {
                    const id = asNonEmptyString(sb.subBoardId)
                    const slug = asNonEmptyString(sb.slug)
                    if (!id || !slug) continue
                    subBoards.push({
                      id,
                      slug,
                      name: asString(sb.name, slug),
                      description: asString(sb.description, ''),
                      access: mapRelaySubBoardAccess(sb.access),
                      postCount: asSafeInt(sb.postCount) ?? 0,
                    })
                  }
                } else {
                  filterFailures.push('Sub-board 목록 조회 실패: 응답 형식이 예상과 다릅니다')
                }
                break
              }
              case 'BoardSubBoardsUnavailable':
                filterFailures.push(
                  `Sub-board 목록 조회 실패: ${asNonEmptyString(sbResult.detail) ?? '소스를 일시적으로 사용할 수 없습니다'}`,
                )
                break
              default: {
                const unnamed: '%other' = sbResult.__typename
                void unnamed
                filterFailures.push('Sub-board 목록 조회 실패: 응답 형식이 예상과 다릅니다')
                break
              }
            }
          }
        }
        return ok({
          posts,
          hearths,
          subBoards,
          hasMore: boardPosts.hasMore === true,
          filteredOutCount: asSafeInt(boardPosts.filteredOutCount) ?? 0,
          signalScanTruncated: boardPosts.signalScanTruncated === true,
          filterError: filterFailures.length > 0 ? filterFailures.join(' · ') : null,
        })
      },
      { ttlMs: 10_000, topics: ['board', 'board_post', 'board_comment'], reason },
    )
    if (seq !== boardSeqRef.current) return
    setLoading(false)
    if (obs.kind === 'value') {
      setBundle(obs.data)
      markViewSynced()
      setSelectedPostId((prev) => {
        if (prev && (prev === props.entityId || obs.data.posts.some((p) => p.id === prev))) return prev
        return obs.data.posts[0]?.id ?? null
      })
    } else if (obs.kind === 'failed') {
      setLoadError(obs.error.message)
    }
  }, [sortBy, signalOnly, selectedHearth, props.entityId, canReadBoard])

  useEffect(() => {
    if (props.entityId) setSelectedPostId(props.entityId)
  }, [props.entityId])

  useEffect(() => {
    void loadBoard('mount')
  }, [loadBoard])

  const recordMissingPost = useCallback((postId: string, error: ApiError): boolean => {
    if (error.kind !== 'not_found') return false
    setMissingPostId(postId)
    setDetail(null)
    return true
  }, [])

  const loadPostDetail = useCallback(
    async (
      postId: string,
      signal?: AbortSignal,
      opts?: { readonly preserveOnError?: boolean; readonly resetWindow?: boolean },
    ) => {
      if (!canAccessMemberWorkspace(authSession.peek())) return
      const preserveOnError = opts?.preserveOnError ?? false
      const resetWindow = opts?.resetWindow ?? true
      const seq = ++detailSeqRef.current
      loadMoreAbortRef.current?.abort()
      setLoadingMoreComments(false)
      const existing = detailRef.current
      const samePost = existing !== null && existing.post.id === postId
      const targetLoadedCount =
        samePost && !resetWindow
          ? Math.max(COMMENT_PAGE_LIMIT, existing.comments.length)
          : COMMENT_PAGE_LIMIT

      detailRefreshingRef.current = true
      setDetailRefreshing(true)
      if (!preserveOnError) setDetailLoading(true)
      setDetailError(null)
      try {
        const replyView = replyViewRef.current
        const focusId = replyView?.postId === postId ? replyView.commentId : null
        const res = await fetchRelayQuery<BoardTabPostQuery>(
          boardTabPostQuery,
          {
            id: postId,
            commentLimit: COMMENT_PAGE_LIMIT,
            commentOffset: 0,
            commentFocus: focusId,
            includeContext: focusId !== null,
          },
          { signal },
        )
        if (signal?.aborted || seq !== detailSeqRef.current) return
        setDetailLoading(false)
        if (!res.ok) {
          if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
          if (recordMissingPost(postId, res.error)) return
          if (!preserveOnError) setDetail(null)
          setDetailError(`게시글 상세/댓글 조회 실패: ${res.error.message}`)
          return
        }
        const boardPost = res.value?.boardPost
        if (!boardPost) {
          if (!preserveOnError) setDetail(null)
          setDetailError('게시글 상세 응답 형식이 올바르지 않습니다.')
          return
        }
        let found: RelayBoardPostFound
        switch (boardPost.__typename) {
          case 'BoardPostFound':
            found = boardPost
            break
          case 'BoardPostNotFound':
            setMissingPostId(postId)
            setDetail(null)
            return
          case 'BoardPostInvalidPage':
            if (!preserveOnError) setDetail(null)
            setDetailError(
              `게시글 상세/댓글 조회 실패: ${asNonEmptyString(boardPost.detail) ?? '댓글 페이지 요청이 올바르지 않습니다'}`,
            )
            return
          case 'BoardPostUnavailable':
            if (!preserveOnError) setDetail(null)
            setDetailError(
              `게시글 상세/댓글 조회 실패: ${asNonEmptyString(boardPost.detail) ?? '게시글을 일시적으로 불러올 수 없습니다'}`,
            )
            return
          default: {
            const unnamed: '%other' = boardPost.__typename
            void unnamed
            if (!preserveOnError) setDetail(null)
            setDetailError('게시글 상세 응답 형식이 올바르지 않습니다.')
            return
          }
        }
        const post = mapRelayBoardPost(found.post)
        if (!post) {
          if (!preserveOnError) setDetail(null)
          setDetailError('게시글 상세 파싱에 실패했습니다.')
          return
        }
        const rawComments = Array.isArray(found.comments as unknown) ? found.comments : []
        const comments: BoardCommentItem[] = []
        const seenIds = new Set<string>()
        for (const c of rawComments) {
          const dec = mapRelayBoardComment(c)
          if (dec && !seenIds.has(dec.id)) {
            seenIds.add(dec.id)
            comments.push(dec)
          }
        }
        // Supplemental context contains ancestors and the requested comment. The
        // numeric page alone owns the forward cursor and loaded-row count.
        const rawContext = Array.isArray(found.commentContext as unknown) ? found.commentContext ?? [] : []
        const focusContext = focusId
          ? rawContext
              .map((entry) => mapRelayBoardComment(entry.comment))
              .filter((row): row is BoardCommentItem => row !== null && row.postId === postId)
          : []
        let focusedComment = focusId
          ? comments.find((row) => row.id === focusId && row.postId === postId)
            ?? focusContext.find((row) => row.id === focusId)
            ?? null
          : null
        let commentPage = mapRelayCommentPageInfo(found.commentPage)

        // Each HTTP request stays at COMMENT_PAGE_LIMIT (<= server max 100 in
        // Board_types.Limits.max_comment_page_limit). When refreshing a post
        // that already had multiple pages loaded, continue fetching contiguous
        // pages until the entire previously read range is restored. On any
        // transient continuation error or cursor mismatch, preserve the existing detail &
        // reading window and surface an error rather than silently replacing
        // with a truncated prefix.
        let prevExpectedOffset = 0
        while (
          samePost
          && !resetWindow
          && comments.length < targetLoadedCount
          && commentPage !== null
          && commentPage.nextOffset !== null
          && commentPage.nextOffset > prevExpectedOffset
        ) {
          const expectedOffset = commentPage.nextOffset
          const nextRes = await fetchRelayQuery<BoardTabPostQuery>(
            boardTabPostQuery,
            {
              id: postId,
              commentLimit: COMMENT_PAGE_LIMIT,
              commentOffset: expectedOffset,
              commentFocus: null,
              includeContext: false,
            },
            { signal },
          )
          if (signal?.aborted || seq !== detailSeqRef.current) return
          if (!nextRes.ok) {
            if (nextRes.error.kind === 'aborted' || nextRes.error.kind === 'epoch_stale') return
            if (recordMissingPost(postId, nextRes.error)) return
            setDetailError(`게시글 상세/댓글 조회 실패: ${nextRes.error.message}`)
            return
          }
          const nextBoardPost = nextRes.value?.boardPost
          if (!nextBoardPost) {
            setDetailError('게시글 댓글 페이지 응답 형식이 올바르지 않아 기존 목록을 유지합니다.')
            return
          }
          let nextFound: RelayBoardPostFound
          switch (nextBoardPost.__typename) {
            case 'BoardPostFound':
              nextFound = nextBoardPost
              break
            case 'BoardPostNotFound':
              setMissingPostId(postId)
              setDetail(null)
              return
            case 'BoardPostInvalidPage':
              setDetailError(
                `게시글 상세/댓글 조회 실패: ${asNonEmptyString(nextBoardPost.detail) ?? '댓글 페이지 요청이 올바르지 않습니다'}`,
              )
              return
            case 'BoardPostUnavailable':
              setDetailError(
                `게시글 상세/댓글 조회 실패: ${asNonEmptyString(nextBoardPost.detail) ?? '게시글을 일시적으로 불러올 수 없습니다'}`,
              )
              return
            default: {
              const unnamed: '%other' = nextBoardPost.__typename
              void unnamed
              setDetailError('게시글 댓글 페이지 응답 형식이 올바르지 않아 기존 목록을 유지합니다.')
              return
            }
          }
          const nextPage = mapRelayCommentPageInfo(nextFound.commentPage)
          if (nextPage !== null && nextPage.offset !== expectedOffset) {
            setDetailError('게시글 댓글 페이지 순서가 어긋나 기존 목록을 유지합니다.')
            return
          }
          const nextRaw = Array.isArray(nextFound.comments as unknown) ? nextFound.comments : []
          let added = 0
          for (const c of nextRaw) {
            const dec = mapRelayBoardComment(c)
            if (dec && !seenIds.has(dec.id)) {
              seenIds.add(dec.id)
              comments.push(dec)
              added += 1
            }
          }
          commentPage = nextPage
          prevExpectedOffset = expectedOffset
          if (focusId && !focusedComment) {
            focusedComment = comments.find((row) => row.id === focusId && row.postId === postId) ?? null
          }
          if (added === 0 || nextPage === null || nextPage.nextOffset === null || nextPage.nextOffset <= expectedOffset) {
            break
          }
        }

        if (signal?.aborted || seq !== detailSeqRef.current) return
        if (resetWindow) {
          setCommentWindowStart(0)
        } else {
          setCommentWindowStart((cur) => Math.min(cur, Math.max(0, comments.length - MAX_RENDERED_COMMENTS)))
        }
        setMissingPostId(null)
        setDetail({ post, comments, commentPage, focusedComment, focusContext })
      } finally {
        if (seq === detailSeqRef.current) {
          detailRefreshingRef.current = false
          setDetailRefreshing(false)
        }
      }
    },
    [recordMissingPost],
  )

  useEffect(() => {
    const boardTopics = new Set(['board', 'board_post', 'board_comment', 'board_changed', 'notifications/board'])
    let timer: ReturnType<typeof setTimeout> | null = null
    let pendingCommentReload = false
    const unsub = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (!topics.some((t) => boardTopics.has(t))) return
      const eventPostId = isRecord(frame.data)
        ? (asNonEmptyString(frame.data.post_id)
          ?? (isRecord(frame.data.payload) ? asNonEmptyString(frame.data.payload.post_id) : null))
        : null
      const activeNow = selectedPostIdRef.current
      if (
        topics.includes('board_comment')
        && (!eventPostId || (activeNow !== null && eventPostId === activeNow))
      ) {
        pendingCommentReload = true
      }
      if (timer) return
      timer = setTimeout(() => {
        timer = null
        const reloadDetail = pendingCommentReload
        pendingCommentReload = false
        void loadBoard('sse')
        const activeId = selectedPostIdRef.current
        if (reloadDetail && activeId) {
          detailAbortRef.current?.abort()
          const ctrl = new AbortController()
          detailAbortRef.current = ctrl
          void loadPostDetail(activeId, ctrl.signal, { preserveOnError: true, resetWindow: false })
        }
      }, 450)
    })
    const recoverBoardAndDetail = () => {
      if (timer) {
        clearTimeout(timer)
        timer = null
      }
      pendingCommentReload = false
      void loadBoard('sse')
      const activeId = selectedPostIdRef.current
      if (activeId) {
        detailAbortRef.current?.abort()
        const ctrl = new AbortController()
        detailAbortRef.current = ctrl
        void loadPostDetail(activeId, ctrl.signal, { preserveOnError: true, resetWindow: false })
      }
    }
    const unsubReconnect = subscribeObserverReconnect(recoverBoardAndDetail)
    const unsubResync = subscribeObserverResync(recoverBoardAndDetail)
    return () => {
      unsub()
      unsubReconnect()
      unsubResync()
      if (timer) clearTimeout(timer)
    }
  }, [loadBoard, loadPostDetail])

  const activeDetail = detail && detail.post.id === selectedPostId ? detail : null
  const focusedComment = activeDetail?.focusedComment

  const visibleComments = useMemo(() => {
    if (!activeDetail) return []
    const slice = activeDetail.comments.slice(commentWindowStart, commentWindowStart + MAX_RENDERED_COMMENTS)
    if (!focusedComment) return slice

    const byId = new Map(activeDetail.focusContext.map((row) => [row.id, row]))
    for (const row of activeDetail.comments) {
      if (row.postId === activeDetail.post.id) byId.set(row.id, row)
    }
    const visibleIds = new Set(slice.map((row) => row.id))
    const visited = new Set<string>()
    const path: BoardCommentItem[] = []
    let current: BoardCommentItem | undefined = byId.get(focusedComment.id) ?? focusedComment
    while (current && !visited.has(current.id)) {
      visited.add(current.id)
      path.push(current)
      current = current.parentId ? byId.get(current.parentId) : undefined
    }
    // Keep the page's order and insert missing ancestors before their visible descendants.
    const insertions = new Map<string, BoardCommentItem[]>()
    let pending: BoardCommentItem[] = []
    for (const row of path.reverse()) {
      if (!visibleIds.has(row.id)) {
        pending.push(row)
      } else if (pending.length > 0) {
        insertions.set(row.id, pending)
        pending = []
      }
    }
    return [...slice.flatMap((row) => [...(insertions.get(row.id) ?? []), row]), ...pending]
  }, [activeDetail, commentWindowStart, focusedComment])

  useEffect(() => {
    const view = replyViewRef.current
    if (!view?.scroll || view.postId !== activeDetail?.post.id) return
    const target = view.commentId === null ? commentsEndRef.current
      : activeDetail.focusedComment?.id === view.commentId ? focusedCommentRef.current : null
    if (target) {
      view.scroll = false
      target.scrollIntoView?.({ block: 'nearest', behavior: 'smooth' })
    }
  }, [activeDetail])

  const handleLoadMoreComments = useCallback(async () => {
    if (
      !activeDetail
      || activeDetail.commentPage?.nextOffset == null
      || loadingMoreComments
      || detailRefreshingRef.current
    ) {
      return
    }
    loadMoreAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadMoreAbortRef.current = ctrl
    const targetPostId = activeDetail.post.id
    const expectedSeq = detailSeqRef.current
    const expectedOffset = activeDetail.commentPage.nextOffset
    setLoadingMoreComments(true)
    setDetailError(null)
    try {
      const res = await fetchRelayQuery<BoardTabPostQuery>(
        boardTabPostQuery,
        {
          id: targetPostId,
          commentLimit: COMMENT_PAGE_LIMIT,
          commentOffset: expectedOffset,
          commentFocus: null,
          includeContext: false,
        },
        { signal: ctrl.signal },
      )
      if (
        ctrl.signal.aborted
        || selectedPostIdRef.current !== targetPostId
        || expectedSeq !== detailSeqRef.current
      ) {
        return
      }
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        if (recordMissingPost(targetPostId, res.error)) return
        setDetailError(`추가 댓글 조회 실패: ${res.error.message}`)
        return
      }
      const boardPost = res.value?.boardPost
      if (!boardPost) return
      let found: RelayBoardPostFound
      switch (boardPost.__typename) {
        case 'BoardPostFound':
          found = boardPost
          break
        case 'BoardPostNotFound':
          setMissingPostId(targetPostId)
          setDetail(null)
          return
        case 'BoardPostInvalidPage':
          setDetailError(
            `추가 댓글 조회 실패: ${asNonEmptyString(boardPost.detail) ?? '댓글 페이지 요청이 올바르지 않습니다'}`,
          )
          return
        case 'BoardPostUnavailable':
          setDetailError(
            `추가 댓글 조회 실패: ${asNonEmptyString(boardPost.detail) ?? '게시글을 일시적으로 불러올 수 없습니다'}`,
          )
          return
        default: {
          const unnamed: '%other' = boardPost.__typename
          void unnamed
          return
        }
      }
      const rawComments = Array.isArray(found.comments as unknown) ? found.comments : []
      const nextComments: BoardCommentItem[] = []
      for (const c of rawComments) {
        const dec = mapRelayBoardComment(c)
        if (dec) nextComments.push(dec)
      }
      const nextPage = mapRelayCommentPageInfo(found.commentPage)
      if (nextPage !== null && nextPage.offset !== expectedOffset) return
      let mergedLen = 0
      let applied = false
      setDetail((prev) => {
        if (!prev || prev.post.id !== targetPostId) return prev
        if (expectedSeq !== detailSeqRef.current) return prev
        // Verify contiguous page range: never append offset N onto a refreshed
        // state whose cursor moved elsewhere (which would permanently skip a gap).
        if (prev.commentPage?.nextOffset !== expectedOffset) return prev
        const seen = new Set(prev.comments.map((c) => c.id))
        const merged = [...prev.comments]
        for (const c of nextComments) {
          if (!seen.has(c.id)) {
            seen.add(c.id)
            merged.push(c)
          }
        }
        mergedLen = merged.length
        applied = true
        return { ...prev, comments: merged, commentPage: nextPage }
      })
      if (applied && mergedLen > MAX_RENDERED_COMMENTS) {
        setCommentWindowStart(Math.max(0, mergedLen - MAX_RENDERED_COMMENTS))
      }
    } finally {
      if (loadMoreAbortRef.current === ctrl) {
        setLoadingMoreComments(false)
      }
    }
  }, [activeDetail, loadingMoreComments, recordMissingPost])

  useEffect(() => {
    detailSeqRef.current += 1
    detailAbortRef.current?.abort()
    loadMoreAbortRef.current?.abort()
    detailRefreshingRef.current = false
    setDetailRefreshing(false)
    setLoadingMoreComments(false)
    setCommentWindowStart(0)
    setReplyParentId(null)
    setReplyText('')
    revokeComposerPreviews(replyAttachmentsRef.current)
    setReplyAttachments([])
    if (!selectedPostId) {
      setDetail(null)
      setDetailLoading(false)
      setDetailError(null)
      return
    }
    const ctrl = new AbortController()
    replyViewRef.current = { postId: selectedPostId, commentId: routedCommentId, scroll: routedCommentId !== null }
    detailAbortRef.current = ctrl
    void loadPostDetail(selectedPostId, ctrl.signal, { preserveOnError: false, resetWindow: true })
    return () => {
      replyViewRef.current = null
      ctrl.abort()
      detailAbortRef.current?.abort()
      loadMoreAbortRef.current?.abort()
    }
  }, [selectedPostId, canReadBoard, loadPostDetail, routedCommentId])

  const foldedFeed = useMemo<readonly FoldedBoardEntry[]>(() => {
    const q = query.trim().toLowerCase()
    if (!signalOnly && !selectedHearth && q.length === 0) {
      return foldSuccessionChains(bundle.posts)
    }
    const visible = bundle.posts.filter((p) => {
      if (signalOnly && p.isSignal === false) return false
      if (selectedHearth && p.hearth !== selectedHearth) return false
      if (q && !p.title.toLowerCase().includes(q) && !p.body.toLowerCase().includes(q) && !p.author.toLowerCase().includes(q)) {
        return false
      }
      return true
    })
    return foldSuccessionChains(visible)
  }, [bundle.posts, signalOnly, selectedHearth, query])

  const selectedListPost = useMemo(
    () => bundle.posts.find((p) => p.id === selectedPostId) ?? null,
    [bundle.posts, selectedPostId],
  )
  const activePost = detail?.post.id === selectedPostId ? detail.post : selectedListPost
  const activeEntry = useMemo(
    () => foldedFeed.find((e) => e.head.id === selectedPostId) ?? null,
    [foldedFeed, selectedPostId],
  )

  const refreshActiveDetail = async (postId: string) => {
    detailAbortRef.current?.abort()
    const ctrl = new AbortController()
    detailAbortRef.current = ctrl
    await loadPostDetail(postId, ctrl.signal, { preserveOnError: true, resetWindow: false })
  }

  const refreshByHand = () => loadBoard('manual')

  const handleToggleCreatePost = () => {
    if (!canWriteWorkspaceContent(authSession.peek())) return
    if (showCreate) {
      const uploading = postAttachmentsRef.current.filter((item) => item.status === 'uploading')
      if (uploading.length > 0) {
        revokeComposerPreviews(uploading)
        setPostAttachments((prev) => prev.filter((item) => item.status !== 'uploading'))
      }
      setShowCreate(false)
    } else {
      setShowCreate(true)
    }
  }

  const handleCreatePost = async (e: SyntheticEvent) => {
    e.preventDefault()
    const cur = authSession.peek()
    if (!canWriteWorkspaceContent(cur)) return
    if (hasUploadingAttachments(postAttachmentsRef.current)) {
      setFeedback({ kind: 'err', message: '첨부 파일 업로드가 완료된 뒤 게시하세요.' })
      return
    }
    if (hasFailedAttachments(postAttachmentsRef.current)) {
      setFeedback({ kind: 'err', message: '업로드에 실패한 첨부 파일을 재시도하거나 제거한 뒤 게시하세요.' })
      return
    }
    const readyAtts = readyAttachmentsOf(postAttachmentsRef.current)
    if (!newTitle.trim() || !newBody.trim()) {
      setFeedback({ kind: 'err', message: '제목과 본문을 입력하세요.' })
      return
    }
    const startEpoch = currentSessionEpoch()
    setBusy(true)
    setFeedback(null)
    const body: Record<string, unknown> = {
      title: newTitle.trim(),
      content: newBody.trim(),
      author: boardActorForSession(cur),
    }
    if (newHearth.trim()) body.hearth = newHearth.trim()
    if (readyAtts.length > 0) {
      body.attachment_ids = readyAtts.map((a) => a.attachment_id || a.id)
    }
    const res = await apiMutate<unknown>('POST', '/api/v1/tools/masc_board_post', body)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `게시글 작성 실패: ${res.error.message}` })
      return
    }
    setNewTitle('')
    setNewBody('')
    revokeComposerPreviews(postAttachmentsRef.current)
    setPostAttachments([])
    setShowCreate(false)
    setFeedback(null)
    pushShellToast('게시글을 작성했습니다.', 'success')
    resourceCache.invalidateTopic('board')
    await loadBoard('manual')
  }

  const handleReply = async (e: SyntheticEvent) => {
    e.preventDefault()
    const cur = authSession.peek()
    if (!canWriteWorkspaceContent(cur)) return
    const view = replyViewRef.current
    if (hasUploadingAttachments(replyAttachmentsRef.current)) {
      setFeedback({ kind: 'err', message: '첨부 파일 업로드가 완료된 뒤 등록하세요.' })
      return
    }
    if (hasFailedAttachments(replyAttachmentsRef.current)) {
      setFeedback({ kind: 'err', message: '업로드에 실패한 첨부 파일을 재시도하거나 제거한 뒤 등록하세요.' })
      return
    }
    if (!activePost || view?.postId !== activePost.id) return
    if (!replyText.trim()) {
      setFeedback({ kind: 'err', message: '댓글 본문을 입력하세요.' })
      return
    }
    const readyAtts = readyAttachmentsOf(replyAttachmentsRef.current)
    const startEpoch = currentSessionEpoch()
    setBusy(true)
    setFeedback(null)
    const body: Record<string, unknown> = {
      post_id: activePost.id,
      author: boardActorForSession(cur),
      content: replyText.trim(),
    }
    if (replyParentId) body.parent_id = replyParentId
    if (readyAtts.length > 0) {
      body.attachment_ids = readyAtts.map((a) => a.attachment_id || a.id)
    }
    const res = await apiMutate<unknown>('POST', '/api/v1/tools/masc_board_comment', body)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(false)
    if (view !== replyViewRef.current || selectedPostIdRef.current !== activePost.id) return
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `댓글 작성 실패: ${res.error.message}` })
      return
    }
    setReplyText('')
    setReplyParentId(null)
    revokeComposerPreviews(replyAttachmentsRef.current)
    setReplyAttachments([])
    setFeedback(null)
    pushShellToast('댓글이 등록되었습니다.', 'success')
    view.commentId = postedCommentId(res.value, activePost.id)
    view.scroll = true
    await refreshActiveDetail(activePost.id)
  }

  const handleVotePost = async (postId: string, direction: 'up' | 'down') => {
    const cur = authSession.peek()
    if (!canWriteWorkspaceContent(cur)) return
    const startEpoch = currentSessionEpoch()
    setBusy(true)
    const res = await apiMutate<unknown>('POST', '/api/v1/tools/masc_board_vote', {
      post_id: postId,
      direction,
      voter: boardActorForSession(cur),
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `투표 실패: ${res.error.message}` })
      return
    }
    resourceCache.invalidateTopic('board')
    await loadBoard('manual')
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (selectedPostIdRef.current === postId) await refreshActiveDetail(postId)
  }

  const handleVoteComment = async (commentId: string, direction: 'up' | 'down') => {
    const cur = authSession.peek()
    if (!canWriteWorkspaceContent(cur)) return
    const startEpoch = currentSessionEpoch()
    const targetPostId = selectedPostIdRef.current
    setBusy(true)
    const res = await apiMutate<unknown>('POST', '/api/v1/tools/masc_board_comment_vote', {
      comment_id: commentId,
      direction,
      voter: boardActorForSession(cur),
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `댓글 투표 실패: ${res.error.message}` })
      return
    }
    if (targetPostId && selectedPostIdRef.current === targetPostId) {
      await refreshActiveDetail(targetPostId)
    }
  }

  const handleToggleReaction = async (targetType: 'post' | 'comment', targetId: string, emoji: string) => {
    if (!canWriteWorkspaceContent(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    const targetPostId = selectedPostIdRef.current
    setBusy(true)
    const res = await apiMutate<unknown>('POST', '/api/v1/board/reactions', {
      target_type: targetType,
      target_id: targetId,
      emoji,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `반응 변경 실패: ${res.error.message}` })
      return
    }
    if (targetPostId && selectedPostIdRef.current === targetPostId) {
      await refreshActiveDetail(targetPostId)
    }
  }

  const handlePinPost = async (post: BoardPostItem) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    setBusy(true)
    const res = await apiMutate<unknown>('POST', '/api/v1/dashboard/board/pin', {
      post_id: post.id,
      pinned: !post.pinned,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `고정 변경 실패: ${res.error.message}` })
      return
    }
    setFeedback(null)
    pushShellToast(post.pinned ? '고정이 해제되었습니다.' : '게시글이 고정되었습니다.', 'success')
    resourceCache.invalidateTopic('board')
    await loadBoard('manual')
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (selectedPostIdRef.current === post.id) await refreshActiveDetail(post.id)
  }

  const handleDeletePost = async (postId: string) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    setBusy(true)
    const res = await apiMutate<unknown>('POST', '/api/v1/dashboard/board/delete', { post_id: postId })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `게시글 삭제 실패: ${res.error.message}` })
      return
    }
    setFeedback(null)
    pushShellToast(`게시글 ${postId} 삭제 완료`, 'success')
    setSelectedPostId((cur) => (cur === postId ? null : cur))
    resourceCache.invalidateTopic('board')
    await loadBoard('manual')
  }

  const TOP_HEARTH_CHIP_LIMIT = 6
  const allHearthOptions = useMemo(() => {
    const sortedHearths = [...bundle.hearths]
      .sort((a, b) => b.count - a.count || a.name.localeCompare(b.name))
      .map((h) => ({ key: `h:${h.name}`, value: h.name, label: `#${h.name}`, count: h.count, title: h.name }))
    const subBoardItems = bundle.subBoards.map((sb) => ({
      key: `sb:${sb.id}`,
      value: sb.slug,
      label: `/${sb.slug}`,
      count: sb.postCount,
      title: sb.description || sb.name,
    }))
    return [...sortedHearths, ...subBoardItems]
  }, [bundle.hearths, bundle.subBoards])

  const visibleHearthChips = useMemo(() => {
    const top = allHearthOptions.slice(0, TOP_HEARTH_CHIP_LIMIT)
    if (selectedHearth && !top.some((item) => item.value === selectedHearth)) {
      const activeOption = allHearthOptions.find((item) => item.value === selectedHearth)
      if (activeOption) return [...top, activeOption]
    }
    return top
  }, [allHearthOptions, selectedHearth])

  const overflowHearthCount = Math.max(0, allHearthOptions.length - TOP_HEARTH_CHIP_LIMIT)
  // A phone picks a Hearth from the one list that holds them all, beside the other filters.
  const mobile = isMobileViewport.value

  foldedFeedRef.current = foldedFeed
  useEffect(() => {
    if (!canReadBoard) return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null) return
      const items = foldedFeedRef.current
      if (items.length === 0) return
      const selectedIdx = items.findIndex((entry) => entry.head.id === selectedPostIdRef.current)
      const currentIdx = kbdCursorRef.current !== null && kbdCursorRef.current >= 0 && kbdCursorRef.current < items.length
        ? kbdCursorRef.current
        : selectedIdx
      if (action === 'enter') {
        const targetIdx = currentIdx >= 0 ? currentIdx : 0
        const entry = items[targetIdx]
        if (!entry) return
        event.preventDefault()
        setKbdCursorIndex(targetIdx)
        setSelectedPostId(entry.head.id)
        return
      }
      const nextIdx = action === 'home'
        ? 0
        : action === 'end'
          ? items.length - 1
          : currentIdx < 0
            ? 0
            : Math.max(0, Math.min(items.length - 1, currentIdx + action))
      event.preventDefault()
      setKbdCursorIndex(nextIdx)
      scrollVlistIndexIntoView(boardMasterRef.current?.querySelector<HTMLElement>('.vlist'), nextIdx, items.length, 84, 480)
      boardListRef.current?.focusIndex(nextIdx)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [canReadBoard])

  const renderNowBucketMs = Math.floor(Date.now() / 15_000) * 15_000
  const getBoardRowKey = useCallback((e: FoldedBoardEntry) => e.head.id, [])
  const renderBoardRow = useCallback((entry: FoldedBoardEntry, index: number) => {
    const p = entry.head
    return html`
      <button
        type="button"
        className="kn-row-btn kn-board-row"
        data-selected=${selectedPostId === p.id ? 'true' : 'false'}
        data-kbd-cursor=${index === kbdCursorIndex ? 'true' : undefined}
        onFocus=${(e: ReactFocusEvent<HTMLButtonElement>) => {
          if (e.relatedTarget instanceof HTMLElement && e.currentTarget.closest('.vlist')?.contains(e.relatedTarget)) {
            setKbdCursorIndex(index)
          }
        }}
        onClick=${() => {
          setKbdCursorIndex(index)
          setSelectedPostId(p.id)
        }}
      >
        <div className="kn-row-top">
          <span className="kn-row-title">
            ${p.pinned ? '📌 ' : ''}${p.title}
          </span>
          ${p.hearth && html`<span className="kn-badge">#${p.hearth}</span>`}
        </div>
        <div className="kn-row-meta">
          <${KeeperBadge} id=${p.author} />
          <span className="tnum">▲ ${p.votes}</span>
          <span className="tnum">💬 ${p.commentCount}</span>
          ${p.attachments.length > 0 && html`<span className="tnum" aria-label=${`첨부 ${p.attachments.length}개`}>📎 ${p.attachments.length}</span>`}
          <span>${formatRelativeTime(p.updatedAt || p.createdAt, renderNowBucketMs)}</span>
          ${renderAudienceBadges(p.audience, true)}
          ${entry.predecessors.length > 0 && html`
            <span className="kn-badge kn-badge--info">계승 체인 +${entry.predecessors.length}</span>
          `}
        </div>
      </button>
    `
  }, [selectedPostId, kbdCursorIndex, renderNowBucketMs])

  const masterPane = useMemo(() => {
    // The feed holds the newest BOARD_FEED_LIMIT posts and the search looks only there. A phone
    // says so in the search field instead of a note above the list.
    const searchHint = mobile && bundle.hasMore ? `최근 ${BOARD_FEED_LIMIT}건에서 검색…` : '제목, 본문, 작성자 검색…'
    const emptyText = query.trim() !== '' && bundle.hasMore
      ? `최근 ${BOARD_FEED_LIMIT}건 안에 맞는 글이 없습니다.`
      : '표시할 게시글이 없습니다.'
    // A phone puts the search first, on screen and for the keyboard and reader alike.
    const searchField = html`
      <input
        type="search"
        className="kn-input"
        data-shortcut-search="true"
        placeholder=${searchHint}
        value=${query}
        onInput=${(e: SyntheticEvent) => setQuery((e.target as HTMLInputElement).value)}
        onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
          if (!isDismissEscape(e)) return
          if (query !== '') {
            e.preventDefault()
            e.stopPropagation()
            setQuery('')
          } else {
            e.currentTarget.blur()
          }
        }}
        aria-label="게시판 검색"
      />
    `
    // A phone names the list by its tab above and puts these buttons beside the search.
    const createFace = createButtonFace(mobile, showCreate, '새 글')
    const headButtons = html`
      ${canWriteBoard && html`
        <button type="button" className=${createFace.className} aria-label=${createFace.ariaLabel} onClick=${handleToggleCreatePost}>
          ${createFace.content}
        </button>
      `}
      <${RefreshButton} onRefresh=${refreshByHand} icon=${refreshIcon(mobile)} />
    `
    return html`
    <div ref=${boardMasterRef} className="kn-pane-col">
      ${mobile ? html`<h2 className="sr-only">Board (${foldedFeed.length})</h2>` : html`
        <div className="kn-pane-head">
          <h2 className="kn-pane-title">Board <span className="kn-count">(${foldedFeed.length})</span></h2>
          <div className="kn-actions">${headButtons}</div>
        </div>
      `}

      <div className="kn-filter-bar kn-board-filter-bar">
        ${mobile && html`<div className="list-head-row">${searchField}${headButtons}</div>`}
        <div className="kn-toolbar">
          <div className="kn-chips" role="group" aria-label="피드 신호 필터">
            <button
              type="button"
              className="btn-ghost btn-sm"
              aria-pressed=${signalOnly}
              onClick=${() => setSignalOnly(true)}
            >
              신호 글만
            </button>
            <button
              type="button"
              className="btn-ghost btn-sm"
              aria-pressed=${!signalOnly}
              onClick=${() => setSignalOnly(false)}
            >
              전체 글
            </button>
          </div>
          <select
            className="kn-select"
            value=${sortBy}
            onChange=${(e: SyntheticEvent) => setSortBy((e.target as HTMLSelectElement).value as 'recent' | 'hot' | 'trending' | 'discussed')}
            aria-label="정렬 기준"
          >
            <option value="recent">최신순</option>
            <option value="hot">인기순</option>
            <option value="trending">트렌딩</option>
            <option value="discussed">댓글순</option>
          </select>
        </div>

        ${!mobile && searchField}

        ${(allHearthOptions.length > 0 || selectedHearth !== '') && html`
          <div className="kn-hearth-bar">
            ${!mobile && html`<div className="kn-hearth-strip" role="group" aria-label="Hearth 및 Sub-board 필터">
              <button
                type="button"
                className="btn-ghost btn-sm"
                aria-pressed=${selectedHearth === ''}
                onClick=${() => setSelectedHearth('')}
              >
                전체 Hearth
              </button>
              ${visibleHearthChips.map((item) => html`
                <button
                  key=${item.key}
                  type="button"
                  className="btn-ghost btn-sm"
                  aria-pressed=${selectedHearth === item.value}
                  onClick=${() => setSelectedHearth(item.value)}
                  title=${item.title}
                >
                  ${item.label} <span className="kn-count">${item.count}</span>
                </button>
              `)}
            </div>`}
            ${(mobile || overflowHearthCount > 0) && html`
              <select
                className="kn-select kn-hearth-select"
                aria-label="전체 Hearth 선택"
                value=${selectedHearth}
                onChange=${(e: SyntheticEvent) => setSelectedHearth((e.target as HTMLSelectElement).value)}
              >
                <option value="">${mobile ? '전체 Hearth' : `더보기 (+${overflowHearthCount})`}</option>
                ${selectedHearth !== '' && !allHearthOptions.some((item) => item.value === selectedHearth) && html`
                  <option value=${selectedHearth}>${selectedHearth}</option>
                `}
                ${allHearthOptions.map((item) => html`
                  <option key=${item.key} value=${item.value}>
                    ${item.label} (${item.count})
                  </option>
                `)}
              </select>
            `}
          </div>
        `}
      </div>

      ${showCreate && canWriteBoard && html`
        <form className="kn-section kn-inset" onSubmit=${handleCreatePost}>
          <h3 className="kn-section-title">새 게시글 작성</h3>
          <input
            type="text"
            className="kn-input"
            required
            placeholder="제목"
            value=${newTitle}
            onInput=${(e: SyntheticEvent) => setNewTitle((e.target as HTMLInputElement).value)}
          />
          <input
            type="text"
            className="kn-input"
            placeholder="Hearth / Sub-board (선택, 예: engineering)"
            value=${newHearth}
            onInput=${(e: SyntheticEvent) => setNewHearth((e.target as HTMLInputElement).value)}
          />
          <${AttachmentComposer}
            items=${postAttachments}
            onChange=${setPostAttachments}
            disabled=${busy}
            triggerLabel="이미지 · 파일 첨부"
            onError=${(message: string) => setFeedback({ kind: 'err', message })}
          >
            <textarea
              className="kn-textarea"
              required
              placeholder="Markdown 본문 (필수 · 이미지 붙여넣기/드롭 지원 · ⌘↵ 게시)"
              value=${newBody}
              onInput=${(e: SyntheticEvent) => setNewBody((e.target as HTMLTextAreaElement).value)}
              onKeyDown=${(e: ReactKeyboardEvent) => {
                if (isImeComposing(e)) return
                if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && !busy) {
                  e.preventDefault()
                  void handleCreatePost(e)
                }
              }}
            />
          <//>
          <div className="kn-actions">
            <button
              type="submit"
              className="btn-primary"
              disabled=${busy || !newTitle.trim() || !newBody.trim() || hasUploadingAttachments(postAttachments) || hasFailedAttachments(postAttachments)}
            >
              게시
            </button>
            <button
              type="button"
              className="btn-ghost"
              onClick=${() => {
                revokeComposerPreviews(postAttachmentsRef.current)
                setPostAttachments([])
                setShowCreate(false)
              }}
            >
              취소
            </button>
          </div>
        </form>
      `}

      ${loadError && html`<div className="kn-notice kn-notice--err kn-inset" role="alert">${loadError}</div>`}
      ${bundle.filterError && html`<div className="kn-notice kn-notice--err kn-inset" role="alert">${bundle.filterError}</div>`}

      ${(bundle.signalScanTruncated || (!mobile && (bundle.hasMore || bundle.filteredOutCount > 0))) && html`
        <div className="kn-notice kn-notice--info kn-inset" role="note">
          ${bundle.signalScanTruncated
            ? '신호 필터가 오래된 글 일부를 건너뛰었을 수 있습니다. 전체 글에서 보세요.'
            : bundle.hasMore
              ? `${BOARD_FEED_LIMIT}건까지만 표시합니다.`
              : ''}
          ${bundle.filteredOutCount > 0
            ? `${bundle.signalScanTruncated || bundle.hasMore ? ' · ' : ''}숨긴 글 ${bundle.filteredOutCount}건`
            : ''}
        </div>
      `}

      ${loading && bundle.posts.length === 0
        ? html`<div className="kn-detail-pad"><span className="dtable-absent">게시글 불러오는 중…</span></div>`
        : html`
            <${VirtualList}
              navRef=${boardListRef}
              selectedKey=${selectedPostId}
              scrollParent=${isPhoneOnItsSide.value}
              items=${foldedFeed}
              estimateSize=${84}
              height="100%"
              ariaLabel="게시판 목록"
              keyboardNavigation=${true}
              getItemKey=${getBoardRowKey}
              empty=${html`<div className="kn-detail-pad"><span className="dtable-absent">${emptyText}</span></div>`}
              renderItem=${renderBoardRow}
            />
          `}
    </div>
  `
  }, [
    foldedFeed,
    canWriteBoard,
    showCreate,
    loadBoard,
    signalOnly,
    sortBy,
    query,
    allHearthOptions,
    selectedHearth,
    visibleHearthChips,
    overflowHearthCount,
    mobile,
    newTitle,
    newHearth,
    newBody,
    postAttachments,
    busy,
    loadError,
    bundle.filterError,
    bundle.signalScanTruncated,
    bundle.hasMore,
    bundle.filteredOutCount,
    bundle.posts.length,
    loading,
    selectedPostId,
    getBoardRowKey,
    renderBoardRow,
  ])

  const postMissing = missingPostId !== null && missingPostId === selectedPostId
  const detailPane = postMissing
    ? html`<div className="kn-detail-pad"><span className="dtable-absent" role="status">게시글을 찾지 못했습니다.</span></div>`
    : activePost
    ? html`
        <div className="kn-detail-pad">
          ${feedback && html`<div className="kn-notice kn-notice--err" role="alert">${feedback.message}</div>`}
          ${detailError && html`<div className="kn-notice kn-notice--err" role="alert">${detailError}</div>`}
          <div className="kn-section-head">
            <div className="kn-min-w-0">
              <div className="kn-row-meta">
                <${KeeperBadge} id=${activePost.author} />
                ${renderPostOrigin(activePost)}
                ${activePost.hearth && html`<span className="kn-badge">#${activePost.hearth}</span>`}
                ${renderAudienceBadges(activePost.audience)}
                ${activePost.pinned && html`<span className="kn-badge kn-badge--info">Pinned</span>`}
                <span>${formatRelativeTime(activePost.createdAt)}</span>
                ${activePost.updatedAt && activePost.updatedAt !== activePost.createdAt && html`
                  <span>· 수정 ${formatRelativeTime(activePost.updatedAt)}</span>
                `}
              </div>
              <h2 className="kn-heading">${activePost.title}</h2>
            </div>
            ${canWriteBoard && html`
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-ghost"
                  disabled=${busy}
                  onClick=${() => void handleVotePost(activePost.id, 'up')}
                >
                  ▲ ${activePost.votes}
                </button>
                <button
                  type="button"
                  className="btn-ghost"
                  disabled=${busy}
                  onClick=${() => void handleVotePost(activePost.id, 'down')}
                  aria-label="비추천"
                >
                  ▼
                </button>
                ${canAdminBoard && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    disabled=${busy}
                    onClick=${() => void handlePinPost(activePost)}
                  >
                    ${activePost.pinned ? '고정 해제' : '고정'}
                  </button>
                  <button
                    type="button"
                    ref=${deleteButtonRef}
                    className="kn-btn-danger"
                    disabled=${busy}
                    aria-expanded=${deleteAskedFor === activePost.id ? 'true' : 'false'}
                    onClick=${() => setDeleteAskedFor(activePost.id)}
                  >
                    삭제
                  </button>
                `}
              </div>
            `}
          </div>
          ${canAdminBoard && deleteAskedFor === activePost.id && html`
            <div role="alertdialog" aria-label="게시글 삭제 확인" data-testid="board-delete-confirm"
              className="kn-notice kn-notice--err kn-delete-confirm">
              <span>이 글을 지웁니다. 되돌릴 수 없습니다.</span>
              <div className="kn-actions">
                <button type="button" className="btn-ghost" autoFocus=${true} onClick=${() => {
                  setDeleteAskedFor(null)
                  deleteButtonRef.current?.focus()
                }}>취소</button>
                <button
                  type="button"
                  className="kn-btn-danger"
                  disabled=${busy}
                  onClick=${() => {
                    setDeleteAskedFor(null)
                    void handleDeletePost(activePost.id)
                  }}
                >
                  삭제 확인
                </button>
              </div>
            </div>
          `}

          ${activeEntry && activeEntry.predecessors.length > 0 && html`
            <section className="kn-section" aria-label="접힌 계승 체인">
              <div className="kn-section-head">
                <span className="kn-section-title">Succession Chain (${activeEntry.predecessors.length}개 이전 글 접힘)</span>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => setExpandedChainHeads((prev) => ({
                    ...prev,
                    [activePost.id]: !prev[activePost.id],
                  }))}
                >
                  ${expandedChainHeads[activePost.id] ? '접기' : '이전 체인 펼치기'}
                </button>
              </div>
              ${expandedChainHeads[activePost.id] && html`
                <div className="kn-stack-1">
                  ${activeEntry.predecessors.map((pred) => html`
                    <div key=${pred.id} className="kn-card-row">
                      <button type="button" className="kn-row-btn" onClick=${() => setSelectedPostId(pred.id)}>
                        <span className="kn-row-top">
                          <span className="kn-row-title">${pred.title}</span>
                          <span className="kn-badge kn-badge--idle">Superseded</span>
                        </span>
                        <span className="kn-row-meta mono">${pred.id}</span>
                      </button>
                      ${pred.closed?.summary && html`<${MarkdownContent} class="kn-body-sm" text=${pred.closed.summary} />`}
                    </div>
                  `)}
                </div>
              `}
            </section>
          `}

          <article>
            <${MarkdownContent} text=${activePost.body} document />
            ${activePost.attachments.length > 0 && html`
              <${AttachmentGallery}
                attachments=${activePost.attachments}
                workspaceEpoch=${currentSessionEpoch()}
                originContext=${canWriteBoard ? {
                  kind: 'board',
                  postId: activePost.id,
                  onPosted: () => void refreshActiveDetail(activePost.id),
                } : undefined}
              />
            `}
            <${BoardTypedMediaList} media=${activePost.typedMedia} workspaceEpoch=${currentSessionEpoch()} />
          </article>

          <${ReactionBar}
            reactions=${activePost.reactions}
            supportedEmojis=${activePost.supportedReactionEmojis}
            disabled=${busy || !canWriteBoard}
            readOnly=${!canWriteBoard}
            onToggle=${(emoji: string) => void handleToggleReaction('post', activePost.id, emoji)}
          />

          <section className="kn-section" aria-label="댓글 스레드">
            <h3 className="kn-section-title">
              Comments (${activeDetail ? `${activeDetail.comments.length}${activeDetail.commentPage && activeDetail.commentPage.total > activeDetail.comments.length ? ` / ${activeDetail.commentPage.total}` : ''}` : activePost.commentCount})
            </h3>
            ${detailLoading && !activeDetail && html`<span className="dtable-absent">댓글 불러오는 중…</span>`}
            ${activeDetail && visibleComments.length === 0 && html`<span className="dtable-absent">아직 댓글이 없습니다.</span>`}
            ${activeDetail && commentWindowStart > 0 && html`
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => setCommentWindowStart((s) => Math.max(0, s - MAX_RENDERED_COMMENTS))}
                >
                  이전 댓글 보기 (${commentWindowStart}건 접힘)
                </button>
              </div>
            `}
            ${visibleComments.map((c) => html`
              <div key=${c.id} ref=${c.id === focusedComment?.id ? focusedCommentRef : undefined}
                aria-current=${c.id === focusedComment?.id ? 'location' : undefined}
                className=${`kn-comment ${c.parentId ? 'kn-comment--nested' : ''}`.trim()}>
                <div className="kn-row-top">
                  <div className="kn-row-meta">
                    <${KeeperBadge} id=${c.author} />
                    ${renderAudienceBadges(c.audience)}
                    <span>${formatRelativeTime(c.createdAt)}</span>
                  </div>
                  ${!canWriteBoard ? html`<span className="tnum">▲ ${c.votes}</span>` : html`<div className="kn-actions">
                    <button type="button" className="btn-ghost kn-btn-compact" disabled=${busy} onClick=${() => void handleVoteComment(c.id, 'up')}>
                      ▲ ${c.votes}
                    </button>
                    <button type="button" className="btn-ghost kn-btn-compact" disabled=${busy} onClick=${() => void handleVoteComment(c.id, 'down')} aria-label="댓글 비추천">
                      ▼
                    </button>
                    <button
                      type="button"
                      className="btn-ghost kn-btn-compact"
                      onClick=${() => {
                        setReplyParentId(c.id)
                        queueMicrotask(() => {
                          replyTextareaRef.current?.focus()
                          replyTextareaRef.current?.scrollIntoView?.({ block: 'nearest', behavior: 'smooth' })
                        })
                      }}
                    >
                      답글
                    </button>
                  </div>`}
                </div>
                <${MarkdownContent} class="kn-body-md" text=${c.content} document />
                ${c.attachments.length > 0 && html`
                  <${AttachmentGallery}
                    attachments=${c.attachments}
                    workspaceEpoch=${currentSessionEpoch()}
                    compact=${true}
                    originContext=${canWriteBoard ? {
                      kind: 'board',
                      postId: activePost.id,
                      parentCommentId: c.id,
                      onPosted: () => void refreshActiveDetail(activePost.id),
                    } : undefined}
                  />
                `}
                <${ReactionBar}
                  reactions=${c.reactions}
                  supportedEmojis=${activePost.supportedReactionEmojis}
                  disabled=${busy || !canWriteBoard}
                  readOnly=${!canWriteBoard}
                  onToggle=${(emoji: string) => void handleToggleReaction('comment', c.id, emoji)}
                />
              </div>
            `)}
            ${activeDetail && (commentWindowStart + MAX_RENDERED_COMMENTS < activeDetail.comments.length) && html`
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => setCommentWindowStart((s) => Math.min(activeDetail.comments.length - MAX_RENDERED_COMMENTS, s + MAX_RENDERED_COMMENTS))}
                >
                  다음 로드된 댓글 보기
                </button>
              </div>
            `}
            ${activeDetail && activeDetail.commentPage && activeDetail.commentPage.nextOffset !== null && html`
              <div className="kn-actions">
                <button
                  type="button"
                  className="btn-ghost"
                  disabled=${loadingMoreComments || detailRefreshing}
                  onClick=${() => void handleLoadMoreComments()}
                >
                  ${loadingMoreComments
                    ? '댓글 불러오는 중…'
                    : `댓글 더 불러오기 (${activeDetail.comments.length} / ${activeDetail.commentPage.total})`}
                </button>
              </div>
            `}

            <div ref=${commentsEndRef} />

            ${canWriteBoard && html`<form className="kn-reply-form" onSubmit=${handleReply}>
              ${replyParentId && html`
                <div className="kn-notice kn-notice--info">
                  댓글 <span className="mono">${replyParentId}</span>에 답글 작성 중
                  <button type="button" className="btn-ghost kn-btn-ml" onClick=${() => setReplyParentId(null)}>
                    취소
                  </button>
                </div>
              `}
              <${AttachmentComposer}
                items=${replyAttachments}
                onChange=${setReplyAttachments}
                disabled=${busy}
                triggerLabel="댓글 파일 첨부"
                onError=${(message: string) => setFeedback({ kind: 'err', message })}
              >
                <textarea
                  ref=${replyTextareaRef}
                  className="kn-textarea kn-textarea--reply"
                  required
                  placeholder="댓글 내용을 입력하세요 (필수 · Markdown · 이미지 붙여넣기/드롭 · ⌘↵ 등록)…"
                  value=${replyText}
                  onInput=${(e: SyntheticEvent) => setReplyText((e.target as HTMLTextAreaElement).value)}
                  onKeyDown=${(e: ReactKeyboardEvent) => {
                    if (isImeComposing(e)) return
                    if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && !busy && replyText.trim()) {
                      e.preventDefault()
                      void handleReply(e)
                    }
                  }}
                />
              <//>
              <div className="kn-actions">
                <button
                  type="submit"
                  className="btn-primary"
                  disabled=${busy || !replyText.trim() || hasUploadingAttachments(replyAttachments) || hasFailedAttachments(replyAttachments)}
                >
                  댓글 등록
                </button>
              </div>
            </form>`}
          </section>
        </div>
      `
    // A post is selected and is not there: the pane says whether it is on its way.
    : html`
        <div className="kn-detail-pad">
          ${detailLoading || loading
            ? html`<span className="dtable-absent">게시글 불러오는 중…</span>`
            : html`<div className="kn-notice kn-notice--err" role="alert">${detailError ?? `게시글 ${selectedPostId}을 확인할 수 없습니다.`}</div>`}
        </div>
      `

  return html`
    <${MasterDetail}
      splitId="knowledge-board"
      master=${masterPane}
      detail=${detailPane}
      hasSelection=${selectedPostId !== null}
      selectionKey=${selectedPostId}
      linkedKey=${props.entityId ?? null}
      masterLabel="게시글 목록"
      detailLabel="게시글 상세"
      emptyDetail=${html`<div className="kn-detail-pad"><span className="dtable-absent">게시글을 선택하세요.</span></div>`}
    />
  `
}
