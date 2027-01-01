/** What the rack lights up for the flow or the cable the reader points at, and what it dims meanwhile. */

import { useMemo } from 'react'
import type { CableFocus } from './patchbay-cable-focus'
import type { filterPatchByGoal } from '../../patchbay/patchbay-goal-links'
import { extractJackModuleKey, type FlowSummaryChip, type PatchbayCable } from '../../patchbay/patchbay-model'

export interface CableHighlight {
  /** The cable the reader picked, as the rack draws it. */
  readonly selectedCable: PatchbayCable | null
  /** The cable whose record the reader is shown: the first of the flow, or the one under the pointer. */
  readonly inspectedCable: PatchbayCable | null
  readonly cableIds: ReadonlySet<string> | null
  readonly jacks: ReadonlySet<string> | null
  /** True for a card none of whose modules is in the goal's scope, or at an end of what is lit. */
  readonly isDimmed: (moduleKeys: readonly string[]) => boolean
}

export function useCableHighlight(input: {
  readonly focus: CableFocus
  readonly chips: readonly FlowSummaryChip[]
  readonly cables: readonly PatchbayCable[]
  /** The part of the patch that serves the goal in focus. */
  readonly goalScope: ReturnType<typeof filterPatchByGoal>
  /** Modules the reader took off the shelf. */
  readonly hiddenModules: ReadonlySet<string>
}): CableHighlight {
  const { focus, chips, cables, goalScope, hiddenModules } = input
  const { selectedCableId, hoveredCableId } = focus
  const { visibleCables, activeModuleKeys } = goalScope
  const flowId = focus.hoveredFlowId ?? focus.pinnedFlowId
  const flow = useMemo(
    () => (flowId !== null ? chips.find((c) => c.id === flowId) ?? null : null),
    [flowId, chips],
  )
  const cableIds = useMemo<ReadonlySet<string> | null>(
    () => (flow !== null ? new Set(flow.cableIds) : null),
    [flow],
  )
  const jacks = useMemo<ReadonlySet<string> | null>(() => {
    const lit = new Set<string>(cableIds)
    if (hoveredCableId !== null) lit.add(hoveredCableId)
    if (selectedCableId !== null) lit.add(selectedCableId)
    if (lit.size === 0) return null
    return new Set(visibleCables.filter((c) => lit.has(c.id)).flatMap((c) => [c.fromJack, c.toJack]))
  }, [cableIds, hoveredCableId, selectedCableId, visibleCables])
  // A focus on modules the reader hid from 보기 has nothing drawn to light, so it dims nothing either.
  const moduleKeys = useMemo<ReadonlySet<string> | null>(() => {
    if (jacks === null) return null
    const keys = new Set<string>()
    for (const jack of jacks) {
      const key = extractJackModuleKey(jack)
      if (key !== null && !hiddenModules.has(key)) keys.add(key)
    }
    return keys.size === 0 ? null : keys
  }, [jacks, hiddenModules])

  const cableOf = (id: string | null) => (id === null ? null : cables.find((c) => c.id === id) ?? null)
  return {
    selectedCable: cableOf(selectedCableId),
    inspectedCable: cableOf(flow !== null ? flow.primaryCableId : hoveredCableId),
    cableIds,
    jacks,
    isDimmed: (keys) => [activeModuleKeys, moduleKeys].some((lit) => lit !== null && !keys.some((key) => lit.has(key))),
  }
}
