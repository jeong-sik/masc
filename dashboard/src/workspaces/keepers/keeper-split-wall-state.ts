/**
 * Bounded Pin-to-Split state (2..4 pinned Keepers) persisted per workspace/account/scope/epoch
 * in `sessionStorage`, with automatic pruning when pinned Keepers leave the roster.
 */

import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react'
import { canAccessMemberWorkspace, type AuthSession } from '../../core/auth'
import { isRecord } from '../../lib/type-guards'

export const SPLIT_WALL_MIN_PINS = 2
export const SPLIT_WALL_MAX_PINS = 4

export type SplitWallLayout = '2-pane' | '2x2'
export type SplitWallScope = 'operator' | 'personal'

export interface SplitWallState {
  readonly pinned: readonly string[]
  readonly active: boolean
  readonly layout: SplitWallLayout
}

export type PinToggleOutcome = 'pinned' | 'unpinned' | 'limit_reached' | 'invalid'

export const EMPTY_SPLIT_WALL_STATE: SplitWallState = Object.freeze({
  pinned: Object.freeze([]),
  active: false,
  layout: '2-pane',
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
  epoch: number,
): string | null {
  if (!canAccessMemberWorkspace(session) || session.kind !== 'signed_in') return null
  return `${STORAGE_PREFIX}${JSON.stringify([
    epoch,
    session.workspaceId,
    session.reportedWorkspaceId ?? null,
    session.accountId,
    scope,
  ])}`
}

export function canActivateSplitWall(state: SplitWallState): boolean {
  return state.pinned.length >= SPLIT_WALL_MIN_PINS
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

function parseLayout(raw: unknown): SplitWallLayout | null {
  if (raw === '2-pane' || raw === '2x2') return raw
  return null
}

/**
 * Strict decoder (`strict_parse_no_default`): corrupt or unknown storage payloads
 * fail closed to `EMPTY_SPLIT_WALL_STATE`.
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
  const layout = parseLayout(parsed.layout)
  if (pinned === null || layout === null || typeof parsed.active !== 'boolean') {
    return EMPTY_SPLIT_WALL_STATE
  }
  const active = parsed.active && pinned.length >= SPLIT_WALL_MIN_PINS
  return { pinned, active, layout }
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
    const normalized: SplitWallState = {
      pinned: state.pinned.slice(0, SPLIT_WALL_MAX_PINS),
      active: state.active && state.pinned.length >= SPLIT_WALL_MIN_PINS,
      layout: state.layout,
    }
    storage.setItem(storageKey, JSON.stringify(normalized))
  } catch {
    /* ignore storage quota / private mode errors */
  }
}

function layoutAfterShrink(pinnedCount: number, current: SplitWallLayout): SplitWallLayout {
  return pinnedCount <= SPLIT_WALL_MIN_PINS ? '2-pane' : current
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
      state: { pinned: nextPinned, active: nextActive, layout: nextLayout },
      outcome: 'unpinned',
    }
  }

  if (state.pinned.length >= SPLIT_WALL_MAX_PINS) {
    return { state, outcome: 'limit_reached' }
  }

  const nextPinned = [...state.pinned, name]
  const crossedThreshold = state.pinned.length < SPLIT_WALL_MIN_PINS && nextPinned.length >= SPLIT_WALL_MIN_PINS
  const nextActive = state.active || crossedThreshold
  const nextLayout: SplitWallLayout =
    state.pinned.length <= SPLIT_WALL_MIN_PINS && nextPinned.length > SPLIT_WALL_MIN_PINS
      ? '2x2'
      : state.layout

  return {
    state: { pinned: nextPinned, active: nextActive, layout: nextLayout },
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

export function clearSplitWallPins(state: SplitWallState): SplitWallState {
  if (state.pinned.length === 0 && !state.active && state.layout === '2-pane') return state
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
  }
}

export interface SplitWallController {
  readonly state: SplitWallState
  readonly togglePin: (name: string) => PinToggleOutcome
  readonly unpin: (name: string) => void
  readonly setActive: (active: boolean) => void
  readonly setLayout: (layout: SplitWallLayout) => void
  readonly clearPins: () => void
}

interface ScopedSplitWallState {
  readonly scopeKey: string | null
  readonly state: SplitWallState
}

/**
 * Manages scoped Split Wall state with immediate scope/epoch isolation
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
      if (next === base && scopedRef.current.scopeKey === storageKey) return
      writeSplitWallState(storageKey, next)
      const nextScoped = { scopeKey: storageKey, state: next }
      scopedRef.current = nextScoped
      setScoped(nextScoped)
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
  const clearPins = useCallback(() => commit((prev) => clearSplitWallPins(prev)), [commit])

  return {
    state: currentState,
    togglePin,
    unpin,
    setActive,
    setLayout,
    clearPins,
  }
}
