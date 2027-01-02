/**
 * Bounded Keepers 4-Preset Fixed-Grid Workbench state (2..4 pinned Keepers +
 * per-slot `WorkbenchPaneKind`) persisted per workspace/account/scope in
 * `sessionStorage`, with automatic pruning when pinned Keepers leave the roster.
 */

import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react'
import { canAccessMemberWorkspace, type AuthSession } from '../../core/auth'
import { isRecord } from '../../lib/type-guards'
import { ROUTE } from '../../routes/paths'

export const SPLIT_WALL_MIN_PINS = 2
export const SPLIT_WALL_MAX_PINS = 4
export const SPLIT_WALL_VIEW = 'wall'

/** Fixed-grid presets supported by the Keepers docking workbench. */
export type SplitWallLayout = '1+1' | '2-col' | '1+2' | '2x2'
export type WorkbenchGridPreset = SplitWallLayout

export const WORKBENCH_GRID_PRESETS: readonly SplitWallLayout[] = Object.freeze([
  '1+1',
  '2-col',
  '1+2',
  '2x2',
])

export type WorkbenchPaneKind = 'chat' | 'code_diff' | 'patchbay_monitor' | 'collab_graph' | 'sandbox_pty'

export const WORKBENCH_PANE_KINDS: readonly WorkbenchPaneKind[] = Object.freeze([
  'chat',
  'code_diff',
  'patchbay_monitor',
  'collab_graph',
  'sandbox_pty',
])

export const WORKBENCH_PRESET_PANES: Readonly<Record<SplitWallLayout, readonly WorkbenchPaneKind[]>> = {
  '2-col': ['chat', 'chat'],
  '1+1': ['chat', 'code_diff'],
  '1+2': ['chat', 'collab_graph', 'patchbay_monitor'],
  '2x2': ['chat', 'code_diff', 'collab_graph', 'patchbay_monitor'],
}

export type SplitWallScope = 'operator' | 'personal'

export interface SplitWallState {
  readonly pinned: readonly string[]
  readonly active: boolean
  readonly layout: SplitWallLayout
  /** Per-pinned-Keeper pane kind override; omitted keys default to `'chat'`. */
  readonly paneKinds: Readonly<Record<string, WorkbenchPaneKind>>
}

export type PinToggleOutcome = 'pinned' | 'unpinned' | 'limit_reached' | 'invalid'

const EMPTY_PANE_KINDS: Readonly<Record<string, WorkbenchPaneKind>> = Object.freeze({})

export const EMPTY_SPLIT_WALL_STATE: SplitWallState = Object.freeze({
  pinned: Object.freeze([]),
  active: false,
  layout: '2-col',
  paneKinds: EMPTY_PANE_KINDS,
})

const STORAGE_PREFIX = 'masc:keeper-split-wall:v1:'

type StorageLike = Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>

function defaultSessionStorage(): StorageLike | null {
  try {
    return typeof window !== 'undefined' ? window.sessionStorage : null
  } catch {
    return null
  }
}

export function splitWallStorageKey(
  session: AuthSession,
  scope: SplitWallScope,
): string | null {
  if (!canAccessMemberWorkspace(session) || session.kind !== 'signed_in') return null
  return `${STORAGE_PREFIX}${JSON.stringify([
    session.workspaceId,
    session.reportedWorkspaceId ?? null,
    session.accountId,
    scope,
  ])}`
}

export function canActivateSplitWall(state: SplitWallState): boolean {
  return state.pinned.length >= SPLIT_WALL_MIN_PINS
}

export function parseSplitWallLayout(raw: unknown): SplitWallLayout | null {
  if (raw === '1+1' || raw === '2-col' || raw === '1+2' || raw === '2x2') return raw
  // Preserve pre-4A sessionStorage entries written under the same key with `layout: '2-pane'`.
  if (raw === '2-pane') return '2-col'
  return null
}

export function parseWorkbenchPaneKind(raw: unknown): WorkbenchPaneKind | null {
  return WORKBENCH_PANE_KINDS.find(kind => raw === kind) ?? null
}

export function splitWallPath(preset?: SplitWallLayout): string {
  if (preset === undefined) return `${ROUTE.keepers}?view=${SPLIT_WALL_VIEW}`
  const params = new URLSearchParams({ view: SPLIT_WALL_VIEW, preset })
  return `${ROUTE.keepers}?${params.toString()}`
}

export function paneKindOf(
  paneKinds: Readonly<Record<string, WorkbenchPaneKind>> | undefined,
  keeperName: string,
): WorkbenchPaneKind {
  return paneKinds && Object.hasOwn(paneKinds, keeperName) ? paneKinds[keeperName] ?? 'chat' : 'chat'
}

function normalizePinned(raw: unknown): readonly string[] | null {
  if (!Array.isArray(raw)) return null
  const seen = new Set<string>()
  const result: string[] = []
  for (const entry of raw) {
    if (typeof entry !== 'string') return null
    const name = entry.trim()
    if (name === '' || seen.has(name)) continue
    seen.add(name)
    result.push(name)
    if (result.length >= SPLIT_WALL_MAX_PINS) break
  }
  return result
}

function normalizePaneKinds(
  raw: unknown,
  pinned: readonly string[],
): Readonly<Record<string, WorkbenchPaneKind>> | null {
  if (raw === undefined) return EMPTY_PANE_KINDS
  if (!isRecord(raw)) return null
  const pinnedSet = new Set(pinned)
  const out: Record<string, WorkbenchPaneKind> = Object.create(null)
  let count = 0
  for (const [key, value] of Object.entries(raw)) {
    const kind = parseWorkbenchPaneKind(value)
    if (kind === null) return null
    if (!pinnedSet.has(key) || kind === 'chat') continue
    out[key] = kind
    count += 1
  }
  return count === 0 ? EMPTY_PANE_KINDS : out
}

function retainPaneKinds(
  paneKinds: Readonly<Record<string, WorkbenchPaneKind>>,
  pinned: readonly string[],
): Readonly<Record<string, WorkbenchPaneKind>> {
  const keys = Object.keys(paneKinds)
  if (keys.length === 0) return EMPTY_PANE_KINDS
  const pinnedSet = new Set(pinned)
  const out: Record<string, WorkbenchPaneKind> = Object.create(null)
  let changed = false
  let count = 0
  for (const key of keys) {
    const kind = paneKinds[key]
    if (kind === undefined || !pinnedSet.has(key) || kind === 'chat') {
      changed = true
      continue
    }
    out[key] = kind
    count += 1
  }
  if (!changed) return paneKinds
  return count === 0 ? EMPTY_PANE_KINDS : out
}

/**
 * Strict decoder (`strict_parse_no_default`): corrupt or unknown storage payloads
 * (including unknown layout presets or unknown pane kinds) fail closed to
 * `EMPTY_SPLIT_WALL_STATE`.
 */
export function parseSplitWallState(raw: string | null): SplitWallState {
  if (raw === null || raw.trim() === '') return EMPTY_SPLIT_WALL_STATE
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch {
    return EMPTY_SPLIT_WALL_STATE
  }
  if (!isRecord(parsed)) return EMPTY_SPLIT_WALL_STATE
  const pinned = normalizePinned(parsed.pinned)
  const layout = parseSplitWallLayout(parsed.layout)
  if (pinned === null || layout === null || typeof parsed.active !== 'boolean') {
    return EMPTY_SPLIT_WALL_STATE
  }
  const paneKinds = normalizePaneKinds(parsed.paneKinds, pinned)
  if (paneKinds === null) return EMPTY_SPLIT_WALL_STATE
  const active = parsed.active && pinned.length >= SPLIT_WALL_MIN_PINS
  return { pinned, active, layout, paneKinds }
}

export function readSplitWallState(
  storageKey: string | null,
  storage: StorageLike | null = defaultSessionStorage(),
): SplitWallState {
  if (storageKey === null || storage === null) return EMPTY_SPLIT_WALL_STATE
  try {
    return parseSplitWallState(storage.getItem(storageKey))
  } catch {
    return EMPTY_SPLIT_WALL_STATE
  }
}

export function writeSplitWallState(
  storageKey: string | null,
  state: SplitWallState,
  storage: StorageLike | null = defaultSessionStorage(),
): void {
  if (storageKey === null || storage === null) return
  try {
    if (state.pinned.length === 0) {
      storage.removeItem(storageKey)
      return
    }
    const pinned = state.pinned.slice(0, SPLIT_WALL_MAX_PINS)
    const paneKinds = retainPaneKinds(state.paneKinds, pinned)
    const payload: Record<string, unknown> = {
      pinned,
      active: state.active && pinned.length >= SPLIT_WALL_MIN_PINS,
      layout: state.layout,
    }
    if (Object.keys(paneKinds).length > 0) {
      payload.paneKinds = paneKinds
    }
    storage.setItem(storageKey, JSON.stringify(payload))
  } catch {
    /* ignore storage quota / private mode errors */
  }
}

function layoutAfterShrink(pinnedCount: number, current: SplitWallLayout): SplitWallLayout {
  if (pinnedCount <= SPLIT_WALL_MIN_PINS) {
    return current === '1+1' ? '1+1' : '2-col'
  }
  return current
}

function layoutAfterGrow(prevCount: number, nextCount: number, current: SplitWallLayout): SplitWallLayout {
  if (prevCount <= SPLIT_WALL_MIN_PINS && nextCount === 3 && (current === '2-col' || current === '1+1')) {
    return '1+2'
  }
  if (prevCount < SPLIT_WALL_MAX_PINS && nextCount >= SPLIT_WALL_MAX_PINS && current !== '2x2') {
    return '2x2'
  }
  return current
}

export function togglePinnedKeeper(
  state: SplitWallState,
  rawName: string,
): { readonly state: SplitWallState; readonly outcome: PinToggleOutcome } {
  const name = rawName.trim()
  if (name === '') return { state, outcome: 'invalid' }

  if (state.pinned.includes(name)) {
    const nextPinned = state.pinned.filter((item) => item !== name)
    const nextActive = state.active && nextPinned.length >= SPLIT_WALL_MIN_PINS
    const nextLayout = layoutAfterShrink(nextPinned.length, state.layout)
    return {
      state: {
        pinned: nextPinned,
        active: nextActive,
        layout: nextLayout,
        paneKinds: retainPaneKinds(state.paneKinds, nextPinned),
      },
      outcome: 'unpinned',
    }
  }

  if (state.pinned.length >= SPLIT_WALL_MAX_PINS) {
    return { state, outcome: 'limit_reached' }
  }

  const nextPinned = [...state.pinned, name]
  const crossedThreshold = state.pinned.length < SPLIT_WALL_MIN_PINS && nextPinned.length >= SPLIT_WALL_MIN_PINS
  const nextActive = state.active || crossedThreshold
  const nextLayout = layoutAfterGrow(state.pinned.length, nextPinned.length, state.layout)

  return {
    state: {
      pinned: nextPinned,
      active: nextActive,
      layout: nextLayout,
      paneKinds: state.paneKinds,
    },
    outcome: 'pinned',
  }
}

export function unpinKeeper(state: SplitWallState, name: string): SplitWallState {
  if (!state.pinned.includes(name)) return state
  const nextPinned = state.pinned.filter((item) => item !== name)
  return {
    pinned: nextPinned,
    active: state.active && nextPinned.length >= SPLIT_WALL_MIN_PINS,
    layout: layoutAfterShrink(nextPinned.length, state.layout),
    paneKinds: retainPaneKinds(state.paneKinds, nextPinned),
  }
}

export function setSplitWallActive(state: SplitWallState, active: boolean): SplitWallState {
  const nextActive = active && state.pinned.length >= SPLIT_WALL_MIN_PINS
  if (nextActive === state.active) return state
  return { ...state, active: nextActive }
}

export function setSplitWallLayout(state: SplitWallState, layout: SplitWallLayout): SplitWallState {
  if (state.layout === layout) return state
  return { ...state, layout }
}

export function setSlotPaneKind(
  state: SplitWallState,
  keeperName: string,
  kind: WorkbenchPaneKind,
): SplitWallState {
  if (!state.pinned.includes(keeperName)) return state
  const current = paneKindOf(state.paneKinds, keeperName)
  if (current === kind) return state
  const next: Record<string, WorkbenchPaneKind> = { ...state.paneKinds, [keeperName]: kind }
  if (kind === 'chat') {
    delete next[keeperName]
  }
  return {
    ...state,
    paneKinds: Object.keys(next).length === 0 ? EMPTY_PANE_KINDS : next,
  }
}

/** Apply the layout and its contents in a single storage update. Keep existing
 * pins in order, filling vacancies only from the current readable roster. */
export function applyWorkbenchPreset(
  state: SplitWallState,
  layout: SplitWallLayout,
  candidates: readonly string[],
): SplitWallState {
  const kinds = WORKBENCH_PRESET_PANES[layout]
  const pinned = [...state.pinned]
  for (const candidate of candidates) {
    if (pinned.length >= kinds.length) break
    if (candidate.trim() !== '' && !pinned.includes(candidate)) pinned.push(candidate)
  }
  const paneKinds = Object.fromEntries(pinned.flatMap((name, i) => {
    const kind = kinds[i] ?? 'chat'
    return kind === 'chat' ? [] : [[name, kind] as const]
  }))
  return { ...state, layout, pinned, paneKinds }
}

/** A full wall reuses the graph's own slot. Other Keepers' panes and drafts
 * stay where the operator left them. */
export function openGraphKeeper(state: SplitWallState, from: string, name: string): SplitWallState {
  if (!state.pinned.includes(from) || paneKindOf(state.paneKinds, from) !== 'collab_graph'
    || name.trim() === '') return state
  if (state.pinned.includes(name)) return setSlotPaneKind(state, name, 'chat')
  if (state.pinned.length < SPLIT_WALL_MAX_PINS) return togglePinnedKeeper(state, name).state
  const pinned = state.pinned.map(pin => pin === from ? name : pin)
  return { ...state, pinned, paneKinds: retainPaneKinds(state.paneKinds, pinned) }
}

export function clearSplitWallPins(state: SplitWallState): SplitWallState {
  if (
    state.pinned.length === 0
    && !state.active
    && state.layout === '2-col'
    && Object.keys(state.paneKinds).length === 0
  ) {
    return state
  }
  return EMPTY_SPLIT_WALL_STATE
}

/**
 * Removes pinned names that no longer exist in an authoritative roster listing.
 * Returns the exact previous object reference when nothing was pruned.
 */
export function pruneSplitWallState(
  state: SplitWallState,
  presentNames: ReadonlySet<string>,
): SplitWallState {
  if (state.pinned.length === 0) return state
  const nextPinned = state.pinned.filter((name) => presentNames.has(name))
  if (nextPinned.length === state.pinned.length) return state
  return {
    pinned: nextPinned,
    active: state.active && nextPinned.length >= SPLIT_WALL_MIN_PINS,
    layout: layoutAfterShrink(nextPinned.length, state.layout),
    paneKinds: retainPaneKinds(state.paneKinds, nextPinned),
  }
}

export interface SplitWallController {
  readonly state: SplitWallState
  readonly togglePin: (name: string) => PinToggleOutcome
  readonly unpin: (name: string) => void
  readonly setActive: (active: boolean) => void
  readonly setLayout: (layout: SplitWallLayout) => void
  readonly applyPreset: (layout: SplitWallLayout, candidates: readonly string[]) => void
  readonly openGraphKeeper: (from: string, name: string) => SplitWallLayout
  readonly setPaneKind: (keeperName: string, kind: WorkbenchPaneKind) => void
  readonly clearPins: () => void
}

interface ScopedSplitWallState {
  readonly scopeKey: string | null
  readonly state: SplitWallState
}

/**
 * Manages scoped workbench state with immediate scope/epoch isolation
 * (zero flash or cross-scope persistence when session epoch or scope changes)
 * and automatic pruning whenever an authoritative roster snapshot arrives.
 */
export function useSplitWallState(
  storageKey: string | null,
  authoritativeNames: ReadonlySet<string> | null,
): SplitWallController {
  const [scoped, setScoped] = useState<ScopedSplitWallState>(() => ({
    scopeKey: storageKey,
    state: readSplitWallState(storageKey),
  }))

  // Derive the active scope's state synchronously if scopeKey changed so an
  // epoch/workspace/account change never displays another session's pins.
  const currentState = scoped.scopeKey === storageKey
    ? scoped.state
    : readSplitWallState(storageKey)

  const scopedRef = useRef<ScopedSplitWallState>({
    scopeKey: storageKey,
    state: currentState,
  })
  useLayoutEffect(() => {
    scopedRef.current = {
      scopeKey: storageKey,
      state: currentState,
    }
  }, [storageKey, currentState])

  useEffect(() => {
    if (scoped.scopeKey === storageKey) return
    const nextScoped = { scopeKey: storageKey, state: readSplitWallState(storageKey) }
    scopedRef.current = nextScoped
    setScoped(nextScoped)
  }, [scoped.scopeKey, storageKey])

  useEffect(() => {
    if (authoritativeNames === null) return
    const base = scopedRef.current.scopeKey === storageKey
      ? scopedRef.current.state
      : readSplitWallState(storageKey)
    const pruned = pruneSplitWallState(base, authoritativeNames)
    if (pruned === base && scopedRef.current.scopeKey === storageKey) return
    if (pruned !== base) writeSplitWallState(storageKey, pruned)
    const nextScoped = { scopeKey: storageKey, state: pruned }
    scopedRef.current = nextScoped
    setScoped(nextScoped)
  }, [authoritativeNames, storageKey])

  const commit = useCallback(
    (updater: (prev: SplitWallState) => SplitWallState) => {
      const base = scopedRef.current.scopeKey === storageKey
        ? scopedRef.current.state
        : readSplitWallState(storageKey)
      const next = updater(base)
      if (next === base && scopedRef.current.scopeKey === storageKey) return base
      writeSplitWallState(storageKey, next)
      const nextScoped = { scopeKey: storageKey, state: next }
      scopedRef.current = nextScoped
      setScoped(nextScoped)
      return next
    },
    [storageKey],
  )

  const togglePin = useCallback(
    (name: string): PinToggleOutcome => {
      const base = scopedRef.current.scopeKey === storageKey
        ? scopedRef.current.state
        : readSplitWallState(storageKey)
      const res = togglePinnedKeeper(base, name)
      if (res.state !== base || scopedRef.current.scopeKey !== storageKey) {
        writeSplitWallState(storageKey, res.state)
        const nextScoped = { scopeKey: storageKey, state: res.state }
        scopedRef.current = nextScoped
        setScoped(nextScoped)
      }
      return res.outcome
    },
    [storageKey],
  )

  const unpin = useCallback((name: string) => commit((prev) => unpinKeeper(prev, name)), [commit])
  const setActive = useCallback((active: boolean) => commit((prev) => setSplitWallActive(prev, active)), [commit])
  const setLayout = useCallback((layout: SplitWallLayout) => commit((prev) => setSplitWallLayout(prev, layout)), [commit])
  const applyPreset = useCallback(
    (layout: SplitWallLayout, candidates: readonly string[]) =>
      commit(prev => applyWorkbenchPreset(prev, layout, candidates)),
    [commit],
  )
  const openFromGraph = useCallback(
    (from: string, name: string) => commit(prev => openGraphKeeper(prev, from, name)).layout,
    [commit],
  )
  const setPaneKind = useCallback(
    (keeperName: string, kind: WorkbenchPaneKind) => commit((prev) => setSlotPaneKind(prev, keeperName, kind)),
    [commit],
  )
  const clearPins = useCallback(() => commit((prev) => clearSplitWallPins(prev)), [commit])

  return {
    state: currentState,
    togglePin,
    unpin,
    setActive,
    setLayout,
    applyPreset,
    openGraphKeeper: openFromGraph,
    setPaneKind,
    clearPins,
  }
}
