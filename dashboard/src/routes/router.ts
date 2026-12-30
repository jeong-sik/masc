/**
 * Declarative Proposal A+ Router & RBAC Route Manifest.
 *
 * - The workspace manifest supplies both the rail and the mobile navigation.
 * - A workspace and its subtabs can have different access requirements.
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
import { pictureId, type PictureId } from '../lib/picture-names'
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
  DESIGN_BOARD_SEGMENT,
  designBoardPath,
  entityPath,
  KEEPER_ENTITY_TABS,
  keeperPath,
  MUSIC_STUDIO_SEGMENT,
  musicStudioPath,
  ROUTE,
  settingsSectionPath,
  type KeeperEntityTab,
} from './paths'

export type RouteAccess = 'public' | 'member' | 'admin'

export interface L1SubTab {
  readonly id: string
  readonly labelCopy: BilingualCopy
  readonly path: string
  readonly access: RouteAccess
  readonly activeSubroutes?: readonly string[]
  /** The phone opens the subtab that supplies the workspace count. */
  readonly badge?: 'inbox'
  readonly defaultProvenance?: Exclude<ViewProvenance, 'STREAM_GAP'>
}

export interface WorkspaceNavDef {
  readonly id: WorkspaceId
  readonly labelCopy: BilingualCopy
  readonly shortLabelCopy: BilingualCopy
  readonly trunkKey?: '1' | '2' | '3' | '4' | '5' | '6'
  readonly shortcut?: string
  readonly section: 'trunk' | 'footer'
  readonly mobile: 'tab' | 'more'
  readonly defaultPath: string
  readonly access: RouteAccess
  readonly defaultProvenance: Exclude<ViewProvenance, 'STREAM_GAP'>
  readonly subtabs: readonly L1SubTab[]
}

export interface APlusRouteEntry {
  readonly id: string
  readonly workspace: WorkspaceId
  readonly subroute: string
  readonly entityTab?: string
  readonly path: string
  readonly keywords: readonly string[]
  readonly access: RouteAccess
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
  readonly defaultProvenance: Exclude<ViewProvenance, 'STREAM_GAP'>
}

export type { KeeperEntityTab }

// Keep this a query on the fleet. /keepers/connectors is a valid Keeper.
export const KEEPER_TIMELINE = {
  id: CONNECTOR_VIEW,
  path: connectorTimelinePath(),
  personal: connectorTimelinePath() + '&scope=personal',
  access: 'member',
} as const

export const SETTINGS_CONNECTORS = {
  id: 'settings-connectors', workspace: 'settings', subroute: 'connectors',
  path: ROUTE.settingsConnectors, access: 'member',
  keywords: ['connector', 'connectors', 'slack', 'discord', 'telegram', 'imessage', '메신저', '커넥터',
    '메신저 커넥터', '봇', '바인딩', 'mcp', 'oauth', 'webhook', '웹훅', '수신', '발신', '연결 점검'],
  defaultProvenance: 'SYNCED',
} as const satisfies APlusRouteEntry

/** The settings pages a member may open. The server refuses the edits a member may not make; every other page is for admins. */
export const SETTINGS_MEMBER_PAGES: readonly APlusRouteEntry[] = Object.freeze([
  SETTINGS_CONNECTORS,
  { id: 'settings-repositories', workspace: 'settings', subroute: 'repositories', path: ROUTE.settingsRepositories, keywords: ['repo', 'repos', 'git', 'diff', '저장소', 'repositories', 'clone', 'sync', '동기화'], access: 'member', defaultProvenance: 'SNAPSHOT' },
  { id: 'settings-prompts', workspace: 'settings', subroute: 'prompts', path: ROUTE.settingsPrompts, keywords: ['prompt', 'prompts', 'world', 'worldview', 'override', '프롬프트', '세계관', '공유'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'settings-presets', workspace: 'settings', subroute: 'presets', path: ROUTE.settingsPresets, keywords: ['preset', 'presets', 'snapshot', 'restore', 'backup', 'model', 'instructions', '프리셋', '모델', '지시문', '저장', '복원', '되돌리기'], access: 'member', defaultProvenance: 'SYNCED' },
])

export function isKeeperTimeline(route: ResolvedRoute): boolean {
  return route.workspace === 'keepers' && route.subroute === KEEPER_TIMELINE.id
}

/** One Keeper's own screens (`/keepers/:name/*`). On a phone they cover the whole shell. */
export function isKeeperDetail(route: ResolvedRoute): boolean {
  return route.workspace === 'keepers' && !!route.entityId
}

/** The design board (`/lanes/addons/:id/board`). On a phone it covers the whole shell, tabs too: it has its own way back. */
export function isDesignBoard(route: ResolvedRoute): boolean {
  return route.workspace === 'lanes' && route.entityTab === DESIGN_BOARD_SEGMENT
}

export type KeeperNavGroupId = 'chat' | 'memory' | 'workspace' | 'portrait-candle' | 'settings'

export interface KeeperNavGroupDef {
  readonly id: KeeperNavGroupId
  readonly labelCopy: BilingualCopy
  readonly defaultTab: KeeperEntityTab
  readonly tabs: readonly KeeperEntityTab[]
}

/**
 * Grouped Keeper Detail L1 navigation (7 entity tabs → 5 groups).
 * `KEEPER_ENTITY_TABS` stays intact as the 7-tuple URL resolution SSOT.
 */
export const KEEPER_NAV_GROUPS: readonly KeeperNavGroupDef[] = Object.freeze([
  { id: 'chat', labelCopy: KEEPER_GROUP_COPY.chat, defaultTab: 'chat', tabs: ['chat'] },
  { id: 'memory', labelCopy: KEEPER_GROUP_COPY.memory, defaultTab: 'memory', tabs: ['memory'] },
  { id: 'workspace', labelCopy: KEEPER_GROUP_COPY.workspace, defaultTab: 'work-sandbox', tabs: ['work-sandbox', 'files', 'prompt'] },
  { id: 'portrait-candle', labelCopy: KEEPER_GROUP_COPY['portrait-candle'], defaultTab: 'portrait-candle', tabs: ['portrait-candle'] },
  { id: 'settings', labelCopy: KEEPER_GROUP_COPY.settings, defaultTab: 'config', tabs: ['config'] },
])

export function keeperNavGroupOf(tab: KeeperEntityTab): KeeperNavGroupDef {
  return KEEPER_NAV_GROUPS.find((group) => group.tabs.includes(tab)) ?? KEEPER_NAV_GROUPS[0]!
}

/** A part of the `config` tab with a screen of its own, by the `section` its tab opens. */
export type KeeperSettingsSection = 'connections' | 'services' | 'secrets'

/** The second row under a group. */
export type KeeperSegment = 'work-sandbox' | 'files' | 'prompt' | 'config' | KeeperSettingsSection

const KEEPER_GROUP_SEGMENTS: Readonly<Record<KeeperNavGroupId, readonly KeeperSegment[]>> = Object.freeze({
  chat: [],
  memory: [],
  workspace: ['work-sandbox', 'files', 'prompt'],
  'portrait-candle': [],
  settings: ['config', 'connections', 'services', 'secrets'],
})

/** Whether the address reads the roster of the person's own Keepers. */
function isPersonalScope(query: ResolvedRoute['query']): boolean {
  return query.scope === 'personal'
}

/** The second row under a group. A personal Keeper's settings are one screen, its model and its readers. */
export function keeperSegmentsOf(group: KeeperNavGroupId, query: ResolvedRoute['query']): readonly KeeperSegment[] {
  return group === 'settings' && isPersonalScope(query) ? [] : KEEPER_GROUP_SEGMENTS[group]
}

/** `oauth` and `slack-bot` are links that also take the focus to their part of the screen. */
const SETTINGS_SECTIONS: ReadonlyMap<string, KeeperSettingsSection> = new Map([
  ['connections', 'connections'],
  ['slack-bot', 'connections'],
  ['services', 'services'],
  ['oauth', 'services'],
  ['secrets', 'secrets'],
])

/** The screen of the `config` tab that a `section` opens; null for the settings themselves. */
export function keeperSettingsSectionOf(section: string | undefined): KeeperSettingsSection | null {
  return section === undefined ? null : SETTINGS_SECTIONS.get(section.trim().toLowerCase()) ?? null
}

/** The second-row screen an address opens; a tab whose group has no second row has none. */
export function keeperSegmentOf(tab: KeeperEntityTab, query: ResolvedRoute['query']): KeeperSegment | null {
  switch (tab) {
    case 'config':
      if (isPersonalScope(query)) return null
      return keeperSettingsSectionOf(query.section) ?? 'config'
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
  readonly labelCopy: BilingualCopy
  readonly path: string
  readonly access: RouteAccess
  readonly defaultProvenance: Exclude<ViewProvenance, 'STREAM_GAP'>
}

/** Per-subroute RBAC & provenance SSOT for Observability (independent of grouped L1 tabs). */
export const OBSERVABILITY_SUBROUTES: readonly SubrouteMeta[] = Object.freeze([
  { id: 'pulse', labelCopy: NAV_SUBTAB_COPY.pulse, path: ROUTE.pulse, access: 'member', defaultProvenance: 'LIVE SSE' },
  { id: 'quotas', labelCopy: NAV_L2_SEGMENT_COPY.quotas, path: ROUTE.runtimeQuotas, access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'quotas-limits', labelCopy: NAV_L2_SEGMENT_COPY['quotas-limits'], path: ROUTE.runtimeQuotasLimits, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'usage', labelCopy: NAV_L2_SEGMENT_COPY.usage, path: ROUTE.runtimeUsage, access: 'member', defaultProvenance: 'LIVE SSE' },
  { id: 'job-runs', labelCopy: NAV_L2_SEGMENT_COPY['job-runs'], path: ROUTE.jobRuns, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'tools', labelCopy: NAV_SUBTAB_COPY.tools, path: ROUTE.runtimeTools, access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'sandboxes', labelCopy: NAV_L2_SEGMENT_COPY.sandboxes, path: ROUTE.infraSandboxes, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'disk', labelCopy: NAV_L2_SEGMENT_COPY.disk, path: ROUTE.infraDisk, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'logs', labelCopy: NAV_L2_SEGMENT_COPY.logs, path: ROUTE.infraLogs, access: 'admin', defaultProvenance: 'LIVE SSE' },
])

/** Per-subroute RBAC & provenance SSOT for Account (independent of grouped L1 tabs). */
export const ACCOUNT_SUBROUTES: readonly SubrouteMeta[] = Object.freeze([
  { id: 'profile', labelCopy: NAV_L2_SEGMENT_COPY.profile, path: ROUTE.accountProfile, access: 'public', defaultProvenance: 'SYNCED' },
  { id: 'pats', labelCopy: NAV_L2_SEGMENT_COPY.pats, path: ROUTE.accountPats, access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'providers', labelCopy: NAV_L2_SEGMENT_COPY.providers, path: ROUTE.accountProviders, access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'slack', labelCopy: NAV_L2_SEGMENT_COPY.slack, path: ROUTE.accountSlack, access: 'public', defaultProvenance: 'SYNCED' },
  { id: 'members', labelCopy: NAV_L2_SEGMENT_COPY.members, path: ROUTE.accountMembers, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'credentials', labelCopy: NAV_L2_SEGMENT_COPY.credentials, path: ROUTE.accountCredentials, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'permission-sets', labelCopy: NAV_L2_SEGMENT_COPY['permission-sets'], path: ROUTE.accountPermissionSets, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'invites', labelCopy: NAV_L2_SEGMENT_COPY.invites, path: ROUTE.accountInvites, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'allowlist', labelCopy: NAV_L2_SEGMENT_COPY.allowlist, path: ROUTE.accountAllowlist, access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'changes', labelCopy: NAV_L2_SEGMENT_COPY.changes, path: ROUTE.accountChanges, access: 'admin', defaultProvenance: 'SYNCED' },
])

export function isSubtabActive(tab: L1SubTab, subroute: string): boolean {
  return tab.activeSubroutes ? tab.activeSubroutes.includes(subroute) : tab.id === subroute
}

/**
 * Workspace order, keyboard shortcuts and placement on both screen sizes.
 */
export const WORKSPACE_NAV: readonly WorkspaceNavDef[] = Object.freeze([
  {
    id: 'lanes',
    labelCopy: NAV_TRUNK_COPY.lanes,
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.lanes,
    mobile: 'tab',
    trunkKey: '1',
    shortcut: '1',
    section: 'trunk',
    defaultPath: ROUTE.lanes,
    access: 'member',
    defaultProvenance: 'LIVE SSE',
    subtabs: [
      { id: 'workflows', labelCopy: NAV_SUBTAB_COPY.workflows, path: ROUTE.lanes, access: 'member', defaultProvenance: 'LIVE SSE' },
      { id: 'addons', labelCopy: NAV_SUBTAB_COPY.addons, path: ROUTE.lanesAddons, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'course', labelCopy: NAV_SUBTAB_COPY.course, path: ROUTE.lanesCourse, access: 'member', defaultProvenance: 'SNAPSHOT' },
    ],
  },
  {
    id: 'work',
    labelCopy: NAV_TRUNK_COPY.work,
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.work,
    mobile: 'tab',
    trunkKey: '2',
    shortcut: '2',
    section: 'trunk',
    defaultPath: ROUTE.workGoals,
    access: 'member',
    defaultProvenance: 'SYNCED',
    subtabs: [
      { id: 'goals', labelCopy: NAV_SUBTAB_COPY.goals, path: ROUTE.workGoals, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'tasks', labelCopy: NAV_SUBTAB_COPY.tasks, path: ROUTE.workTasks, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'schedules', labelCopy: NAV_SUBTAB_COPY.schedules, path: ROUTE.workSchedules, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'inbox', badge: 'inbox', labelCopy: NAV_SUBTAB_COPY.inbox, path: ROUTE.workInbox, access: 'member', defaultProvenance: 'LIVE SSE' },
      { id: 'candle', labelCopy: NAV_SUBTAB_COPY.candle, path: ROUTE.workCandle, access: 'member', defaultProvenance: 'SYNCED' },
    ],
  },
  {
    id: 'keepers',
    labelCopy: NAV_TRUNK_COPY.keepers,
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.keepers,
    mobile: 'tab',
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
    labelCopy: NAV_TRUNK_COPY.knowledge,
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.knowledge,
    mobile: 'tab',
    trunkKey: '4',
    shortcut: '4',
    section: 'trunk',
    defaultPath: ROUTE.knowledgeBoard,
    access: 'member',
    defaultProvenance: 'SYNCED',
    subtabs: [
      { id: 'board', labelCopy: NAV_SUBTAB_COPY.board, path: ROUTE.knowledgeBoard, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'wiki', labelCopy: NAV_SUBTAB_COPY.wiki, path: ROUTE.knowledgeWiki, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'artifacts', labelCopy: NAV_SUBTAB_COPY.artifacts, path: ROUTE.knowledgeArtifacts, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'memory', labelCopy: NAV_SUBTAB_COPY.memory, path: ROUTE.knowledgeMemory, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'constitution', labelCopy: NAV_SUBTAB_COPY.constitution, path: ROUTE.knowledgeConstitution, access: 'member', defaultProvenance: 'SYNCED' },
      { id: 'skills', labelCopy: NAV_SUBTAB_COPY.skills, path: ROUTE.knowledgeSkills, access: 'member', defaultProvenance: 'SYNCED' },
    ],
  },
  {
    id: 'observability',
    labelCopy: NAV_TRUNK_COPY.observability,
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.observability,
    mobile: 'more',
    trunkKey: '5',
    shortcut: '5',
    section: 'trunk',
    defaultPath: ROUTE.pulse,
    access: 'member',
    defaultProvenance: 'LIVE SSE',
    subtabs: [
      { id: 'pulse', labelCopy: NAV_SUBTAB_COPY.pulse, path: ROUTE.pulse, access: 'member', activeSubroutes: ['pulse'], defaultProvenance: 'LIVE SSE' },
      { id: 'quotas', labelCopy: NAV_SUBTAB_COPY.quotas, path: ROUTE.runtimeQuotas, access: 'member', activeSubroutes: ['quotas', 'quotas-limits', 'usage'], defaultProvenance: 'SYNCED' },
      { id: 'tools', labelCopy: NAV_SUBTAB_COPY.tools, path: ROUTE.runtimeTools, access: 'member', activeSubroutes: ['tools'], defaultProvenance: 'SYNCED' },
      { id: 'sandboxes', labelCopy: NAV_SUBTAB_COPY.sandboxes, path: ROUTE.infraSandboxes, access: 'admin', activeSubroutes: ['sandboxes', 'disk', 'logs', 'job-runs'], defaultProvenance: 'SYNCED' },
    ],
  },
  {
    id: 'models',
    labelCopy: NAV_TRUNK_COPY.models,
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.models,
    mobile: 'more',
    trunkKey: '6',
    shortcut: '6',
    section: 'trunk',
    defaultPath: ROUTE.models,
    access: 'admin',
    defaultProvenance: 'SYNCED',
    subtabs: [
      { id: 'models', labelCopy: NAV_SUBTAB_COPY.models, path: ROUTE.models, access: 'admin', defaultProvenance: 'SYNCED' },
      { id: 'answers', labelCopy: NAV_SUBTAB_COPY['model-answers'], path: ROUTE.modelAnswers, access: 'admin', defaultProvenance: 'SYNCED' },
    ],
  },
  {
    id: 'settings',
    labelCopy: NAV_TRUNK_COPY.settings,
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.settings,
    mobile: 'more',
    shortcut: ',',
    section: 'footer',
    defaultPath: ROUTE.settings,
    access: 'member',
    defaultProvenance: 'SYNCED',
    subtabs: [],
  },
  {
    id: 'account',
    labelCopy: NAV_TRUNK_COPY.account,
    shortLabelCopy: NAV_TRUNK_SHORT_COPY.account,
    mobile: 'more',
    section: 'footer',
    defaultPath: ROUTE.account,
    access: 'public',
    defaultProvenance: 'SYNCED',
    subtabs: [
      { id: 'profile', labelCopy: NAV_SUBTAB_COPY['account-profile'], path: ROUTE.accountProfile, access: 'public', activeSubroutes: ['profile', 'pats', 'providers', 'slack'], defaultProvenance: 'SYNCED' },
      { id: 'members', labelCopy: NAV_SUBTAB_COPY['account-members'], path: ROUTE.accountMembers, access: 'admin', activeSubroutes: ['members', 'credentials', 'permission-sets', 'invites', 'allowlist', 'changes'], defaultProvenance: 'SYNCED' },
    ],
  },
])

export function inboxTab(item: WorkspaceNavDef): L1SubTab | undefined {
  return item.subtabs.find(tab => tab.badge === 'inbox')
}

export const TRUNK_NAV: readonly WorkspaceNavDef[] = Object.freeze(
  WORKSPACE_NAV.filter((entry) => entry.section === 'trunk'),
)

export const FOOTER_NAV: readonly WorkspaceNavDef[] = Object.freeze(
  WORKSPACE_NAV.filter((entry) => entry.section === 'footer'),
)

export const WORKSPACE_NAV_BY_ID: Readonly<Record<WorkspaceId, WorkspaceNavDef>> = Object.freeze(
  Object.fromEntries(WORKSPACE_NAV.map((entry) => [entry.id, entry])) as Record<WorkspaceId, WorkspaceNavDef>,
)

/** The brand, empty addresses and unrecognised addresses open this same screen. */
export const DASHBOARD_HOME = {
  id: 'lanes-workflows', workspace: 'lanes', subroute: 'workflows', path: ROUTE.lanes,
  keywords: ['lane', 'flow', 'workflow', 'home', 'keeper', 'goal', '레인', '흐름', '워크플로우', '홈', 'monitor', '모니터링', '감시', '연결'],
  access: 'member', defaultProvenance: 'LIVE SSE',
} as const satisfies APlusRouteEntry

/**
 * The screens the command palette opens, with words that also find them. Their names are the menu's (`screenName`).
 * The path and role also apply to direct links.
 */
export const ROUTE_MANIFEST: readonly APlusRouteEntry[] = Object.freeze([
  DASHBOARD_HOME,
  { id: 'lanes-course', workspace: 'lanes', subroute: 'course', path: ROUTE.lanesCourse, keywords: ['patchbay', 'course', 'recipe', 'lesson', '패치베이', '강좌', '강의', '실습', '배선', '업무 조합'], access: 'member', defaultProvenance: 'SNAPSHOT' },
  { id: 'lanes-addons', workspace: 'lanes', subroute: 'addons', path: ROUTE.lanesAddons, keywords: ['addon', 'browser', 'plugin', 'rack', '애드온', '모듈', '브라우저', 'browser lane', '구독', 'webhook', '웹훅', '입출력'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'work-goals', workspace: 'work', subroute: 'goals', path: ROUTE.workGoals, keywords: ['goal', 'criterion', 'verification', '목표'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'work-tasks', workspace: 'work', subroute: 'tasks', path: ROUTE.workTasks, keywords: ['task', 'backlog', '작업'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'work-schedules', workspace: 'work', subroute: 'schedules', path: ROUTE.workSchedules, keywords: ['schedule', 'schedules', 'cron', 'automation', '일정', '예약', '스케줄', '알람', 'alarm', 'timer'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'work-inbox', workspace: 'work', subroute: 'inbox', path: ROUTE.workInbox, keywords: ['inbox', 'approval', 'ask', 'gate', '승인', '질문', '인박스', 'hitl', 'unified'], access: 'member', defaultProvenance: 'LIVE SSE' },
  { id: 'work-candle', workspace: 'work', subroute: 'candle', path: ROUTE.workCandle, keywords: ['candle', 'ledger', 'reward', 'scorecard', '캔들', '보상'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'keepers-fleet', workspace: 'keepers', subroute: 'fleet', path: ROUTE.keepers, keywords: ['keeper', 'agent', 'fleet', 'chat', '키퍼', '목록', '대화', 'wall', '생성', '설정'], access: 'member', defaultProvenance: 'LIVE SSE' },
  { id: 'knowledge-board', workspace: 'knowledge', subroute: 'board', path: ROUTE.knowledgeBoard, keywords: ['board', 'hearth', 'post', 'comment', '게시판', '보드'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'knowledge-wiki', workspace: 'knowledge', subroute: 'wiki', path: ROUTE.knowledgeWiki, keywords: ['wiki', 'lint', 'librarian', '위키'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'knowledge-artifacts', workspace: 'knowledge', subroute: 'artifacts', path: ROUTE.knowledgeArtifacts, keywords: ['artifact', 'html', 'markdown', '아티팩트', '산출물'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'knowledge-memory', workspace: 'knowledge', subroute: 'memory', path: ROUTE.knowledgeMemory, keywords: ['memory', 'world', 'conflict', 'diff', '기억', '메모리', '공유 기억', '세계 기억', '월드 메모리'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'knowledge-constitution', workspace: 'knowledge', subroute: 'constitution', path: ROUTE.knowledgeConstitution, keywords: ['constitution', 'norms', '헌법', '규범', '조항', '개정', '의회'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'knowledge-skills', workspace: 'knowledge', subroute: 'skills', path: ROUTE.knowledgeSkills, keywords: ['skill', 'skills', 'SKILL.md', '스킬', '작업 요령'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'obs-pulse', workspace: 'observability', subroute: 'pulse', path: ROUTE.pulse, keywords: ['overview', 'pulse', 'kpi', 'heartbeat', '펄스', '관측', '개요'], access: 'member', defaultProvenance: 'LIVE SSE' },
  { id: 'obs-quotas', workspace: 'observability', subroute: 'quotas', path: ROUTE.runtimeQuotas, keywords: ['running', 'live', 'turn', 'keeper', 'account', '실행', '도는 것', '턴', '계정', '막힘', '제공자'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'obs-quotas-limits', workspace: 'observability', subroute: 'quotas-limits', path: ROUTE.runtimeQuotasLimits, keywords: ['provider', 'quota', 'rate limit', '429', '프로바이더', '할당량', 'codex', 'claude', 'antigravity', 'glm', 'kimi', '한도', '잔액', '제공자'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'obs-usage', workspace: 'observability', subroute: 'usage', path: ROUTE.runtimeUsage, keywords: ['usage', 'cache', 'cost', 'spend', 'velocity', 'prompt', 'token', '사용량', '캐시', '효율', '토큰', '비용'], access: 'member', defaultProvenance: 'LIVE SSE' },
  { id: 'obs-job-runs', workspace: 'observability', subroute: 'job-runs', path: ROUTE.jobRuns, keywords: ['job', 'run', 'history', 'exact', 'judge', 'verifier', 'librarian', '내부 작업', '기록', '이력', '검증', '심판'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'obs-tools', workspace: 'observability', subroute: 'tools', path: ROUTE.runtimeTools, keywords: ['tool', '도구', 'mcp', '호출', '실패율'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'obs-sandboxes', workspace: 'observability', subroute: 'sandboxes', path: ROUTE.infraSandboxes, keywords: ['sandbox', 'microvm', 'ssh', 'docker', '샌드박스', 'firecracker', '파이어크래커', '작업 공간'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'obs-disk', workspace: 'observability', subroute: 'disk', path: ROUTE.infraDisk, keywords: ['disk', 'host storage', 'space', 'volume', '디스크', '용량', '저장소', '여유 공간', '저장 공간', '볼륨', '정리'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'obs-logs', workspace: 'observability', subroute: 'logs', path: ROUTE.infraLogs, keywords: ['log', 'logs', 'stream', '로그', 'live', 'sse', 'activity', '서버 로그', '활동 기록'], access: 'admin', defaultProvenance: 'LIVE SSE' },
  { id: 'models', workspace: 'models', subroute: 'models', path: ROUTE.models, keywords: ['model', 'models', 'account', 'order', 'login', 'subscription', 'api key', 'quota', '모델', '계정', '순서', '구독', '로그인', '한도', '추론 강도', 'claude', 'codex', 'lane', '레인', 'failover', '페일오버', 'routing', '라우팅', 'provider', '제공자', '프로바이더', 'runtime', '런타임'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'settings', workspace: 'settings', subroute: 'runtime', path: ROUTE.settings, keywords: ['setting', 'config', 'toml', 'schema', '설정', 'diff', 'runtime.toml', 'patch'], access: 'member', defaultProvenance: 'SYNCED' },
  ...SETTINGS_MEMBER_PAGES,
  { id: 'shared-storage', workspace: 'settings', subroute: 'storage', path: ROUTE.sharedStorage, keywords: ['storage', 'shared folders', 'dropbox', 'google drive', 'icloud', '공유', '폴더', '드라이브', '저장소'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'account-profile', workspace: 'account', subroute: 'profile', path: ROUTE.accountProfile, keywords: ['account', 'profile', 'login', 'logout', 'workspace', 'bearer', '계정', 'whoami', 'local-operator', '프로필', 'appearance', 'microphone', 'theme', 'font', 'density', '화면', '마이크', '설정', 'session', '로그인한 곳', 'preferences'], access: 'public', defaultProvenance: 'SYNCED' },
  { id: 'account-pats', workspace: 'account', subroute: 'pats', path: ROUTE.accountPats, keywords: ['account', 'pat', 'token', 'mcp', '토큰', 'personal access token', '개인 액세스 토큰', 'pats'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'account-providers', workspace: 'account', subroute: 'providers', path: ROUTE.accountProviders, keywords: ['account', 'provider', 'api key', 'oauth', 'login', 'subscription', '제공자', '구독', 'API 키', 'provider accounts'], access: 'member', defaultProvenance: 'SYNCED' },
  { id: 'account-slack', workspace: 'account', subroute: 'slack', path: ROUTE.accountSlack, keywords: ['account', 'slack', 'link', 'unlink', 'sign in with slack', '슬랙', '연결', 'Slack 계정'], access: 'public', defaultProvenance: 'SYNCED' },
  { id: 'account-members', workspace: 'account', subroute: 'members', path: ROUTE.accountMembers, keywords: ['account', 'member', 'admin', 'disable', 'revoke', '구성원', 'members'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'account-credentials', workspace: 'account', subroute: 'credentials', path: ROUTE.accountCredentials, keywords: ['account', 'credential', 'session', 'sign-in', 'token', 'pat', 'revoke', '세션', '토큰', '해지'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'account-permission-sets', workspace: 'account', subroute: 'permission-sets', path: ROUTE.accountPermissionSets, keywords: ['account', 'permission', 'permission set', 'boundary', 'rbac', '권한 묶음', 'permission sets'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'account-invites', workspace: 'account', subroute: 'invites', path: ROUTE.accountInvites, keywords: ['account', 'invite', '초대', 'invitation'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'account-allowlist', workspace: 'account', subroute: 'allowlist', path: ROUTE.accountAllowlist, keywords: ['account', 'allowlist', 'google', 'github', '로그인 허용 목록', 'sign-in'], access: 'admin', defaultProvenance: 'SYNCED' },
  { id: 'account-changes', workspace: 'account', subroute: 'changes', path: ROUTE.accountChanges, keywords: ['account', 'changes', 'audit', '접근 변경', '변경', 'access'], access: 'admin', defaultProvenance: 'SYNCED' },
])

/**
 * Legacy hash aliases cleanly mapped onto Proposal A+ canonical paths.
 */
const LEGACY_PATH_ALIASES: Readonly<Record<string, string>> = Object.freeze({
  '': DASHBOARD_HOME.path,
  '/': DASHBOARD_HOME.path,
  '/flows': ROUTE.lanes,
  '/workflows': ROUTE.lanes,
  '/pulse': ROUTE.pulse,
  '/overview': ROUTE.pulse,
  '/command': ROUTE.pulse,
  '/runtime': ROUTE.runtimeQuotas,
  '/runtime/quotas': ROUTE.runtimeQuotas,
  '/runtime/efficiency': ROUTE.runtimeUsage,
  '/observability/efficiency': ROUTE.runtimeUsage,
  '/observability/quotas/usage': ROUTE.runtimeUsage,
  '/runtime/tools': ROUTE.runtimeTools,
  '/runtime/prompts': ROUTE.settingsPrompts,
  '/observability/prompts': ROUTE.settingsPrompts,
  '/runtime/addons': ROUTE.lanesAddons,
  '/addons': ROUTE.lanesAddons,
  '/infra': ROUTE.infraSandboxes,
  '/infra/sandboxes': ROUTE.infraSandboxes,
  '/infra/repos': ROUTE.settingsRepositories,
  '/observability/repos': ROUTE.settingsRepositories,
  '/infra/logs': ROUTE.infraLogs,
  '/monitoring': ROUTE.runtimeUsage,
  '/monitor': ROUTE.runtimeUsage,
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
  '/skills': ROUTE.knowledgeSkills,
  '/logs': ROUTE.infraLogs,
  '/sandboxes': ROUTE.infraSandboxes,
  '/repos': ROUTE.settingsRepositories,
  '/config': ROUTE.settings,
  '/accounts': ROUTE.account,
  '/login': ROUTE.account,
})

/** The screens that open under an Add-on installation's address. Each asks for the admin role. */
const ADDON_SCREENS = [
  { segment: MUSIC_STUDIO_SEGMENT, path: musicStudioPath },
  { segment: DESIGN_BOARD_SEGMENT, path: designBoardPath },
] as const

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

/** The settings page that stands under the Models menu. Its address under the settings opens it there. */
const MODEL_ANSWERS = 'answers'

function modelsRoute(screen: string | undefined, query: Record<string, string>): ResolvedRoute {
  const { subtabs } = WORKSPACE_NAV_BY_ID.models
  const { id, path, access, defaultProvenance = 'SYNCED' } = subtabs.find((tab) => tab.id === screen) ?? subtabs[0]!
  return { path, workspace: 'models', subroute: id, query, access, defaultProvenance }
}

export function resolveRoute(rawInput: string): ResolvedRoute {
  const { pathname, query } = normalizeRawInput(rawInput)
  const segments = pathname.split('/').filter(Boolean)
  const head = segments[0]?.toLowerCase()

  if (head === 'lanes') {
    const valid = WORKSPACE_NAV_BY_ID.lanes.subtabs
    const requested = (segments[1] ?? 'workflows').toLowerCase()
    const tab = valid.find((t) => t.id === requested) ?? valid[0]!
    const entityId = tab.id === 'addons' && segments[2] ? decodeURIComponent(segments[2]) : undefined
    const screen = ADDON_SCREENS.find(({ segment }) => segment === segments[3]?.toLowerCase())
    if (entityId !== undefined && screen !== undefined) {
      return {
        path: screen.path(entityId),
        workspace: 'lanes',
        subroute: tab.id,
        entityId,
        entityTab: screen.segment,
        query,
        access: 'admin',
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
        defaultProvenance: timeline ? 'SYNCED' : 'LIVE SSE',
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
      defaultProvenance: entityTab === 'chat' ? 'LIVE SSE' : 'SYNCED',
    }
  }

  if (head === 'observability') {
    // A screen may own two segments; an address below no screen opens the one above it.
    const at = (depth: number) => {
      const path = `/${segments.slice(0, depth).join('/').toLowerCase()}`
      return OBSERVABILITY_SUBROUTES.find((screen) => screen.path === path)
    }
    const tab = at(3) ?? at(2) ?? OBSERVABILITY_SUBROUTES[0]!
    return {
      path: tab.path,
      workspace: 'observability',
      subroute: tab.id,
      entityId: undefined,
      query,
      access: tab.access,
      defaultProvenance: tab.defaultProvenance ?? 'SYNCED',
    }
  }

  if (head === 'models') return modelsRoute(segments[1]?.toLowerCase(), query)

  if (head === 'settings') {
    const sub = segments[1]?.toLowerCase() || 'runtime'
    const named = sub === 'runtime' ? query.section?.toLowerCase() : sub
    if (named === MODEL_ANSWERS) {
      const { section: _section, ...rest } = query
      return modelsRoute(MODEL_ANSWERS, sub === 'runtime' ? rest : query)
    }
    const memberPage = SETTINGS_MEMBER_PAGES.find((page) => page.subroute === named)
    if (memberPage) {
      const { section: _section, ...rest } = query
      return {
        path: memberPage.path,
        workspace: 'settings',
        subroute: memberPage.subroute,
        query: sub === 'runtime' ? rest : query,
        access: memberPage.access,
        defaultProvenance: memberPage.defaultProvenance,
      }
    }
    return {
      path: sub === 'runtime' ? ROUTE.settings : settingsSectionPath(sub),
      workspace: 'settings',
      subroute: sub,
      query,
      // The home lists the pages the reader may open.
      access: named === undefined ? 'member' : 'admin',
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
      defaultProvenance: 'SYNCED',
    }
  }

  const { path, workspace, subroute, access, defaultProvenance } = DASHBOARD_HOME
  return { path, workspace, subroute, query, access, defaultProvenance }
}

// ── RBAC Evaluation (Fail-Closed, Zero Speculative 403s) ────────────────

export type RouteGuardDecision =
  | { readonly allowed: true }
  | {
      readonly allowed: false
      readonly reason: 'probing' | 'auth_required' | 'admin_only' | 'role_restricted' | 'account_changed' | 'access_denied' | 'unavailable'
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
    case 'access_denied':
      return { allowed: false, reason: 'access_denied' }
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
  return resolveRoute(typeof window === 'undefined' ? '' : window.location.hash)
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

export function chatPictureOf(query: ResolvedRoute['query']): PictureId | null {
  return pictureId(query.chatPicture)
}

/** A roster can show a conversation at /keepers before the reader picks a row.
 * A picture link always names the actual Keeper, even if the roster changes. */
export function chatPictureAddress(keeper: string, current: ResolvedRoute['query'], picture: PictureId | null): string {
  const query = { ...current }
  if (picture === null) delete query.chatPicture
  else query.chatPicture = picture
  return routeAddress({ path: keeperPath(keeper, 'chat'), query })
}

/** One Keeper's screen. The name alone can also identify an Operator Keeper, so the address keeps
 *  the roster the person came from (`scope`), without carrying a tab's filters along. */
export function keeperTabAddress(
  keeper: string,
  query: ResolvedRoute['query'],
  tab: KeeperEntityTab,
  section?: KeeperSettingsSection,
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

export function resetRouterForTests(initialPath: string = DASHBOARD_HOME.path): void {
  currentRouteSignal.value = resolveRoute(initialPath)
}
