/** Which cable the reader holds, picked or points at, and which flow they pinned. */

import { useCallback, useLayoutEffect, useState } from 'react'
import type { Point2D } from './patchbay-cables-svg'

export type ReceivingJackInput = 'pointer' | 'focus'

interface ReceivingJacks {
  readonly pointer: string | null
  readonly focus: string | null
  readonly latestInput: ReceivingJackInput
}

const NO_RECEIVING_JACKS: ReceivingJacks = { pointer: null, focus: null, latestInput: 'pointer' }

export interface CableFocus {
  /** The 내보냄 jack whose cable is in hand, or null. */
  readonly armedOutJack: string | null
  /** The 받음 jacks pointed at and focused while a cable is in hand. */
  readonly receivingJacks: ReceivingJacks
  readonly pointer: Point2D | null
  readonly selectedCableId: string | null
  readonly hoveredCableId: string | null
  readonly hoveredFlowId: string | null
  readonly pinnedFlowId: string | null
  /** Takes a cable in hand from a 내보냄 jack. */
  readonly takeCable: (outJack: string) => void
  /** Puts the cable in hand down and forgets where it was held. */
  readonly dropCable: () => void
  readonly enterInJack: (input: ReceivingJackInput, jack: string) => void
  readonly leaveInJack: (input: ReceivingJackInput, jack: string) => void
  readonly setPointer: (at: Point2D) => void
  /** Picks one cable, with no flow pinned. Null puts the picked cable and the pinned flow down. */
  readonly selectCable: (cableId: string | null) => void
  /** Puts the picked cable down. A pinned flow stays. */
  readonly deselectCable: () => void
  /** As a press on the cable: picks it, or puts it down when it is the picked one. */
  readonly toggleCable: (cableId: string) => void
  readonly setHoveredCableId: (cableId: string | null) => void
  readonly hoverFlow: (flowId: string | null) => void
  /** Ends the hover on one flow. A hover that moved on to another stays. */
  readonly leaveFlow: (flowId: string) => void
  readonly pinFlow: (flowId: string, cableId: string) => void
  /** Puts down the cable in hand, the picked one and the pinned flow. */
  readonly clear: () => void
}

/** `scene` is everything whose change puts other cables under the pointer: the hover on a cable ends with it. */
export function useCableFocus(scene: string, onPick: (cableId: string) => void): CableFocus {
  const [armedOutJack, setArmedOutJack] = useState<string | null>(null)
  const [pointer, setPointer] = useState<Point2D | null>(null)
  const [receivingJacks, setReceivingJacks] = useState<ReceivingJacks>(NO_RECEIVING_JACKS)
  const [picked, setPicked] = useState<{ readonly cableId: string | null; readonly flowId: string | null }>({
    cableId: null, flowId: null,
  })
  const [hoveredCableId, setHoveredCableId] = useState<string | null>(null)
  useLayoutEffect(() => {
    setHoveredCableId(null)
    setReceivingJacks(NO_RECEIVING_JACKS)
  }, [scene])
  const [hoveredFlowId, setHoveredFlowId] = useState<string | null>(null)

  const dropCable = useCallback(() => {
    setArmedOutJack(null)
    setReceivingJacks(NO_RECEIVING_JACKS)
    setPointer(null)
  }, [])
  const selectCable = useCallback((cableId: string | null) => {
    if (cableId !== null) onPick(cableId)
    setPicked({ cableId, flowId: null })
  }, [onPick])
  const clear = useCallback(() => {
    selectCable(null)
    dropCable()
  }, [selectCable, dropCable])

  return {
    armedOutJack,
    receivingJacks,
    pointer,
    selectedCableId: picked.cableId,
    hoveredCableId,
    hoveredFlowId,
    pinnedFlowId: picked.flowId,
    takeCable: (outJack) => {
      setArmedOutJack(outJack)
      setReceivingJacks(NO_RECEIVING_JACKS)
      setPointer(null)
    },
    dropCable,
    enterInJack: (input, jack) => {
      if (armedOutJack !== null) {
        setReceivingJacks(current => current[input] === jack && current.latestInput === input
          ? current : { ...current, [input]: jack, latestInput: input })
      }
    },
    leaveInJack: (input, jack) => {
      setReceivingJacks(current => current[input] === jack ? { ...current, [input]: null } : current)
    },
    setPointer,
    selectCable,
    deselectCable: () => setPicked((prev) => ({ ...prev, cableId: null })),
    toggleCable: (cableId) => {
      if (picked.cableId !== cableId) onPick(cableId)
      setPicked((prev) => ({ cableId: prev.cableId === cableId ? null : cableId, flowId: null }))
    },
    setHoveredCableId,
    hoverFlow: setHoveredFlowId,
    leaveFlow: (flowId) => setHoveredFlowId((current) => (current === flowId ? null : current)),
    pinFlow: (flowId, cableId) => {
      onPick(cableId)
      dropCable()
      // The cable strip replaces the chip row under the pointer, so its
      // mouseleave never comes; a kept hover would hold the highlight after Esc.
      setHoveredFlowId(null)
      setPicked({ cableId, flowId })
    },
    clear,
  }
}
