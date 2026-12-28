/**
 * Putting another module in a card's seat on the Lanes stages.
 *
 * A template names role seats (`keeper:coordinator`, `group:workers`). 「바꾸기」
 * on a card asks the server to put a module the rack knows in every place
 * the patch names that card's module (`Query.patchbayReseat`): the cable
 * ends, and the gates and filters that call it by name. Whether the patch
 * still holds after the change is the server's answer. This file lists who
 * can be chosen and shows the answer.
 */

import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

/** A module the rack can put in a seat. */
export interface SeatOccupant {
  readonly address: string
  readonly label: string
  readonly kind: 'keeper' | 'group'
}

/** The seat being filled on one patch, and what the server said last. */
export interface OpenSeat {
  readonly forPatch: PatchbayPatch
  readonly seat: string
  readonly busy: boolean
  /** Why the last occupant was not seated. */
  readonly refusal: string | null
}

export interface StageReseat {
  /** Whether the server can be asked at all. */
  readonly available: boolean
  readonly open: OpenSeat | null
  readonly begin: (seat: string) => void
  readonly submit: (occupant: SeatOccupant) => void
  readonly cancel: () => void
}

export interface StageReseatArgs {
  /** The patch on the rack as the reader has it. */
  readonly patch: PatchbayPatch | null
  /** Whether the patch can be changed here now. */
  readonly enabled: boolean
  readonly reseat: PatchbayTransport['reseat']
  /** The document after the change, with the seat and who took it. */
  readonly onReseated: ((patch: PatchbayPatch, seat: string, occupant: SeatOccupant) => void) | undefined
}

export function useStageReseat(args: StageReseatArgs): StageReseat {
  const { patch, enabled, reseat, onReseated } = args
  const [openSeat, setOpen] = useState<OpenSeat | null>(null)
  const requestRef = useRef<AbortController | null>(null)
  // The form belongs to one patch while it can be changed. When either ends,
  // and when the stages leave the screen, the form is closed and the answer
  // on its way is not taken: the same patch coming back does not bring the
  // form back with it.
  useEffect(
    () => () => {
      requestRef.current?.abort()
      setOpen(null)
    },
    [patch, enabled],
  )
  const latestPatchRef = useRef(patch)
  latestPatchRef.current = patch
  // Closed from the render the patch changes in, before the effect has run.
  const open = openSeat !== null && openSeat.forPatch === patch ? openSeat : null

  const cancel = () => {
    requestRef.current?.abort()
    setOpen(null)
  }

  const begin = (seat: string) => {
    if (reseat === undefined || onReseated === undefined || patch === null) return
    requestRef.current?.abort()
    setOpen({ forPatch: patch, seat, busy: false, refusal: null })
  }

  const submit = (occupant: SeatOccupant) => {
    if (reseat === undefined || onReseated === undefined || patch === null || open === null || open.busy) return
    const seat = open.seat
    requestRef.current?.abort()
    const controller = new AbortController()
    requestRef.current = controller
    setOpen({ forPatch: patch, seat, busy: true, refusal: null })
    void reseat({ id: patch.id, toml: renderPatchToml(patch) }, seat, occupant.address, controller.signal).then((res) => {
      if (controller.signal.aborted || latestPatchRef.current !== patch) return
      if (!res.ok) {
        setOpen({ forPatch: patch, seat, busy: false, refusal: `서버에 묻지 못했습니다: ${res.error.message}` })
        return
      }
      const outcome = res.value
      switch (outcome.kind) {
        case 'viewed':
          setOpen(null)
          onReseated(outcome.patch, seat, occupant)
          return
        case 'validation_failure':
          setOpen({ forPatch: patch, seat, busy: false, refusal: outcome.reason })
          return
      }
    })
  }

  return {
    available: enabled && reseat !== undefined && onReseated !== undefined && patch !== null,
    open,
    begin,
    submit,
    cancel,
  }
}

const OCCUPANT_KIND_LABEL: Readonly<Record<SeatOccupant['kind'], string>> = {
  keeper: 'Keeper',
  group: '그룹',
}

/** The form under a card: who takes the card's seat. */
export function StageCardReseat(props: {
  readonly seat: string
  readonly seatTitle: string
  /** Who can be chosen: the rack's modules, less the one in the seat. */
  readonly occupants: readonly SeatOccupant[]
  readonly busy: boolean
  readonly refusal: string | null
  readonly onSubmit: (occupant: SeatOccupant) => void
  readonly onCancel: () => void
}) {
  const [chosenAddress, setChosen] = useState('')
  const chosen = props.occupants.find((occupant) => occupant.address === chosenAddress) ?? null
  const inputId = `pb-stage-reseat-select-${props.seat}`
  const handleSubmit = (event: SyntheticEvent) => {
    event.preventDefault()
    if (chosen !== null) props.onSubmit(chosen)
  }
  // Escape closes this form and nothing else on the rack.
  const handleKeyDown = (event: ReactKeyboardEvent<HTMLFormElement>) => {
    if (!isDismissEscape(event)) return
    event.stopPropagation()
    props.onCancel()
  }
  // The kinds in the order the rack lists them.
  const kinds = [...new Set(props.occupants.map((occupant) => occupant.kind))]
  return html`
    <form
      className="pb-stage-reseat"
      data-testid=${`pb-stage-reseat-${props.seat}`}
      onSubmit=${handleSubmit}
      onKeyDown=${handleKeyDown}
    >
      <label className="pb-stage-reseat-label" htmlFor=${inputId}>${props.seatTitle} 자리에 앉힐 모듈</label>
      <select
        id=${inputId}
        className="pb-select"
        data-testid=${`pb-stage-reseat-select-${props.seat}`}
        value=${chosenAddress}
        disabled=${props.busy}
        onChange=${(e: SyntheticEvent<HTMLSelectElement>) => setChosen(e.currentTarget.value)}
      >
        <option value="">고르세요</option>
        ${kinds.map((kind) => html`
          <optgroup key=${kind} label=${OCCUPANT_KIND_LABEL[kind]}>
            ${props.occupants
              .filter((occupant) => occupant.kind === kind)
              .map((occupant) => html`<option key=${occupant.address} value=${occupant.address}>${occupant.label}</option>`)}
          </optgroup>
        `)}
      </select>
      <button
        type="submit"
        className="pb-stage-link"
        data-testid=${`pb-stage-reseat-submit-${props.seat}`}
        disabled=${props.busy || chosen === null}
        aria-busy=${props.busy}
      >
        ${props.busy ? '바꾸는 중…' : '배치하기'}
      </button>
      <button
        type="button"
        className="pb-stage-link"
        data-testid=${`pb-stage-reseat-cancel-${props.seat}`}
        onClick=${props.onCancel}
      >
        취소
      </button>
      ${props.refusal !== null && html`
        <p className="pb-stage-reseat-refusal" role="alert" data-testid=${`pb-stage-reseat-refusal-${props.seat}`}>
          배치하지 못했습니다: ${props.refusal}
        </p>
      `}
    </form>
  `
}
