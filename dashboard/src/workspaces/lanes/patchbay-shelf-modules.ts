/**
 * Which modules the two shelves draw for the patch on the rack: every one that can be wired in
 * 편집, and the ends of the patch's cables in 보기, less what the reader filtered out.
 */

import { useMemo } from 'react'
import { moduleAddrKey, parseModuleAddr, splitInJack } from './patchbay-address'
import { shownScope } from './patchbay-hidden-modules'
import {
  DOMAIN_SOURCES,
  isGoalSource,
  parseInJack,
  parseOutJack,
  type PatchbayAddonPort,
  type PatchbayCable,
  type PatchbayCategoryFilter,
  type PatchbayGroup,
  type PatchbayOutJack,
  type PatchbayPatch,
  type PatchbaySnapshot,
  type PatchbayToolPort,
  type PatchbayUtility,
  type PatchbayWalk,
} from './patchbay-model'
import {
  addonKey,
  fusionKey,
  groupKey,
  keeperKey,
  keepersWiredBy,
  mergeWiredAddons,
  mergeWiredTools,
  scheduleKey,
  toolKey,
  utilityKey,
  walkKey,
  wiredOutPortsFor,
} from './patchbay-rack-helpers'
import { onShelf, unusedOnShelf, type RackMode } from './patchbay-rack-scope'
import { onlyReviews } from './patchbay-walk-card'
import { mergeWalkthroughTools, type WalkthroughTrack } from './patchbay-walkthrough'

const NO_OUT_JACKS: readonly PatchbayOutJack[] = []

/** A source of the workspace's own events, by its module address. */
export interface DomainSource {
  readonly address: string
  readonly ports: readonly string[]
}

/** The events of one goal, or of every goal when `id` is null. */
export interface GoalSource {
  readonly address: string
  readonly id: string | null
  readonly jacks: ReadonlySet<string>
  /** The server offers it now. A saved cable keeps the socket of a goal that is gone. */
  readonly offered: boolean
}

export interface FusionProfile {
  readonly id: string
  readonly outputs: ReadonlySet<string>
}

export interface ShelfKeeper {
  readonly name: string
  readonly wired: boolean
}

/** Every Keeper the workspace knows: configured, on the list's roster, in a group, or named by a file that did not resolve. */
export function workspaceKeepers(
  snapshot: PatchbaySnapshot | null,
  rosterNames: readonly string[],
  liveGroups: readonly PatchbayGroup[],
): readonly string[] {
  const names = new Set<string>()
  for (const name of [...(snapshot?.configuredKeeperNames ?? []), ...rosterNames]) {
    if (name.trim()) names.add(name.trim())
  }
  for (const g of liveGroups) {
    for (const m of g.members) names.add(m.name)
  }
  for (const u of snapshot?.unresolvedKeepers ?? []) {
    if (u.keeperName.trim()) names.add(u.keeperName.trim())
  }
  return [...names].sort((a, b) => a.localeCompare(b))
}

function domainSourcesOf(wiredModuleKeys: ReadonlySet<string>): readonly DomainSource[] {
  const sources: DomainSource[] = DOMAIN_SOURCES.map(({ source, ports }) => ({
    address: moduleAddrKey({ kind: 'domain', source }), ports,
  }))
  // A saved sub-board is a separate cable endpoint. It has no new outputs.
  for (const address of wiredModuleKeys) {
    const owner = parseModuleAddr(address)
    if (owner?.kind === 'domain' && owner.source === 'board' && owner.subBoard !== undefined) {
      sources.push({ address, ports: [] })
    }
  }
  return sources
}

function goalSourcesOf(
  outJacks: readonly PatchbayOutJack[],
  cables: readonly PatchbayCable[],
): readonly GoalSource[] {
  const sources = new Map<string, { address: string; id: string | null; jacks: Set<string>; offered: boolean }>()
  const add = (jack: string, offered: boolean) => {
    const out = parseOutJack(jack)
    if (out === null || !isGoalSource(out.owner)) return
    const address = moduleAddrKey(out.owner)
    const source = sources.get(address) ?? {
      address, id: out.owner.kind === 'goal' ? out.owner.id : null, jacks: new Set<string>(), offered,
    }
    source.jacks.add(jack)
    sources.set(address, source)
  }
  for (const { jack } of outJacks) add(jack, true)
  for (const cable of cables) add(cable.fromJack, false)
  return [...sources.values()]
}

function fusionProfilesOf(
  mounted: readonly string[],
  outJacks: readonly PatchbayOutJack[],
  cables: readonly PatchbayCable[],
): readonly FusionProfile[] {
  const profiles = new Map<string, Set<string>>()
  const ports = (id: string) => {
    const existing = profiles.get(id)
    if (existing) return existing
    const outputs = new Set<string>()
    profiles.set(id, outputs)
    return outputs
  }
  for (const address of mounted) {
    const owner = parseModuleAddr(address)
    if (owner?.kind === 'fusion') ports(owner.id)
  }
  for (const output of outJacks) {
    const out = parseOutJack(output.jack)
    if (out?.owner.kind === 'fusion') ports(out.owner.id).add(out.portName)
  }
  for (const cable of cables) {
    const out = parseOutJack(cable.fromJack)
    const input = parseInJack(cable.toJack)
    if (out?.owner.kind === 'fusion') ports(out.owner.id).add(out.portName)
    if (input?.target.kind === 'fusion') ports(input.target.id)
  }
  return [...profiles].map(([id, outputs]) => ({ id, outputs }))
}

function scheduleIdsOf(mounted: readonly string[], cables: readonly PatchbayCable[]): readonly string[] {
  const ids = new Set<string>()
  for (const address of mounted) {
    const owner = parseModuleAddr(address)
    if (owner?.kind === 'schedule') ids.add(owner.id)
  }
  for (const cable of cables) {
    const owner = parseOutJack(cable.fromJack)?.owner
    if (owner?.kind === 'schedule') ids.add(owner.id)
  }
  return [...ids]
}

/** Each Add-on on one shelf only: the top one when it sends anything out. `wiredOnly` leaves out the ones no cable names. */
function splitAddons(
  addons: readonly PatchbayAddonPort[],
  cables: readonly PatchbayCable[],
  wiredOnly: boolean,
): { readonly top: readonly PatchbayAddonPort[]; readonly bot: readonly PatchbayAddonPort[] } {
  const top: PatchbayAddonPort[] = []
  const bot: PatchbayAddonPort[] = []
  for (const addon of addons) {
    const key = addonKey(addon)
    const hasWiredOut = wiredOutPortsFor(key, cables).length > 0
    const hasWiredIn = cables.some((c) => splitInJack(c.toJack)?.module === key)
    if (wiredOnly && !hasWiredOut && !hasWiredIn) continue
    if (addon.outputs.length > 0 || hasWiredOut) top.push(addon)
    else bot.push(addon)
  }
  return { top, bot }
}

/** The tools whose name or category holds `query`, the wired ones first. */
function matchingTools(
  tools: readonly PatchbayToolPort[],
  query: string,
  wiredModuleKeys: ReadonlySet<string>,
): readonly PatchbayToolPort[] {
  const q = query.trim().toLowerCase()
  const matched = q.length === 0
    ? tools
    : tools.filter((t) => t.toolName.toLowerCase().includes(q) || t.category.toLowerCase().includes(q))
  return [...matched].sort((a, b) => {
    const aw = wiredModuleKeys.has(toolKey(a)) ? 0 : 1
    const bw = wiredModuleKeys.has(toolKey(b)) ? 0 : 1
    if (aw !== bw) return aw - bw
    return a.toolName.localeCompare(b.toolName)
  })
}

/** Every Keeper a cable can reach by name: group members, the workspace's Keepers and those the cables name. */
function directKeepersOf(
  groups: readonly PatchbayGroup[],
  keeperNames: readonly string[],
  cables: readonly PatchbayCable[],
  wiredModuleKeys: ReadonlySet<string>,
): readonly ShelfKeeper[] {
  const names = new Set<string>([
    ...groups.flatMap((g) => g.members.map((m) => m.name)),
    ...keeperNames,
    ...keepersWiredBy(cables),
  ])
  return [...names]
    .map((name) => ({ name, wired: wiredModuleKeys.has(keeperKey(name)) }))
    .sort((a, b) => {
      if (a.wired !== b.wired) return a.wired ? -1 : 1
      return a.name.localeCompare(b.name)
    })
}

/** The modules each shelf draws now, and the whole lists they are taken from. */
export interface ShelfModules {
  /** The modules a cable of the patch names. */
  readonly wired: ReadonlySet<string>
  /** The modules the shelves are held to: the cables' ends, less the hidden ones in 보기. */
  readonly scope: ReadonlySet<string>
  readonly sources: readonly DomainSource[]
  readonly goalSources: readonly GoalSource[]
  readonly schedules: readonly string[]
  readonly fusions: readonly FusionProfile[]
  readonly topAddons: readonly PatchbayAddonPort[]
  readonly botAddons: readonly PatchbayAddonPort[]
  /** Null when the tools card is off the shelf. In 편집 it stays when no tool matches the search, to say so. */
  readonly tools: readonly PatchbayToolPort[] | null
  readonly walks: readonly PatchbayWalk[]
  readonly utilities: readonly PatchbayUtility[]
  readonly groups: readonly PatchbayGroup[]
  readonly keepers: readonly ShelfKeeper[]
  readonly allTools: readonly PatchbayToolPort[]
  readonly allAddons: readonly PatchbayAddonPort[]
  readonly directKeepers: readonly ShelfKeeper[]
  /** No cable names any of a card's modules. */
  readonly isUnused: (keys: readonly string[]) => boolean
}

export interface ShelfModulesInput {
  readonly snapshot: PatchbaySnapshot | null
  readonly draft: PatchbayPatch | null
  readonly cables: readonly PatchbayCable[]
  readonly wiredModuleKeys: ReadonlySet<string>
  /** The modules the reader hid from this patch's 보기. */
  readonly hiddenModules: ReadonlySet<string>
  readonly groups: readonly PatchbayGroup[]
  readonly keeperNames: readonly string[]
  readonly rackMode: RackMode
  readonly category: PatchbayCategoryFilter
  readonly toolFilter: string
  readonly walkthrough: WalkthroughTrack | null
  /** The hands-on lesson keeps to the workspace's events and the groups. */
  readonly handoffOnly: boolean
  /** The reader may write walks, so each one has a card with its form. */
  readonly writesWalks: boolean
  /** A preset preview with no cable in hand shows only the Add-ons its cables name. */
  readonly wiredAddonsOnly: boolean
}

export function useShelfModules(input: ShelfModulesInput): ShelfModules {
  const { snapshot, draft, cables, wiredModuleKeys, hiddenModules, groups, keeperNames, rackMode, category, handoffOnly } = input
  const viewing = rackMode === 'view'
  const mounted = draft?.mounted
  // 보기 draws the cables' ends less the hidden ones; 편집 still marks every module the cables do not name.
  const scope = useMemo(
    () => (viewing ? shownScope(wiredModuleKeys, hiddenModules) : wiredModuleKeys),
    [viewing, wiredModuleKeys, hiddenModules],
  )
  const allTools = useMemo(
    () => mergeWiredTools(mergeWalkthroughTools(snapshot?.availableTools ?? [], input.walkthrough), cables),
    [snapshot?.availableTools, input.walkthrough, cables],
  )
  // The tool search narrows the 편집 shelf. 보기 shows every wired tool whatever the search holds,
  // however the rack came to 보기, so a search never hides a cable there.
  const toolQuery = viewing ? '' : input.toolFilter
  const filteredTools = useMemo(
    () => matchingTools(allTools, toolQuery, wiredModuleKeys),
    [allTools, toolQuery, wiredModuleKeys],
  )
  const allAddons = useMemo(
    () => mergeWiredAddons(snapshot?.availableAddons ?? [], cables),
    [snapshot?.availableAddons, cables],
  )
  const addons = useMemo(
    () => splitAddons(allAddons, cables, input.wiredAddonsOnly),
    [allAddons, cables, input.wiredAddonsOnly],
  )
  const outJacks = snapshot?.outJacks ?? NO_OUT_JACKS
  const goalSources = useMemo(() => goalSourcesOf(outJacks, cables), [outJacks, cables])
  const domainSources = useMemo(() => domainSourcesOf(wiredModuleKeys), [wiredModuleKeys])
  const fusions = useMemo(() => fusionProfilesOf(mounted ?? [], outJacks, cables), [mounted, outJacks, cables])
  const schedules = useMemo(() => scheduleIdsOf(mounted ?? [], cables), [mounted, cables])
  const directKeepers = useMemo(
    () => directKeepersOf(groups, keeperNames, cables, wiredModuleKeys),
    [groups, keeperNames, cables, wiredModuleKeys],
  )

  const drawn = <T>(shown: boolean, items: readonly T[], keyOf: (item: T) => string): readonly T[] =>
    (shown ? onShelf(rackMode, scope, items, keyOf) : [])
  const all = category === 'all'
  const showDomain = all || category === 'goals'
  const showTools = !handoffOnly && (all || category === 'tools')
  const showPlugins = !handoffOnly && (all || category === 'plugins')
  const showGroups = all || category === 'groups' || category === 'goals'
  const showKeepers = !handoffOnly && (all || category === 'groups')
  const tools = drawn(showTools, filteredTools, toolKey)
  const walks = draft?.walks ?? []
  return {
    wired: wiredModuleKeys,
    scope,
    sources: drawn(showDomain, domainSources, (d) => d.address),
    goalSources: drawn(showDomain, goalSources, (goal) => goal.address),
    schedules: drawn(all, schedules, scheduleKey),
    fusions: drawn(showPlugins, fusions, (profile) => fusionKey(profile.id)),
    topAddons: drawn(showPlugins, addons.top, addonKey),
    botAddons: drawn(showPlugins, addons.bot, addonKey),
    tools: showTools && (!viewing || tools.length > 0) ? tools : null,
    // A walk that only reviews shows in the card of the walk it reviews. The server lets no cable onto it in a patch
    // that is switched on; one a cable touches all the same (a patch switched off is not held to that) keeps its jacks.
    // While an operator edits, every walk has a strip of its own, since each has a form.
    walks: drawn(
      true,
      walks.filter((w) => input.writesWalks || !onlyReviews(w, walks, cables) || wiredModuleKeys.has(walkKey(w.id))),
      (w) => walkKey(w.id),
    ),
    utilities: drawn(true, draft?.utilities ?? [], (u) => utilityKey(u.id)),
    groups: drawn(showGroups, groups, (g) => groupKey(g.id)),
    keepers: drawn(showKeepers, directKeepers, (k) => keeperKey(k.name)),
    allTools,
    allAddons,
    directKeepers,
    isUnused: (keys) => unusedOnShelf(rackMode, scope, keys),
  }
}
