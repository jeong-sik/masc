// Every static route path of the Dashboard, spelled once.
//
// The router's navigation tables, its legacy redirects and its resolver read
// these, and so does any screen that links to a route. A path that is spelled
// in one place cannot drift between the table that defines a route and the
// link that opens it.

export const ROUTE = {
  lanes: '/lanes',
  lanesAddons: '/lanes/addons',
  lanesCourse: '/lanes/course',
  pulse: '/observability/pulse',
  workGoals: '/work/goals',
  workTasks: '/work/tasks',
  workSchedules: '/work/schedules',
  workInbox: '/work/inbox',
  workCandle: '/work/candle',
  knowledgeBoard: '/knowledge/board',
  knowledgeWiki: '/knowledge/wiki',
  knowledgeArtifacts: '/knowledge/artifacts',
  knowledgeMemory: '/knowledge/memory',
  knowledgeConstitution: '/knowledge/constitution',
  knowledgeSkills: '/knowledge/skills',
  keepers: '/keepers',
  runtimeQuotas: '/observability/quotas',
  runtimeQuotasLimits: '/observability/quotas/limits',
  runtimeUsage: '/observability/usage',
  jobRuns: '/observability/job-runs',
  runtimeTools: '/observability/tools',
  infraSandboxes: '/observability/sandboxes',
  infraDisk: '/observability/disk',
  infraLogs: '/observability/logs',
  models: '/models',
  modelAnswers: '/models/answers',
  settings: '/settings',
  settingsConnectors: '/settings/connectors',
  sharedStorage: '/settings/storage',
  settingsRepositories: '/settings/repositories',
  settingsPrompts: '/settings/prompts',
  settingsPresets: '/settings/presets',
  account: '/account',
  accountProfile: '/account/profile',
  accountPats: '/account/pats',
  accountProviders: '/account/providers',
  accountSlack: '/account/slack',
  accountMembers: '/account/members',
  accountCredentials: '/account/credentials',
  accountPermissionSets: '/account/permission-sets',
  accountInvites: '/account/invites',
  accountAllowlist: '/account/allowlist',
  accountChanges: '/account/changes',
} as const

/** The text of runtime.toml, under the advanced settings. */
export const RUNTIME_TOML_PATH = `${ROUTE.settings}?section=toml`

/** Only focuses the control. Following this link can never change connectivity. */
export const VM_INTERNET_SECTION = 'vm-internet'
export const VM_INTERNET_PATH = `${ROUTE.infraSandboxes}?section=${VM_INTERNET_SECTION}`

/** The models screen with one shared account in sight. */
export function modelAccountPath(account: string): string {
  return `${ROUTE.models}?account=${encodeURIComponent(account)}`
}

/** The models screen with one internal job in sight. */
export function modelJobPath(job: string): string {
  return `${ROUTE.models}?job=${encodeURIComponent(job)}`
}

/** The record of internal jobs, with the runs of one of them alone. */
export function jobRunsPath(job: string): string {
  return `${ROUTE.jobRuns}?job=${encodeURIComponent(job)}`
}

/** What the shared memory screen shows in place of the memories. */
export const MEMORY_SECTION_QUERY = 'section'

/** How the job that picks what a Keeper remembers stands for each Keeper. */
export const MEMORY_JOB_PATH = `${ROUTE.knowledgeMemory}?${MEMORY_SECTION_QUERY}=writers`
export const MEMORY_HISTORY_PATH = `${ROUTE.knowledgeMemory}?${MEMORY_SECTION_QUERY}=history`
export const MEMORY_CONFLICTS_PATH = `${ROUTE.knowledgeMemory}?${MEMORY_SECTION_QUERY}=conflicts`
export const MEMORY_ANALYSIS_PATH = `${ROUTE.knowledgeMemory}?${MEMORY_SECTION_QUERY}=analysis`
export const MEMORY_RELATIONS_PATH = `${ROUTE.knowledgeMemory}?${MEMORY_SECTION_QUERY}=relations`
export const WORLD_LIVE_PATH = `${ROUTE.knowledgeMemory}?${MEMORY_SECTION_QUERY}=live`

/** The settings that hold the words, whatever page they stand on. */
export function settingsSearchPath(words: string): string {
  return `${ROUTE.settings}?q=${encodeURIComponent(words)}`
}
export const LANES_VIEW_QUERY = 'view'
export const LANES_PATCH_QUERY = 'patch'
export const LANES_CHAPTER_QUERY = 'chapter'
export const LANES_PRACTICE_QUERY = 'practice'
export const LANES_TRIGGERS_QUERY = 'triggers'
export const LANES_TRIGGER_INSTALL_QUERY = 'install'
const LANES_TRIGGER_CHOICE_QUERY = 'choice'
export const LANES_TRIGGER_KEEPER_QUERY = 'keeper'

export type PatchbayPractice = 'course-1' | 'course-2' | 'example' | 'it-studio'
export type PatchbayTriggersTab = 'wizard' | 'webhooks' | 'signals' | 'logs'

export interface PatchbayTriggersRequest {
  readonly tab: PatchbayTriggersTab
  readonly installationId: string | null
  readonly keeper?: string | null
  readonly choiceId?: string
}

export function patchbayCoursePath(lesson?: string): string {
  return lesson === undefined ? ROUTE.lanesCourse : `${ROUTE.lanesCourse}?lesson=${encodeURIComponent(lesson)}`
}

/** Never put a work item, amount or evidence reference in the address. */
export function patchbayStudyPath(lesson?: string): string {
  const query = new URLSearchParams({ study: 'outcomes' })
  if (lesson !== undefined) query.set('lesson', lesson)
  return `${ROUTE.lanesCourse}?${query}`
}

/** Cross from the classroom to a clean live picker with only a catalogue number. */
export function patchbayRecipePath(id: string): string {
  return `${patchbayPath()}&recipe=${encodeURIComponent(id)}`
}

export function patchbayRecipeOf(query: Readonly<Record<string, string>>): string | null {
  if (query[LANES_VIEW_QUERY] !== 'patchbay' || query[LANES_PRACTICE_QUERY] !== undefined
      || query[LANES_PATCH_QUERY] !== undefined || query[LANES_TRIGGERS_QUERY] !== undefined) return null
  // The lazy recipe sheet owns the catalogue, including which IDs exist.
  return query.recipe || null
}

export function patchbayTriggerSetupPath(choiceId: string): string {
  return patchbayPath(undefined, { tab: 'wizard', installationId: null, choiceId })
}

export function patchbayTriggersPath(
  tab: PatchbayTriggersTab = 'wizard',
  installationId?: string | null,
  keeper?: string | null,
): string {
  return patchbayPath(undefined, { tab, installationId: installationId?.trim() || null, keeper })
}

export function patchbayTriggersOf(
  query: Readonly<Record<string, string>>,
): PatchbayTriggersRequest | null {
  const raw = query[LANES_TRIGGERS_QUERY]
  if (raw === undefined) return null
  let tab: PatchbayTriggersTab
  switch (raw) {
    case 'wizard':
    case 'webhooks':
    case 'signals':
    case 'logs':
      tab = raw
      break
    default:
      return null
  }
  const rawInstall = query[LANES_TRIGGER_INSTALL_QUERY]?.trim() ?? ''
  const choiceId = tab === 'wizard' ? query[LANES_TRIGGER_CHOICE_QUERY]?.trim() : undefined
  const keeper = query[LANES_TRIGGER_KEEPER_QUERY]?.trim()
  return { tab, installationId: rawInstall || null, ...(choiceId && { choiceId }), ...(keeper && { keeper }) }
}

export function patchbayPracticePath(practice: PatchbayPractice): string {
  return `${patchbayPath()}&${LANES_PRACTICE_QUERY}=${practice}`
}

export function patchbayManualPath(chapter?: string): string {
  const manual = `${patchbayPath()}&${LANES_PRACTICE_QUERY}=manual`
  return chapter === undefined ? manual : `${manual}&${LANES_CHAPTER_QUERY}=${encodeURIComponent(chapter)}`
}

/** A practice link never selects a saved patch, even when the link is malformed. */
export function patchbayPracticeOf(query: Readonly<Record<string, string>>): PatchbayPractice | 'manual' | 'invalid' | null {
  const practice = query[LANES_PRACTICE_QUERY]
  if (practice === undefined) return null
  if (query[LANES_PATCH_QUERY] !== undefined) return 'invalid'
  switch (practice) {
    case 'course-1':
    case 'course-2':
    case 'manual':
    case 'example':
    case 'it-studio':
      return practice
    default:
      return 'invalid'
  }
}

export function patchbayPath(patchId?: string, triggers?: PatchbayTriggersRequest | null): string {
  const params = new URLSearchParams({ [LANES_VIEW_QUERY]: 'patchbay' })
  if (patchId) params.set(LANES_PATCH_QUERY, patchId)
  if (triggers) {
    params.set(LANES_TRIGGERS_QUERY, triggers.tab)
    const trimmedInstall = triggers.installationId?.trim() ?? ''
    if (trimmedInstall !== '') params.set(LANES_TRIGGER_INSTALL_QUERY, trimmedInstall)
    const trimmedKeeper = triggers.keeper?.trim() ?? ''
    if (trimmedKeeper !== '') params.set(LANES_TRIGGER_KEEPER_QUERY, trimmedKeeper)
    if (triggers.tab === 'wizard' && triggers.choiceId) params.set(LANES_TRIGGER_CHOICE_QUERY, triggers.choiceId)
  }
  return `${ROUTE.lanes}?${params}`
}

/** The tabs of one Keeper's page, in the order the page shows them. */
export const KEEPER_ENTITY_TABS = [
  'chat',
  'memory',
  'portrait-candle',
  'work-sandbox',
  'files',
  'config',
  'prompt',
] as const

export type KeeperEntityTab = (typeof KEEPER_ENTITY_TABS)[number]

/** The path of one entity under a tab that lists such entities: a Goal, a
 *  Task, a Board post, a Wiki page, an attached Add-on. */
export function entityPath(tabPath: string, entityId: string): string {
  return `${tabPath}/${encodeURIComponent(entityId)}`
}

/** The Inbox lists an item can be linked from. */
export type InboxItemSource =
  | 'tool_approval' | 'keeper_ask' | 'addon_ask' | 'channel_gate' | 'goal_confirmation' | 'schedule_failure'

/** Keeper links include the owner. Older links can carry just the ID.
 * A schedule name can be reused, so a failure also names the registration. */
export function inboxItemPath(...address:
  | [source: Exclude<InboxItemSource, 'schedule_failure'>, id: string]
  | [source: 'keeper_ask', id: string, keeper: string]
  | [source: 'schedule_failure', id: string, instance: string]
): string {
  const [source, id, instance] = address
  const path = entityPath(ROUTE.workInbox, id)
  if (source === 'keeper_ask') {
    return instance === undefined ? path : `${path}?keeper=${encodeURIComponent(instance)}`
  }
  const params = new URLSearchParams({ source })
  if (source === 'schedule_failure') params.set('instance', instance)
  return `${path}?${params}`
}

/** Show the saved declaration even if the installation's last worker is in history. */
export const ADDON_SETTINGS_VIEW = 'settings'
export function addonSettingsPath(installationId: string): string {
  return `${entityPath(ROUTE.lanesAddons, installationId)}?view=${ADDON_SETTINGS_VIEW}`
}

/** The segment after an Add-on installation that opens its Music Studio. */
export const MUSIC_STUDIO_SEGMENT = 'studio'

/** The Music Studio of one Add-on installation: the installation's address
 *  followed by {@link MUSIC_STUDIO_SEGMENT}. */
export function musicStudioPath(installationId: string): string {
  return `${entityPath(ROUTE.lanesAddons, installationId)}/${MUSIC_STUDIO_SEGMENT}`
}

/** A link to that studio, opened at one project when one is given. */
export function musicStudioLink(installationId: string, project?: string): string {
  const path = musicStudioPath(installationId)
  return project === undefined ? path : `${path}?project=${encodeURIComponent(project)}`
}

/** The segment after an Add-on installation that opens its design board. */
export const DESIGN_BOARD_SEGMENT = 'board'

/** The board of one design studio installation: the installation's address
 *  followed by {@link DESIGN_BOARD_SEGMENT}. */
export function designBoardPath(installationId: string): string {
  return `${entityPath(ROUTE.lanesAddons, installationId)}/${DESIGN_BOARD_SEGMENT}`
}

/** One question on that board. */
export function designQuestionLink(
  installationId: string, { design, round }: { readonly design: string; readonly round: number },
): string {
  return `${designBoardPath(installationId)}?${new URLSearchParams({ design, round: String(round) })}`
}

/** How one design came to be, on that board. */
export function designStoryLink(installationId: string, design: string): string {
  return `${designBoardPath(installationId)}?${new URLSearchParams({ design })}`
}

/** What the designs of one project share, and the designs. */
export function designProjectLink(installationId: string, project: string): string {
  return `${designBoardPath(installationId)}?${new URLSearchParams({ project })}`
}

/** Where a person puts designs together, or changes a project that is there. */
export function designGatherLink(installationId: string, project?: string): string {
  const params = new URLSearchParams({ gather: '1' })
  if (project !== undefined) params.set('project', project)
  return `${designBoardPath(installationId)}?${params}`
}

export interface DesignDraftLinkOptions {
  readonly frame?: string
  readonly compare?: number
}

/** One draft of that story, beside the one that it was made from (or a chosen frame/draft). */
export function designDraftLink(
  installationId: string,
  design: string,
  draft: number,
  options?: DesignDraftLinkOptions,
): string {
  const params = new URLSearchParams({ design, draft: String(draft) })
  if (options?.frame) params.set('frame', options.frame)
  if (options?.compare !== undefined) params.set('compare', String(options.compare))
  return `${designBoardPath(installationId)}?${params}`
}

/** How the board is used, from a request to code. */
export function designGuideLink(installationId: string): string {
  return `${designBoardPath(installationId)}?${new URLSearchParams({ guide: '1' })}`
}

/** The same question, for a caller that knows only the id under which the host asks it. */
export function designAskLink(installationId: string, ask: string): string {
  return `${designBoardPath(installationId)}?${new URLSearchParams({ ask })}`
}

/** The path of one Keeper's tab. */
export function keeperPath(name: string, tab: KeeperEntityTab): string {
  return `${ROUTE.keepers}/${encodeURIComponent(name)}/${tab}`
}

/** Deep-link into a Keeper's chat view with the Debug Companion opened to Causal Waterfall for a turn. */
export function keeperCausalWaterfallPath(keeper: string, turnRef: string): string {
  const params = new URLSearchParams({ panel: 'debug', debugTab: 'causal' })
  const trimmed = turnRef.trim()
  if (trimmed.length > 0) params.set('turnRef', trimmed)
  return `${keeperPath(keeper, 'chat')}?${params}`
}

export const CONNECTOR_VIEW = 'connectors'

/**
 * What a link to the connector timeline opens. A link with none opens its
 * first screen, the feed. One opens the services, and every other one the
 * records: all of them, or the ones it names.
 */
export type ConnectorTimelineTarget =
  | { kind: 'records' }
  /** The MCP services the Keepers are signed in to, or those of one Keeper. */
  | { kind: 'services'; keeper?: string }
  /** The reference selects one turn. Its bounds in Unix seconds describe the selection. */
  | { kind: 'turn'; keeper: string; turnRef: string; from: number; until: number }
  | { kind: 'service'; service: string; keeper?: string }
  | { kind: 'tools'; keeper: string }
  | { kind: 'webhook'; installation: string; binding?: string }
  | { kind: 'receipt'; id: string }
  | { kind: 'patch'; id: string }
  | { kind: 'task'; id: string }

/** Only record identifiers travel between the settings and timeline routes. */
export function connectorTimelinePath(target?: ConnectorTimelineTarget, personal = false): string {
  const params = new URLSearchParams({ view: CONNECTOR_VIEW })
  switch (target?.kind) {
    case 'records':
      params.set('mode', target.kind)
      break
    case 'services':
      params.set('mode', target.kind)
      if (target.keeper) params.set('keeper', target.keeper)
      break
    case 'turn':
      params.set(target.kind, target.keeper)
      params.set('turn_ref', target.turnRef)
      params.set('from', String(target.from))
      params.set('until', String(target.until))
      break
    case 'service':
      params.set('service', target.service)
      if (target.keeper) params.set('keeper', target.keeper)
      break
    case 'tools':
      params.set('tools', target.keeper)
      break
    case 'webhook':
      params.set('installation', target.installation)
      if (target.binding) params.set('binding', target.binding)
      break
    case 'task':
    case 'patch':
    case 'receipt':
      params.set(target.kind, target.id)
      break
  }
  if (personal) params.set('scope', 'personal')
  return `${ROUTE.keepers}?${params}`
}

export function connectorSetupPath(target?: ConnectorTimelineTarget, personal = false): string {
  return `${connectorTimelinePath(target, personal)}&setup=add`
}

export function connectorTimelineTarget(query: Readonly<Record<string, string>>): ConnectorTimelineTarget | undefined {
  if (query.receipt !== undefined) return { kind: 'receipt', id: query.receipt }
  if (query.installation) return { kind: 'webhook', installation: query.installation, binding: query.binding }
  if (query.patch) return { kind: 'patch', id: query.patch }
  if (query.task) return { kind: 'task', id: query.task }
  if (query.tools) return { kind: 'tools', keeper: query.tools }
  if (query.service) return { kind: 'service', service: query.service, keeper: query.keeper }
  if (query.turn) return { kind: 'turn', keeper: query.turn, turnRef: query.turn_ref ?? '', from: Number(query.from), until: Number(query.until) }
  if (query.mode === 'records') return { kind: 'records' }
  if (query.mode === 'services') return { kind: 'services', keeper: query.keeper }
  return undefined
}

export function keeperToolsPath(keeper: string, provider?: string): string {
  const params = new URLSearchParams({ section: 'oauth' })
  if (provider) params.set('provider', provider)
  return `${keeperPath(keeper, 'config')}?${params}`
}

/** The `section` that takes a Keeper's config tab to its own Slack bot. */
export const KEEPER_SLACK_BOT_SECTION = 'slack-bot'

export function keeperSlackBotPath(keeper: string): string {
  const params = new URLSearchParams({ section: KEEPER_SLACK_BOT_SECTION })
  return `${keeperPath(keeper, 'config')}?${params}`
}

/** The path of one Settings section. */
export function settingsSectionPath(section: string): string {
  return `${ROUTE.settings}/${encodeURIComponent(section)}`
}

export function settingsConnectorsPath(opts?: {
  readonly connector?: string
  readonly keeper?: string
}): string {
  const params = new URLSearchParams()
  const connector = opts?.connector?.trim()
  const keeper = opts?.keeper?.trim()
  if (connector) params.set('connector', connector)
  if (keeper) params.set('keeper', keeper)
  const query = params.toString()
  return query ? `${ROUTE.settingsConnectors}?${query}` : ROUTE.settingsConnectors
}

export function sharedStoragePath(keeper?: string): string {
  const path = ROUTE.sharedStorage
  return keeper === undefined ? path : `${path}?keeper=${encodeURIComponent(keeper)}`
}
