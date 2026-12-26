/**
 * The two sandboxes of the rack: a preset preview and a walkthrough. At most one is on. Going in sets the
 * patch on the rack aside, and going out gives it back.
 */

import { useCallback, useMemo, useRef, useState } from 'react'
import type { PatchbayTemplate } from '../../patchbay/patchbay-model'
import { findPatchbayPreset, resolvePatchbayPresets, type PatchbayPreset } from './patchbay-presets'
import type { PatchOnRack } from './patchbay-rack-draft'
import { clonePatch } from './patchbay-rack-helpers'
import type { ShelfViewSetting } from './patchbay-shelf-view'
import { findWalkthroughTrack, type WalkthroughTrack, type WalkthroughTrackId } from './patchbay-walkthrough'

const NO_TEMPLATES: readonly PatchbayTemplate[] = []
const NO_CABLES: readonly string[] = []

/** What a walkthrough set aside. It also changes how the shelf is looked at. */
interface SetAsideForLesson extends PatchOnRack {
  readonly shelf: ShelfViewSetting
}

export interface RackSandbox {
  readonly presets: readonly PatchbayPreset[]
  readonly presetId: string | null
  /** Null as well when the server no longer offers the preset. */
  readonly preset: PatchbayPreset | null
  readonly walkthroughId: WalkthroughTrackId | null
  readonly walkthrough: WalkthroughTrack | null
  /** A preset or a walkthrough is chosen. */
  readonly chosen: boolean
  /** The cables of the lesson a previewed signal has passed. */
  readonly pulsedCableIds: readonly string[]
  readonly setPulsedCableIds: (cableIds: readonly string[]) => void
  readonly forgetPulses: () => void
  /** The patch that comes back when the sandbox ends. */
  readonly setAside: () => PatchOnRack | null
  /** Turns the preview on. The answer is how the shelf was looked at before the walkthrough it replaces, if one was on. */
  readonly enterPreset: (presetId: string, onRack: PatchOnRack) => ShelfViewSetting | null
  readonly enterWalkthrough: (track: WalkthroughTrackId, onRack: PatchOnRack, shelf: ShelfViewSetting) => void
  /** Turn a sandbox off and hand over what it set aside. */
  readonly leavePreset: () => PatchOnRack | null
  readonly leaveWalkthrough: () => SetAsideForLesson | null
  /** Turns both off and forgets what they set aside: another patch takes the rack. */
  readonly end: () => void
}

export function useRackSandbox(input: {
  readonly templates: readonly PatchbayTemplate[] | undefined
  readonly initialPresetId: string | null
  readonly initialWalkthroughId: WalkthroughTrackId | null
}): RackSandbox {
  const { templates = NO_TEMPLATES } = input
  const [presetId, setPresetId] = useState(input.initialPresetId)
  const presets = useMemo(() => resolvePatchbayPresets(templates), [templates])
  const preset = useMemo(
    () => (presetId !== null ? findPatchbayPreset(presets, presetId) : null),
    [presetId, presets],
  )
  const [walkthroughId, setWalkthroughId] = useState(input.initialWalkthroughId)
  const walkthrough = useMemo(
    () => (walkthroughId !== null ? findWalkthroughTrack(walkthroughId) : null),
    [walkthroughId],
  )
  const [pulsedCableIds, setPulsedCableIds] = useState(NO_CABLES)
  const beforePresetRef = useRef<PatchOnRack | null>(null)
  const beforeWalkthroughRef = useRef<SetAsideForLesson | null>(null)

  const forgetPulses = useCallback(() => setPulsedCableIds(NO_CABLES), [])
  const leavePreset = useCallback(() => {
    const before = beforePresetRef.current
    beforePresetRef.current = null
    setPresetId(null)
    return before
  }, [])
  const leaveWalkthrough = useCallback(() => {
    const before = beforeWalkthroughRef.current
    beforeWalkthroughRef.current = null
    setWalkthroughId(null)
    setPulsedCableIds(NO_CABLES)
    return before
  }, [])
  const copyOf = ({ patchId, draft, dirty, isNew }: PatchOnRack): PatchOnRack =>
    ({ patchId, draft: draft ? clonePatch(draft) : null, dirty, isNew })

  return {
    presets,
    presetId,
    preset,
    walkthroughId,
    walkthrough,
    chosen: presetId !== null || walkthroughId !== null,
    pulsedCableIds,
    setPulsedCableIds,
    forgetPulses,
    setAside: () => beforePresetRef.current ?? beforeWalkthroughRef.current,
    enterPreset: (next, onRack) => {
      let shelf: ShelfViewSetting | null = null
      if (presetId === null) {
        const lesson = leaveWalkthrough()
        beforePresetRef.current = lesson ?? copyOf(onRack)
        shelf = lesson?.shelf ?? null
      }
      setPresetId(next)
      return shelf
    },
    enterWalkthrough: (next, onRack, shelf) => {
      if (walkthroughId === null) {
        beforeWalkthroughRef.current = { ...(leavePreset() ?? copyOf(onRack)), shelf }
      }
      setWalkthroughId(next)
      setPulsedCableIds(NO_CABLES)
    },
    leavePreset,
    leaveWalkthrough,
    end: () => {
      leavePreset()
      leaveWalkthrough()
    },
  }
}
