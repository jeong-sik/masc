/** The signals on the rack: the passes the server recorded, the work it says goes on, and the previews. */

import { useCallback, useEffect, useMemo, useRef, type RefObject } from 'react'
import type { PatchbayPractice } from '../../routes/paths'
import { useCableActivity, type CableActivity } from './patchbay-cable-activity'
import {
  formatCableWorkKo,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayPatch,
} from '../../patchbay/patchbay-model'
import type { RackCables } from './patchbay-rack-cables'
import { NO_OUT_JACKS, NO_UTILITIES } from './patchbay-rack-helpers'
import type { RackSandbox } from './patchbay-rack-sandbox'
import type { RackSnapshot } from './patchbay-rack-snapshot'
import { jackRingsFor } from './patchbay-rack-status'
import {
  useRequestPreview,
  useSignalPreview,
  type RequestPreview,
  type SignalPreview,
} from './patchbay-signal-preview'
import { HANDOFF_SOURCE, type WalkthroughProgress } from './patchbay-walkthrough'

export interface RackSignals {
  /** Whether something rings each out jack, as the server answers it. A jack it does not offer stays unknown. */
  readonly producedByJack: ReadonlyMap<string, boolean>
  readonly silentJacks: ReadonlySet<string>
  readonly activity: CableActivity
  /** What each cable's receiver works on now, in words. */
  readonly workByCable: ReadonlyMap<string, string>
  readonly preview: SignalPreview
  readonly requestPreview: RequestPreview
  readonly previewJack: (fromJack: string) => void
}

export function useRackSignals(input: {
  readonly epoch: number
  readonly practice: PatchbayPractice | null
  readonly store: RackSnapshot
  readonly draft: PatchbayPatch | null
  readonly sandbox: RackSandbox
  readonly wiring: RackCables
  /** The cables that serve the goal in focus. */
  readonly visibleCables: readonly PatchbayCable[]
  readonly gateContext: GateEvalContext
  readonly progress: WalkthroughProgress | null
  /** The shelf is on the screen, so a signal has something to run along. */
  readonly drawn: boolean
  readonly mountedRef: RefObject<boolean>
}): RackSignals {
  const { epoch, practice, store, draft, sandbox, visibleCables, gateContext, drawn } = input
  const { savedPatchId, savedPatch, savedCables, cables } = input.wiring
  const { lastRead, nowSec } = store
  // The two result producers in the standalone tools exercise are simulated, even if disabled here.
  const outJacks = practice === 'course-2' ? NO_OUT_JACKS : store.snapshot?.outJacks ?? NO_OUT_JACKS
  const patchId = draft?.id ?? null
  // The saved patch on the rack answers for its own cables' jacks; a jack it does not name falls back on the snapshot.
  const producedByJack = useMemo(() => jackRingsFor(outJacks, savedCables), [outJacks, savedCables])
  const silentJacks = useMemo(
    () => new Set([...producedByJack].filter(([, rings]) => !rings).map(([jack]) => jack)),
    [producedByJack],
  )
  const preview = useSignalPreview({
    epoch,
    practice,
    presetId: sandbox.presetId,
    walkthroughId: sandbox.walkthroughId,
    patchId,
    cables: visibleCables,
    utilities: draft?.utilities ?? NO_UTILITIES,
    mountedRef: input.mountedRef,
  })
  const observedPatch = practice === null && savedPatch?.enabled && draft?.enabled
    && lastRead.epoch === epoch && store.loadError === null
    ? lastRead.patches?.find((patch) => patch.id === savedPatchId) ?? null : null
  const activity = useCableActivity(observedPatch, visibleCables, epoch, preview.wave)
  // Only the last read says who works now, so a rack that lost the server lights no cable.
  const workByCable = useMemo(() => {
    const said = new Map<string, string>()
    if (observedPatch === null) return said
    for (const cable of cables) {
      const work = formatCableWorkKo(cable, nowSec)
      if (work !== null) said.set(cable.id, work)
    }
    return said
  }, [observedPatch, cables, nowSec])
  const requestPreview = useRequestPreview({
    preview,
    cables: visibleCables,
    utilities: draft?.utilities ?? NO_UTILITIES,
    gateContext,
    silentJacks,
    progress: input.progress,
    onPulsed: sandbox.setPulsedCableIds,
  })
  const previewJack = useCallback((fromJack: string) => requestPreview({ kind: 'jack', fromJack }), [requestPreview])
  const exampleStarted = useRef(false)
  useEffect(() => {
    if (practice !== 'example' || !drawn || exampleStarted.current) return
    exampleStarted.current = true
    previewJack(HANDOFF_SOURCE)
  }, [practice, drawn, previewJack])
  return { producedByJack, silentJacks, activity, workByCable, preview, requestPreview, previewJack }
}
