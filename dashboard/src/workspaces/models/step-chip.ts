/** One step of a list: the model, and what it does now. How each account of its service stands is said once, among the accounts. */

import { useState, type DragEvent, type KeyboardEvent } from 'react'
import { ChevronDown } from 'lucide-react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { dragged, dragProps, isPastMiddle, landing, letGo, moveByKeys, pointed } from './dragging'
import { serviceNamed, type ChainRef, type ModelCall, type ModelService, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { hasWords, sought, stepTexts } from './sought'
import { accountSpokenOf, outlookOf, stepState, UNKNOWN } from './standing-words'
import { modelManner, say } from './words'

const labelIn = (service: ModelService | undefined, name: string): string => service?.accounts.find((account) => account.name === name)?.label ?? name

/** The accounts a step names, `null` when it goes by those of its service. Several are counted where the step opens and lists them. */
function ownWords(service: ModelService | undefined, { ownAccounts }: ModelStep, opens: boolean): string | null {
  if (!ownAccounts) return null
  const count = ownAccounts.length
  if (opens && count > 1) return say(`계정 ${count}개`, `${count} accounts`)
  return ownAccounts.map((name) => labelIn(service, name)).join(', ')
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
  const looks = sought.value
  const from = heldIn(held, place)
  const state = stepState(shown, step, now)
  const outlook = answering && outlookOf(answering)
  const service = serviceNamed(shown, step.service)
  const own = ownWords(service, step, mayChange)
  const through = [service?.label ?? step.service, ...(own === null ? [] : [own])].join(' · ')
  // How the accounts of the service stand is told beside it. That a step waits for one of its own is told only here.
  const waitsFor = step.ownAccounts ? accountSpokenOf(step) : null
  const line = (): string => {
    switch (outlook) {
      case 'answers':
        return `${through} · ${say('지금 호출합니다', 'Called now')}`
      case 'retried':
        return say('지난번에 응답하지 못했지만 다시 시도합니다', 'No answer last time, tried again')
      case 'unknown':
        return resolveCopy(UNKNOWN)
      case null:
        return state.words ? [...(waitsFor === null ? [] : [labelIn(service, waitsFor)]), resolveCopy(state.words)].join(' · ') : through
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
    <span className="mdl-step-line"><span className="mdl-dot" data-tone=${state.tone} aria-hidden="true" /><span>${line()}</span></span>
  `
  const look = {
    'data-tone': outlook === 'answers' ? 'now' : state.tone,
    'data-misfit': step.refusal ? 'true' : undefined,
    'data-found': looks !== null && hasWords(looks, stepTexts(shown, step)) ? 'true' : undefined,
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
