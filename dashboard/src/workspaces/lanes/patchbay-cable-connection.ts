/** Plugging a cable from a 내보냄 jack into a 받음 jack, by two presses or by a drag. */

import type { ReadSignal } from '../../patchbay/patchbay-output-fields'
import { useCallback, useMemo, useRef } from 'react'
import { inJack, outJack } from '../../lib/patchbay-address'
import { toolBranch, type ToolConnection } from '../../patchbay/patchbay-tool-branch'
import { keeperKey } from './patchbay-rack-helpers'
import { dismissShellToast, pushShellToast } from '../../shell/shell-state'
import type { CableFocus } from './patchbay-cable-focus'
import type { GhostWireState } from './patchbay-cables-svg'
import { useJackDrag } from './patchbay-jack-drag'
import { cableFrame } from './patchbay-shelf-layout'
import {
  canConnectJacks,
  createEmptyPatch,
  newCable,
  nextUniqueSlug,
  rejectReasonCode,
  shortJackLabel,
  SILENT_JACK_REASON,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import type { RackDraft } from './patchbay-rack-draft'
import type { RackForms } from './patchbay-rack-forms'
import { inactiveOutput } from './patchbay-rack-status'
import type { SignalPreview } from './patchbay-signal-preview'

export interface CableConnectionInput {
  readonly readSignal: ReadSignal
  readonly desk: RackDraft
  readonly focus: CableFocus
  readonly forms: RackForms
  readonly preview: SignalPreview
  readonly cables: readonly PatchbayCable[]
  readonly utilities: readonly PatchbayUtility[]
  readonly gateContext: GateEvalContext
  readonly isAdmin: boolean
  readonly owned: boolean
  readonly peerEnabledPatches: readonly PatchbayPatch[]
  readonly takenPatchIds: readonly string[]
  /** Whether something rings each 내보냄 jack, as far as the server says. */
  readonly producedByJack: ReadonlyMap<string, boolean>
  /** Why no cable can be started. Null when one can. */
  readonly blockedReason: string | null
  readonly groupNameById: ReadonlyMap<string, string>
  readonly utilById: ReadonlyMap<string, PatchbayUtility>
  /** Where the shelves are drawn; null while they are not. */
  readonly chassisEl: HTMLElement | null
  readonly edit: (updater: (prev: PatchbayPatch) => PatchbayPatch) => void
  readonly startNew: (patch: PatchbayPatch) => void
  readonly closePopover: () => void
  readonly onRefused: (message: string) => void
  /** A guide can follow the connection into the draft the first cable creates. */
  readonly onConnected: (patchId: string) => void
}

export function useCableConnection(input: CableConnectionInput) {
  const {
    desk, focus, forms, preview, cables, utilities, gateContext, isAdmin, owned, peerEnabledPatches, takenPatchIds,
    producedByJack, blockedReason, groupNameById, utilById, chassisEl,
  } = input
  const { draft } = desk
  const { armedOutJack, receivingJacks, pointer, dropCable } = focus
  const blockedToastRef = useRef<number | null>(null)

  /** Picks up a cable at a 내보냄 jack. Holding a cable changes no patch.
   *  False when the rack cannot be edited; the reason is then shown. */
  const begin = (jack: string): boolean => {
    const reason = inactiveOutput(jack, producedByJack) ? SILENT_JACK_REASON : blockedReason
    if (reason !== null) {
      // A toast, and one at a time: the error line above the rack would push
      // the jacks down under the pointer between two clicks.
      if (blockedToastRef.current !== null) dismissShellToast(blockedToastRef.current)
      blockedToastRef.current = pushShellToast(reason, 'info')
      return false
    }
    if (forms.keepBeforeMove({ keepsEntries: true })) return false
    input.closePopover()
    desk.dropDelete()
    focus.selectCable(null)
    forms.setNewPatch(null)
    forms.putAwayNewGroup()
    focus.takeCable(jack)
    return true
  }

  const check = useCallback(
    (fromJack: string, toJack: string) => canConnectJacks(fromJack, toJack, utilities, cables, {
      isAdmin,
      owned,
      peerEnabledPatches,
    }),
    [utilities, cables, isAdmin, owned, peerEnabledPatches],
  )
  const receiver = receivingJacks[receivingJacks.latestInput] ?? receivingJacks.pointer ?? receivingJacks.focus
  // With a pointer position, the cord can only snap to a jack under the pointer.
  const ghostReceiver = receivingJacks.pointer ?? (pointer === null ? receivingJacks.focus : null)
  const [target, ghostTarget] = useMemo(() => {
    const aimAt = (jack: string | null) => armedOutJack === null || jack === null
      ? null : { jack, compatibility: check(armedOutJack, jack) }
    const guideTarget = aimAt(receiver)
    return [guideTarget, ghostReceiver === receiver ? guideTarget : aimAt(ghostReceiver)] as const
  }, [armedOutJack, check, ghostReceiver, receiver])

  /** Plugs a cable in. With no patch yet, the cable starts an unsaved one.
   *  False when the pair is refused; the reason is then shown. */
  const plug = (fromJack: string, toJack: string, review?: ToolConnection & {
    readonly inspect: (id: string) => void
  }): boolean => {
    if (blockedReason !== null || inactiveOutput(fromJack, producedByJack)) return false
    const checked = check(fromJack, toJack)
    if (!checked.ok) {
      input.onRefused(
        `${rejectReasonCode(checked.reason)}: ${shortJackLabel(fromJack, groupNameById, utilById)} → ${shortJackLabel(toJack, groupNameById, utilById)}`,
      )
      return false
    }
    const wire = newCable(cables, fromJack, toJack, { fields: input.readSignal(fromJack, { cables, utilities }) })
    const { added, append } = review ? toolBranch(wire, review)
      : { added: wire, append: (lines: readonly PatchbayCable[]) => [...lines, wire] }
    const patchId = draft?.id ?? nextUniqueSlug('patch', takenPatchIds)
    if (draft === null) {
      input.startNew({ ...createEmptyPatch(patchId, patchId), cables: [added] })
      pushShellToast(`${patchId} 초안을 꺼진 채로 만들었습니다. 패치 활성화 스위치를 켜고 저장하세요.`, 'info')
    } else {
      // A new judge and the scoped cable enter the draft in one edit.
      const judge = review?.judge
      input.edit((prev) => ({
        ...prev, cables: append(prev.cables),
        ...(typeof judge === 'object' && { judges: [...(prev.judges ?? []), judge], clearedJudges: false }),
      }))
    }
    dropCable()
    input.onConnected(patchId)
    if (review) review.inspect(added.id)
    else focus.selectCable(added.id)
    preview.flash(added, { id: patchId, cables: append(cables), utilities }, gateContext)
    return true
  }

  const connect = (from: string, to: string) => plug(from, to)
  const connectTool = (request: ToolConnection, inspect: (id: string) => void) => {
    if (!draft || !isAdmin || owned) return false
    const key = keeperKey(request.keeper)
    const from = outJack(key, 'tool_input')
    if (!begin(from)) return false
    if (plug(from, inJack(key, 'tool_run'), { ...request, inspect })) return true
    dropCable()
    return false
  }

  const trackPointer = (clientX: number, clientY: number) => {
    if (chassisEl === null) return
    const rect = cableFrame(chassisEl)
    focus.setPointer({ x: clientX - rect.left, y: clientY - rect.top })
  }

  const drag = useJackDrag(armedOutJack, {
    onStart: (fromJack, clientX, clientY) => {
      if (!begin(fromJack)) return false
      trackPointer(clientX, clientY)
      return true
    },
    onMove: trackPointer,
    onDrop: (fromJack, toJack) => {
      // A cable released over nothing, or over a jack that refuses it, is put down.
      if (toJack === null || !connect(fromJack, toJack)) dropCable()
    },
    onCancel: dropCable,
  })

  /** The cable in hand, drawn from its jack to the pointer. */
  const ghostWire = useMemo<GhostWireState | null>(() => {
    if (armedOutJack === null) return null
    return {
      fromJack: armedOutJack,
      pointer,
      snappedInJack: ghostTarget?.compatibility.ok ? ghostTarget.jack : null,
      compatible: ghostTarget?.compatibility.ok ?? true,
    }
  }, [armedOutJack, pointer, ghostTarget])

  return { begin, check, connect, connectTool, trackPointer, drag, ghostWire, target }
}
