/** The pieces more than one step of the trigger wizard draws. */

import { useEffect, useEffectEvent, type KeyboardEvent as ReactKeyboardEvent, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import type { TriggerDirection } from './patchbay-wizard-draft'

/** The browser can keep a page it left. `forget` empties what must not be found in it. */
export function useForgetOnPageHide(forget: () => void): void {
  const onHide = useEffectEvent(forget)
  useEffect(() => {
    const listener = () => onHide()
    window.addEventListener('pagehide', listener)
    return () => window.removeEventListener('pagehide', listener)
  }, [])
}

const STEP_NAMES = ['신호 선택', '대상 설정', '결과 확인'] as const

export function WizardSteps(props: { readonly current: 1 | 2 | 3 }) {
  return html`
    <ol className="pb-wiz-steps" aria-label="빠른 연결 단계">
      ${STEP_NAMES.map((name, i) => {
        const step = i + 1
        const state = step === props.current ? 'current' : step < props.current ? 'done' : 'todo'
        return html`
          <li key=${name} data-state=${state} aria-current=${state === 'current' ? 'step' : undefined}>
            <span className="pb-wiz-step-num">${step}</span>
            <span>${name}</span>
          </li>
        `
      })}
    </ol>
  `
}

interface ChipProps {
  readonly active: boolean
  readonly tabbable?: boolean
  readonly disabled: boolean
  readonly onPick: () => void
  readonly testId?: string
  readonly children?: ReactNode
}

const RADIO_SELECTOR = '[role="radio"]:not(:disabled)'

/** Move focus and selection across a radio group's enabled buttons (WAI-ARIA APG radiogroup). */
export function handleRadioGroupKeyDown(event: ReactKeyboardEvent<HTMLElement>): void {
  if (!isUnmodifiedKeyDown(event)) return
  if (!(event.currentTarget instanceof HTMLElement) || !(event.target instanceof HTMLElement)) return
  if (!event.target.matches(RADIO_SELECTOR)) return
  const radios = Array.from(event.currentTarget.querySelectorAll<HTMLElement>(RADIO_SELECTOR))
  const idx = radios.indexOf(event.target)
  if (idx < 0 || radios.length === 0) return
  let next: number | null = null
  if (event.key === 'ArrowRight' || event.key === 'ArrowDown') next = (idx + 1) % radios.length
  else if (event.key === 'ArrowLeft' || event.key === 'ArrowUp') next = (idx - 1 + radios.length) % radios.length
  else if (event.key === 'Home') next = 0
  else if (event.key === 'End') next = radios.length - 1
  if (next === null) return
  event.preventDefault()
  const target = radios[next]
  if (!target) return
  target.focus()
  if (next !== idx || target.getAttribute('aria-checked') !== 'true') target.click()
}

/** One of several answers of a radio group. */
export function RadioChip(props: ChipProps) {
  return html`
    <button
      type="button"
      role="radio"
      aria-checked=${props.active}
      tabIndex=${(props.tabbable ?? props.active) ? 0 : -1}
      className="pb-wh-tab"
      data-active=${props.active ? 'true' : 'false'}
      data-testid=${props.testId}
      disabled=${props.disabled}
      onClick=${props.onPick}
    >${props.children}</button>
  `
}

/** One of a row of pressed or unpressed buttons. */
export function ToggleChip(props: ChipProps & { readonly className: 'pb-wh-tab' | 'pb-wiz-chip' }) {
  return html`
    <button
      type="button"
      aria-pressed=${props.active}
      className=${props.className}
      data-active=${props.active ? 'true' : 'false'}
      data-testid=${props.testId}
      disabled=${props.disabled}
      onClick=${props.onPick}
    >${props.children}</button>
  `
}

const WIRE_CURVE = 'M 8 18 C 54 18, 66 18, 132 18'

/** The cable between the trigger and its target, as a picture. */
export function WizardWireStage(props: {
  readonly direction: TriggerDirection
  /** Titles and ports in the order the signal runs. */
  readonly from: { readonly title: string; readonly port: string }
  readonly to: { readonly title: string; readonly port: string }
  readonly jacks: { readonly fromJack: string; readonly toJack: string }
  readonly patchLabel: string | null
  readonly testId?: string
}) {
  const color = props.direction === 'outbound' ? 'var(--pb-orange)' : 'var(--pb-green)'
  const node = (end: { readonly title: string; readonly port: string }) => html`
    <div className="pb-wiz-wire-node">
      <strong>${end.title}</strong>
      <code className="mono">${end.port}</code>
    </div>
  `
  return html`
    <div className="pb-wiz-route-preview" data-direction=${props.direction} data-testid=${props.testId}>
      <div className="pb-wiz-wire-stage">
        ${node(props.from)}
        <svg
          className="pb-wiz-wire-svg"
          viewBox="0 0 140 36"
          aria-hidden="true"
          style=${{ ['--wiz-wire-color' as string]: color }}
        >
          <path className="pb-wiz-wire-shadow" d=${WIRE_CURVE} />
          <path className="pb-wiz-wire-glow" d=${WIRE_CURVE} />
          <path className="pb-wiz-wire-core" d=${WIRE_CURVE} />
          <path className="pb-wiz-wire-sheen" d=${WIRE_CURVE} />
          <path className="pb-wiz-wire-flow" d=${WIRE_CURVE} pathLength="100" />
          <circle className="pb-wiz-wire-plug-ring" cx="8" cy="18" r="5.5" />
          <circle className="pb-wiz-wire-plug" cx="8" cy="18" r="3.2" />
          <circle className="pb-wiz-wire-plug-ring" cx="132" cy="18" r="5.5" />
          <circle className="pb-wiz-wire-plug" cx="132" cy="18" r="3.2" />
          <polygon className="pb-wiz-wire-chevron" points="65,13 77,18 65,23 68,18" />
        </svg>
        ${node(props.to)}
      </div>
      <div className="pb-wiz-wire-meta">
        ${props.patchLabel !== null && html`<span>${props.patchLabel}</span>`}
        <details><summary>배선 주소</summary>
          <code>${props.jacks.fromJack} → ${props.jacks.toJack}</code>
        </details>
      </div>
    </div>
  `
}
