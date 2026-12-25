/** One step of a list: the model, its accounts, and what they can do now. */

import { useState, type DragEvent, type KeyboardEvent } from 'react'
import { ChevronDown } from 'lucide-react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { dragged, dragProps, isPastMiddle, landing, letGo, moveByKeys, pointed } from './dragging'
import { serviceNamed, type ChainRef, type ModelCall, type ModelService, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { outlookOf, stepState, toneOf, UNKNOWN } from './standing-words'
import { modelManner, say } from './words'

/** A dot for each account. Where only some of them can answer, the line beside the dots does not tell, so they say it themselves. */
function AccountDots({ step }: { readonly step: ModelStep }) {
  if (step.refusal || step.calls.length === 0) return null
  const tones = step.calls.map((call) => toneOf(call.enabled, call.standing))
  const ready = tones.filter((tone) => tone === 'ok').length
  const words = say(`계정 ${tones.length}개 가운데 ${ready}개가 지금 답할 수 있습니다.`, `${ready} of its ${tones.length} accounts can answer now.`)
  return html`
    <span className="mdl-dots" aria-hidden="true" title=${ready > 0 && tones.length > 1 ? words : undefined}>
      ${step.calls.map(({ account }, index) => html`<span key=${account} className="mdl-dot" data-tone=${tones[index]} />`)}
    </span>
    ${ready > 0 && ready < tones.length && html`<span className="sr-only">${words}</span>`}
  `
}

/** Who a ready step is called through: the service, and the accounts the step names. Several are counted where the step opens and lists them. */
function serviceLine(service: ModelService | undefined, step: ModelStep, opens: boolean): string {
  const label = service?.label ?? step.service
  if (!step.ownAccounts) return label
  const count = step.ownAccounts.length
  if (opens && count > 1) return `${label} · ${say(`계정 ${count}개`, `${count} accounts`)}`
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

function moveProps(place: StepPlace, held: ReturnType<typeof dragged.peek>, canChange: boolean, onDrop: (side: 'before' | 'after' | null) => void) {
  const from = heldIn(held, place)
  const takes = canChange && from !== -1 && from !== place.index
  return {
    'aria-keyshortcuts': 'Alt+ArrowLeft Alt+ArrowRight',
    onKeyDown: (event: KeyboardEvent) => moveByKeys(event, 'across', place.index, place.keys.length, place.onMove),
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

export function StepChip({ step, place, answering, isOpen, onOpen, register }: StepChipProps) {
  const { shown, now, mayChange, canChange } = useModels()
  const [drop, setDrop] = useState<'before' | 'after' | null>(null)
  const held = dragged.value
  const from = heldIn(held, place)
  const state = stepState(shown, step, now)
  const outlook = answering && outlookOf(answering)
  const line = (): string => {
    switch (outlook) {
      case 'answers':
        return `${serviceLine(serviceNamed(shown, step.service), step, mayChange)} · ${say('지금 부릅니다', 'Called now')}`
      case 'retried':
        return say('지난번에 답하지 못했지만 다시 불러 봅니다', 'No answer last time, tried again')
      case 'unknown':
        return resolveCopy(UNKNOWN)
      case null:
        return state.words ? resolveCopy(state.words) : serviceLine(serviceNamed(shown, step.service), step, mayChange)
    }
  }
  const manner = modelManner(step)
  const content = html`
    ${place && html`<span className="mdl-step-no tnum">${place.index + 1}</span>`}
    <span className="mdl-step-model">
      <span className="mdl-step-name">${step.model}</span>
      ${manner && html`<span className="mdl-step-manner">${resolveCopy(manner)}</span>`}
      ${mayChange && html`<${ChevronDown} className="mdl-step-opens" size=${14} aria-hidden="true" />`}
    </span>
    <span className="mdl-step-line"><${AccountDots} step=${step} /><span>${line()}</span></span>
  `
  const look = {
    'data-tone': outlook === 'answers' ? 'now' : state.tone,
    'data-misfit': step.refusal ? 'true' : undefined,
    'data-testid': 'models-step',
    onPointerEnter: () => { pointed.value = step.service },
    onPointerLeave: () => { pointed.value = null },
  }
  if (!mayChange) return html`<div className="mdl-step" tabIndex=${step.refusal ? -1 : undefined} ...${look}>${content}</div>`
  return html`
    <button
      ref=${register}
      type="button"
      className="mdl-step"
      ...${look}
      ...${place && dragProps({ kind: 'step', chain: place.chain, key: place.keys[place.index] ?? '' }, step.model, canChange)}
      ...${place && moveProps(place, held, canChange, setDrop)}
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
