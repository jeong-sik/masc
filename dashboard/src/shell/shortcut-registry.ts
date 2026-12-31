/**
 * The text of the `?` shortcut help. No key is dispatched from here: each screen matches its own
 * keys, and some that work inside one panel only (image zoom, wiki save) are not listed.
 */

import { NAV_ACCESS_COPY, type BilingualCopy, type UiLang, resolveCopy } from '../lib/copy'
import type { WorkspaceId } from '../workspaces/types'

export type ShortcutGroupId =
  | 'navigation'
  | 'actions'
  | 'keeper'
  | 'timeline'
  | 'approval'
  | 'models'
  | 'help'

export interface ShortcutEntry {
  readonly id: string
  readonly group: ShortcutGroupId
  readonly keys: readonly string[]
  readonly label: BilingualCopy
  readonly description: BilingualCopy
  readonly keywords: readonly string[]
  readonly workspaces?: readonly WorkspaceId[]
}

export interface ShortcutGroupMeta {
  readonly id: ShortcutGroupId
  readonly label: BilingualCopy
  readonly contextWorkspaces?: readonly WorkspaceId[]
}

export const SHORTCUT_GROUPS: readonly ShortcutGroupMeta[] = Object.freeze([
  { id: 'navigation', label: { ko: '전역 탐색', en: 'Navigation' } },
  { id: 'keeper', label: { ko: 'Keeper · 집중 모드', en: 'Keeper & Focus' }, contextWorkspaces: ['keepers'] },
  { id: 'timeline', label: { ko: '목록 · 타임라인', en: 'Lists & Timeline' }, contextWorkspaces: ['lanes', 'work', 'keepers', 'knowledge', 'observability', 'account'] },
  { id: 'approval', label: { ko: '빠른 승인 · 거절', en: 'Fast Approval' }, contextWorkspaces: ['work'] },
  { id: 'models', label: { ko: '모델', en: 'Models' }, contextWorkspaces: ['models'] },
  { id: 'actions', label: { ko: '패널 · 오버레이', en: 'Panels & Overlays' } },
  { id: 'help', label: { ko: '도움말', en: 'Help' } },
])

export const SHORTCUT_REGISTRY: readonly ShortcutEntry[] = Object.freeze([
  {
    id: 'nav-trunks',
    group: 'navigation',
    keys: ['1', '–', '6'],
    label: { ko: '작업 공간 전환', en: 'Switch workspace' },
    description: {
      ko: '1 Lanes · 2 작업 · 3 Keepers · 4 지식 · 5 관측 · 6 모델로 즉시 이동합니다.',
      en: 'Jump to 1 Lanes, 2 Work, 3 Keepers, 4 Knowledge, 5 Observability, or 6 Models.',
    },
    keywords: ['1', '2', '3', '4', '5', '6', 'lanes', 'work', 'keepers', 'knowledge', 'observability', 'models', '작업 공간', '워크스페이스', '이동'],
  },
  {
    id: 'nav-subtabs',
    group: 'navigation',
    keys: ['[', ']'],
    label: { ko: '상위 탭 이전 · 다음', en: 'Previous / next top tab' },
    description: {
      ko: '현재 작업 공간의 잠기지 않은 L1 탭(또는 Keeper 5개 그룹)을 순환합니다.',
      en: 'Cycle unlocked L1 tabs in the current workspace (or the 5 Keeper groups).',
    },
    keywords: ['[', ']', 'bracket', 'tab', 'subtab', '이전', '다음', '탭'],
  },
  {
    id: 'nav-search',
    group: 'navigation',
    keys: ['/'],
    label: { ko: '현재 화면 검색 포커스', en: 'Focus screen search' },
    description: {
      ko: '현재 화면의 기본 검색·필터 입력창으로 포커스를 이동합니다.',
      en: 'Move focus to the primary search or filter input on the active screen.',
    },
    keywords: ['/', 'slash', 'search', 'filter', '검색', '필터', '찾기'],
  },
  {
    id: 'nav-settings',
    group: 'navigation',
    keys: [','],
    label: { ko: '설정', en: 'Settings' },
    description: {
      ko: '설정(/settings)으로 이동합니다.',
      en: 'Open Settings (/settings).',
    },
    keywords: [',', 'comma', 'settings', 'config', '설정', 'toml'],
  },
  {
    id: 'nav-rail',
    group: 'navigation',
    keys: ['b'],
    label: { ko: '사이드바 접기 · 펼치기', en: 'Toggle sidebar rail' },
    description: {
      ko: '데스크톱 좌측 탐색 레일을 208px ↔ 56px로 전환합니다.',
      en: 'Collapse or expand the left desktop navigation rail.',
    },
    keywords: ['b', 'sidebar', 'rail', '사이드바', '레일', '접기', '펼치기'],
  },
  {
    id: 'action-cmdk',
    group: 'actions',
    keys: ['⌘K'],
    label: { ko: '커맨드 팔레트', en: 'Command palette' },
    description: {
      ko: '화면, 계정, 설정, 테마, 동작을 빠르게 검색해 실행합니다 (Ctrl+K 포함).',
      en: 'Search and run routes, accounts, settings, themes, and actions (or Ctrl+K).',
    },
    keywords: ['cmd', 'ctrl', 'k', 'command', 'palette', '커맨드', '팔레트', '명령'],
  },
  {
    id: 'action-queue-ctx',
    group: 'actions',
    keys: ['⌘T'],
    label: NAV_ACCESS_COPY.queueContext,
    description: {
      ko: '대기열과 컨텍스트 빠른 보기 드로어를 엽니다 (Ctrl+T 포함).',
      en: 'Toggle the Queue & Context quick-peek drawer (or Ctrl+T).',
    },
    keywords: ['cmd', 'ctrl', 't', 'queue', 'context', '대기열', '컨텍스트'],
  },
  {
    id: 'action-incidents',
    group: 'actions',
    keys: ['i'],
    label: NAV_ACCESS_COPY.incidents,
    description: {
      ko: '읽기 전용 과거 장애 이력 드로어를 열고 닫습니다.',
      en: 'Toggle the read-only historical incidents drawer.',
    },
    keywords: ['i', 'incident', 'error', 'alert', '장애', '인시던트', '이력'],
  },
  {
    id: 'keeper-focus',
    group: 'keeper',
    keys: ['Alt+B'],
    label: { ko: 'Keeper 목록 집중 모드', en: 'Toggle Keeper roster focus' },
    description: {
      ko: '좌측 Keeper 목록을 접어 대화·작업 공간·설정 폭을 넓힙니다.',
      en: 'Collapse the Keeper roster pane to widen chat, workspace, and settings.',
    },
    keywords: ['alt', 'b', 'keeper', 'roster', 'zen', 'focus', '목록', '집중'],
    workspaces: ['keepers'],
  },
  {
    id: 'approval-fast',
    group: 'approval',
    keys: ['Y', 'N'],
    label: { ko: '빠른 승인 · 거절', en: 'Fast approve / deny' },
    description: {
      ko: '대기 중인 도구 승인 요청을 즉시 승인하거나 거절합니다 (한글 자판에서는 Shift+Y / Shift+N, 입력 중에는 Alt+Y / Alt+N).',
      en: 'Approve or deny the head tool approval request (Shift+Y / Shift+N on a Korean keyboard, Alt+Y / Alt+N while typing).',
    },
    keywords: ['y', 'n', 'shift', 'alt', 'approve', 'deny', 'hitl', '승인', '거절', 'inbox'],
    workspaces: ['work'],
  },
  {
    id: 'approval-jump',
    group: 'approval',
    keys: ['Shift+J'],
    label: { ko: '기다리는 승인 · 질문 열기', en: 'Open the waiting item' },
    description: {
      ko: '기다리는 질문을 지금 화면에서 펼치고, 다른 항목은 「승인 · 질문」 화면에서 엽니다 (입력 중에는 Alt+J).',
      en: 'Unfold the waiting question on this screen, or open any other item in Inbox (Alt+J while typing).',
    },
    keywords: ['j', 'shift', 'alt', 'inbox', 'ask', 'approval', 'gate', '답변', '인박스', '질문'],
    workspaces: ['work'],
  },
  {
    id: 'list-jk',
    group: 'timeline',
    keys: ['j', 'k'],
    label: { ko: '목록 · 타임라인 이동', en: 'Move through list / timeline' },
    description: {
      ko: '다음·이전 항목으로 커서를 이동합니다 (↓ / ↑, 한글 IME 조합 상태에서도 동작, 대화 입력칸에서는 Esc 를 누른 뒤).',
      en: 'Move the cursor to next or previous items (or ArrowDown / ArrowUp; IME-safe; after Esc in the message box).',
    },
    keywords: ['j', 'k', 'arrow', 'list', 'timeline', '이동', '커서', '타임라인', '목록'],
    workspaces: ['lanes', 'work', 'keepers', 'knowledge', 'observability', 'account'],
  },
  {
    id: 'timeline-filter',
    group: 'timeline',
    keys: ['f'],
    label: { ko: '타임라인 필터 접기 · 펼치기', en: 'Toggle timeline filters' },
    description: {
      ko: '커넥터 타임라인의 상세 필터 막대를 접거나 펼칩니다.',
      en: 'Expand or collapse the connector timeline detailed filter bar.',
    },
    keywords: ['f', 'filter', 'timeline', '필터', '타임라인', '접기', '펼치기'],
    workspaces: ['keepers'],
  },
  {
    id: 'design-drafts',
    group: 'timeline',
    keys: ['←', '→', '1', '–', '5', 'Space'],
    label: { ko: '디자인 시안 넘기기', en: 'Turn to a draft' },
    description: {
      ko: '디자인 보드에서 다른 시안을 앞에 놓습니다. 스페이스를 누르고 있는 동안에는 두 시안이 자리를 바꿉니다.',
      en: 'On the design board, bring another draft. While Space is held, two drafts change places.',
    },
    keywords: ['arrow', 'space', 'design', 'draft', 'board', '디자인', '시안', '보드', '스페이스'],
    workspaces: ['lanes'],
  },
  {
    id: 'knowledge-tabs',
    group: 'timeline',
    keys: ['Alt+[', 'Alt+]', 'Alt+W'],
    label: { ko: '문서 탭 이전 · 다음 · 닫기', en: 'Previous, next or close document tab' },
    description: {
      ko: 'Wiki와 산출물에서 열린 문서 탭을 넘기거나 보고 있는 탭을 닫습니다. 글을 쓰는 동안과 휴대폰에서는 동작하지 않습니다.',
      en: 'In Wiki and Artifacts, turn through the open document tabs or close the one being read. Not while typing, and not on a phone.',
    },
    keywords: ['alt', '[', ']', 'w', 'bracket', 'tab', 'close', 'document', 'wiki', 'artifact', '탭', '문서', '닫기', '산출물'],
    workspaces: ['knowledge'],
  },
  {
    id: 'models-move',
    group: 'models',
    keys: ['Alt+←', 'Alt+→'],
    label: { ko: '모델 · 계정 순서 바꾸기', en: 'Move a model or an account' },
    description: {
      ko: '초점이 있는 모델을 앞이나 뒤로 옮깁니다. 계정은 Alt+↑ / Alt+↓ 로 옮깁니다.',
      en: 'Move the focused model earlier or later. Accounts move with Alt+↑ / Alt+↓.',
    },
    keywords: ['alt', 'arrow', 'move', 'order', 'model', 'account', '모델', '계정', '순서', '이동'],
    workspaces: ['models'],
  },
  {
    id: 'models-undo',
    group: 'models',
    keys: ['u'],
    label: { ko: '모델 설정 되돌리기', en: 'Undo a model change' },
    description: {
      ko: '마지막으로 저장한 모델 설정을 되돌립니다. 다시 누르면 그 앞의 것도 되돌립니다.',
      en: 'Take back the last model change that was saved. Press it again for the one before.',
    },
    keywords: ['u', 'undo', 'revert', 'model', '되돌리기', '모델'],
    workspaces: ['models'],
  },
  {
    id: 'models-redo',
    group: 'models',
    keys: ['Shift+U'],
    label: { ko: '되돌린 모델 설정 다시 적용', en: 'Redo a model change' },
    description: {
      ko: '되돌린 모델 설정을 다시 적용합니다.',
      en: 'Make the model change again that was taken back.',
    },
    keywords: ['u', 'shift', 'redo', 'model', '다시 적용', '모델'],
    workspaces: ['models'],
  },
  {
    id: 'help-modal',
    group: 'help',
    keys: ['?'],
    label: { ko: '단축키 도움말', en: 'Keyboard shortcuts help' },
    description: {
      ko: '단축키 도움말 창을 열거나 닫습니다.',
      en: 'Open or close this keyboard shortcuts cheat sheet.',
    },
    keywords: ['?', 'help', 'shortcut', 'keymap', '도움말', '단축키'],
  },
])

export interface OrderedShortcutGroup {
  readonly id: ShortcutGroupId
  readonly label: string
  readonly isContextHighlighted: boolean
  readonly entries: readonly ShortcutEntry[]
}

export function groupShortcutsForContext(
  workspace: WorkspaceId | null,
  lang: UiLang,
  query = '',
  subroute?: string,
): readonly OrderedShortcutGroup[] {
  const normalized = query.trim().toLowerCase()

  const matches = (entry: ShortcutEntry): boolean => {
    if (!normalized) return true
    const haystack = [
      ...entry.keys,
      entry.label.ko,
      entry.label.en,
      entry.description.ko,
      entry.description.en,
      ...entry.keywords,
    ].join(' ').toLowerCase()
    return haystack.includes(normalized)
  }

  const isContextGroup = (meta: ShortcutGroupMeta): boolean => {
    if (workspace === null) return false
    if (meta.id === 'timeline' && workspace === 'observability') {
      return subroute === 'logs'
    }
    return Boolean(meta.contextWorkspaces?.includes(workspace))
  }

  const rawGroups: OrderedShortcutGroup[] = SHORTCUT_GROUPS
    .map((meta) => {
      const entries = SHORTCUT_REGISTRY.filter((entry) => entry.group === meta.id && matches(entry))
      return {
        id: meta.id,
        label: resolveCopy(meta.label, lang),
        isContextHighlighted: isContextGroup(meta),
        entries,
      }
    })
    .filter((group) => group.entries.length > 0)

  // When no route-specific group applies (e.g. Pulse, Lanes, Settings, Account),
  // highlight Global Navigation at top instead of a misleading list/timeline group.
  const hasSpecificContext = rawGroups.some((group) => group.isContextHighlighted)
  const groups = hasSpecificContext || workspace === null
    ? rawGroups
    : rawGroups.map((group) =>
        group.id === 'navigation' ? { ...group, isContextHighlighted: true } : group,
      )

  return groups.sort((a, b) => Number(b.isContextHighlighted) - Number(a.isContextHighlighted))
}
