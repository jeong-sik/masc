/**
 * Declarative Proposal A+ Router & RBAC Route Manifest.
 *
 * - 6 L0 Trunks: `pulse`, `work`, `knowledge`, `keepers`, `runtime`, `infra`.
 * - 2 Rail Footer Anchors: `settings` (Admin-only), `account` (Public).
 * - Two levels: a workspace and its L1 sub-tabs.
 * - Declarative RBAC (`public | member | admin`) aligned with `Auth_gate.decide`
 *   so non-Admin `multi_account` Workers never trigger speculative 403 fetches.
 * - Syncs canonical slash paths via URL hash (`#/work/goals`, `#/keepers/grimja/chat`)
 *   while preserving `?win=24h|7d|30d` in `window.location.search`.
 */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import {
  canAccessAdmin,
  canAccessMemberWorkspace,
  type AuthSession,
} from '../core/auth'
import type { ViewProvenance } from '../core/observer'
import type { WorkspaceId } from '../workspaces/types'
import {
  KEEPER_GROUP_COPY,
  KEEPER_SEGMENT_COPY,
  NAV_L2_SEGMENT_COPY,
  NAV_SUBTAB_COPY,
  NAV_TRUNK_COPY,
  NAV_TRUNK_SHORT_COPY,
  type BilingualCopy,
} from '../lib/copy'
import {
  CONNECTOR_VIEW, connectorTimelinePath,
  entityPath,
  KEEPER_ENTITY_TABS,
  keeperPath,
  MUSIC_STUDIO_SEGMENT,
  musicStudioPath,
  parseQuotasView,
  quotasPath,
  ROUTE,
  settingsSectionPath,
  type KeeperEntityTab,
} from './paths'

export type RouteAccess = 'public' | 'member' | 'admin'

export interface L1SubTab {
  readonly id: string
  readonly label: string
  readonly labelCopy?: BilingualCopy
  readonly path: string
  readonly access: RouteAccess
  readonly activeSubroutes?: readonly string[]
  readonly supportsTimeWindow?: boolean
  readonly defaultProvenance?: Exclude<ViewProvenance, 'STREAM_GAP'>
}

export interface WorkspaceNavDef {
  readonly id: WorkspaceId
  readonly label: string
  readonly labelCopy?: BilingualCopy
  readonly shortLabel: string
  readonly shortLabelCopy?: BilingualCopy
  readonly trunkKey?: '1' | '2' | '3' | '4' | '5' | '6'
  readonly shortcut?: string
  readonly section: 'trunk' | 'footer'
  readonly defaultPath: string
  readonly access: RouteAccess
  readonly supportsTimeWindow?: boolean
  readonly defaultProvenance: Exclude<ViewProvenance, 'STREAM_GAP'>
  readonly subtabs: readonly L1SubTab[]
}

export interface APlusRouteEntry {
  readonly id: string
  readonly workspace: WorkspaceId
  readonly subroute: string
  readonly entityTab?: string
  readonly path: string
  readonly label: string
  readonly keywords: readonly string[]
  readonly access: RouteAccess
  readonly supportsTimeWindow: boolean
  readonly defaultProvenance: Exclude<ViewProvenance, 'STREAM_GAP'>
}

export interface ResolvedRoute {
  readonly path: string
  readonly workspace: WorkspaceId
  readonly subroute: string
  readonly entityId?: string
  readonly entityTab?: string
  readonly query: Readonly<Record<string, string>>
  readonly access: RouteAccess
  readonly supportsTimeWindow: boolean
  readonly defaultProvenance: Exclude<ViewProvenance, 'STREAM_GAP'>
}

export { KEEPER_ENTITY_TABS, type KeeperEntityTab }

// Keep this a query on the fleet. /keepers/connectors is a valid Keeper.
export const KEEPER_TIMELINE = {
  id: CONNECTOR_VIEW,
  label: '커넥터 타임라인',
  path: connectorTimelinePath(),
  personal: connectorTimelinePath() + '&scope=personal',
  access: 'member',
} as const

export const SETTINGS_CONNECTORS = {
  id: 'settings-connectors', workspace: 'settings', subroute: 'connectors',
  path: ROUTE.settingsConnectors, label: '외부 연결', access: 'member',
  keywords: ['connector', 'connectors', 'slack', 'discord', 'telegram', 'imessage', '메신저', '커넥터',
    '메신저 커넥터', '봇', '바인딩', 'mcp', 'oauth', 'webhook', '웹훅', '수신', '발신', '연결 점검'],
  supportsTimeWindow: false, defaultProvenance: 'SYNCED',
} as const satisfies APlusRouteEntry

export function isKeeperTimeline(route: ResolvedRoute): boolean {
  return route.workspace === 'keepers' && route.subroute === KEEPER_TIMELINE.id
}

/** One Keeper's own screens (`/keepers/:name/*`). On a phone they cover the whole shell. */
export function isKeeperDetail(route: ResolvedRoute): boolean {
  return route.workspace === 'keepers' && !!route.entityId
}

export type KeeperNavGroupId = 'chat' | 'memory' | 'workspace' | 'portrait-candle' | 'settings'

export interface KeeperNavGroupDef {
  readonly id: KeeperNavGroupId
  readonly label: string
  readonly labelCopy: BilingualCopy
  readonly defaultTab: KeeperEntityTab
  readonly tabs: readonly KeeperEntityTab[]
}

/**
 * Grouped Keeper Detail L1 navigation (7 entity tabs → 5 groups).
 * `KEEPER_ENTITY_TABS` stays intact as the 7-tuple URL resolution SSOT.
 */
export const KEEPER_NAV_GROUPS: readonly KeeperNavGroupDef[] = Object.freeze([
  { id: 'chat', label: '대화', labelCopy: KEEPER_GROUP_COPY.chat, defaultTab: 'chat', tabs: ['chat'] },
  { id: 'memory', label: '기억', labelCopy: KEEPER_GROUP_COPY.memory, defaultTab: 'memory', tabs: ['memory'] },
  { id: 'workspace', label: '작업공간', labelCopy: KEEPER_GROUP_COPY.workspace, defaultTab: 'work-sandbox', tabs: ['work-sandbox', 'files', 'prompt'] },
  { id: 'portrait-candle', label: '초상화 · 캔들', labelCopy: KEEPER_GROUP_COPY['portrait-candle'], defaultTab: 'portrait-candle', tabs: ['portrait-candle'] },
  { id: 'settings', label: '설정', labelCopy: KEEPER_GROUP_COPY.settings, defaultTab: 'config', tabs: ['config'] },
])

export function keeperNavGroupOf(tab: KeeperEntityTab): KeeperNavGroupDef {
  return KEEPER_NAV_GROUPS.find((group) => group.tabs.includes(tab)) ?? KEEPER_NAV_GROUPS[0]!
}

/** The second row under a group. `connections` is a section of the `config` tab. */
export type KeeperSegment = 'work-sandbox' | 'files' | 'prompt' | 'config' | 'connections'

const KEEPER_GROUP_SEGMENTS: Readonly<Record<KeeperNavGroupId, readonly KeeperSegment[]>> = Object.freeze({
  chat: [],
  memory: [],
  workspace: ['work-sandbox', 'files', 'prompt'],
  'portrait-candle': [],
  settings: ['config', 'connections'],
})

/** Whether the address reads the roster of the person's own Keepers. */
function isPersonalScope(query: ResolvedRoute['query']): boolean {
  return query.scope === 'personal'
}

/** The second row under a group. A personal Keeper's settings are one screen, its model and its readers. */
export function keeperSegmentsOf(group: KeeperNavGroupId, query: ResolvedRoute['query']): readonly KeeperSegment[] {
  return group === 'settings' && isPersonalScope(query) ? [] : KEEPER_GROUP_SEGMENTS[group]
}

const CONNECTIONS_SECTIONS: ReadonlySet<string> = new Set(['connections', 'oauth', 'slack-bot'])

export function isConnectionsSection(section: string | undefined): boolean {
  return section !== undefined && CONNECTIONS_SECTIONS.has(section.trim().toLowerCase())
}

/** The second-row screen an address opens; a tab whose group has no second row has none. */
export function keeperSegmentOf(tab: KeeperEntityTab, query: ResolvedRoute['query']): KeeperSegment | null {
  switch (tab) {
    case 'config':
      if (isPersonalScope(query)) return null
      return isConnectionsSection(query.section) ? 'connections' : 'config'
    case 'work-sandbox':
    case 'files':
    case 'prompt':
      return tab
    case 'chat':
    case 'memory':
    case 'portrait-candle':
      return null
  }
}

/** What the menu calls the screen an address opens inside one Keeper. */
export function keeperScreenCopy(tab: KeeperEntityTab, query: ResolvedRoute['query']): BilingualCopy {
  const segment = keeperSegmentOf(tab, query)
  return segment ? KEEPER_SEGMENT_COPY[segment] : keeperNavGroupOf(tab).labelCopy
}

export interface SubrouteMeta {
  readonly id: string
  readonly label: string
  readonly labelCopy: BilingualCopy
  readonly path: string
  readonly access: RouteAccess
  readonly supportsTimeWindow?: boolean
  readonly defaultProvenance: Exclude<ViewProvenance, 'STREAM_GAP'>
}

/** Per-subroute RBAC & provenance SSOT for Observability (independent of grouped L1 tabs). */
export const OBSERVABILITY_SUBROUTES: readonly SubrouteMeta[] = Object.freeze([
  { id: 'pulse', label: 'Pulse', labelCopy: NAV_SUBTAB_COPY.pulse, path: ROUTE.pulse, access: 'member', supportsTimeWindow: true, defaultProvenance: 'LIVE SSE' },
  { id: 'quotas', label: '한도 · 실행', labelCopy: NAV_L2_SEGMENT_COPY.quotas, path: ROUTE.runtimeQuotas, access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
  { id: 'efficiency', label: '비용 · 캐시', labelCopy: NAV_L2_SEGMENT_COPY.efficiency, path: ROUTE.runtimeEfficiency, access: 'member', supportsTimeWindow: true, defaultProvenance: 'LIVE SSE' },
  { id: 'job-runs', label: '내부 작업 기록', labelCopy: NAV_L2_SEGMENT_COPY['job-runs'], path: ROUTE.jobRuns, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'tools', label: '도구', labelCopy: NAV_L2_SEGMENT_COPY.tools, path: ROUTE.runtimeTools, access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
  { id: 'prompts', label: '공유 프롬프트', labelCopy: NAV_L2_SEGMENT_COPY.prompts, path: ROUTE.runtimePrompts, access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'sandboxes', label: '샌드박스 · 디스크', labelCopy: NAV_L2_SEGMENT_COPY.sandboxes, path: ROUTE.infraSandboxes, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'repos', label: '저장소', labelCopy: NAV_L2_SEGMENT_COPY.repos, path: ROUTE.infraRepos, access: 'member', defaultProvenance: 'SNAPSHOT' },
  { id: 'logs', label: '로그', labelCopy: NAV_L2_SEGMENT_COPY.logs, path: ROUTE.infraLogs, access: 'admin', defaultProvenance: 'LIVE SSE' },
])

/** Per-subroute RBAC & provenance SSOT for Account (independent of grouped L1 tabs). */
export const ACCOUNT_SUBROUTES: readonly SubrouteMeta[] = Object.freeze([
  { id: 'profile', label: '프로필 · 화면', labelCopy: NAV_L2_SEGMENT_COPY.profile, path: ROUTE.accountProfile, access: 'public', defaultProvenance: 'SYNCED' },
  { id: 'pats', label: '액세스 토큰', labelCopy: NAV_L2_SEGMENT_COPY.pats, path: ROUTE.accountPats, access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'providers', label: '모델 계정', labelCopy: NAV_L2_SEGMENT_COPY.providers, path: ROUTE.accountProviders, access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'slack', label: 'Slack', labelCopy: NAV_L2_SEGMENT_COPY.slack, path: ROUTE.accountSlack, access: 'public', defaultProvenance: 'SYNCED' },
  { id: 'members', label: '구성원', labelCopy: NAV_L2_SEGMENT_COPY.members, path: ROUTE.accountMembers, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'permission-sets', label: '권한 묶음', labelCopy: NAV_L2_SEGMENT_COPY['permission-sets'], path: ROUTE.accountPermissionSets, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'invites', label: '초대', labelCopy: NAV_L2_SEGMENT_COPY.invites, path: ROUTE.accountInvites, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'allowlist', label: '허용 목록', labelCopy: NAV_L2_SEGMENT_COPY.allowlist, path: ROUTE.accountAllowlist, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'changes', label: '접근 변경', labelCopy: NAV_L2_SEGMENT_COPY.changes, path: ROUTE.accountChanges, access: 'admin', defaultProvenance: 'SYNCED' },
])

export function isSubtabActive(tab: L1SubTab, subroute: string): boolean {
  return tab.activeSubroutes ? tab.activeSubroutes.includes(subroute) : tab.id === subroute
}

/**
 * Resolves the target path when a user clicks or cycles to an L1 subtab.
 * Non-Admin members entering Observability's `Infra` group land on `Repos`
 * (member-accessible) instead of admin-gated `Sandboxes`.
 */
export function resolveSubtabTargetPath(
  workspace: WorkspaceId,
  tab: L1SubTab,
  session: AuthSession,
): string {
  if (workspace === 'observability' && tab.id === 'sandboxes' && isRouteLockedForSession('admin', session)) {
    return ROUTE.infraRepos
  }
  return tab.path
}

/**
 * Navigation Manifest:
 * 6 L0 Trunks (`1 Lanes`, `2 Work`, `3 Keepers`, `4 Knowledge`, `5 Observability`, `6 Models`)
 * + 2 Rail Footer Anchors (`Settings`, `Account`), each with grouped L1 sub-tabs.
 */
export const WORKSPACE_NAV: readonly WorkspaceNavDef[] = Object.freeze([
  {
    id: 'lanes',
    label: 'Lanes',
    labelCopy: NAV_TRUNK_COPY.lanes,
    shortLabel: 'Lanes',
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.lanes,
    trunkKey: '1',
    shortcut: '1',
    section: 'trunk',
    defaultPath: ROUTE.lanes,
    access: 'member',
    defaultProvenance: 'LIVE SSE',
    subtabs: [
      { id: 'workflows', label: 'Workflows', labelCopy: NAV_SUBTAB_COPY.workflows, path: ROUTE.lanes, access: 'member', defaultProvenance: 'LIVE SSE' },
      { id: 'addons', label: 'Add-ons', labelCopy: NAV_SUBTAB_COPY.addons, path: ROUTE.lanesAddons, access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
    ],
  },
  {
    id: 'work',
    label: 'Work',
    labelCopy: NAV_TRUNK_COPY.work,
    shortLabel: 'Work',
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.work,
    trunkKey: '2',
    shortcut: '2',
    section: 'trunk',
    defaultPath: ROUTE.workGoals,
    access: 'member',
    defaultProvenance: 'SYNCED',
    subtabs: [
      { id: 'goals', label: 'Goals', labelCopy: NAV_SUBTAB_COPY.goals, path: ROUTE.workGoals, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'tasks', label: 'Tasks', labelCopy: NAV_SUBTAB_COPY.tasks, path: ROUTE.workTasks, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'schedules', label: '예약', labelCopy: NAV_SUBTAB_COPY.schedules, path: ROUTE.workSchedules, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'inbox', label: 'Inbox', labelCopy: NAV_SUBTAB_COPY.inbox, path: ROUTE.workInbox, access: 'member', defaultProvenance: 'LIVE SSE' },
      { id: 'candle', label: 'Candle', labelCopy: NAV_SUBTAB_COPY.candle, path: ROUTE.workCandle, access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
    ],
  },
  {
    id: 'keepers',
    label: 'Keepers',
    labelCopy: NAV_TRUNK_COPY.keepers,
    shortLabel: 'Keep',
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.keepers,
    trunkKey: '3',
    shortcut: '3',
    section: 'trunk',
    defaultPath: ROUTE.keepers,
    access: 'member',
    defaultProvenance: 'LIVE SSE',
    subtabs: [],
  },
  {
    id: 'knowledge',
    label: 'Knowledge',
    labelCopy: NAV_TRUNK_COPY.knowledge,
    shortLabel: 'Know',
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.knowledge,
    trunkKey: '4',
    shortcut: '4',
    section: 'trunk',
    defaultPath: ROUTE.knowledgeBoard,
    access: 'member',
    defaultProvenance: 'SYNCED',
    subtabs: [
      { id: 'board', label: 'Board', labelCopy: NAV_SUBTAB_COPY.board, path: ROUTE.knowledgeBoard, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'wiki', label: 'Wiki', labelCopy: NAV_SUBTAB_COPY.wiki, path: ROUTE.knowledgeWiki, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'artifacts', label: 'Artifacts', labelCopy: NAV_SUBTAB_COPY.artifacts, path: ROUTE.knowledgeArtifacts, access: 'member', defaultProvenance: 'SNAPSHOT' },
      { id: 'memory', label: '공유 기억', labelCopy: NAV_SUBTAB_COPY.memory, path: ROUTE.knowledgeMemory, access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
    ],
  },
  {
    id: 'observability',
    label: 'Observability',
    labelCopy: NAV_TRUNK_COPY.observability,
    shortLabel: 'Obs',
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.observability,
    trunkKey: '5',
    shortcut: '5',
    section: 'trunk',
    defaultPath: ROUTE.pulse,
    access: 'member',
    supportsTimeWindow: true,
    defaultProvenance: 'LIVE SSE',
    subtabs: [
      { id: 'pulse', label: 'Pulse', labelCopy: NAV_SUBTAB_COPY.pulse, path: ROUTE.pulse, access: 'member', activeSubroutes: ['pulse'], supportsTimeWindow: true, defaultProvenance: 'LIVE SSE' },
      { id: 'quotas', label: '사용량 · 한도', labelCopy: NAV_SUBTAB_COPY.quotas, path: ROUTE.runtimeQuotas, access: 'member', activeSubroutes: ['quotas', 'efficiency', 'job-runs'], supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
      { id: 'tools', label: '도구 · 프롬프트', labelCopy: NAV_SUBTAB_COPY.tools, path: ROUTE.runtimeTools, access: 'member', activeSubroutes: ['tools', 'prompts'], supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
      { id: 'sandboxes', label: '인프라', labelCopy: NAV_SUBTAB_COPY.sandboxes, path: ROUTE.infraSandboxes, access: 'member', activeSubroutes: ['sandboxes', 'repos', 'logs'], defaultProvenance: 'SYNCED' },
    ],
  },
  {
    id: 'models',
    label: 'Models',
    labelCopy: NAV_TRUNK_COPY.models,
    shortLabel: 'Models',
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.models,
    trunkKey: '6',
    shortcut: '6',
    section: 'trunk',
    defaultPath: ROUTE.models,
    access: 'admin',
    defaultProvenance: 'SYNCED',
    subtabs: [],
  },
  {
    id: 'settings',
    label: 'Settings',
    labelCopy: NAV_TRUNK_COPY.settings,
    shortLabel: 'Set',
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.settings,
    shortcut: ',',
    section: 'footer',
    defaultPath: ROUTE.settings,
    access: 'admin',
    defaultProvenance: 'SYNCED',
    subtabs: [],
  },
  {
    id: 'account',
    label: 'Account',
    labelCopy: NAV_TRUNK_COPY.account,
    shortLabel: 'Acct',
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.account,
    section: 'footer',
    defaultPath: ROUTE.account,
    access: 'public',
    defaultProvenance: 'SYNCED',
    subtabs: [
      { id: 'profile', label: '내 계정', labelCopy: NAV_SUBTAB_COPY['account-profile'], path: ROUTE.accountProfile, access: 'public', activeSubroutes: ['profile', 'pats', 'providers', 'slack'], defaultProvenance: 'SYNCED' },
      { id: 'members', label: '접근 관리', labelCopy: NAV_SUBTAB_COPY['account-members'], path: ROUTE.accountMembers, access: 'admin', activeSubroutes: ['members', 'permission-sets', 'invites', 'allowlist', 'changes'], defaultProvenance: 'SYNCED' },
    ],
  },
])

export const TRUNK_NAV: readonly WorkspaceNavDef[] = Object.freeze(
  WORKSPACE_NAV.filter((entry) => entry.section === 'trunk'),
)

export const FOOTER_NAV: readonly WorkspaceNavDef[] = Object.freeze(
  WORKSPACE_NAV.filter((entry) => entry.section === 'footer'),
)

export const WORKSPACE_NAV_BY_ID: Readonly<Record<WorkspaceId, WorkspaceNavDef>> = Object.freeze(
  Object.fromEntries(WORKSPACE_NAV.map((entry) => [entry.id, entry])) as Record<WorkspaceId, WorkspaceNavDef>,
)

/**
 * Search labels and aliases for the command palette. The path and role also apply to direct links.
 */
export const ROUTE_MANIFEST: readonly APlusRouteEntry[] = Object.freeze([
  { id: 'lanes-workflows', workspace: 'lanes', subroute: 'workflows', path: ROUTE.lanes, label: 'Workflows · 목록', keywords: ['lane', 'flow', 'workflow', 'home', 'keeper', 'goal', '레인', '흐름', '워크플로우', '홈', 'monitor', '모니터링', '감시', '연결'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'LIVE SSE' },
  { id: 'lanes-addons', workspace: 'lanes', subroute: 'addons', path: ROUTE.lanesAddons, label: 'Add-ons', keywords: ['addon', 'browser', 'plugin', 'rack', '애드온', '모듈', '브라우저', 'browser lane', '구독', 'webhook', '웹훅', '입출력'], access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
  { id: 'work-goals', workspace: 'work', subroute: 'goals', path: ROUTE.workGoals, label: 'Goals', keywords: ['goal', 'criterion', 'verification', '목표'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'work-tasks', workspace: 'work', subroute: 'tasks', path: ROUTE.workTasks, label: 'Tasks', keywords: ['task', 'backlog', '작업'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'work-schedules', workspace: 'work', subroute: 'schedules', path: ROUTE.workSchedules, label: '예약', keywords: ['schedule', 'schedules', 'cron', 'automation', '일정', '예약', '스케줄', '알람', 'alarm', 'timer'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'work-inbox', workspace: 'work', subroute: 'inbox', path: ROUTE.workInbox, label: 'Inbox', keywords: ['inbox', 'approval', 'ask', 'gate', '승인', '질문', '인박스', 'hitl', 'unified'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'LIVE SSE' },
  { id: 'work-candle', workspace: 'work', subroute: 'candle', path: ROUTE.workCandle, label: 'Candle', keywords: ['candle', 'ledger', 'reward', 'scorecard', '캔들', '보상'], access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
  { id: 'keepers-fleet', workspace: 'keepers', subroute: 'fleet', path: ROUTE.keepers, label: '목록과 대화', keywords: ['keeper', 'agent', 'fleet', 'chat', '키퍼', 'wall', '생성', '설정'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'LIVE SSE' },
  { id: 'knowledge-board', workspace: 'knowledge', subroute: 'board', path: ROUTE.knowledgeBoard, label: 'Board', keywords: ['board', 'hearth', 'post', 'comment', '게시판', '보드'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'knowledge-wiki', workspace: 'knowledge', subroute: 'wiki', path: ROUTE.knowledgeWiki, label: 'Wiki', keywords: ['wiki', 'lint', 'librarian', '위키'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'knowledge-artifacts', workspace: 'knowledge', subroute: 'artifacts', path: ROUTE.knowledgeArtifacts, label: 'Artifacts', keywords: ['artifact', 'html', 'markdown', '아티팩트', '산출물'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SNAPSHOT' },
  { id: 'knowledge-memory', workspace: 'knowledge', subroute: 'memory', path: ROUTE.knowledgeMemory, label: '공유 기억', keywords: ['memory', 'world', 'conflict', 'diff', '기억', '메모리', '공유 기억', '세계 기억', '월드 메모리'], access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
  { id: 'obs-pulse', workspace: 'observability', subroute: 'pulse', path: ROUTE.pulse, label: 'Pulse', keywords: ['overview', 'pulse', 'kpi', 'heartbeat', '펄스', '관측', '개요'], access: 'member', supportsTimeWindow: true, defaultProvenance: 'LIVE SSE' },
  { id: 'obs-quotas', workspace: 'observability', subroute: 'quotas', path: ROUTE.runtimeQuotas, label: 'Quotas · 사용량과 한도', keywords: ['provider', 'quota', 'rate limit', '429', '프로바이더', '할당량', 'codex', 'claude', 'antigravity', 'glm', 'kimi', '한도', '제공자'], access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
  { id: 'obs-efficiency', workspace: 'observability', subroute: 'efficiency', path: ROUTE.runtimeEfficiency, label: 'Efficiency · 비용과 캐시', keywords: ['cache', 'cost', 'spend', 'velocity', '캐시', '효율', 'prompt', 'token', '토큰', '비용'], access: 'member', supportsTimeWindow: true, defaultProvenance: 'LIVE SSE' },
  { id: 'obs-job-runs', workspace: 'observability', subroute: 'job-runs', path: ROUTE.jobRuns, label: '내부 작업 기록', keywords: ['job', 'run', 'history', 'exact', 'judge', 'verifier', 'librarian', '내부 작업', '기록', '이력', '검증', '심판'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'obs-tools', workspace: 'observability', subroute: 'tools', path: ROUTE.runtimeTools, label: 'Tools · 도구와 스킬', keywords: ['tool', 'skill', '도구', 'mcp', 'skills', '스킬', '호출', '실패율'], access: 'member', supportsTimeWindow: true, defaultProvenance: 'SYNCED' },
  { id: 'obs-prompts', workspace: 'observability', subroute: 'prompts', path: ROUTE.runtimePrompts, label: 'Prompts', keywords: ['prompt', 'world', 'worldview', 'preset', 'override', '프롬프트', '세계관', '프리셋', '공유'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'obs-sandboxes', workspace: 'observability', subroute: 'sandboxes', path: ROUTE.infraSandboxes, label: 'Sandboxes', keywords: ['sandbox', 'microvm', 'ssh', 'docker', '샌드박스'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'obs-repos', workspace: 'observability', subroute: 'repos', path: ROUTE.infraRepos, label: 'Repos', keywords: ['repo', 'git', 'diff', '저장소', 'repositories', '24h'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SNAPSHOT' },
  { id: 'obs-logs', workspace: 'observability', subroute: 'logs', path: ROUTE.infraLogs, label: 'Logs', keywords: ['log', 'logs', 'stream', '로그', 'live', 'sse', 'activity', '서버 로그', '활동 기록'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'LIVE SSE' },
  { id: 'models', workspace: 'models', subroute: 'models', path: ROUTE.models, label: '모델 · 모델 계정과 순서', keywords: ['model', 'models', 'account', 'order', 'login', 'subscription', 'api key', 'quota', '모델', '계정', '순서', '구독', '로그인', '한도', '추론 강도', 'claude', 'codex', 'lane', '레인', 'failover', '페일오버', 'routing', '라우팅', 'provider', '제공자', '프로바이더', 'runtime', '런타임'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'settings', workspace: 'settings', subroute: 'runtime', path: ROUTE.settings, label: '워크스페이스 설정', keywords: ['setting', 'config', 'toml', 'schema', '설정', 'diff', 'runtime.toml', 'patch'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  SETTINGS_CONNECTORS,
  { id: 'shared-storage', workspace: 'settings', subroute: 'storage', path: ROUTE.sharedStorage, label: '공유 폴더', keywords: ['storage', 'shared folders', 'dropbox', 'google drive', 'icloud', '공유', '폴더', '드라이브', '저장소'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-profile', workspace: 'account', subroute: 'profile', path: ROUTE.accountProfile, label: '프로필 · 화면과 마이크', keywords: ['account', 'profile', 'login', 'logout', 'workspace', 'bearer', '계정', 'whoami', 'local-operator', '프로필', 'appearance', 'microphone', 'theme', 'font', 'density', '화면', '마이크', '설정', 'session', 'preferences'], access: 'public', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-pats', workspace: 'account', subroute: 'pats', path: ROUTE.accountPats, label: '개인 액세스 토큰', keywords: ['account', 'pat', 'token', 'mcp', '토큰', 'personal access token', 'pats'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-providers', workspace: 'account', subroute: 'providers', path: ROUTE.accountProviders, label: '모델 계정', keywords: ['account', 'provider', 'api key', 'oauth', 'login', 'subscription', '제공자', '구독', 'API 키', 'provider accounts'], access: 'member', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-slack', workspace: 'account', subroute: 'slack', path: ROUTE.accountSlack, label: 'Slack 계정 연결', keywords: ['account', 'slack', 'link', 'unlink', 'sign in with slack', '슬랙', '연결', 'Slack 계정'], access: 'public', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-members', workspace: 'account', subroute: 'members', path: ROUTE.accountMembers, label: '구성원', keywords: ['account', 'member', 'admin', 'disable', 'revoke', '구성원', 'members'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-permission-sets', workspace: 'account', subroute: 'permission-sets', path: ROUTE.accountPermissionSets, label: '권한 묶음', keywords: ['account', 'permission', 'permission set', 'boundary', 'rbac', '권한 묶음', 'permission sets'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-invites', workspace: 'account', subroute: 'invites', path: ROUTE.accountInvites, label: '초대', keywords: ['account', 'invite', '초대', 'invitation'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-allowlist', workspace: 'account', subroute: 'allowlist', path: ROUTE.accountAllowlist, label: '로그인 허용 목록', keywords: ['account', 'allowlist', 'google', 'github', '허용 목록', 'sign-in'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
  { id: 'account-changes', workspace: 'account', subroute: 'changes', path: ROUTE.accountChanges, label: '접근 변경', keywords: ['account', 'changes', 'audit', '접근 변경', '변경', 'access'], access: 'admin', supportsTimeWindow: false, defaultProvenance: 'SYNCED' },
])

/**
 * Legacy hash aliases cleanly mapped onto Proposal A+ canonical paths.
 */
const LEGACY_PATH_ALIASES: Readonly<Record<string, string>> = Object.freeze({
  '': ROUTE.lanes,
  '/': ROUTE.lanes,
  '/flows': ROUTE.lanes,
  '/workflows': ROUTE.lanes,
  '/pulse': ROUTE.pulse,
  '/overview': ROUTE.pulse,
  '/command': ROUTE.pulse,
  '/runtime': ROUTE.runtimeQuotas,
  '/runtime/quotas': ROUTE.runtimeQuotas,
  '/runtime/efficiency': ROUTE.runtimeEfficiency,
  '/runtime/tools': ROUTE.runtimeTools,
  '/runtime/prompts': ROUTE.runtimePrompts,
  '/runtime/addons': ROUTE.lanesAddons,
  '/addons': ROUTE.lanesAddons,
  '/infra': ROUTE.infraSandboxes,
  '/infra/sandboxes': ROUTE.infraSandboxes,
  '/infra/repos': ROUTE.infraRepos,
  '/infra/logs': ROUTE.infraLogs,
  '/monitoring': ROUTE.runtimeEfficiency,
  '/monitor': ROUTE.runtimeEfficiency,
  '/connectors': ROUTE.settingsConnectors,
  '/tools': ROUTE.runtimeTools,
  '/approvals': ROUTE.workInbox,
  '/inbox': ROUTE.workInbox,
  '/gate': ROUTE.workInbox,
  '/goals': ROUTE.workGoals,
  '/tasks': ROUTE.workTasks,
  '/schedule': ROUTE.workSchedules,
  '/schedules': ROUTE.workSchedules,
  '/candle': ROUTE.workCandle,
  '/board': ROUTE.knowledgeBoard,
  '/wiki': ROUTE.knowledgeWiki,
  '/artifacts': ROUTE.knowledgeArtifacts,
  '/memory': ROUTE.knowledgeMemory,
  '/logs': ROUTE.infraLogs,
  '/sandboxes': ROUTE.infraSandboxes,
  '/repos': ROUTE.infraRepos,
  '/config': ROUTE.settings,
  '/accounts': ROUTE.account,
  '/login': ROUTE.account,
})

function parseQueryString(rawQuery: string): Record<string, string> {
  const out: Record<string, string> = {}
  if (!rawQuery) return out
  const params = new URLSearchParams(rawQuery)
  params.forEach((value, key) => {
    out[key] = value
  })
  return out
}

function normalizeRawInput(raw: string): { readonly pathname: string; readonly query: Record<string, string> } {
  const trimmed = raw.trim()
  // Keeper responses include the root slash. Location.hash starts at the hash.
  const withoutHash = trimmed.replace(/^\/?#/, '')
  const qIndex = withoutHash.indexOf('?')
  const pathPart = qIndex === -1 ? withoutHash : withoutHash.slice(0, qIndex)
  const queryPart = qIndex === -1 ? '' : withoutHash.slice(qIndex + 1)
  const query = parseQueryString(queryPart)

  let pathname = pathPart.startsWith('/') ? pathPart : `/${pathPart}`
  pathname = pathname.replace(/\/+/g, '/')
  if (pathname.length > 1 && pathname.endsWith('/')) {
    pathname = pathname.slice(0, -1)
  }

  const lower = pathname.toLowerCase()
  if ((lower === '/monitoring' || lower === '/monitor') && query.section === 'board') {
    return { pathname: ROUTE.knowledgeBoard, query }
  }
  if (lower.startsWith('/pulse/')) {
    return { pathname: ROUTE.pulse, query }
  }
  if (lower.startsWith('/runtime/addons/')) {
    return { pathname: `/lanes/addons/${pathname.slice('/runtime/addons/'.length)}`, query }
  }
  if (lower.startsWith('/runtime/')) {
    const rest = lower.slice('/runtime/'.length).split('/')[0] ?? 'quotas'
    const mapped = LEGACY_PATH_ALIASES[`/runtime/${rest}`] ?? ROUTE.runtimeQuotas
    return { pathname: mapped, query }
  }
  if (lower.startsWith('/infra/')) {
    const rest = lower.slice('/infra/'.length).split('/')[0] ?? 'sandboxes'
    const mapped = LEGACY_PATH_ALIASES[`/infra/${rest}`] ?? ROUTE.infraSandboxes
    return { pathname: mapped, query }
  }
  const aliased = LEGACY_PATH_ALIASES[lower]
  // Bookmarks and Keeper history links used to open a Tasks filter.
  if ((aliased ?? lower) === ROUTE.workTasks && query.view === 'schedules') {
    delete query.view
    return { pathname: ROUTE.workSchedules, query }
  }
  if (aliased) {
    return { pathname: aliased, query }
  }
  return { pathname, query }
}

export function parseKeeperEntityTab(value: string | undefined): KeeperEntityTab {
  return KEEPER_ENTITY_TABS.find((tab) => tab === value) ?? 'chat'
}

export function resolveRoute(rawInput: string): ResolvedRoute {
  const { pathname, query } = normalizeRawInput(rawInput)
  const segments = pathname.split('/').filter(Boolean)
  const head = (segments[0] ?? 'lanes').toLowerCase()

  if (head === 'lanes') {
    const valid = WORKSPACE_NAV_BY_ID.lanes.subtabs
    const requested = (segments[1] ?? 'workflows').toLowerCase()
    const tab = valid.find((t) => t.id === requested) ?? valid[0]!
    const entityId = tab.id === 'addons' && segments[2] ? decodeURIComponent(segments[2]) : undefined
    if (entityId !== undefined && segments[3]?.toLowerCase() === MUSIC_STUDIO_SEGMENT) {
      return {
        path: musicStudioPath(entityId),
        workspace: 'lanes',
        subroute: tab.id,
        entityId,
        entityTab: MUSIC_STUDIO_SEGMENT,
        query,
        access: 'admin',
        supportsTimeWindow: false,
        defaultProvenance: 'SYNCED',
      }
    }
    return {
      path: entityId ? entityPath(tab.path, entityId) : tab.path,
      workspace: 'lanes',
      subroute: tab.id,
      entityId,
      query,
      access: tab.access,
      supportsTimeWindow: tab.supportsTimeWindow === true,
      defaultProvenance: tab.defaultProvenance ?? 'LIVE SSE',
    }
  }

  if (head === 'work') {
    const valid = WORKSPACE_NAV_BY_ID.work.subtabs
    const requested = (segments[1] ?? 'goals').toLowerCase()
    const tab = valid.find((t) => t.id === requested) ?? valid[0]!
    const entityId = segments[2] ? decodeURIComponent(segments[2]) : undefined
    return {
      path: entityId ? entityPath(tab.path, entityId) : tab.path,
      workspace: 'work',
      subroute: tab.id,
      entityId,
      query,
      access: tab.access,
      supportsTimeWindow: tab.supportsTimeWindow === true,
      defaultProvenance: tab.defaultProvenance ?? 'SYNCED',
    }
  }

  if (head === 'knowledge') {
    const valid = WORKSPACE_NAV_BY_ID.knowledge.subtabs
    const requested = (segments[1] ?? 'board').toLowerCase()
    const tab = valid.find((t) => t.id === requested) ?? valid[0]!
    const entityId = segments[2] ? decodeURIComponent(segments[2])
      : tab.id === 'board' ? query.post || undefined : undefined
    return {
      path: entityId ? entityPath(tab.path, entityId) : tab.path,
      workspace: 'knowledge',
      subroute: tab.id,
      entityId,
      query,
      access: tab.access,
      supportsTimeWindow: tab.supportsTimeWindow === true,
      defaultProvenance: tab.defaultProvenance ?? 'SYNCED',
    }
  }

  if (head === 'keepers') {
    if (!segments[1]) {
      const timeline = query.view === KEEPER_TIMELINE.id
      return {
        path: ROUTE.keepers,
        workspace: 'keepers',
        subroute: timeline ? KEEPER_TIMELINE.id : 'fleet',
        query,
        access: timeline && query.setup === 'add' ? 'admin' : 'member',
        supportsTimeWindow: false,
        defaultProvenance: timeline ? 'SNAPSHOT' : 'LIVE SSE',
      }
    }
    const entityId = decodeURIComponent(segments[1])
    const entityTab = parseKeeperEntityTab(segments[2]?.toLowerCase())
    return {
      path: keeperPath(entityId, entityTab),
      workspace: 'keepers',
      subroute: 'detail',
      entityId,
      entityTab,
      query,
      access: 'member',
      supportsTimeWindow: false,
      defaultProvenance: entityTab === 'chat' ? 'LIVE SSE' : 'SYNCED',
    }
  }

  if (head === 'observability') {
    const valid = OBSERVABILITY_SUBROUTES
    const requested = (segments[1] ?? 'pulse').toLowerCase()
    const tab = valid.find((t) => t.id === requested) ?? valid[0]!
    if (tab.id === 'quotas') {
      // The bare path stays bare, like the Account profile; the time window
      // reads only usage, the other two tabs are always now.
      const segment = segments[2]?.toLowerCase()
      const view = parseQuotasView(segment)
      return {
        path: segment === view ? quotasPath(view) : ROUTE.runtimeQuotas,
        workspace: 'observability',
        subroute: tab.id,
        entityId: undefined,
        entityTab: view,
        query,
        access: tab.access,
        supportsTimeWindow: view === 'usage' && tab.supportsTimeWindow === true,
        defaultProvenance: tab.defaultProvenance ?? 'SYNCED',
      }
    }
    return {
      path: tab.path,
      workspace: 'observability',
      subroute: tab.id,
      entityId: undefined,
      query,
      access: tab.access,
      supportsTimeWindow: tab.supportsTimeWindow === true,
      defaultProvenance: tab.defaultProvenance ?? 'SYNCED',
    }
  }

  if (head === 'models') {
    return {
      path: ROUTE.models,
      workspace: 'models',
      subroute: 'models',
      query,
      access: 'admin',
      supportsTimeWindow: false,
      defaultProvenance: 'SYNCED',
    }
  }

  if (head === 'settings') {
    const sub = segments[1]?.toLowerCase() || 'runtime'
    const normalizedFromQuery = sub === 'runtime' && query.section?.toLowerCase() === 'connectors'
    const isConnectors = sub === 'connectors' || normalizedFromQuery
    const effectiveSub = isConnectors ? 'connectors' : sub
    let normalizedQuery = query
    if (normalizedFromQuery) {
      const rest: Record<string, string> = {}
      for (const [k, v] of Object.entries(query)) {
        if (k !== 'section') rest[k] = v
      }
      normalizedQuery = rest
    }
    return {
      path: effectiveSub === 'runtime'
        ? ROUTE.settings
        : isConnectors
          ? ROUTE.settingsConnectors
          : settingsSectionPath(effectiveSub),
      workspace: 'settings',
      subroute: effectiveSub,
      query: normalizedQuery,
      access: isConnectors ? 'member' : 'admin',
      supportsTimeWindow: false,
      defaultProvenance: 'SYNCED',
    }
  }

  if (head === 'account') {
    const valid = ACCOUNT_SUBROUTES
    const requested = (segments[1] ?? 'profile').toLowerCase()
    const tab = valid.find((t) => t.id === requested) ?? valid[0]!
    return {
      path: tab.id === 'profile' && !segments[1] ? ROUTE.account : tab.path,
      workspace: 'account',
      subroute: tab.id,
      query,
      access: tab.access,
      supportsTimeWindow: false,
      defaultProvenance: 'SYNCED',
    }
  }

  return {
    path: ROUTE.lanes,
    workspace: 'lanes',
    subroute: 'workflows',
    query,
    access: 'member',
    supportsTimeWindow: false,
    defaultProvenance: 'LIVE SSE',
  }
}

// ── RBAC Evaluation (Fail-Closed, Zero Speculative 403s) ────────────────

export type RouteGuardDecision =
  | { readonly allowed: true }
  | {
      readonly allowed: false
      readonly reason: 'probing' | 'auth_required' | 'admin_only' | 'role_restricted' | 'account_changed' | 'unavailable'
    }

/**
 * Judges whether the current `AuthSession` may mount a route with `access`.
 * - `public` routes (e.g. `/account`) always mount.
 * - `signed_in`:
 *   - `admin`: unlocks `member` and `admin`.
 *   - `worker`: unlocks `member`; receives `admin_only` on `admin` without speculative fetches.
 *   - `player` (holds only `CanPlayMachine`): receives `role_restricted` on `member` and
 *     `admin_only` on `admin` without mounting or firing speculative 403 requests.
 */
export function evaluateRouteAccess(
  access: RouteAccess,
  session: AuthSession,
): RouteGuardDecision {
  if (access === 'public') return { allowed: true }

  switch (session.kind) {
    case 'probing':
      return { allowed: false, reason: 'probing' }
    case 'unavailable':
      return { allowed: false, reason: 'unavailable' }
    case 'account_changed':
      return { allowed: false, reason: 'account_changed' }
    case 'signed_out':
      return { allowed: false, reason: 'auth_required' }
    case 'signed_in':
      if (access === 'admin' && !canAccessAdmin(session)) {
        return { allowed: false, reason: 'admin_only' }
      }
      if (access === 'member' && !canAccessMemberWorkspace(session)) {
        return { allowed: false, reason: 'role_restricted' }
      }
      return { allowed: true }
  }
}

export function isRouteLockedForSession(access: RouteAccess, session: AuthSession): boolean {
  if (access === 'admin') return !canAccessAdmin(session)
  if (access === 'member') return session.kind === 'signed_in' && !canAccessMemberWorkspace(session)
  return false
}

// ── Reactive Hash Router ────────────────────────────────────────────────

function readLocationRoute(): ResolvedRoute {
  return resolveRoute(typeof window === 'undefined' ? '#/lanes' : window.location.hash || '#/lanes')
}

const currentRouteSignal = signal<ResolvedRoute>(readLocationRoute())
export const currentRoute: ReadonlySignal<ResolvedRoute> = currentRouteSignal

let hashListenerInstalled = false

/** A route's address as the hash carries it, without the `#`: the path, then the query when there is one. */
export function routeAddress(route: Pick<ResolvedRoute, 'path' | 'query'>): string {
  const queryEntries = Object.entries(route.query)
  return queryEntries.length > 0
    ? `${route.path}?${new URLSearchParams(queryEntries).toString()}`
    : route.path
}

/** One Keeper's screen. The name alone can also identify an Operator Keeper, so the address keeps
 *  the roster the person came from (`scope`), without carrying a tab's filters along. */
export function keeperTabAddress(
  keeper: string,
  query: ResolvedRoute['query'],
  tab: KeeperEntityTab,
  section?: 'connections',
): string {
  const next: Record<string, string> = {}
  if (isPersonalScope(query)) next.scope = 'personal'
  if (section) next.section = section
  return routeAddress({ path: keeperPath(keeper, tab), query: next })
}

export function navigate(rawPath: string, opts: { readonly replace?: boolean } = {}): ResolvedRoute {
  const next = resolveRoute(rawPath)
  const nextHash = `#${routeAddress(next)}`

  currentRouteSignal.value = next

  if (typeof window !== 'undefined') {
    if (opts.replace && typeof window.history?.replaceState === 'function') {
      window.history.replaceState(null, '', `${window.location.pathname}${window.location.search}${nextHash}`)
    } else if (window.location.hash !== nextHash) {
      window.location.hash = nextHash
    }
  }
  return next
}

export function initAPlusRouter(): () => void {
  if (typeof window === 'undefined') return () => {}

  const syncFromLocation = () => {
    currentRouteSignal.value = readLocationRoute()
  }
  syncFromLocation()

  if (hashListenerInstalled) return () => {}
  hashListenerInstalled = true
  window.addEventListener('hashchange', syncFromLocation)
  window.addEventListener('popstate', syncFromLocation)

  return () => {
    hashListenerInstalled = false
    window.removeEventListener('hashchange', syncFromLocation)
    window.removeEventListener('popstate', syncFromLocation)
  }
}

export function resetRouterForTests(initialPath: string = ROUTE.lanes): void {
  currentRouteSignal.value = resolveRoute(initialPath)
}
