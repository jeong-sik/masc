/** Preview signals on the rack: a wave drawn along the cables, with nothing sent to a Keeper. */

import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type RefObject } from 'react'
import type { PatchbayPractice } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import {
  cableSignature,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { SILENT_PULSE_NOTE } from './patchbay-rack-helpers'
import { traceCablePulse, traceSignalFlow, type PreviewGateStop, type SignalWave } from './patchbay-signal-flow'
import type { WalkthroughProgress, WalkthroughPulseRequest } from './patchbay-walkthrough'

export interface SignalPreview {
  /** The wave on the rack now. Null once a cable it runs along is gone. */
  readonly wave: SignalWave | null
  /** The result still belongs to this jack after its animation ends. */
  readonly originJack: string | null
  readonly stoppedUtilities: ReadonlyMap<string, PreviewGateStop>
  readonly stoppedCables: ReadonlyMap<string, PreviewGateStop>
  readonly clearResult: (() => void) | null
  readonly assumeUnknown: boolean
  /** Starts a deliberate preview of the wiring on the rack. */
  readonly play: (wave: SignalWave, nextDraft?: PatchbayPatch | null) => void
  readonly nextWaveId: () => number
  /** Flashes a cable that was just plugged in. */
  readonly flash: (cable: PatchbayCable, patch: {
    readonly id: string | null
    readonly cables: readonly PatchbayCable[]
    readonly utilities: readonly PatchbayUtility[]
  }, gateContext: GateEvalContext) => void
}

const NO_STOPS: ReadonlyMap<string, PreviewGateStop> = new Map()

function wiringSignature(cables: readonly PatchbayCable[], utilities: readonly PatchbayUtility[]): string {
  return JSON.stringify([cables.map(cableSignature), utilities])
}

export function useSignalPreview(input: {
  /** What a wave belongs to: a change of any of it ends the wave. */
  readonly epoch: number
  readonly practice: PatchbayPractice | null
  readonly presetId: string | null
  readonly walkthroughId: string | null
  readonly patchId: string | null
  readonly cables: readonly PatchbayCable[]
  readonly utilities: readonly PatchbayUtility[]
  readonly mountedRef: RefObject<boolean>
}): SignalPreview {
  const { epoch, practice, presetId, walkthroughId, patchId: shownPatchId, cables, utilities, mountedRef } = input
  const assumeUnknown = presetId !== null
  const waveIdRef = useRef(0)
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const scope = useMemo(
    () => ({ epoch, practice, presetId, walkthroughId }),
    [epoch, practice, presetId, walkthroughId],
  )
  const wiring = useMemo(() => wiringSignature(cables, utilities), [cables, utilities])
  const [preview, setPreview] = useState<{
    readonly scope: typeof scope
    readonly patchId: string | null
    readonly wave: SignalWave
    readonly playing: boolean
    /** A stop from an explicit preview remains readable after the packet fades. */
    readonly resultWiring: string | null
  } | null>(null)
  useEffect(() => () => {
    if (timerRef.current !== null) clearTimeout(timerRef.current)
  }, [])

  const matching = useMemo(() => {
    if (preview?.scope !== scope || preview.patchId !== shownPatchId) return null
    if (preview.resultWiring !== null) return preview.resultWiring === wiring ? preview : null
    const routes = new Set(cables.map(cableSignature))
    return preview.wave.hops.every((hop) => routes.has(hop.route)) ? preview : null
  }, [preview, scope, shownPatchId, cables, wiring])
  useLayoutEffect(() => {
    if (preview !== null && matching === null) {
      setPreview(current => current === preview ? null : current)
    }
  }, [preview, matching])

  const show = useCallback((next: SignalWave, patchId: string | null, resultWiring: string | null) => {
    setPreview({ scope, patchId, wave: next, playing: true, resultWiring })
    if (timerRef.current !== null) clearTimeout(timerRef.current)
    timerRef.current = setTimeout(() => {
      timerRef.current = null
      if (mountedRef.current) setPreview(current => {
        if (current?.wave !== next) return current
        return current.resultWiring === null ? null : { ...current, playing: false }
      })
    }, next.totalDurationMs)
  }, [scope, mountedRef])
  const play = useCallback((next: SignalWave, nextDraft?: PatchbayPatch | null) => {
    let resultWiring = null
    if (next.hops.some(hop => hop.stop !== null)) {
      resultWiring = nextDraft == null ? wiring : wiringSignature(nextDraft.cables, nextDraft.utilities)
    }
    show(next, nextDraft?.id ?? shownPatchId, resultWiring)
  }, [show, shownPatchId, wiring])
  const clear = useCallback(() => {
    if (timerRef.current !== null) clearTimeout(timerRef.current)
    timerRef.current = null
    setPreview(null)
  }, [])
  const nextWaveId = useCallback(() => {
    waveIdRef.current += 1
    return waveIdRef.current
  }, [])

  const wave = matching?.playing ? matching.wave : null
  const result = matching?.wave ?? null
  const stoppedCables = useMemo(() => result === null ? NO_STOPS : new Map(
    result.hops.flatMap(({ cableId, stop }) => stop === null ? [] : [[cableId, stop] as const]),
  ), [result])
  return {
    wave,
    originJack: result?.originJack ?? null,
    stoppedUtilities: wave?.stoppedUtilities ?? NO_STOPS,
    stoppedCables,
    clearResult: matching?.resultWiring != null ? clear : null,
    assumeUnknown,
    play,
    nextWaveId,
    flash: (cable, patch, gateContext) => show(
      traceCablePulse(cable.id, patch.cables, patch.utilities, { waveId: nextWaveId(), gateContext, assumeUnknown }),
      patch.id, null,
    ),
  }
}

export type RequestPreview = (request: WalkthroughPulseRequest, nextDraft?: PatchbayPatch | null) => SignalWave | null

/** Plays a wave from a jack or along a cable. In a walkthrough, the cables it passes count for the step. */
export function useRequestPreview(input: {
  readonly preview: SignalPreview
  readonly cables: readonly PatchbayCable[]
  readonly utilities: readonly PatchbayUtility[]
  readonly gateContext: GateEvalContext
  /** Nothing in the workspace rings these jacks. */
  readonly silentJacks: ReadonlySet<string>
  readonly progress: WalkthroughProgress | null
  readonly onPulsed: (cableIds: readonly string[]) => void
}): RequestPreview {
  const { cables, utilities, gateContext, silentJacks, progress, onPulsed } = input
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
    play(wave, nextDraft)
    if (progress !== null && !progress.allDone) {
      const passed = wave.hops.filter((hop) => hop.stop === null)
      onPulsed(passed.map((hop) => hop.cableId))
      const conditions = [...wave.hops.map((hop) => hop.stop), ...wave.stoppedUtilities.values()]
      if (conditions.includes('closed')) {
        pushShellToast('신호가 멈췄습니다. 케이블이나 제어 모듈의 통과 조건을 확인하세요.', 'info')
      } else if (conditions.includes('dynamic')) {
        pushShellToast('이 조건은 실제 사건에서 확인할 수 있습니다. 실습을 계속하려면 통과 조건을 바꿔 보세요.', 'info')
      }
    }
    return wave
  }, [silentJacks, cables, utilities, gateContext, play, nextWaveId, progress, onPulsed, assumeUnknown])
}
