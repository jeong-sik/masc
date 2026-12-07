/**
 * Pure typed client model for the Eurorack Modular Patchbay (`Query.patchbay`).
 *
 * Mirrors the closed-sum signal algebra and strict TOML contract in
 * `lib/patchbay/patchbay_signal.mli` and `lib/patchbay/patchbay_toml.mli`
 * without relying on unsafe wire casts or silent unknown-value fallbacks.
 */

export type PatchbayWakeMode = 'NOW' | 'AT_TICK' | 'CARRY'

export type PatchbayUtilityKind = 'JOIN' | 'GATE' | 'SWITCH'

export type PatchbayMemberStatus = 'IDLE' | 'BUSY'

export type PatchbayUnresolvedStatus =
  | 'MISSING_GROUP'
  | 'INVALID_REFERENCE'
  | 'UNREADABLE_GROUP'

export type PatchbayDomainSource =
  | 'tasks'
  | 'goals'
  | 'verifier'
  | 'artifacts'
  | 'board'

export type PatchbayPayloadRefKind =
  | 'task'
  | 'goal'
  | 'verification'
  | 'artifact'
  | 'addon_output'
  | 'board_post'
  | 'turn_receipt'

export type PatchbaySignalKind =
  | 'trigger'
  | 'gate'
  | 'join'
  | 'stalled'
  | 'tool'
  | 'addon'

export type PatchbayCategoryFilter =
  | 'all'
  | 'goals'
  | 'tools'
  | 'plugins'
  | 'groups'

export type PatchbayGateState = 'open' | 'closed' | 'dynamic'

export interface PatchbayGroupMember {
  readonly name: string
  readonly status: PatchbayMemberStatus
}

export interface PatchbayInboxItem {
  readonly eventId: string
  readonly subjectKey: string
  readonly cableId: string
  readonly actor: string | null
}

export interface PatchbayGroup {
  readonly id: string
  readonly name: string
  readonly description: string
  readonly instructions: string
  readonly goals: readonly string[]
  readonly members: readonly PatchbayGroupMember[]
  readonly inboxDepth: number
  readonly inboxItems: readonly PatchbayInboxItem[]
}

export interface PatchbayRefusedFile {
  readonly idOrFile: string
  readonly reason: string
  readonly detail: string | null
}

export interface PatchbayUnresolvedKeeper {
  readonly keeperName: string
  readonly groupRef: string
  readonly status: PatchbayUnresolvedStatus
  readonly detail: string | null
}

export interface PatchbayJoinProgress {
  readonly subjectKey: string
  readonly arrivedSlots: readonly string[]
  readonly requiredSlots: readonly string[]
  readonly arrivedCount: number
  readonly requiredCount: number
}

export interface PatchbayUtility {
  readonly id: string
  readonly kind: PatchbayUtilityKind
  readonly slots: readonly string[]
  readonly gate: string | null
  readonly branches: readonly string[]
  readonly joinProgress: readonly PatchbayJoinProgress[]
}

export interface PatchbayCable {
  readonly id: string
  readonly fromJack: string
  readonly toJack: string
  readonly wake: PatchbayWakeMode
  readonly whenFilter: string
  readonly excludeActor: boolean
  readonly gate: string | null
  readonly lastDigest: string | null
}

export interface PatchbayInsert {
  readonly id: string
  readonly scope: string
  readonly point: string
  readonly addon: string | null
  readonly gate: string | null
}

export interface PatchbayPatch {
  readonly id: string
  readonly name: string
  readonly description: string
  readonly enabled: boolean
  readonly operatorAuthority: boolean
  readonly toml: string
  readonly utilities: readonly PatchbayUtility[]
  readonly cables: readonly PatchbayCable[]
  readonly inserts: readonly PatchbayInsert[]
}

export interface PatchbayToolPort {
  readonly toolName: string
  readonly category: string
  readonly outPorts: readonly string[]
}

export interface PatchbayAddonPort {
  readonly runId: string
  readonly installationId: string
  readonly outputs: readonly string[]
  readonly actions: readonly string[]
  readonly inPorts: readonly string[]
  readonly outPorts: readonly string[]
}

export interface PatchbayGoalThroughput {
  readonly activeGoalCount: number
  readonly patchedGroupCount: number
  readonly idleVoiceCount: number
  readonly busyVoiceCount: number
  readonly queuedInboxCount: number
  readonly stalledDigestCount: number
  readonly activeCableCount: number
  readonly linkedGoalIds: readonly string[]
}

export interface PatchbaySnapshot {
  readonly groups: readonly PatchbayGroup[]
  readonly refusedGroups: readonly PatchbayRefusedFile[]
  readonly unresolvedKeepers: readonly PatchbayUnresolvedKeeper[]
  readonly patches: readonly PatchbayPatch[]
  readonly refusedPatches: readonly PatchbayRefusedFile[]
  readonly availableTools: readonly PatchbayToolPort[]
  readonly availableAddons: readonly PatchbayAddonPort[]
  readonly goalThroughput: PatchbayGoalThroughput
  readonly stateError: string | null
}

export type ParsedModuleAddr =
  | { readonly kind: 'keeper'; readonly name: string }
  | { readonly kind: 'group'; readonly id: string }
  | { readonly kind: 'addon'; readonly runId: string; readonly installationId: string }
  | { readonly kind: 'domain'; readonly source: PatchbayDomainSource }
  | { readonly kind: 'utility'; readonly id: string }
  | { readonly kind: 'tool'; readonly name: string }

export type ParsedOutPort =
  | { readonly kind: 'all' }
  | { readonly kind: 'task_submitted' }
  | { readonly kind: 'verdict_approved' }
  | { readonly kind: 'verdict_rejected' }
  | { readonly kind: 'artifact_published' }
  | { readonly kind: 'turn_closed' }
  | { readonly kind: 'group_all_idle' }
  | { readonly kind: 'stalled' }
  | { readonly kind: 'utility_fire' }
  | { readonly kind: 'switch_branch'; readonly branch: string }
  | { readonly kind: 'tool_called' }
  | { readonly kind: 'tool_succeeded' }
  | { readonly kind: 'tool_failed' }
  | { readonly kind: 'addon_output'; readonly outputId: string }
  | { readonly kind: 'addon_action_completed'; readonly actionId: string }

export type ParsedInPort =
  | { readonly kind: 'keeper_inbox' }
  | { readonly kind: 'group_dispatch_one' }
  | { readonly kind: 'group_route_owner' }
  | { readonly kind: 'group_broadcast' }
  | { readonly kind: 'group_quorum'; readonly required: number }
  | { readonly kind: 'utility_slot'; readonly slot: string }
  | { readonly kind: 'utility_trigger' }
  | { readonly kind: 'addon_refresh' }
  | { readonly kind: 'addon_act'; readonly actionId: string }

export interface ParsedOutJack {
  readonly raw: string
  readonly owner: ParsedModuleAddr
  readonly port: ParsedOutPort
}

export interface ParsedInJack {
  readonly raw: string
  readonly target: ParsedModuleAddr
  readonly port: ParsedInPort
}

export type JackRejectReason =
  | 'invalid_from_jack'
  | 'invalid_to_jack'
  | 'output_only_target'
  | 'incompatible_module_port'
  | 'operator_authority_required'
  | 'invalid_quorum'
  | 'undeclared_utility'
  | 'undeclared_join_slot'
  | 'undeclared_switch_branch'
  | 'duplicate_cable'
  | 'combinational_cycle'
  | 'turnless_addon_cycle'
  | 'conflicting_tool_filter'
  | 'incompatible_payload_ref'

export type JackCompatibility =
  | { readonly ok: true }
  | { readonly ok: false; readonly reason: JackRejectReason }

export const PATCH_SLUG_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/
export const PATCH_SLUG_MAX_LEN = 64

export const ALL_PAYLOAD_REF_KINDS: readonly PatchbayPayloadRefKind[] = [
  'task',
  'goal',
  'verification',
  'artifact',
  'addon_output',
  'board_post',
  'turn_receipt',
]

export const DOMAIN_SOURCES: readonly {
  readonly source: PatchbayDomainSource
  readonly label: string
  readonly ports: readonly string[]
}[] = [
  { source: 'tasks', label: 'TASKS', ports: ['task_submitted', 'all'] },
  { source: 'goals', label: 'GOALS', ports: ['all'] },
  { source: 'verifier', label: 'VERIFIER', ports: ['verdict_approved', 'verdict_rejected'] },
  { source: 'artifacts', label: 'ARTIFACTS', ports: ['artifact_published'] },
  { source: 'board', label: 'BOARD', ports: ['all'] },
]

export const WAKE_OPTIONS: readonly { readonly mode: PatchbayWakeMode; readonly label: string; readonly toml: string }[] = [
  { mode: 'NOW', label: 'NOW', toml: 'now' },
  { mode: 'AT_TICK', label: 'TICK', toml: 'at_tick' },
  { mode: 'CARRY', label: 'CARRY', toml: 'carry' },
]

export const FILTER_PRESETS: readonly string[] = [
  'any',
  'verdict:approved',
  'verdict:rejected',
  'has_ref:task',
  'has_ref:goal',
  'has_ref:verification',
  'has_ref:artifact',
  'has_ref:addon_output',
  'has_ref:board_post',
  'has_ref:turn_receipt',
]

export function validatePatchSlug(raw: string): boolean {
  return raw.length > 0 && raw.length <= PATCH_SLUG_MAX_LEN && PATCH_SLUG_RE.test(raw)
}

function isBlank(value: string): boolean {
  return value.trim().length === 0
}

function parseDomainSource(raw: string): PatchbayDomainSource | null {
  switch (raw) {
    case 'tasks':
    case 'goals':
    case 'verifier':
    case 'artifacts':
    case 'board':
      return raw
    default:
      return null
  }
}

export function parsePayloadRefKind(raw: string): PatchbayPayloadRefKind | null {
  switch (raw) {
    case 'task':
    case 'goal':
    case 'verification':
    case 'artifact':
    case 'addon_output':
    case 'board_post':
    case 'turn_receipt':
      return raw
    default:
      return null
  }
}

export function parseModuleAddr(raw: string): ParsedModuleAddr | null {
  const colon = raw.indexOf(':')
  if (colon <= 0) return null
  const prefix = raw.slice(0, colon)
  const rest = raw.slice(colon + 1)
  if (isBlank(rest)) return null
  switch (prefix) {
    case 'keeper':
      return { kind: 'keeper', name: rest }
    case 'group':
      return validatePatchSlug(rest) ? { kind: 'group', id: rest } : null
    case 'addon': {
      const slash = rest.indexOf('/')
      if (slash <= 0 || rest.indexOf('/', slash + 1) >= 0) return null
      const runId = rest.slice(0, slash)
      const installationId = rest.slice(slash + 1)
      if (isBlank(runId) || isBlank(installationId)) return null
      return { kind: 'addon', runId, installationId }
    }
    case 'domain': {
      const source = parseDomainSource(rest)
      return source !== null ? { kind: 'domain', source } : null
    }
    case 'utility':
      return { kind: 'utility', id: rest }
    case 'tool':
      return { kind: 'tool', name: rest }
    default:
      return null
  }
}

export function moduleAddrKey(addr: ParsedModuleAddr): string {
  switch (addr.kind) {
    case 'keeper':
      return `keeper:${addr.name}`
    case 'group':
      return `group:${addr.id}`
    case 'addon':
      return `addon:${addr.runId}/${addr.installationId}`
    case 'domain':
      return `domain:${addr.source}`
    case 'utility':
      return `utility:${addr.id}`
    case 'tool':
      return `tool:${addr.name}`
  }
}

function splitJackMarker(raw: string, marker: '.out.' | '.in.'): readonly [string, string] | null {
  const idx = raw.lastIndexOf(marker)
  if (idx <= 0) return null
  const addrRaw = raw.slice(0, idx)
  const portRaw = raw.slice(idx + marker.length)
  if (isBlank(addrRaw) || isBlank(portRaw)) return null
  return [addrRaw, portRaw]
}

export function parseOutJack(raw: string): ParsedOutJack | null {
  const split = splitJackMarker(raw, '.out.')
  if (split === null) return null
  const [ownerRaw, portRaw] = split
  const owner = parseModuleAddr(ownerRaw)
  if (owner === null) return null

  if (owner.kind === 'tool') {
    switch (portRaw) {
      case 'all':
        return { raw, owner, port: { kind: 'all' } }
      case 'called':
        return { raw, owner, port: { kind: 'tool_called' } }
      case 'succeeded':
        return { raw, owner, port: { kind: 'tool_succeeded' } }
      case 'failed':
        return { raw, owner, port: { kind: 'tool_failed' } }
      default:
        return null
    }
  }

  if (owner.kind === 'addon') {
    if (portRaw === 'all') return { raw, owner, port: { kind: 'all' } }
    if (portRaw.startsWith('action_completed:')) {
      const actionId = portRaw.slice('action_completed:'.length)
      return isBlank(actionId) ? null : { raw, owner, port: { kind: 'addon_action_completed', actionId } }
    }
    return { raw, owner, port: { kind: 'addon_output', outputId: portRaw } }
  }

  if (owner.kind === 'utility') {
    if (portRaw === 'fire') return { raw, owner, port: { kind: 'utility_fire' } }
    if (portRaw.startsWith('branch:')) {
      const branch = portRaw.slice('branch:'.length)
      return isBlank(branch) ? null : { raw, owner, port: { kind: 'switch_branch', branch } }
    }
    return null
  }

  if (owner.kind === 'domain') {
    if (portRaw === 'all') return { raw, owner, port: { kind: 'all' } }
    switch (owner.source) {
      case 'tasks':
        return portRaw === 'task_submitted' ? { raw, owner, port: { kind: 'task_submitted' } } : null
      case 'verifier':
        if (portRaw === 'verdict_approved') return { raw, owner, port: { kind: 'verdict_approved' } }
        if (portRaw === 'verdict_rejected') return { raw, owner, port: { kind: 'verdict_rejected' } }
        return null
      case 'artifacts':
        return portRaw === 'artifact_published' ? { raw, owner, port: { kind: 'artifact_published' } } : null
      case 'goals':
      case 'board':
        return null
    }
  }

  switch (portRaw) {
    case 'all':
      return { raw, owner, port: { kind: 'all' } }
    case 'task_submitted':
      return { raw, owner, port: { kind: 'task_submitted' } }
    case 'verdict_approved':
      return { raw, owner, port: { kind: 'verdict_approved' } }
    case 'verdict_rejected':
      return { raw, owner, port: { kind: 'verdict_rejected' } }
    case 'artifact_published':
      return { raw, owner, port: { kind: 'artifact_published' } }
    case 'turn_closed':
      return { raw, owner, port: { kind: 'turn_closed' } }
    case 'all_idle':
      return owner.kind === 'group'
        ? { raw, owner, port: { kind: 'group_all_idle' } }
        : null
    case 'stalled':
      return { raw, owner, port: { kind: 'stalled' } }
    default:
      return null
  }
}

export function parseInJack(raw: string): ParsedInJack | null {
  const split = splitJackMarker(raw, '.in.')
  if (split === null) return null
  const [targetRaw, portRaw] = split
  const target = parseModuleAddr(targetRaw)
  if (target === null) return null

  if (target.kind === 'tool' || target.kind === 'domain') {
    return null
  }

  if (portRaw === 'inbox') return { raw, target, port: { kind: 'keeper_inbox' } }
  if (portRaw === 'dispatch_one') return { raw, target, port: { kind: 'group_dispatch_one' } }
  if (portRaw === 'route_owner') return { raw, target, port: { kind: 'group_route_owner' } }
  if (portRaw === 'broadcast') return { raw, target, port: { kind: 'group_broadcast' } }
  if (portRaw.startsWith('quorum:')) {
    const numRaw = portRaw.slice('quorum:'.length)
    if (!/^-?\d+$/.test(numRaw)) return null
    const required = Number.parseInt(numRaw, 10)
    return { raw, target, port: { kind: 'group_quorum', required } }
  }
  if (portRaw.startsWith('slot:')) {
    const slot = portRaw.slice('slot:'.length)
    return isBlank(slot) ? null : { raw, target, port: { kind: 'utility_slot', slot } }
  }
  if (portRaw === 'trigger') return { raw, target, port: { kind: 'utility_trigger' } }
  if (portRaw === 'refresh') return { raw, target, port: { kind: 'addon_refresh' } }
  if (portRaw.startsWith('act:')) {
    const actionId = portRaw.slice('act:'.length)
    return isBlank(actionId) ? null : { raw, target, port: { kind: 'addon_act', actionId } }
  }
  return null
}

export function producedRefKinds(port: ParsedOutPort): readonly PatchbayPayloadRefKind[] {
  switch (port.kind) {
    case 'task_submitted':
      return ['task', 'goal']
    case 'verdict_approved':
    case 'verdict_rejected':
      return ['verification', 'task', 'goal', 'artifact']
    case 'artifact_published':
      return ['artifact', 'task', 'goal']
    case 'addon_output':
      return ['addon_output']
    case 'group_all_idle':
      return []
    case 'turn_closed':
    case 'stalled':
    case 'all':
    case 'utility_fire':
    case 'switch_branch':
    case 'tool_called':
    case 'tool_succeeded':
    case 'tool_failed':
    case 'addon_action_completed':
      return ALL_PAYLOAD_REF_KINDS
  }
}

export function requiredRefKinds(port: ParsedInPort): readonly PatchbayPayloadRefKind[] {
  switch (port.kind) {
    case 'keeper_inbox':
    case 'group_dispatch_one':
    case 'group_route_owner':
    case 'group_broadcast':
    case 'group_quorum':
    case 'utility_slot':
    case 'utility_trigger':
    case 'addon_refresh':
    case 'addon_act':
      return []
  }
}

export function parseSwitchBranchNames(utility: PatchbayUtility): readonly string[] {
  return utility.branches.flatMap((entry) => {
    const eq = entry.indexOf('=')
    if (eq <= 0) return []
    const name = entry.slice(0, eq).trim()
    return name.length > 0 ? [name] : []
  })
}

export function parseSwitchBranches(utility: PatchbayUtility): readonly { readonly name: string; readonly filter: string }[] {
  return utility.branches.flatMap((entry) => {
    const eq = entry.indexOf('=')
    if (eq <= 0) return []
    const name = entry.slice(0, eq).trim()
    const filter = entry.slice(eq + 1).trim()
    return name.length > 0 ? [{ name, filter: filter || 'any' }] : []
  })
}

/**
 * Return true when any cable targets an add-on actuator (`addon:<run>/<inst>.in.act:<action_id>`).
 * Mirrors `Patchbay_toml.has_addon_act_cable`.
 */
export function hasAddonActCable(cables: readonly Pick<PatchbayCable, 'toJack'>[]): boolean {
  return cables.some((cable) => {
    const parsed = parseInJack(cable.toJack)
    return parsed !== null && parsed.target.kind === 'addon' && parsed.port.kind === 'addon_act'
  })
}

/**
 * Return true when editing/deleting `patch` requires Operator (`CanAdmin`) authority.
 * Mirrors `Patchbay_toml.is_protected`.
 */
export function isPatchOperatorProtected(
  patch: Pick<PatchbayPatch, 'operatorAuthority' | 'inserts' | 'cables'>,
): boolean {
  return patch.operatorAuthority || patch.inserts.length > 0 || hasAddonActCable(patch.cables)
}

type TurnlessNodeKind = 'utility' | 'addon'

interface TurnlessNode {
  readonly kind: TurnlessNodeKind
  readonly key: string
}

const CANDIDATE_PATCH_SCOPE = 'c'

function peerPatchScope(patchId: string): string {
  return `p:${patchId}`
}

function turnlessNodeOf(addr: ParsedModuleAddr, scope: string): TurnlessNode | null {
  switch (addr.kind) {
    case 'utility':
      // Scope utilities per patch with length-prefix so candidate and peer IDs
      // never collide with each other or with shared add-on vertices.
      return { kind: 'utility', key: `u:${scope.length}:${scope}:${addr.id}` }
    case 'addon':
      // Add-ons are shared across patches; length-prefix runId so arbitrary
      // characters (including `/`) never collide or need re-splitting.
      return { kind: 'addon', key: `a:${addr.runId.length}:${addr.runId}:${addr.installationId}` }
    case 'keeper':
    case 'group':
    case 'tool':
    case 'domain':
      return null
  }
}

function canReach(
  startKey: string,
  targetKey: string,
  adj: ReadonlyMap<string, readonly string[]>,
): boolean {
  const visited = new Set<string>()
  const stack: string[] = [startKey]
  while (stack.length > 0) {
    const cur = stack.pop()!
    if (cur === targetKey) return true
    if (visited.has(cur)) continue
    visited.add(cur)
    for (const next of adj.get(cur) ?? []) {
      if (!visited.has(next)) stack.push(next)
    }
  }
  return false
}

function pushAdjEdge(adj: Map<string, string[]>, fromKey: string, toKey: string): void {
  const list = adj.get(fromKey) ?? []
  list.push(toKey)
  adj.set(fromKey, list)
}

function addScopedTurnlessEdges(
  cables: readonly PatchbayCable[],
  scope: string,
  allAdj: Map<string, string[]>,
  utilAdj: Map<string, string[]> | null,
): void {
  for (const cable of cables) {
    const src = parseOutJack(cable.fromJack)
    const dst = parseInJack(cable.toJack)
    if (src === null || dst === null) continue
    const srcNode = turnlessNodeOf(src.owner, scope)
    const dstNode = turnlessNodeOf(dst.target, scope)
    if (srcNode === null || dstNode === null) continue
    pushAdjEdge(allAdj, srcNode.key, dstNode.key)
    if (utilAdj !== null && srcNode.kind === 'utility' && dstNode.kind === 'utility') {
      pushAdjEdge(utilAdj, srcNode.key, dstNode.key)
    }
  }
}

function detectTurnlessCycle(
  fromAddr: ParsedModuleAddr,
  toAddr: ParsedModuleAddr,
  existingCables: readonly PatchbayCable[],
  peerEnabledPatches: readonly PatchbayPatch[] = [],
): 'combinational_cycle' | 'turnless_addon_cycle' | null {
  const fromNode = turnlessNodeOf(fromAddr, CANDIDATE_PATCH_SCOPE)
  const toNode = turnlessNodeOf(toAddr, CANDIDATE_PATCH_SCOPE)
  if (fromNode === null || toNode === null) return null

  const candidateHasAddon = fromNode.kind === 'addon' || toNode.kind === 'addon'
  if (fromNode.key === toNode.key) {
    return candidateHasAddon ? 'turnless_addon_cycle' : 'combinational_cycle'
  }

  const allAdj = new Map<string, string[]>()
  const utilAdj = candidateHasAddon ? null : new Map<string, string[]>()
  addScopedTurnlessEdges(existingCables, CANDIDATE_PATCH_SCOPE, allAdj, utilAdj)
  for (const peer of peerEnabledPatches) {
    if (!peer.enabled) continue
    addScopedTurnlessEdges(peer.cables, peerPatchScope(peer.id), allAdj, null)
  }

  // Prefer classifying pure same-patch utility loops as `combinational_cycle` when both exist.
  if (utilAdj !== null && canReach(toNode.key, fromNode.key, utilAdj)) {
    return 'combinational_cycle'
  }
  if (canReach(toNode.key, fromNode.key, allAdj)) {
    return 'turnless_addon_cycle'
  }
  return null
}

/**
 * Pure closed-sum jack compatibility checker mirroring `Patchbay_signal.validate_graph`,
 * `Patchbay_signal.validate_patch_union`, and `Patchbay_toml.authorize_write`
 * (`in.act:<action_id>` requires Operator authority).
 *
 * Feedback cycles crossing turn-bearing actor boundaries (`keeper:`, `group:`)
 * are explicitly allowed (governed by runtime Sample & Hold), while 0-delay
 * `utility: -> ... -> utility:` combinational cycles and turnless cycles composed
 * solely of `addon:` / `utility:` nodes (including across enabled peer patches via
 * shared `addon:` nodes) are rejected.
 */
export function canConnectJacks(
  fromJack: string,
  toJack: string,
  utilities: readonly PatchbayUtility[] = [],
  existingCables: readonly PatchbayCable[] = [],
  whenFilter = 'any',
  isAdmin = true,
  peerEnabledPatches: readonly PatchbayPatch[] = [],
): JackCompatibility {
  const from = parseOutJack(fromJack)
  if (from === null) {
    return { ok: false, reason: 'invalid_from_jack' }
  }

  const toSplit = splitJackMarker(toJack, '.in.')
  if (toSplit === null) {
    return { ok: false, reason: 'invalid_to_jack' }
  }
  const rawTarget = parseModuleAddr(toSplit[0])
  if (rawTarget === null) {
    return { ok: false, reason: 'invalid_to_jack' }
  }
  if (rawTarget.kind === 'tool' || rawTarget.kind === 'domain') {
    return { ok: false, reason: 'output_only_target' }
  }

  const to = parseInJack(toJack)
  if (to === null) {
    return { ok: false, reason: 'invalid_to_jack' }
  }

  const utilById = new Map(utilities.map((u) => [u.id, u]))

  if (from.owner.kind === 'utility') {
    const util = utilById.get(from.owner.id)
    if (util === undefined) return { ok: false, reason: 'undeclared_utility' }
    if (util.kind === 'SWITCH') {
      if (from.port.kind !== 'switch_branch') {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      if (!parseSwitchBranchNames(util).includes(from.port.branch)) {
        return { ok: false, reason: 'undeclared_switch_branch' }
      }
    } else if (from.port.kind !== 'utility_fire') {
      return { ok: false, reason: 'incompatible_module_port' }
    }
  }

  switch (to.target.kind) {
    case 'keeper':
      if (to.port.kind !== 'keeper_inbox') {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      break
    case 'group':
      if (to.port.kind === 'group_quorum') {
        if (!Number.isSafeInteger(to.port.required) || to.port.required < 1) {
          return { ok: false, reason: 'invalid_quorum' }
        }
      } else if (
        to.port.kind !== 'group_dispatch_one'
        && to.port.kind !== 'group_route_owner'
        && to.port.kind !== 'group_broadcast'
      ) {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      break
    case 'addon':
      if (to.port.kind !== 'addon_refresh' && to.port.kind !== 'addon_act') {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      if (to.port.kind === 'addon_act' && !isAdmin) {
        return { ok: false, reason: 'operator_authority_required' }
      }
      break
    case 'utility': {
      const util = utilById.get(to.target.id)
      if (util === undefined) return { ok: false, reason: 'undeclared_utility' }
      if (util.kind === 'JOIN') {
        if (to.port.kind !== 'utility_slot') {
          return { ok: false, reason: 'incompatible_module_port' }
        }
        if (!util.slots.includes(to.port.slot)) {
          return { ok: false, reason: 'undeclared_join_slot' }
        }
      } else if (to.port.kind !== 'utility_trigger') {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      break
    }
    case 'tool':
    case 'domain':
      return { ok: false, reason: 'output_only_target' }
  }

  if (existingCables.some((c) => c.fromJack === fromJack && c.toJack === toJack)) {
    return { ok: false, reason: 'duplicate_cable' }
  }

  const cycleReason = detectTurnlessCycle(from.owner, to.target, existingCables, peerEnabledPatches)
  if (cycleReason !== null) {
    return { ok: false, reason: cycleReason }
  }

  const produced = producedRefKinds(from.port)
  const required = requiredRefKinds(to.port)
  for (const req of required) {
    if (!produced.includes(req)) {
      return { ok: false, reason: 'incompatible_payload_ref' }
    }
  }
  const trimmedFilter = whenFilter.trim()
  if (from.owner.kind === 'tool' && trimmedFilter.startsWith('tool:')) {
    const filterTool = trimmedFilter.slice('tool:'.length)
    if (!isBlank(filterTool) && filterTool !== from.owner.name) {
      return { ok: false, reason: 'conflicting_tool_filter' }
    }
  }
  if (trimmedFilter.startsWith('has_ref:')) {
    const refKind = parsePayloadRefKind(trimmedFilter.slice('has_ref:'.length))
    if (refKind !== null && !produced.includes(refKind)) {
      return { ok: false, reason: 'incompatible_payload_ref' }
    }
  }

  return { ok: true }
}

export function rejectReasonCode(reason: JackRejectReason): string {
  switch (reason) {
    case 'invalid_from_jack':
      return 'BAD OUT'
    case 'invalid_to_jack':
      return 'BAD IN'
    case 'output_only_target':
      return 'OUT-ONLY'
    case 'incompatible_module_port':
      return 'PORT MISMATCH'
    case 'operator_authority_required':
      return 'ADMIN ONLY'
    case 'invalid_quorum':
      return 'Q >= 1'
    case 'undeclared_utility':
      return 'NO UTIL'
    case 'undeclared_join_slot':
      return 'NO SLOT'
    case 'undeclared_switch_branch':
      return 'NO BRANCH'
    case 'duplicate_cable':
      return 'WIRED'
    case 'combinational_cycle':
      return '0-DELAY LOOP'
    case 'turnless_addon_cycle':
      return 'NO TURN'
    case 'conflicting_tool_filter':
      return 'TOOL MATCH'
    case 'incompatible_payload_ref':
      return 'REF DISJOINT'
  }
}

export function classifyCableSignal(
  cable: Pick<PatchbayCable, 'fromJack' | 'toJack' | 'gate'>,
  utilities: readonly PatchbayUtility[] = [],
): PatchbaySignalKind {
  const from = parseOutJack(cable.fromJack)
  const to = parseInJack(cable.toJack)
  if (from?.port.kind === 'stalled') return 'stalled'

  const utilById = new Map(utilities.map((u) => [u.id, u]))
  if (to?.target.kind === 'utility' && utilById.get(to.target.id)?.kind === 'JOIN') return 'join'
  if (from?.owner.kind === 'utility' && utilById.get(from.owner.id)?.kind === 'JOIN') return 'join'
  if (
    (cable.gate !== null && cable.gate.trim().length > 0)
    || (to?.target.kind === 'utility' && utilById.get(to.target.id)?.kind === 'GATE')
    || (from?.owner.kind === 'utility' && utilById.get(from.owner.id)?.kind === 'GATE')
  ) {
    return 'gate'
  }
  if (from?.owner.kind === 'tool') return 'tool'
  if (from?.owner.kind === 'addon' || to?.target.kind === 'addon') return 'addon'
  return 'trigger'
}

function splitTopLevelCommas(expr: string): readonly string[] | null {
  const out: string[] = []
  let depth = 0
  let start = 0
  for (let i = 0; i < expr.length; i += 1) {
    const ch = expr[i]
    if (ch === '(') depth += 1
    else if (ch === ')') {
      depth -= 1
      if (depth < 0) return null
    } else if (ch === ',' && depth === 0) {
      out.push(expr.slice(start, i))
      start = i + 1
    }
  }
  if (depth !== 0) return null
  out.push(expr.slice(start))
  return out
}

export interface GateEvalContext {
  readonly groups: readonly PatchbayGroup[]
  readonly goalPhases?: ReadonlyMap<string, string>
}

export function evaluateGateState(raw: string | null, ctx: GateEvalContext): PatchbayGateState {
  if (raw === null) return 'open'
  const expr = raw.trim()
  if (expr.length === 0 || expr === 'true') return 'open'
  if (expr === 'false') return 'closed'
  if (expr === 'approval_clear') return 'open'

  if (expr.startsWith('not(') && expr.endsWith(')')) {
    const inner = evaluateGateState(expr.slice(4, -1), ctx)
    if (inner === 'open') return 'closed'
    if (inner === 'closed') return 'open'
    return 'dynamic'
  }

  if (expr.startsWith('all(') && expr.endsWith(')')) {
    const parts = splitTopLevelCommas(expr.slice(4, -1))
    if (parts === null || parts.length === 0) return 'dynamic'
    let sawDynamic = false
    for (const part of parts) {
      const state = evaluateGateState(part, ctx)
      if (state === 'closed') return 'closed'
      if (state === 'dynamic') sawDynamic = true
    }
    return sawDynamic ? 'dynamic' : 'open'
  }

  if (expr.startsWith('group_has_idle:')) {
    const gid = expr.slice('group_has_idle:'.length).trim()
    const group = ctx.groups.find((g) => g.id === gid)
    if (group === undefined) return 'dynamic'
    return group.members.some((m) => m.status === 'IDLE') ? 'open' : 'closed'
  }

  if (expr.startsWith('goal_phase:')) {
    const rest = expr.slice('goal_phase:'.length)
    const eq = rest.indexOf('=')
    if (eq <= 0) return 'dynamic'
    const goalId = rest.slice(0, eq).trim()
    const expected = rest.slice(eq + 1).trim().toLowerCase()
    const actual = ctx.goalPhases?.get(goalId)
    if (actual === undefined) return 'dynamic'
    return actual.toLowerCase() === expected ? 'open' : 'closed'
  }

  return 'dynamic'
}

export function wakeModeToToml(mode: PatchbayWakeMode): 'now' | 'at_tick' | 'carry' {
  switch (mode) {
    case 'NOW':
      return 'now'
    case 'AT_TICK':
      return 'at_tick'
    case 'CARRY':
      return 'carry'
  }
}

export function wakeModeFromToml(raw: string): PatchbayWakeMode | null {
  switch (raw) {
    case 'now':
    case 'NOW':
      return 'NOW'
    case 'at_tick':
    case 'AT_TICK':
      return 'AT_TICK'
    case 'carry':
    case 'CARRY':
      return 'CARRY'
    default:
      return null
  }
}

export function quoteTomlString(value: string): string {
  let out = '"'
  for (let i = 0; i < value.length; i += 1) {
    const ch = value[i]!
    const code = ch.charCodeAt(0)
    switch (ch) {
      case '\\':
        out += '\\\\'
        break
      case '"':
        out += '\\"'
        break
      case '\b':
        out += '\\b'
        break
      case '\t':
        out += '\\t'
        break
      case '\n':
        out += '\\n'
        break
      case '\f':
        out += '\\f'
        break
      case '\r':
        out += '\\r'
        break
      default:
        if (code < 0x20 || code === 0x7f) {
          out += `\\u${code.toString(16).padStart(4, '0')}`
        } else {
          out += ch
        }
    }
  }
  return `${out}"`
}

function renderTomlStringArray(items: readonly string[]): string {
  return `[${items.map(quoteTomlString).join(', ')}]`
}

/**
 * Render canonical TOML 1.0 accepted by `Patchbay_toml.parse_toml ~id`.
 *
 * Invariants preserved:
 * - Never emits `id` inside `[patch]` (id comes from filename / mutation arg).
 * - Forces `operator_authority = true` whenever `patch.inserts` is non-empty
 *   or any cable targets `addon:<run>/<inst>.in.act:<action_id>`.
 * - Emits strictly allowed keys per utility kind (`join` -> `slots`, `gate` -> `gate`, `switch` -> `branches`).
 */
export function renderPatchToml(patch: PatchbayPatch): string {
  const effectiveAuthority = isPatchOperatorProtected(patch)
  const lines: string[] = [
    '[patch]',
    `name = ${quoteTomlString(patch.name.trim() || patch.id)}`,
    `description = ${quoteTomlString(patch.description)}`,
    `enabled = ${patch.enabled ? 'true' : 'false'}`,
    `operator_authority = ${effectiveAuthority ? 'true' : 'false'}`,
  ]

  for (const util of patch.utilities) {
    lines.push('')
    lines.push('[[utilities]]')
    lines.push(`id = ${quoteTomlString(util.id)}`)
    switch (util.kind) {
      case 'JOIN':
        lines.push('kind = "join"')
        lines.push(`slots = ${renderTomlStringArray(util.slots)}`)
        break
      case 'GATE':
        lines.push('kind = "gate"')
        lines.push(`gate = ${quoteTomlString(util.gate?.trim() || 'true')}`)
        break
      case 'SWITCH':
        lines.push('kind = "switch"')
        lines.push(`branches = ${renderTomlStringArray(util.branches)}`)
        break
    }
  }

  for (const cable of patch.cables) {
    lines.push('')
    lines.push('[[cables]]')
    lines.push(`id = ${quoteTomlString(cable.id)}`)
    lines.push(`from = ${quoteTomlString(cable.fromJack)}`)
    lines.push(`to = ${quoteTomlString(cable.toJack)}`)
    lines.push(`wake = ${quoteTomlString(wakeModeToToml(cable.wake))}`)
    lines.push(`when = ${quoteTomlString(cable.whenFilter.trim() || 'any')}`)
    lines.push(`exclude_actor = ${cable.excludeActor ? 'true' : 'false'}`)
    if (cable.gate !== null && cable.gate.trim().length > 0) {
      lines.push(`gate = ${quoteTomlString(cable.gate.trim())}`)
    }
  }

  for (const ins of patch.inserts) {
    lines.push('')
    lines.push('[[inserts]]')
    lines.push(`id = ${quoteTomlString(ins.id)}`)
    lines.push(`scope = ${quoteTomlString(ins.scope)}`)
    lines.push(`point = ${quoteTomlString(ins.point)}`)
    if (ins.addon !== null && ins.addon.trim().length > 0) {
      lines.push(`addon = ${quoteTomlString(ins.addon.trim())}`)
    }
    if (ins.gate !== null && ins.gate.trim().length > 0) {
      lines.push(`gate = ${quoteTomlString(ins.gate.trim())}`)
    }
  }

  lines.push('')
  return lines.join('\n')
}

export function extractJackModuleKey(jack: string): string | null {
  const out = parseOutJack(jack)
  if (out !== null) return moduleAddrKey(out.owner)
  const inp = parseInJack(jack)
  if (inp !== null) return moduleAddrKey(inp.target)
  return null
}

/**
 * Filter visible cables & highlighted module addresses when focusing a single Goal.
 */
export function filterPatchByGoal(
  patch: PatchbayPatch | null,
  groups: readonly PatchbayGroup[],
  goalId: string | null,
): {
  readonly activeGroupIds: ReadonlySet<string>
  readonly activeModuleKeys: ReadonlySet<string> | null
  readonly visibleCables: readonly PatchbayCable[]
} {
  if (goalId === null) {
    return {
      activeGroupIds: new Set(groups.map((g) => g.id)),
      activeModuleKeys: null,
      visibleCables: patch?.cables ?? [],
    }
  }

  const groupIds = new Set<string>()
  const moduleKeys = new Set<string>()
  for (const g of groups) {
    if (g.goals.includes(goalId)) {
      groupIds.add(g.id)
      moduleKeys.add(`group:${g.id}`)
      for (const m of g.members) moduleKeys.add(`keeper:${m.name}`)
    }
  }

  const cables = patch?.cables ?? []
  const goalToken = `goal:${goalId}`
  // Fixed-point expansion across cables connected to matching groups/goal filters.
  let changed = true
  while (changed) {
    changed = false
    for (const cable of cables) {
      const srcKey = extractJackModuleKey(cable.fromJack)
      const dstKey = extractJackModuleKey(cable.toJack)
      const touchesGoal =
        cable.whenFilter === goalToken
        || (cable.gate !== null && cable.gate.includes(`goal_phase:${goalId}=`))
        || (srcKey !== null && moduleKeys.has(srcKey))
        || (dstKey !== null && moduleKeys.has(dstKey))
      if (!touchesGoal) continue
      if (srcKey !== null && !moduleKeys.has(srcKey)) {
        moduleKeys.add(srcKey)
        changed = true
      }
      if (dstKey !== null && !moduleKeys.has(dstKey)) {
        moduleKeys.add(dstKey)
        changed = true
      }
    }
  }

  const visibleCables = cables.filter((cable) => {
    const srcKey = extractJackModuleKey(cable.fromJack)
    const dstKey = extractJackModuleKey(cable.toJack)
    return (
      cable.whenFilter === goalToken
      || (srcKey !== null && moduleKeys.has(srcKey))
      || (dstKey !== null && moduleKeys.has(dstKey))
    )
  })

  return { activeGroupIds: groupIds, activeModuleKeys: moduleKeys, visibleCables }
}

export function nextUniqueSlug(prefix: string, existing: Iterable<string>): string {
  const taken = new Set(existing)
  const cleanPrefix = prefix
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'item'
  let n = 1
  while (taken.has(`${cleanPrefix}-${n}`)) {
    n += 1
  }
  return `${cleanPrefix}-${n}`
}

export function shortPortLabel(port: string): string {
  switch (port) {
    case 'task_submitted':
      return 'SUB'
    case 'verdict_approved':
      return 'APPR'
    case 'verdict_rejected':
      return 'REJ'
    case 'artifact_published':
      return 'ARTF'
    case 'turn_closed':
      return 'CLOSE'
    case 'all_idle':
      return 'IDLE'
    case 'stalled':
      return 'STALL'
    case 'all':
      return 'ALL'
    case 'fire':
      return 'FIRE'
    case 'called':
      return 'CALL'
    case 'succeeded':
      return 'OK'
    case 'failed':
      return 'ERR'
    case 'inbox':
      return 'INBOX'
    case 'dispatch_one':
      return 'DISP_1'
    case 'route_owner':
      return 'OWNER'
    case 'broadcast':
      return 'BCAST'
    case 'trigger':
      return 'TRIG'
    case 'refresh':
      return 'REFR'
    default:
      if (port.startsWith('quorum:')) return `Q:${port.slice('quorum:'.length)}`
      if (port.startsWith('slot:')) return port.slice('slot:'.length).toUpperCase()
      if (port.startsWith('branch:')) return port.slice('branch:'.length).toUpperCase()
      if (port.startsWith('act:')) return `ACT:${port.slice('act:'.length)}`
      if (port.startsWith('action_completed:')) return `DONE:${port.slice('action_completed:'.length)}`
      return port
  }
}

export function shortJackLabel(jack: string): string {
  const outIdx = jack.lastIndexOf('.out.')
  if (outIdx > 0) {
    return `${jack.slice(0, outIdx).replace(/^(domain|group|keeper|utility|tool|addon):/, '')}.${shortPortLabel(jack.slice(outIdx + 5))}`
  }
  const inIdx = jack.lastIndexOf('.in.')
  if (inIdx > 0) {
    return `${jack.slice(0, inIdx).replace(/^(domain|group|keeper|utility|tool|addon):/, '')}.${shortPortLabel(jack.slice(inIdx + 4))}`
  }
  return jack
}

export function createEmptyPatch(id: string, name?: string): PatchbayPatch {
  const base: PatchbayPatch = {
    id,
    name: name?.trim() || id,
    description: '',
    enabled: true,
    operatorAuthority: false,
    toml: '',
    utilities: [],
    cables: [],
    inserts: [],
  }
  return { ...base, toml: renderPatchToml(base) }
}
