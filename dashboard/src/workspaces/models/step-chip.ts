/** One step of a list: the model, its accounts, and what they can do now. */

import { useState, type DragEvent, type KeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { dragged, dragProps, isPastMiddle, landing, letGo, pointed } from './dragging'
import { serviceNamed, type ChainRef, type ModelCall, type ModelService, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { refusalWords } from './refusal-words'
import type { Refusal } from './refusals'
import { isRetry, stepState, toneOf } from './standing-words'
import { modelManner, say } from './words'

function AccountDots({ step }: { readonly step: ModelStep }) {
  if (step.refusal || step.calls.length === 0) return null
  return html`
    <span className="mdl-dots" aria-hidden="true">
      ${step.calls.map((call) => html`<span key=${call.account} className="mdl-dot" data-tone=${toneOf(call.enabled, call.standing)} />`)}
    </span>
  `
}

/** Who a ready step is called through: the service, and the accounts when the step names its own. */
function serviceLine(service: ModelService | undefined, step: ModelStep): string {
  const label = service?.label ?? step.service
  if (!step.ownAccounts) return label
  const names = step.ownAccounts.map((name) => service?.accounts.find((account) => account.name === name)?.label ?? name)
  return `${label} · ${names.join(', ')}`
}

/** Where a step stands in its list. A step that stands alone has no place to move to. */
export interface StepPlace {
  readonly chain: ChainRef
  readonly index: number
  /** The keys of all the steps in the list. */
  readonly keys: readonly string[]
  readonly onMove: (from: number, to: number) => void
}

export interface StepChipProps {
  readonly step: ModelStep
  readonly place: StepPlace | null
  /** The call that answers now, when it is one of this step. */
  readonly answering: ModelCall | null
  readonly refusals: readonly Refusal[]
  readonly isOpen: boolean
  readonly onOpen: () => void
  readonly register: (element: HTMLElement | null) => void
}

/** Where the step that is held stands in the same list now, or -1. */
const heldIn = (held: ReturnType<typeof dragged.peek>, place: StepPlace | null): number =>
  held?.kind === 'step' && place !== null && held.chain.kind === place.chain.kind && held.chain.name === place.chain.name
    ? place.keys.indexOf(held.key)
    : -1

/** Which way the list runs at this width: chips stand side by side, and in a narrow list, which is a grid, under each other. */
function sideOf(event: DragEvent<HTMLElement>): 'before' | 'after' {
  const list = event.currentTarget.closest('ol')
  const runs = list && getComputedStyle(list).display === 'grid' ? 'down' : 'across'
  return isPastMiddle(event, runs) ? 'after' : 'before'
}

function moveProps(place: StepPlace, held: ReturnType<typeof dragged.peek>, onDrop: (side: 'before' | 'after' | null) => void) {
  const from = heldIn(held, place)
  const takes = from !== -1 && from !== place.index
  return {
    'aria-keyshortcuts': 'Alt+ArrowLeft Alt+ArrowRight',
    onKeyDown: (event: KeyboardEvent) => {
      const by = event.key === 'ArrowLeft' ? -1 : event.key === 'ArrowRight' ? 1 : 0
      if (by === 0 || !event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
      event.preventDefault()
      const to = place.index + by
      if (to >= 0 && to < place.keys.length) place.onMove(place.index, to)
    },
    onDragOver: (event: DragEvent<HTMLElement>) => {
      if (!takes) return
      event.preventDefault()
      event.dataTransfer.dropEffect = 'move'
      onDrop(sideOf(event))
    },
    onDragLeave: () => onDrop(null),
    onDrop: (event: DragEvent<HTMLElement>) => {
      onDrop(null)
      if (!takes) return
      event.preventDefault()
      letGo()
      const to = landing(from, place.index, sideOf(event) === 'after')
      if (to !== from) place.onMove(from, to)
    },
  }
}

export function StepChip({ step, place, answering, refusals, isOpen, onOpen, register }: StepChipProps) {
  const { shown, now, editable } = useModels()
  const [drop, setDrop] = useState<'before' | 'after' | null>(null)
  const held = dragged.value
  const from = heldIn(held, place)
  const state = stepState(shown, step, now)
  const isAgain = isRetry(answering)
  const answers = answering !== null && !isAgain
  const line = answers
    ? say('지금 답합니다', 'Answering now')
    : isAgain
      ? say('지난번에 답하지 못했지만 다시 불러 봅니다', 'No answer last time, tried again')
      : state.words ? resolveCopy(state.words) : serviceLine(serviceNamed(shown, step.service), step)
  const manner = modelManner(step)
  const says = refusals.map((refusal) => resolveCopy(refusalWords(refusal, shown)))
  const content = html`
    ${place && html`<span className="mdl-step-no tnum">${place.index + 1}</span>`}
    <span className="mdl-step-model">
      <span className="mdl-step-name">${step.model}</span>
      ${manner && html`<span className="mdl-step-manner">${resolveCopy(manner)}</span>`}
    </span>
    <span className="mdl-step-line">
      ${says.length > 0 ? says.join(' ') : html`<${AccountDots} step=${step} /><span>${line}</span>`}
    </span>
  `
  const look = {
    'data-tone': says.length > 0 ? 'refused' : answers ? 'now' : state.tone,
    'data-misfit': step.refusal ? 'true' : undefined,
    'data-testid': 'models-step',
    onPointerEnter: () => { pointed.value = step.service },
    onPointerLeave: () => { pointed.value = null },
  }
  if (!editable) return html`<div className="mdl-step" ...${look}>${content}</div>`
  return html`
    <button
      ref=${register}
      type="button"
      className="mdl-step"
      ...${look}
      ...${place && dragProps({ kind: 'step', chain: place.chain, key: place.keys[place.index] ?? '' }, step.model)}
      ...${place && moveProps(place, held, setDrop)}
      data-held=${from !== -1 && from === place?.index ? 'true' : undefined}
      data-drop=${from !== -1 && drop ? drop : undefined}
      aria-expanded=${isOpen ? 'true' : 'false'}
      title=${place && place.keys.length > 1
        ? say('눌러서 바꿉니다. 끌거나 Alt+←/→ 로 옮깁니다.', 'Press to change it. Drag it, or use Alt+←/→, to move it.')
        : say('눌러서 바꿉니다.', 'Press to change it.')}
      onClick=${onOpen}
    >${content}</button>
  `
}
