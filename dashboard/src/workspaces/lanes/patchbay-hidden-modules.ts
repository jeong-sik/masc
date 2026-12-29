/**
 * The modules a reader took off a patch's 보기, kept per patch in this browser.
 *
 * 보기 draws the modules a patch's cables name. A patch with many Keepers and groups is still
 * crowded, so a reader can hide a module there: its card leaves the shelf and its cables go with
 * it, while the 상태 sentence and the chips still count every cable. The choice is how this reader
 * looks at the patch, not part of the patch, so it stays in localStorage and never reaches the
 * server. These choices never hide the ends of a cable while editing.
 */

import { useMemo } from 'react'
import { persistentSignal } from '../../lib/persisted-ui-signal'
import { type ParsedModuleAddr, parseModuleAddr } from '../../lib/patchbay-address'
import { humanModuleTitle, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { rackScopeOf } from './patchbay-rack-scope'

/**
 * Patch id → the module keys (`moduleAddrKey`) hidden from its 보기. A map, not an object: a patch id is any
 * slug, and `constructor` is one.
 */
export type HiddenModules = ReadonlyMap<string, readonly string[]>

/**
 * Reads the stored record. A patch id whose value is not a list of strings is dropped, and so
 * is the whole record when it is not an object: a stale entry must not hide a module no one hid.
 */
export function parseHiddenModules(raw: string): HiddenModules {
  const value: unknown = JSON.parse(raw)
  const out = new Map<string, readonly string[]>()
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return out
  for (const [patchId, keys] of Object.entries(value)) {
    if (!Array.isArray(keys)) continue
    const strings = keys.filter((key): key is string => typeof key === 'string')
    if (strings.length > 0) out.set(patchId, strings)
  }
  return out
}

export function serializeHiddenModules(record: HiddenModules): string {
  return JSON.stringify(Object.fromEntries(record))
}

export const hiddenModulesByPatch = persistentSignal<HiddenModules>({
  key: 'dashboard:patchbay-hidden-modules',
  defaultValue: new Map(),
  serialize: serializeHiddenModules,
  deserialize: parseHiddenModules,
})

export function hiddenIn(record: HiddenModules, patchId: string): ReadonlySet<string> {
  return new Set(record.get(patchId) ?? [])
}

function withPatch(record: HiddenModules, patchId: string, keys: ReadonlySet<string>): HiddenModules {
  const next = new Map(record)
  if (keys.size === 0) next.delete(patchId)
  else next.set(patchId, [...keys].sort())
  return next
}

/**
 * The record with one module hidden or shown again. A key the patch no longer wires is dropped on the way:
 * the menu cannot show it, and kept it would hide the module again the day a cable names it once more.
 */
export function withModuleHidden(
  record: HiddenModules,
  patchId: string,
  wired: ReadonlySet<string>,
  moduleKey: string,
  hidden: boolean,
): HiddenModules {
  const keys = new Set([...hiddenIn(record, patchId)].filter((key) => wired.has(key)))
  if (hidden) keys.add(moduleKey)
  else keys.delete(moduleKey)
  return withPatch(record, patchId, keys)
}

/** The record with only the hidden keys a saved patch still wires. Returns the same record when none goes. */
export function withOnlyWired(record: HiddenModules, patchId: string, wired: ReadonlySet<string>): HiddenModules {
  const stored = hiddenIn(record, patchId)
  const kept = new Set([...stored].filter((key) => wired.has(key)))
  return kept.size === stored.size ? record : withPatch(record, patchId, kept)
}

/** A saved patch keeps only the hidden modules its cables still name, so one wired again later is drawn. */
export function forgetUnwiredHidden(saved: PatchbayPatch): void {
  hiddenModulesByPatch.value = withOnlyWired(hiddenModulesByPatch.peek(), saved.id, rackScopeOf(saved.cables))
}

/** The record without the patch: every module shown again, or the patch deleted. */
export function withoutPatch(record: HiddenModules, patchId: string): HiddenModules {
  return withPatch(record, patchId, new Set())
}

/** 보기's shelf scope: the modules the cables name, less the ones the reader hid. */
export function shownScope(wired: ReadonlySet<string>, hidden: ReadonlySet<string>): ReadonlySet<string> {
  if (hidden.size === 0) return wired
  return new Set([...wired].filter((key) => !hidden.has(key)))
}

export function kindLabel(addr: ParsedModuleAddr): string {
  switch (addr.kind) {
    case 'keeper':
      return 'Keeper'
    case 'group':
      return '그룹'
    case 'goal':
      return '목표'
    case 'fusion':
      return '패널 심의'
    case 'addon':
      return 'Add-on'
    case 'domain':
      return '기본 이벤트'
    case 'utility':
      return '논리 제어'
    case 'tool':
      return '도구'
    case 'schedule':
      return '예약'
    case 'walk':
      return 'walk'
  }
}

function nameOf(addr: ParsedModuleAddr, groupNameById: ReadonlyMap<string, string>): string {
  switch (addr.kind) {
    case 'keeper':
      return addr.name
    case 'group':
      return groupNameById.get(addr.id) || addr.id
    case 'goal':
      return addr.id
    case 'addon':
      // Two runs can install the same Add-on, so the list names it by both, as its card does.
      return `${addr.installationId} (${addr.runId})`
    case 'domain':
      return humanModuleTitle(addr)
    case 'fusion':
    case 'utility':
    case 'schedule':
    case 'walk':
      return addr.id
    case 'tool':
      return addr.name
  }
}

export interface ModuleListItem {
  readonly key: string
  readonly label: string
}

/**
 * The modules 보기 can hide, in the order the shelves draw them: sources and controls on top,
 * then groups and Keepers. Every key comes from `moduleAddrKey` of a parsed address, so it parses back.
 */
export function moduleListItems(
  wired: ReadonlySet<string>,
  groupNameById: ReadonlyMap<string, string>,
): readonly ModuleListItem[] {
  const order: Record<ParsedModuleAddr['kind'], number> = {
    domain: 0,
    goal: 0,
    schedule: 0,
    tool: 1,
    addon: 2,
    utility: 3,
    fusion: 3,
    walk: 3,
    group: 4,
    keeper: 5,
  }
  return [...wired]
    .flatMap((key) => {
      const addr = parseModuleAddr(key)
      return addr === null ? [] : [{ key, label: `${kindLabel(addr)} · ${nameOf(addr, groupNameById)}`, rank: order[addr.kind] }]
    })
    .sort((a, b) => a.rank - b.rank || a.label.localeCompare(b.label))
    .map(({ key, label }) => ({ key, label }))
}

export interface HiddenShelf {
  /** The modules off the shelf in 보기. */
  readonly modules: ReadonlySet<string>
  /** How many of them the cables name. */
  readonly count: number
  readonly setHidden: (moduleKey: string, hidden: boolean) => void
  readonly showAll: () => void
}

/** The modules this reader hid from a saved patch's 보기. A preview, a walkthrough or a new patch opens in 편집. */
export function useHiddenShelf(input: {
  readonly savedPatchId: string | null
  readonly cables: readonly PatchbayCable[]
  /** The modules the cables name. */
  readonly wired: ReadonlySet<string>
  readonly selectedCableId: string | null
}): HiddenShelf {
  const { savedPatchId, cables, wired, selectedCableId } = input
  const record = hiddenModulesByPatch.value
  const modules = useMemo(() => {
    const hidden = savedPatchId === null ? new Set<string>() : new Set(hiddenIn(record, savedPatchId))
    // Reveal a selected cable without changing the reader's saved shelf preferences.
    const selected = cables.find((c) => c.id === selectedCableId)
    if (selected) {
      for (const key of rackScopeOf([selected])) hidden.delete(key)
    }
    return hidden
  }, [record, savedPatchId, cables, selectedCableId])
  return {
    modules,
    count: [...modules].filter((key) => wired.has(key)).length,
    setHidden: (moduleKey, hidden) => {
      if (savedPatchId === null) return
      hiddenModulesByPatch.value = withModuleHidden(hiddenModulesByPatch.peek(), savedPatchId, wired, moduleKey, hidden)
    },
    showAll: () => {
      if (savedPatchId !== null) hiddenModulesByPatch.value = withoutPatch(hiddenModulesByPatch.peek(), savedPatchId)
    },
  }
}
