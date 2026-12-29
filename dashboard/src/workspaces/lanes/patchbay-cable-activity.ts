/** A Poke receipt says the webhook was retained. Only a saved cable's
 * newest delivery moving forward says the engine dispatched on that cable. A
 * read can cover many events, so we cannot infer counts or downstream edges. */
import { useLayoutEffect, useMemo, useRef, useState } from 'react'
import { cableSignature, extractJackModuleKey, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { PULSE_HOP_DURATION_MS, type PreviewGateStop, type SignalWave } from './patchbay-signal-flow'

// Projection only. Keep the editor's immutable draft and its in-flight save
// identity intact, including when a different route reuses a cable ID. Every
// field the passage record fills is taken from the same read, so a cable is
// never drawn with a newer delivery beside an older list of missed ones. A
// route the read does not hold has no line in the record yet.
export function cablesWithActivity(
  cables: readonly PatchbayCable[],
  latest: readonly PatchbayCable[],
): readonly PatchbayCable[] {
  if (cables === latest) return cables
  const history = new Map(latest.map((cable) => [cableSignature(cable), cable]))
  return cables.map((cable) => {
    const read = history.get(cableSignature(cable))
    return {
      ...cable,
      lastFiredAt: read?.lastFiredAt ?? null,
      lastSubjectKey: read?.lastSubjectKey ?? null,
      waiting: read?.waiting,
      turns: read?.turns,
      undelivered: read?.undelivered,
      recentDeliveries: read?.recentDeliveries,
      fromJackProduced: read?.fromJackProduced,
    }
  })
}

// A mutation acknowledges the wiring. It may arrive after a newer observer
// read. Only full snapshot reads advance the activity of matching routes.
export function recordSavedPatch(
  patches: readonly PatchbayPatch[],
  receipt: PatchbayPatch,
): readonly PatchbayPatch[] {
  const previous = patches.find((patch) => patch.id === receipt.id)
  const saved = { ...receipt, cables: cablesWithActivity(receipt.cables, previous?.cables ?? []) }
  return previous ? patches.map((patch) => patch === previous ? saved : patch) : [...patches, saved]
}

interface Reading {
  readonly patchId: string
  readonly epoch: number
  readonly byRoute: ReadonlyMap<string, PatchbayCable>
}

function readVisibleRoutes(
  saved: PatchbayPatch | null,
  visible: readonly PatchbayCable[],
  epoch: number,
): Reading | null {
  if (!saved?.enabled) return null
  const routes = new Set(visible.map(cableSignature))
  const byRoute = new Map<string, PatchbayCable>()
  for (const cable of saved.cables) {
    const route = cableSignature(cable)
    // A record the server could not read observes nothing, so the next read
    // that can read it starts a new baseline for the route.
    if (routes.has(route) && cable.undelivered !== null) byRoute.set(route, cable)
  }
  return { patchId: saved.id, epoch, byRoute }
}

function deliveredSince(before: PatchbayCable, after: PatchbayCable): boolean {
  // The server keeps a cable's newest delivery by its time, then its subject,
  // so only a delivery moves it forward. A row a queue already held does not
  // move it, and a newest delivery that moved back is no new one, so neither
  // paints a dispatch.
  const at = after.lastFiredAt
  if (typeof at !== 'number' || !Number.isFinite(at)) return false
  const was = before.lastFiredAt
  if (typeof was !== 'number' || !Number.isFinite(was) || at > was) return true
  return at === was && (after.lastSubjectKey ?? '') > (before.lastSubjectKey ?? '')
}

interface Dispatch {
  readonly cable: PatchbayCable
  readonly batch: number
}

function useObservedDispatches(reading: Reading | null) {
  const baseline = useRef<Reading | null>(null)
  const sequence = useRef(0)
  const timers = useRef(new Set<ReturnType<typeof setTimeout>>())
  const [active, setActive] = useState<ReadonlyMap<string, Dispatch>>(new Map())
  useLayoutEffect(() => {
    const pending = timers.current
    return () => {
      for (const timer of pending) clearTimeout(timer)
      pending.clear()
    }
  }, [])
  useLayoutEffect(() => {
    const previous = baseline.current
    baseline.current = reading
    if (!reading || previous?.patchId !== reading.patchId || previous.epoch !== reading.epoch) {
      for (const timer of timers.current) clearTimeout(timer)
      timers.current.clear()
      setActive((current) => current.size === 0 ? current : new Map())
      return
    }

    const updates = new Map<string, PatchbayCable>()
    for (const [route, cable] of reading.byRoute) {
      const before = previous.byRoute.get(route)
      if (before && deliveredSince(before, cable)) updates.set(route, cable)
    }
    const batch = ++sequence.current
    setActive((current) => {
      const next = new Map(current)
      for (const route of current.keys()) {
        if (!Number.isFinite(reading.byRoute.get(route)?.lastFiredAt)) {
          next.delete(route)
        }
      }
      for (const [route, cable] of updates) next.set(route, { cable, batch })
      return updates.size === 0 && next.size === current.size ? current : next
    })
    if (!updates.size) return
    // A timer retires just its own paint. It never decides whether a newer
    // dispatch is accepted, even when it occurs on the same wire.
    const timer = setTimeout(() => {
      timers.current.delete(timer)
      setActive((current) => {
        let next: Map<string, Dispatch> | undefined
        for (const route of updates.keys()) {
          if (current.get(route)?.batch !== batch) continue
          next ??= new Map(current)
          next.delete(route)
        }
        return next ?? current
      })
    }, PULSE_HOP_DURATION_MS)
    timers.current.add(timer)
  }, [reading])
  return active
}

export interface WirePulse {
  readonly kind: 'observed' | 'preview'
  readonly key: string
  readonly delayMs: number
  readonly durationMs: number
  readonly hopIndex: number
  readonly stop?: PreviewGateStop
}

export interface CableActivity {
  readonly byCable: ReadonlyMap<string, readonly WirePulse[]>
  readonly observedIds: ReadonlySet<string>
  readonly reachedJacks: ReadonlySet<string>
  readonly reachedModules: ReadonlySet<string>
}

export function useCableActivity(
  saved: PatchbayPatch | null,
  visible: readonly PatchbayCable[],
  epoch: number,
  preview: SignalWave | null,
): CableActivity {
  const reading = useMemo(() => readVisibleRoutes(saved, visible, epoch), [saved, visible, epoch])
  const observed = useObservedDispatches(reading)
  return useMemo(() => {
    const reachedJacks = new Set(preview?.reachedJacks)
    const reachedModules = new Set(preview?.reachedModules)
    const observedIds = new Set<string>()
    const byCable = new Map<string, readonly WirePulse[]>()
    if (preview) {
      for (const { cableId, delayMs, durationMs, hopIndex, stop } of preview.hops) {
        byCable.set(cableId, [{ kind: 'preview', key: `preview-${preview.waveId}`, delayMs, durationMs, hopIndex, stop: stop ?? undefined }])
      }
    }
    for (const { cable, batch } of observed.values()) {
      observedIds.add(cable.id)
      // Leave a concurrent preview mounted so it cannot restart when this
      // dispatch ends. The observed packet takes precedence in the label.
      const packet: WirePulse = {
        kind: 'observed', key: `dispatch-${batch}`, delayMs: 0, durationMs: PULSE_HOP_DURATION_MS, hopIndex: 0,
      }
      byCable.set(cable.id, [packet, ...(byCable.get(cable.id) ?? [])])
      for (const jack of [cable.fromJack, cable.toJack]) {
        reachedJacks.add(jack)
        const address = extractJackModuleKey(jack)
        if (address !== null) reachedModules.add(address)
      }
    }
    return { byCable, observedIds, reachedJacks, reachedModules }
  }, [observed, preview])
}
