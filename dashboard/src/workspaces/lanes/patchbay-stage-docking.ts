/**
 * Carrying something over the Lanes stages and dropping it: a cable drawn out
 * of a card, a card that is being moved, or a module that is not on the rack
 * yet.
 *
 * The server says where the carried thing can go (`Query.patchbayDockTargets`)
 * and what a drop does (`Query.patchbayDock`). This hook keeps what is carried
 * and what the server said about it. It decides nothing about what fits where.
 *
 * What the server said holds for the document it was asked about. The carried
 * thing is tied to that patch: when the rack's patch changes, it is let go
 * and an answer that comes late is dropped.
 */

import { useEffect, useRef, useState } from 'react'
import { moduleAddrKey } from '../../lib/patchbay-address'
import { renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type {
  DockAnswer,
  DockQuestion,
  DockRejected,
  DockSubject,
  DockTarget,
  DockTargetCheck,
  DockTemplate,
} from '../../patchbay/patchbay-dock'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import type { StageModel } from './patchbay-stage-model'

/** What the reader is carrying. */
export type Carried =
  | { readonly kind: 'cable'; readonly fromAddress: string }
  | { readonly kind: 'module'; readonly address: string }
  | { readonly kind: 'template'; readonly template: DockTemplate }
  /** A walk the patch declares that has no card on the stages yet. */
  | { readonly kind: 'walk'; readonly walkId: string }

/** A place the carried thing may be dropped. `key` is how the view finds the
 *  server's answer for it. */
export interface DropPlace {
  readonly key: string
  readonly target: DockTarget
}

export function dockSubjectOf(carried: Carried): DockSubject {
  switch (carried.kind) {
    case 'cable':
      return { kind: 'cable_from_card', address: carried.fromAddress }
    case 'module':
      return { kind: 'module', address: carried.address }
    case 'template':
      return { kind: 'template', template: carried.template }
    // The server places a module it is given by address, on the stages or not.
    case 'walk':
      return { kind: 'module', address: moduleAddrKey({ kind: 'walk', id: carried.walkId }) }
  }
}

export function dropPlace(target: DockTarget): DropPlace {
  switch (target.kind) {
    case 'in_card':
      return { key: `card:${target.address}`, target }
    case 'bay_gap':
      return { key: `gap:${target.insertIndex}`, target }
    case 'bay_slot':
      return { key: `slot:${target.bayIndex}:${target.slotIndex}`, target }
    case 'cable_splice':
      return { key: `splice:${target.cableId}`, target }
    case 'in_jack':
      return { key: `jack:${target.inJack}`, target }
  }
}

/** Where a cable can end: every card on the stages. */
export function cablePlaces(model: StageModel): readonly DropPlace[] {
  return model.columns.flatMap((column) =>
    column.cards.map((card) => dropPlace({ kind: 'in_card', address: card.address })),
  )
}

/** Where a module can stand: a new stage before each stage and after the
 *  last, and the foot of each stage. A rack with no stage has one place. */
export function modulePlaces(model: StageModel): readonly DropPlace[] {
  const gaps = [...model.columns.map((column) => column.index), model.columns.length].map((insertIndex) =>
    dropPlace({ kind: 'bay_gap', insertIndex }),
  )
  const slots = model.columns.map((column) =>
    dropPlace({ kind: 'bay_slot', bayIndex: column.index, slotIndex: column.cards.length }),
  )
  return [...gaps, ...slots]
}

/** Something carried over one patch. `checks` is null while the server is
 *  being asked which places take it. `droppingAt` is the key of the place a
 *  drop is on its way to, until the server answers. */
export interface HeldThing {
  readonly forPatch: PatchbayPatch
  readonly carried: Carried
  readonly checks: ReadonlyMap<string, DockTargetCheck> | null
  readonly droppingAt: string | null
}

/** A drop the server has questions about. */
export interface AskedDrop {
  readonly forPatch: PatchbayPatch
  readonly carried: Carried
  readonly place: DropPlace
  readonly questions: readonly DockQuestion[]
  readonly rejected: DockRejected | null
  readonly busy: boolean
}

export interface StageDocking {
  /** Whether the server can be asked at all. */
  readonly available: boolean
  readonly held: HeldThing | null
  readonly asked: AskedDrop | null
  /** Why the last pick-up or drop did not go through. */
  readonly notice: string | null
  readonly pickUp: (carried: Carried, places: readonly DropPlace[]) => void
  /** Drops what is carried, or answers the questions of the open drop. */
  readonly drop: (carried: Carried, place: DropPlace, answers: readonly DockAnswer[]) => void
  readonly putDown: () => void
}

export interface StageDockingArgs {
  /** The patch on the rack as the reader has it. */
  readonly patch: PatchbayPatch | null
  readonly dock: PatchbayTransport['dock']
  readonly dockTargets: PatchbayTransport['dockTargets']
  /** The document after a drop, with what was dropped where and the module
   *  the server points at. */
  readonly onDocked:
    | ((patch: PatchbayPatch, carried: Carried, place: DropPlace, focusModule: string | null) => void)
    | undefined
}

export function useStageDocking(args: StageDockingArgs): StageDocking {
  const { patch, dock, dockTargets, onDocked } = args
  const [heldThing, setHeld] = useState<HeldThing | null>(null)
  const [askedDrop, setAsked] = useState<AskedDrop | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const requestRef = useRef<AbortController | null>(null)
  // What is carried belongs to one patch. When the patch changes, and when
  // the stages leave the screen, it is put down and the answer on its way is
  // not taken: the same patch coming back does not bring it back.
  useEffect(
    () => () => {
      requestRef.current?.abort()
      setHeld(null)
      setAsked(null)
    },
    [patch],
  )
  const latestPatchRef = useRef(patch)
  latestPatchRef.current = patch

  const newRequest = (): AbortSignal => {
    requestRef.current?.abort()
    const controller = new AbortController()
    requestRef.current = controller
    return controller.signal
  }

  const putDown = () => {
    requestRef.current?.abort()
    setHeld(null)
    setAsked(null)
  }

  const pickUp = (carried: Carried, places: readonly DropPlace[]) => {
    if (dockTargets === undefined || patch === null) return
    const signal = newRequest()
    setHeld({ forPatch: patch, carried, checks: null, droppingAt: null })
    setAsked(null)
    setNotice(null)
    void dockTargets(
      { id: patch.id, toml: renderPatchToml(patch) },
      dockSubjectOf(carried),
      places.map((place) => place.target),
      signal,
    ).then((res) => {
      if (signal.aborted || latestPatchRef.current !== patch) return
      if (!res.ok) {
        setHeld(null)
        setNotice(`놓을 수 있는 자리를 읽지 못했습니다: ${res.error.message}`)
        return
      }
      switch (res.value.kind) {
        case 'invalid_draft':
          setHeld(null)
          setNotice(`지금 초안은 패치로 읽히지 않아 놓을 수 없습니다: ${res.value.reason}`)
          return
        case 'checked': {
          const checks = res.value.checks
          if (checks.length !== places.length) {
            setHeld(null)
            setNotice('서버가 자리 수와 다른 답을 보냈습니다. 다시 시도해 주세요.')
            return
          }
          setHeld({
            forPatch: patch,
            carried,
            checks: new Map(places.map((place, i) => [place.key, checks[i]!])),
            droppingAt: null,
          })
          return
        }
      }
    })
  }

  const drop = (carried: Carried, place: DropPlace, answers: readonly DockAnswer[]) => {
    if (dock === undefined || onDocked === undefined || patch === null) return
    const signal = newRequest()
    // Until the server answers, no place takes another press.
    setHeld((prev) => (prev === null ? prev : { ...prev, droppingAt: place.key }))
    setAsked((prev) => (prev === null ? prev : { ...prev, busy: true }))
    setNotice(null)
    void dock(
      { id: patch.id, toml: renderPatchToml(patch) },
      dockSubjectOf(carried),
      place.target,
      answers,
      signal,
    ).then((res) => {
      if (signal.aborted || latestPatchRef.current !== patch) return
      if (!res.ok) {
        setHeld((prev) => (prev === null ? prev : { ...prev, droppingAt: null }))
        setAsked((prev) => (prev === null ? prev : { ...prev, busy: false }))
        setNotice(`놓지 못했습니다: ${res.error.message}`)
        return
      }
      const outcome = res.value
      switch (outcome.kind) {
        case 'docked':
          setHeld(null)
          setAsked(null)
          onDocked(outcome.patch, carried, place, outcome.focusModule)
          return
        case 'needs_answers':
          setAsked({
            forPatch: patch,
            carried,
            place,
            questions: outcome.questions,
            rejected: outcome.rejected,
            busy: false,
          })
          return
        case 'refused':
          setHeld(null)
          setAsked(null)
          setNotice(`여기에는 놓을 수 없습니다: ${outcome.detail}`)
          return
        case 'invalid_draft':
          setHeld(null)
          setAsked(null)
          setNotice(`놓은 뒤의 초안이 패치로 읽히지 않습니다: ${outcome.reason}`)
          return
      }
    })
  }

  return {
    available: dock !== undefined && dockTargets !== undefined && onDocked !== undefined && patch !== null,
    // Something carried over a patch that has changed since is no longer carried.
    held: heldThing !== null && heldThing.forPatch === patch ? heldThing : null,
    asked: askedDrop !== null && askedDrop.forPatch === patch ? askedDrop : null,
    notice,
    pickUp,
    drop,
    putDown,
  }
}
