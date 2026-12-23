/**
 * Cross-surface Bilingual UI Copy SSOT (`ko` | `en`) paired with TUI `Say.t`
 * (`lib/masc_tui/core/say.ml`) and `dashboard/design-system/SPEC.md` §7.
 *
 * - Closed language union (`'ko' | 'en'`).
 * - Strict language parser (`parseUiLang` returns `null` for unknown codes).
 * - Closed key tables for workspaces, settings categories, common actions,
 *   feedback states, reload scopes, diff statuses, running-turn activities,
 *   Task states, and the 16 closed `Prompt_block_id` labels.
 */

import { signal } from '@preact/signals-react'

export type UiLang = 'ko' | 'en'

export interface BilingualCopy {
  readonly ko: string
  readonly en: string
}

export const DEFAULT_UI_LANG: UiLang = 'ko'

const uiLangSignal = signal<UiLang | null>(null)

/** Update the reactive UI language signal (called by `userPrefs` on apply/change). */
export function setUiLang(lang: UiLang | null): void {
  uiLangSignal.value = lang
}

/** Strict parser aligned with `Say.lang_of_code` (`lib/masc_tui/core/say.ml`). */
export function parseUiLang(raw: string): UiLang | null {
  switch (raw.trim().toLowerCase()) {
    case 'ko':
    case 'ko-kr':
      return 'ko'
    case 'en':
    case 'en-us':
      return 'en'
    default:
      return null
  }
}

export function currentUiLang(): UiLang {
  // Always read the Preact signal so components calling `tCommon(...)` re-render on language change.
  const reactive = uiLangSignal.value
  if (typeof document !== 'undefined') {
    const attr = document.documentElement.dataset.lang ?? document.documentElement.lang
    const parsedAttr = attr ? parseUiLang(attr) : null
    if (parsedAttr !== null) return parsedAttr
  }
  return reactive ?? DEFAULT_UI_LANG
}

export function resolveCopy(entry: BilingualCopy, lang: UiLang = currentUiLang()): string {
  return lang === 'en' ? entry.en : entry.ko
}

export const WORKSPACE_COPY = Object.freeze({
  pulse: { ko: '펄스', en: 'Pulse' },
  work: { ko: '작업', en: 'Work' },
  knowledge: { ko: '지식', en: 'Knowledge' },
  keepers: { ko: '키퍼', en: 'Keepers' },
  runtime: { ko: '런타임', en: 'Runtime' },
  infra: { ko: '인프라', en: 'Infra' },
  settings: { ko: '설정', en: 'Settings' },
  account: { ko: '계정', en: 'Account' },
} as const satisfies Record<string, BilingualCopy>)

export type WorkspaceCopyKey = keyof typeof WORKSPACE_COPY

/**
 * Dashboard L0 trunk & footer anchor labels (`ko` | `en`).
 * Domain proper nouns (`Lanes`, `Work`, `Keepers`, `Knowledge`, `Pulse`,
 * `Task`, `Goal`, `Board`, `Wiki`, `Add-on`, `Candle`, `Inbox`, `Slack`)
 * follow `SPEC.md` §7.1.1 & §7.4.
 */
export const NAV_TRUNK_COPY = Object.freeze({
  lanes: { ko: 'Lanes', en: 'Lanes' },
  work: { ko: 'Work', en: 'Work' },
  keepers: { ko: 'Keepers', en: 'Keepers' },
  knowledge: { ko: 'Knowledge', en: 'Knowledge' },
  observability: { ko: '관측', en: 'Observability' },
  models: { ko: '모델', en: 'Models' },
  settings: { ko: '설정', en: 'Settings' },
  account: { ko: '계정', en: 'Account' },
} as const satisfies Record<string, BilingualCopy>)

export const NAV_TRUNK_SHORT_COPY = Object.freeze({
  lanes: { ko: 'Lanes', en: 'Lanes' },
  work: { ko: 'Work', en: 'Work' },
  keepers: { ko: '키퍼', en: 'Keepers' },
  knowledge: { ko: '지식', en: 'Knowledge' },
  observability: { ko: '관측', en: 'Obs' },
  models: { ko: '모델', en: 'Models' },
  settings: { ko: '설정', en: 'Set' },
  account: { ko: '계정', en: 'Acct' },
} as const satisfies Record<string, BilingualCopy>)

/** Grouped L1 TopBar subtab labels (`Observability` 10→4, `Account` 9→2). */
export const NAV_SUBTAB_COPY = Object.freeze({
  workflows: { ko: 'Workflows', en: 'Workflows' },
  addons: { ko: 'Add-on', en: 'Add-ons' },
  goals: { ko: 'Goal', en: 'Goals' },
  tasks: { ko: 'Task', en: 'Tasks' },
  schedules: { ko: '예약', en: 'Schedules' },
  inbox: { ko: 'Inbox', en: 'Inbox' },
  candle: { ko: 'Candle', en: 'Candle' },
  board: { ko: 'Board', en: 'Board' },
  wiki: { ko: 'Wiki', en: 'Wiki' },
  artifacts: { ko: '산출물', en: 'Artifacts' },
  memory: { ko: '공유 기억', en: 'Shared Memory' },
  pulse: { ko: 'Pulse', en: 'Pulse' },
  quotas: { ko: '사용량 · 한도', en: 'Usage & Quotas' },
  'model-lanes': { ko: '런타임', en: 'Runtime' },
  sandboxes: { ko: '인프라', en: 'Infra' },
  'account-profile': { ko: '내 계정', en: 'My Account' },
  'account-members': { ko: '접근 관리', en: 'Access Control' },
} as const satisfies Record<string, BilingualCopy>)

/** L2 `<SegmentedControl>` labels inside Observability & Account grouped tabs.
 *  A screen's own title is the name on the menu entry that opens it, so the
 *  screens read it from here and from {@link NAV_SUBTAB_COPY}. */
export const NAV_L2_SEGMENT_COPY = Object.freeze({
  quotas: { ko: '한도 · 실행', en: 'Limits & Live' },
  efficiency: { ko: '비용 · 캐시', en: 'Cost & Cache' },
  'model-lanes': { ko: '모델 라우팅', en: 'Model Routing' },
  tools: { ko: '도구', en: 'Tools' },
  prompts: { ko: '공유 프롬프트', en: 'Shared Prompts' },
  config: { ko: '설정 원문', en: 'Runtime Config' },
  sandboxes: { ko: '샌드박스 · 디스크', en: 'Sandboxes & Disk' },
  repos: { ko: '저장소', en: 'Repos' },
  logs: { ko: '로그', en: 'Logs' },
  profile: { ko: '프로필 · 화면', en: 'Profile & UI' },
  pats: { ko: '액세스 토큰', en: 'Access Tokens' },
  providers: { ko: '모델 계정', en: 'Model Accounts' },
  slack: { ko: 'Slack', en: 'Slack' },
  members: { ko: '구성원', en: 'Members' },
  'permission-sets': { ko: '권한 묶음', en: 'Permission Sets' },
  invites: { ko: '초대', en: 'Invites' },
  allowlist: { ko: '허용 목록', en: 'Allowlist' },
  changes: { ko: '접근 변경', en: 'Access Changes' },
} as const satisfies Record<string, BilingualCopy>)

/** Grouped Keeper Detail L1 tabs (7→5). */
export const KEEPER_GROUP_COPY = Object.freeze({
  chat: { ko: '대화', en: 'Chat' },
  memory: { ko: '기억', en: 'Memory' },
  workspace: { ko: '작업공간', en: 'Workspace' },
  'portrait-candle': { ko: '초상화 · 캔들', en: 'Portrait & Candle' },
  settings: { ko: '설정', en: 'Settings' },
} as const satisfies Record<string, BilingualCopy>)

export type KeeperGroupCopyKey = keyof typeof KEEPER_GROUP_COPY

/** Keeper Detail L2 `<SegmentedControl>` labels under `작업공간` and `설정`. */
export const KEEPER_SEGMENT_COPY = Object.freeze({
  'work-sandbox': { ko: '작업 · 샌드박스', en: 'Work & Sandbox' },
  files: { ko: '파일', en: 'Files' },
  config: { ko: '런타임 설정', en: 'Runtime Config' },
  prompt: { ko: '프롬프트', en: 'Prompt' },
  connections: { ko: '외부 연결 · 시크릿', en: 'Connections & Secrets' },
} as const satisfies Record<string, BilingualCopy>)

export const NAV_ACCESS_COPY = Object.freeze({
  adminOnly: { ko: '관리자 전용', en: 'Admin only' },
  memberOnly: { ko: '멤버 전용', en: 'Member only' },
  selectTab: { ko: '탭 선택', en: 'Select tab' },
  subtabsSuffix: { ko: '하위 탭', en: 'subtabs' },
  keeperDetailTabs: { ko: 'Keeper 상세 탭', en: 'Keeper detail tabs' },
  keeperDetailView: { ko: 'Keeper 상세 보기', en: 'Keeper detail view' },
  accountSection: { ko: '계정 섹션', en: 'Account section' },
  observabilitySection: { ko: '관측 섹션', en: 'Observability section' },
  keeperList: { ko: 'Keeper 목록', en: 'Keeper list' },
  connectorTimeline: { ko: '커넥터 타임라인', en: 'Connector Timeline' },
  shortcutHelp: { ko: '단축키 도움말', en: 'Keyboard shortcuts help' },
} as const satisfies Record<string, BilingualCopy>)

export const SETTINGS_CATEGORY_COPY = Object.freeze({
  general: { ko: '일반 · 화면 · 관측', en: 'General, UI & Monitoring' },
  providers: { ko: '프로바이더 · 모델', en: 'Providers & Models' },
  routing: { ko: '라우팅 · 페일오버', en: 'Routing & Failover' },
  keepers: { ko: 'Keeper · 자율 실행', en: 'Keepers & Autonomy' },
  sandbox: { ko: '샌드박스 · SSH', en: 'Sandbox & SSH' },
  voice: { ko: '음성 · 미디어 · 연동', en: 'Voice, Media & Integrations' },
  board_memory_candle: { ko: '보드 · 기억 · 검색', en: 'Board, Memory & Search' },
} as const satisfies Record<string, BilingualCopy>)

export type SettingsCategoryKey = keyof typeof SETTINGS_CATEGORY_COPY

export const COMMON_COPY = Object.freeze({
  working: { ko: '작업 중', en: 'Working' },
  loading: { ko: '불러오는 중…', en: 'Loading…' },
  empty: { ko: '없음', en: 'Empty' },
  noData: { ko: '데이터 없음', en: 'No data' },
  nothingToDisplay: { ko: '표시할 내용이 없습니다.', en: 'Nothing to display.' },
  selectItem: { ko: '항목을 선택하세요.', en: 'Select an item.' },
  listPane: { ko: '목록', en: 'List' },
  detailPane: { ko: '상세 정보', en: 'Details' },
  viewRegion: { ko: '표시할 영역', en: 'Visible pane' },
  retry: { ko: '다시 시도', en: 'Retry' },
  reload: { ko: '다시 불러오기', en: 'Reload' },
  apply: { ko: '적용', en: 'Apply' },
  cancel: { ko: '취소', en: 'Cancel' },
  close: { ko: '닫기', en: 'Close' },
  resetDefault: { ko: '기본값 복원', en: 'Reset to default' },
  revertChange: { ko: '변경 취소', en: 'Revert change' },
  removed: { ko: '제거 예정', en: 'Removed' },
  recoverable: { ko: '복구 가능', en: 'Recoverable' },
  fatal: { ko: '치명적', en: 'Fatal' },
  errorOccurred: { ko: '오류가 발생했습니다.', en: 'An error occurred.' },
  viewCards: { ko: '카드', en: 'Cards' },
  viewTable: { ko: '테이블', en: 'Table' },
  previewDiff: { ko: '변경 미리보기', en: 'Preview Diff' },
  applyPatch: { ko: '패치 적용', en: 'Apply Patch' },
  readOnly: { ko: '읽기 전용', en: 'Read-only' },
  paused: { ko: '일시정지', en: 'Paused' },
  secret: { ko: '비밀', en: 'Secret' },
  splitHandleHint: {
    ko: '드래그 또는 방향키로 조절, 더블클릭/Enter로 기본값 복원',
    en: 'Drag or use arrow keys to resize; double-click or press Enter to reset',
  },
  scrollTabsLeft: { ko: '이전 탭 보기', en: 'Scroll tabs left' },
  scrollTabsRight: { ko: '다음 탭 보기', en: 'Scroll tabs right' },
  noMatchingCommands: { ko: '일치하는 명령이 없습니다.', en: 'No matching commands.' },
  tokenAuthRequired: {
    ko: '운영자 토큰 인증이 필요합니다.',
    en: 'Operator token authentication required.',
  },
  adminTokenRequired: {
    ko: '관리자 토큰 인증 세션에서 사용할 수 있습니다.',
    en: 'Requires an admin token-authenticated session.',
  },
  adminRoleRequired: {
    ko: '관리자 권한이 필요합니다.',
    en: 'Administrator permission required.',
  },
  hostRuntimeOnlyTitle: {
    ko: '호스트 서버 런타임 전용',
    en: 'Host Server Runtime Only',
  },
  hostRuntimeOnlyDetail: {
    ko: '이 기능은 호스트 런타임 서버에 직접 연결된 운영자 세션에서만 제공됩니다. 계정 서버에서는 미지원 요청을 전송하지 않습니다.',
    en: 'This feature is only served on direct host-runtime operator sessions. Unbridged requests are skipped on account servers.',
  },
  hostMetricsUnbridged: {
    ko: '○ 호스트 지표 미제공',
    en: '○ Host metrics unavailable',
  },
  readOnlyInAccountServer: {
    ko: '계정 서버에서는 읽기 전용입니다.',
    en: 'Read-only on account servers.',
  },
  localOperatorAuthDesc: {
    ko: '호스트 로컬 운영자 모드입니다. masc login의 ?token=을 인식해 URL 기록에서 제거하며, 토큰은 탭 범위 sessionStorage에만 보관합니다(localStorage 미사용).',
    en: 'Local host operator mode. Accepts ?token= from masc login (stripped from URL history) and keeps the bearer in tab-scoped sessionStorage (never localStorage).',
  },
} as const satisfies Record<string, BilingualCopy>)

export type CommonCopyKey = keyof typeof COMMON_COPY

export const DIFF_STATUS_COPY = Object.freeze({
  added: { ko: '추가됨', en: 'Added' },
  removed: { ko: '제거됨', en: 'Removed' },
  changed: { ko: '변경됨', en: 'Changed' },
  unchanged: { ko: '동일', en: 'Unchanged' },
} as const satisfies Record<string, BilingualCopy>)

export type DiffStatusKey = keyof typeof DIFF_STATUS_COPY

/** What a running turn is doing. The Keeper chat, the roster line and
 *  Quotas · 지금 say the same state with the same word. Those lines are
 *  written in Korean, so they read `.ko` and stay in one language whatever
 *  the UI language is. */
export const TURN_ACTIVITY_COPY = Object.freeze({
  preparing: { ko: '준비 중', en: 'Preparing' },
  waiting: { ko: '응답 대기 중', en: 'Awaiting response' },
  streaming: { ko: '응답 받는 중', en: 'Receiving response' },
  tool: { ko: '도구 실행 중', en: 'Running tool' },
  failed: { ko: '시도 실패', en: 'Attempt failed' },
} as const satisfies Record<string, BilingualCopy>)

/** A Task's state, for Work and the Keeper connector timeline. The keys are
 *  the server's `TaskStatus` words, so a new state fails the type check where
 *  a caller indexes the table. Work and the timeline are written in Korean and
 *  read `.ko`. */
export const TASK_STATUS_COPY = Object.freeze({
  Todo: { ko: '시작 전', en: 'To do' },
  Claimed: { ko: '배정', en: 'Claimed' },
  InProgress: { ko: '진행 중', en: 'In progress' },
  AwaitingVerification: { ko: '검증 대기', en: 'Awaiting verification' },
  Done: { ko: '완료', en: 'Done' },
  Cancelled: { ko: '취소됨', en: 'Cancelled' },
} as const satisfies Record<string, BilingualCopy>)

export const RELOAD_SCOPE_COPY = Object.freeze({
  hot_reload: {
    label: { ko: '바로 반영', en: 'Applies now' },
    detail: {
      ko: '적용하면 돌고 있는 서버에 바로 반영됩니다. 다시 시작하지 않아도 됩니다.',
      en: 'Takes effect immediately on the running server. No restart required.',
    },
    tone: 'ok' as const,
  },
  next_turn: {
    label: { ko: '다음 턴부터 반영', en: 'From the next turn' },
    detail: {
      ko: '지금 하고 있는 턴은 그대로 두고, 다음 턴부터 새 설정을 씁니다.',
      en: 'In-flight turns continue unchanged; new settings apply on the next turn.',
    },
    tone: 'info' as const,
  },
  restart_required: {
    label: { ko: '서버 재시작 필요', en: 'Restart required' },
    detail: {
      ko: '설정 파일에는 저장되지만, MASC 서버를 다시 시작해야 모두 반영됩니다.',
      en: 'Saved to the settings file, but the MASC server must restart for full effect.',
    },
    tone: 'warn' as const,
  },
})

/** Closed 16 `Prompt_block_id` labels matching `prompt-capture-wire.ts` and `SPEC.md` §7.3. */
export const PROMPT_BLOCK_COPY = Object.freeze({
  keeper_instructions: { ko: '키퍼 지침', en: 'Keeper Instructions' },
  dynamic_context: { ko: '동적 컨텍스트', en: 'Dynamic Context' },
  active_goals: { ko: '활성 목표', en: 'Active Goals' },
  direct_input_source: { ko: '직접 입력 출처', en: 'Direct Input Source' },
  completion_authority: { ko: '완료 판정 권한', en: 'Completion Authority' },
  goals_awaiting_proof: { ko: '증명 대기 목표', en: 'Goals Awaiting Proof' },
  constitution_amendments: { ko: '헌법 개정 사항', en: 'Constitution Amendments' },
  temporal_summary: { ko: '시간 경과 요약', en: 'Temporal Summary' },
  memory_os_recall: { ko: '메모리 OS 회상', en: 'Memory OS Recall' },
  librarian_working_context: { ko: '사서 작업 컨텍스트', en: 'Librarian Working Context' },
  recalled_memory: { ko: '회상된 기억', en: 'Recalled Memory' },
  recalled_memory_status: { ko: '기억 회상 상태', en: 'Recalled Memory Status' },
  operator_note: { ko: '운영자 메모', en: 'Operator Note' },
  skill_compositions: { ko: '스킬 조합', en: 'Skill Compositions' },
  arrived_stimuli: { ko: '도착한 자극', en: 'Arrived Stimuli' },
  meter: { ko: '계기판', en: 'Meter' },
} as const satisfies Record<string, BilingualCopy>)

export type PromptBlockCopyKey = keyof typeof PROMPT_BLOCK_COPY

export function tCommon(key: CommonCopyKey, lang?: UiLang): string {
  return resolveCopy(COMMON_COPY[key], lang)
}

export function tWorkspace(key: WorkspaceCopyKey, lang?: UiLang): string {
  return resolveCopy(WORKSPACE_COPY[key], lang)
}

export function tSettingsCategory(key: SettingsCategoryKey, lang?: UiLang): string {
  return resolveCopy(SETTINGS_CATEGORY_COPY[key], lang)
}

export function tDiffStatus(key: DiffStatusKey, lang?: UiLang): string {
  return resolveCopy(DIFF_STATUS_COPY[key], lang)
}

export function tPromptBlock(key: PromptBlockCopyKey, lang?: UiLang): string {
  return resolveCopy(PROMPT_BLOCK_COPY[key], lang)
}
