/**
 * Keeper Chat `/` Slash Commands & `@` Mention Items.
 *
 * Every slash command wires to a real existing dashboard/server capability (zero stubs).
 * `@` mentions surface warm Keepers + lazily loaded Changed Files (gated by RBAC).
 */

import { useEffect, useRef } from 'react'
import { revokeComposerPreviews } from '../../components/attachments'
import {
  extractCommandTrigger,
  type CommandTriggerMatch,
} from '../../components/primitives/command-search'
import type { SlashCommandItem } from '../../components/primitives/slash-command-menu'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
  type AuthSession,
} from '../../core/auth'
import { keeperRosterSources } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { isUuid } from '../../lib/uuid'
import { keeperPath } from '../../routes/paths'
import { navigate } from '../../routes/router'
import {
  pendingApprovals,
  pendingGateApprovals,
  pushShellToast,
  type ShellToastTone,
} from '../../shell/shell-state'
import {
  canAccessKeeperChat,
  canAccessKeeperPrivateContent,
  canAdminOperatorKeeper,
} from './keeper-access'
import {
  folderChangesKey,
  loadFolderChanges,
  loadWorkFolders,
  workFoldersKey,
  type ChangeKind,
  type FolderChanges,
  type UncommittedKind,
  type WorkFolders,
} from './keeper-changed-files-api'
import { chatApprovalsOf } from './keeper-chat-approvals'
import type { KeeperChatDraft } from './keeper-chat-draft'
import type { SendIntent } from './keeper-chat-send'
import { NOT_STARTED_LABEL, keeperPhaseLabel, parseKeeperPhase } from './keeper-health'
import {
  interruptKeeperTurnAction,
  pauseKeeperAction,
  resumeKeeperAction,
} from './keeper-lifecycle-api'
import { actionNotice, failedAction, type KeeperActionNotice } from './keeper-lifecycle-feedback'
import { loadKeeperRoster, type KeeperListing } from './keeper-roster-read'
import type { KeeperRosterItem } from './types'

const MAX_OBSERVED_WORK_FOLDERS = 8

export interface ComposerChangedFileEntry {
  readonly path: string
  readonly kindLabel: string
}

/**
 * Pure: detect an active `/` or `@` trigger at `cursor`, gated on `!isComposing`.
 * `/` is strictly restricted to index 0 so file paths like `src/foo` mid-sentence
 * never open the slash command menu. `@` triggers at index 0 or after whitespace.
 */
export function detectComposerTrigger(
  text: string,
  cursor: number,
  isComposing: boolean,
): CommandTriggerMatch | null {
  if (isComposing) return null
  const match = extractCommandTrigger(text, cursor, ['/', '@'])
  if (match === null) return null
  if (match.trigger === '/' && match.start !== 0) return null
  return match
}

/** Pure: parse a leading `/steer` command from trimmed composer text. */
export function parseSteerSlashCommand(trimmedText: string): { readonly body: string } | null {
  const match = /^\/steer(?:\s+([\s\S]*))?$/.exec(trimmedText)
  if (match === null) return null
  return { body: (match[1] ?? '').trim() }
}

/** Pure: replace `[trigger.start, trigger.end]` in `text` with `token`, ensuring a single trailing space. */
export function replaceComposerToken(
  text: string,
  trigger: CommandTriggerMatch,
  token: string,
): { readonly nextText: string; readonly nextCursor: number } {
  const before = text.slice(0, trigger.start)
  const after = text.slice(trigger.end)
  const hasTrailingSpace = after.startsWith(' ')
  const inserted = hasTrailingSpace ? token : `${token} `
  const nextText = `${before}${inserted}${after}`
  const nextCursor = before.length + token.length + 1
  return { nextText, nextCursor }
}

function toShellToastTone(tone: KeeperActionNotice['tone']): ShellToastTone {
  switch (tone) {
    case 'success': return 'success'
    case 'info': return 'info'
    case 'warn': return 'warning'
    case 'bad': return 'error'
  }
}

function changeKindLabel(kind: UncommittedKind | ChangeKind, committed: boolean): string {
  if (committed) {
    switch (kind) {
      case 'added': return '커밋 · 추가됨'
      case 'modified': return '커밋 · 수정됨'
      case 'deleted': return '커밋 · 삭제됨'
      case 'type_changed': return '커밋 · 형식 변경'
      default: return '커밋됨'
    }
  }
  switch (kind) {
    case 'added': return '추가됨'
    case 'modified': return '수정됨'
    case 'deleted': return '삭제됨'
    case 'type_changed': return '형식 변경'
    case 'new': return '새 파일'
    case 'unmerged': return '충돌'
    case 'repository': return '하위 저장소'
  }
}

/** Pure: extract deduplicated changed file paths from cached `FolderChanges` snapshots. */
export function collectChangedFiles(
  changesList: readonly FolderChanges[],
): readonly ComposerChangedFileEntry[] {
  const seen = new Set<string>()
  const out: ComposerChangedFileEntry[] = []
  for (const changes of changesList) {
    for (const file of changes.uncommitted.files) {
      if (file.path === '' || seen.has(file.path)) continue
      seen.add(file.path)
      out.push({ path: file.path, kindLabel: changeKindLabel(file.change, false) })
    }
    if (changes.committed.kind === 'since_fork') {
      for (const file of changes.committed.changes.files) {
        if (file.path === '' || seen.has(file.path)) continue
        seen.add(file.path)
        out.push({ path: file.path, kindLabel: changeKindLabel(file.change, true) })
      }
    }
  }
  return out
}

export interface BuildKeeperSlashOptions {
  readonly keeper: KeeperRosterItem
  readonly session: AuthSession
  readonly draft: KeeperChatDraft
  readonly pendingApprovalCount: number
  readonly onSubmit: (intent: SendIntent) => Promise<void>
  readonly onInsertToken: (token: string) => void
  readonly onClearTriggerText: (keepFocus?: boolean) => void
  readonly onClearDraft?: () => void
  readonly onOpenBtw?: () => void
  readonly onToggleDebug?: () => void
  readonly onMutated?: () => void
}

/** Pure builder for REAL `/` slash commands (zero stubs; no `/compact`). */
export function buildKeeperSlashCommands(opts: BuildKeeperSlashOptions): readonly SlashCommandItem[] {
  const {
    keeper,
    session,
    draft,
    pendingApprovalCount,
    onSubmit,
    onInsertToken,
    onClearTriggerText,
    onClearDraft,
    onOpenBtw,
    onToggleDebug,
    onMutated,
  } = opts

  const items: SlashCommandItem[] = []
  const canAdminLifecycle = canAdminOperatorKeeper(keeper.ownership, session)
  const canChat = canAccessKeeperChat(keeper.ownership, session)
  const isPaused = keeper.paused || parseKeeperPhase(keeper.phase) === 'paused'
  const canPause = canAdminLifecycle && !keeper.declaration && !keeper.paused && keeper.keepalive_running
  const canResume = canAdminLifecycle && !keeper.declaration && isPaused
  const interruptToken =
    canChat
    && keeper.active_turn?.lane !== 'maintenance'
    && isUuid(keeper.active_turn?.interrupt_token)
      ? keeper.active_turn.interrupt_token
      : null

  items.push(
    {
      id: 'slash:btw',
      label: '/btw',
      category: '대화',
      description: '임시 사이드 질의 열기 (대화 기록 미포함)',
      keywords: ['btw', '사이드', '질의', 'side', 'ephemeral'],
      onSelect: () => {
        onClearTriggerText(false)
        if (onOpenBtw) {
          onOpenBtw()
        } else {
          draft.isSideOpen.value = true
          draft.focusSideOnOpen = true
        }
      },
    },
    {
      id: 'slash:steer',
      label: '/steer',
      category: '대화',
      description: '실행 중인 턴에 끼어들어 바로 전달',
      keywords: ['steer', '끼어들기', '즉시 전달'],
      onSelect: () => onInsertToken('/steer'),
    },
    {
      id: 'slash:approve',
      label: '/승인',
      category: '승인',
      description: pendingApprovalCount > 0
        ? `대기 중인 승인 ${pendingApprovalCount}건 중 맨 위 승인`
        : '대기 중인 승인 없음',
      keywords: ['승인', 'approve', 'ok', 'allow'],
      onSelect: () => {
        draft.text.value = '/승인'
        void onSubmit('queue')
      },
    },
    {
      id: 'slash:deny',
      label: '/거절',
      category: '승인',
      description: pendingApprovalCount > 0
        ? `대기 중인 승인 ${pendingApprovalCount}건 중 맨 위 거절 (사유 입력 가능)`
        : '대기 중인 승인 없음',
      keywords: ['거절', 'deny', 'reject'],
      onSelect: () => onInsertToken('/거절'),
    },
  )

  if (canPause) {
    items.push({
      id: 'slash:pause',
      label: '/pause',
      category: '제어',
      description: `${keeper.name} 일시정지`,
      keywords: ['pause', '일시정지', '멈춤'],
      onSelect: () => {
        onClearTriggerText()
        void (async () => {
          const cur = authSession.peek()
          if (!canAdminOperatorKeeper(keeper.ownership, cur)) return
          const startEpoch = currentSessionEpoch()
          const label = `${keeper.name} 일시정지`
          const res = await pauseKeeperAction(keeper.name)
          if (!isEpochCurrent(startEpoch)) return
          const notice = res.ok ? actionNotice(label, res.value) : failedAction(label, res.error)
          pushShellToast(notice.text, toShellToastTone(notice.tone))
          onMutated?.()
        })()
      },
    })
  }

  if (canResume) {
    items.push({
      id: 'slash:resume',
      label: '/resume',
      category: '제어',
      description: `${keeper.name} 재개`,
      keywords: ['resume', '재개', '다시 시작'],
      onSelect: () => {
        onClearTriggerText()
        void (async () => {
          const cur = authSession.peek()
          if (!canAdminOperatorKeeper(keeper.ownership, cur)) return
          const startEpoch = currentSessionEpoch()
          const label = `${keeper.name} 재개`
          const res = await resumeKeeperAction(keeper.name)
          if (!isEpochCurrent(startEpoch)) return
          const notice = res.ok ? actionNotice(label, res.value) : failedAction(label, res.error)
          pushShellToast(notice.text, toShellToastTone(notice.tone))
          onMutated?.()
        })()
      },
    })
  }

  if (interruptToken !== null) {
    items.push({
      id: 'slash:interrupt',
      label: '/interrupt',
      category: '제어',
      description: '현재 실행 중인 턴 중단 신호 보내기',
      keywords: ['interrupt', '중단', '멈춰', 'stop'],
      onSelect: () => {
        onClearTriggerText()
        void (async () => {
          const cur = authSession.peek()
          if (!canAccessKeeperChat(keeper.ownership, cur)) return
          const startEpoch = currentSessionEpoch()
          const label = `${keeper.name} 턴 중단`
          const res = await interruptKeeperTurnAction(keeper.name, interruptToken)
          if (!isEpochCurrent(startEpoch)) return
          const notice = res.ok ? actionNotice(label, res.value) : failedAction(label, res.error)
          pushShellToast(notice.text, toShellToastTone(notice.tone))
          onMutated?.()
        })()
      },
    })
  }

  items.push(
    {
      id: 'slash:files',
      label: '/files',
      category: '이동 · 보기',
      description: `${keeper.name} 파일 탭 열기`,
      keywords: ['files', '파일', '코드', 'diff'],
      onSelect: () => {
        onClearTriggerText(false)
        navigate(keeperPath(keeper.name, 'files'))
      },
    },
    {
      id: 'slash:memory',
      label: '/memory',
      category: '이동 · 보기',
      description: `${keeper.name} 기억 탭 열기`,
      keywords: ['memory', '기억', '메모리'],
      onSelect: () => {
        onClearTriggerText(false)
        navigate(keeperPath(keeper.name, 'memory'))
      },
    },
  )

  if (onToggleDebug) {
    items.push({
      id: 'slash:debug',
      label: '/debug',
      category: '이동 · 보기',
      description: 'Debug Companion 열기·닫기',
      shortcut: '⌘.',
      keywords: ['debug', 'trace', '디버그', '실행 추적', '패널'],
      onSelect: () => {
        onClearTriggerText()
        onToggleDebug()
      },
    })
  }

  items.push({
    id: 'slash:clear',
    label: '/clear',
    category: '초안',
    description: '입력 초안 비우기 (서버 대화 기록 유지)',
    keywords: ['clear', '비우기', '초안', '지우기', 'reset'],
    onSelect: () => {
      const prevAttachments = draft.attachments.peek()
      if (prevAttachments.length > 0) {
        revokeComposerPreviews(prevAttachments)
        draft.attachments.value = []
      }
      draft.text.value = ''
      draft.problem.value = null
      draft.returned = null
      onClearDraft?.()
    },
  })

  return items
}

/** Pure builder for REAL `@` mention items (Keepers + Changed Files). */
export function buildKeeperMentionItems(opts: {
  readonly keepers: readonly KeeperRosterItem[]
  readonly changedFiles: readonly ComposerChangedFileEntry[]
  readonly onInsertToken: (token: string) => void
}): readonly SlashCommandItem[] {
  const { keepers, changedFiles, onInsertToken } = opts
  const items: SlashCommandItem[] = []

  for (const row of keepers) {
    const phase = row.declaration ? NOT_STARTED_LABEL : keeperPhaseLabel(row.phase)
    items.push({
      id: `mention:keeper:${row.name}`,
      label: `@${row.name}`,
      category: 'Keeper',
      description: row.paused && parseKeeperPhase(row.phase) !== 'paused' ? `${phase} · 일시정지` : phase,
      keywords: [row.name, 'keeper', '키퍼', row.phase],
      onSelect: () => onInsertToken(`@${row.name}`),
    })
  }

  for (const file of changedFiles) {
    items.push({
      id: `mention:file:${file.path}`,
      label: `@${file.path}`,
      category: '변경된 파일',
      description: file.kindLabel,
      keywords: [file.path, ...file.path.split('/'), 'file', '파일'],
      onSelect: () => onInsertToken(`@${file.path}`),
    })
  }

  return items
}

/**
 * Observe warm Keepers, pending approvals, and Changed Files for the composer menu.
 * Lazily fetches work folders + folder changes ONLY on first `@` open when
 * `canAccessKeeperPrivateContent(keeper.ownership, session)` holds.
 */
export function useComposerMenuSources(opts: {
  readonly keeper: KeeperRosterItem
  readonly session: AuthSession
  readonly mentionOpen: boolean
}): {
  readonly pendingApprovalCount: number
  readonly keepers: readonly KeeperRosterItem[]
  readonly changedFiles: readonly ComposerChangedFileEntry[]
} {
  const { keeper, session, mentionOpen } = opts
  const epoch = sessionEpoch.value
  const isMember = canAccessMemberWorkspace(session)
  const canReadPrivate = canAccessKeeperPrivateContent(keeper.ownership, session)

  const pendingApprovalCount = chatApprovalsOf(
    keeper.name,
    pendingApprovals.value,
    pendingGateApprovals.value,
  ).length

  const rosterObs = resourceCache.observe<KeeperListing>(keeperRosterSources.listing).value
  const keepers = isMember && rosterObs.kind === 'value' ? rosterObs.data.rows : []

  const foldersObs = canReadPrivate
    ? resourceCache.observe<WorkFolders>(workFoldersKey(keeper.name)).value
    : null
  const folderPaths = foldersObs?.kind === 'value'
    ? foldersObs.data.folders.slice(0, MAX_OBSERVED_WORK_FOLDERS).map((f) => f.path)
    : []

  const folderChangesList: FolderChanges[] = []
  if (canReadPrivate) {
    for (const folderPath of folderPaths) {
      const obs = resourceCache.observe<FolderChanges>(folderChangesKey(keeper.name, folderPath)).value
      if (obs.kind === 'value') folderChangesList.push(obs.data)
    }
  }

  const changedFiles = collectChangedFiles(folderChangesList)

  const loadedMentionKeyRef = useRef<string | null>(null)

  useEffect(() => {
    if (!mentionOpen) return
    const loadKey = `${epoch}:${keeper.name}:${canReadPrivate ? 'p' : 'n'}`
    if (loadedMentionKeyRef.current === loadKey) return

    const controller = new AbortController()
    const startEpoch = currentSessionEpoch()

    if (isMember && resourceCache.peek<KeeperListing>(keeperRosterSources.listing)?.kind !== 'value') {
      void loadKeeperRoster('mount').catch(() => undefined)
    }

    if (!canReadPrivate) {
      loadedMentionKeyRef.current = loadKey
      return () => {
        controller.abort('composer_mention_closed')
      }
    }

    void (async () => {
      try {
        const foldersRes = await loadWorkFolders(keeper.name, 'mount')
        if (!isEpochCurrent(startEpoch) || controller.signal.aborted) return
        if (foldersRes.kind !== 'value') return
        const targets = foldersRes.data.folders.slice(0, MAX_OBSERVED_WORK_FOLDERS)
        const changesPromises = targets.map((folder) => loadFolderChanges(keeper.name, folder.path, 'mount'))
        loadedMentionKeyRef.current = loadKey
        await Promise.allSettled(changesPromises)
      } catch {
        // Silent background fill: composer stays usable even if git endpoints fail.
      }
    })()

    return () => {
      controller.abort('composer_mention_closed')
    }
  }, [mentionOpen, epoch, keeper.name, isMember, canReadPrivate])

  return { pendingApprovalCount, keepers, changedFiles }
}
