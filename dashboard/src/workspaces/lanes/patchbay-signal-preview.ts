/** Preview signals on the rack: a wave drawn along the cables, with nothing sent to a Keeper. */

import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type RefObject } from 'react'
import type { PatchbayPractice } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import {
  cableSignature,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayGateState,
  type PatchbayPatch,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { SILENT_PULSE_NOTE } from './patchbay-rack-helpers'
import { traceCablePulse, traceSignalFlow, type SignalWave } from './patchbay-signal-flow'
import type { WalkthroughProgress, WalkthroughPulseRequest } from './patchbay-walkthrough'

export interface SignalPreview {
  /** The wave on the rack now. Null once a cable it runs along is gone. */
  readonly wave: SignalWave | null
  readonly stoppedUtilities: ReadonlyMap<string, PatchbayGateState>
  readonly assumeUnknown: boolean
  /** Stable while the patch and the scene stay. */
  readonly play: (wave: SignalWave, patchId?: string | null) => void
  readonly nextWaveId: () => number
  /** Flashes a cable that was just plugged in. */
  readonly flash: (cable: PatchbayCable, patch: {
    readonly id: string | null
    readonly cables: readonly PatchbayCable[]
    readonly utilities: readonly PatchbayUtility[]
  }, gateContext: GateEvalContext) => void
}

const NO_STOPS: ReadonlyMap<string, PatchbayGateState> = new Map()

export function useSignalPreview(input: {
  /** What a wave belongs to: a change of any of it ends the wave. */
  readonly epoch: number
  readonly practice: PatchbayPractice | null
  readonly presetId: string | null
  readonly walkthroughId: string | null
  readonly patchId: string | null
  readonly cables: readonly PatchbayCable[]
  readonly mountedRef: RefObject<boolean>
}): SignalPreview {
  const { epoch, practice, presetId, walkthroughId, patchId: shownPatchId, cables, mountedRef } = input
  const assumeUnknown = presetId !== null
  const waveIdRef = useRef(0)
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const scope = useMemo(
    () => ({ epoch, practice, presetId, walkthroughId }),
    [epoch, practice, presetId, walkthroughId],
  )
  const [preview, setPreview] = useState<{
    readonly scope: typeof scope
    readonly patchId: string | null
    readonly wave: SignalWave
  } | null>(null)
  useEffect(() => () => {
    if (timerRef.current !== null) clearTimeout(timerRef.current)
  }, [])

  const wave = useMemo(() => {
    if (preview?.scope !== scope || preview.patchId !== shownPatchId) return null
    const routes = new Set(cables.map(cableSignature))
    return preview.wave.hops.every((hop) => routes.has(hop.route)) ? preview.wave : null
  }, [preview, scope, shownPatchId, cables])
  useLayoutEffect(() => {
    if (preview !== null && wave === null) setPreview(null)
  }, [preview, wave])

  const play = useCallback((next: SignalWave, patchId: string | null = shownPatchId) => {
    setPreview({ scope, patchId, wave: next })
    if (timerRef.current !== null) clearTimeout(timerRef.current)
    timerRef.current = setTimeout(() => {
      if (mountedRef.current) setPreview(null)
    }, next.totalDurationMs)
  }, [scope, shownPatchId, mountedRef])
  const nextWaveId = useCallback(() => {
    waveIdRef.current += 1
    return waveIdRef.current
  }, [])

  return {
    wave,
    stoppedUtilities: wave?.stoppedUtilities ?? NO_STOPS,
    assumeUnknown,
    play,
    nextWaveId,
    flash: (cable, patch, gateContext) =>
      play(traceCablePulse(cable.id, patch.cables, patch.utilities, { waveId: nextWaveId(), gateContext, assumeUnknown }), patch.id),
  }
}

export type RequestPreview = (request: WalkthroughPulseRequest, nextDraft?: PatchbayPatch | null) => SignalWave | null

/** Plays a wave from a jack or along a cable. In a walkthrough, the cables it passes count for the step. */
export function useRequestPreview(input: {
  readonly preview: SignalPreview
  readonly patchId: string | null
  readonly cables: readonly PatchbayCable[]
  readonly utilities: readonly PatchbayUtility[]
  readonly gateContext: GateEvalContext
  /** Nothing in the workspace rings these jacks. */
  readonly silentJacks: ReadonlySet<string>
  readonly progress: WalkthroughProgress | null
  readonly onPulsed: (cableIds: readonly string[]) => void
}): RequestPreview {
  const { patchId, cables, utilities, gateContext, silentJacks, progress, onPulsed } = input
  const { play, nextWaveId, assumeUnknown } = input.preview
  // A preview counts only when the wave actually traversed a lesson cable. The flash
  // on connecting a new cable is separate and never completes the preview step.
  return useCallback((request, nextDraft) => {
    const lines = nextDraft?.cables ?? cables
    const modules = nextDraft?.utilities ?? utilities
    const source = request.kind === 'jack' ? request.fromJack : lines.find((c) => c.id === request.cableId)?.fromJack
    if (source === undefined) return null
    if (silentJacks.has(source)) {
      pushShellToast(SILENT_PULSE_NOTE, 'info')
      return null
    }
    const options = { waveId: nextWaveId(), gateContext, silentJacks, assumeUnknown }
    const wave = request.kind === 'cable'
      ? traceCablePulse(request.cableId, lines, modules, options)
      : traceSignalFlow(source, lines, modules, options)
    play(wave, nextDraft?.id ?? patchId)
    if (progress !== null && !progress.allDone) {
      const passed = wave.hops.filter((hop) => hop.gateState === 'open')
      onPulsed(passed.map((hop) => hop.cableId))
      const conditions = [...wave.hops.map((hop) => hop.gateState), ...wave.stoppedUtilities.values()]
      if (conditions.includes('closed')) {
        pushShellToast('신호가 멈췄습니다. 케이블이나 제어 모듈의 통과 조건을 확인하세요.', 'info')
      } else if (conditions.includes('dynamic')) {
        pushShellToast('이 조건은 실제 사건에서 확인할 수 있습니다. 실습을 계속하려면 통과 조건을 바꿔 보세요.', 'info')
      }
    }
    return wave
  }, [silentJacks, cables, utilities, gateContext, play, nextWaveId, progress, patchId, onPulsed, assumeUnknown])
}
