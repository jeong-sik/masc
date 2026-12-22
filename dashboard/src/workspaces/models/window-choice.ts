/** How much a model reads at once: the window of one order, or the limit that holds for all of them. */

import { useId, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { PopoverMenu, type PopoverMenuControls } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { isSubmitEnter } from '../../lib/keyboard'
import { offerOf, type ModelOrder, type ModelSettings } from './model-types'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import { setContextCap, setOrderWindow } from './settings-edits'
import { readTokens, say, tokenWords } from './words'

interface WindowChoiceProps {
  readonly label: string
  readonly trigger: string
  /** The limit that is set, `null` when it is left open. */
  readonly value: number | null
  /** What leaving it open means. */
  readonly openLabel: string
  readonly sizes: readonly number[]
  readonly note: string | null
  readonly onPick: (tokens: number | null) => void
}

function WindowChoice({ label, trigger, value, openLabel, sizes, note, onPick }: WindowChoiceProps) {
  const [text, setText] = useState('')
  const inputId = useId()
  const typed = readTokens(text)
  const listed = value === null || sizes.includes(value) ? sizes : [...sizes, value].sort((a, b) => a - b)
  return html`
    <${PopoverMenu}
      role="dialog" align="right" fitViewport=${true} ariaLabel=${label}
      triggerLabel=${trigger} triggerClassName="mdl-quiet tnum" popoverClassName="mdl-pop"
      onOpenChange=${() => setText('')}
    >${({ close }: PopoverMenuControls) => {
      const pick = (tokens: number | null) => {
        close()
        if (tokens !== value) onPick(tokens)
      }
      return html`
        <p className="mdl-hint">${say('컨텍스트는 모델이 한 번에 읽는 양입니다.', 'The context is how much a model reads at once.')}</p>
        <div className="mdl-toggles">
          <button type="button" className="mdl-toggle" aria-pressed=${value === null ? 'true' : 'false'} onClick=${() => pick(null)}>${openLabel}</button>
          ${listed.map((size) => html`
            <button key=${size} type="button" className="mdl-toggle tnum" aria-pressed=${size === value ? 'true' : 'false'} onClick=${() => pick(size)}>
              ${tokenWords(size)}
            </button>
          `)}
        </div>
        <div className="mdl-pop-row">
          <label htmlFor=${inputId}>${say('직접 적기', 'Another size')}</label>
          <input
            id=${inputId} className="ap-input mdl-tokens" type="text" autoComplete="off" placeholder="200k" value=${text}
            onChange=${(event: SyntheticEvent<HTMLInputElement>) => setText(event.currentTarget.value)}
            onKeyDown=${(event: KeyboardEvent) => {
              if (!isSubmitEnter(event) || typed === null) return
              event.preventDefault()
              pick(typed)
            }}
          />
          <button type="button" className="btn-ghost btn-sm" disabled=${typed === null} onClick=${() => pick(typed)}>${say('정하기', 'Set')}</button>
        </div>
        ${note && html`<p className="mdl-hint">${note}</p>`}
      `
    }}<//>
  `
}

/** The step that keeps the window of an order smaller than its limit, if one does. */
function narrowest(settings: ModelSettings, order: ModelOrder): { readonly index: number; readonly model: string; readonly window: number } | null {
  const limit = order.contextLimit ?? settings.contextCap
  const { window } = order
  if (typeof window !== 'number' || (typeof limit === 'number' && window >= limit)) return null
  const index = order.steps.findIndex((step) => step.window === window)
  const step = order.steps[index]
  return step ? { index, model: step.model, window } : null
}

/** The most every step of the order takes, or `null` when a service does not say. */
function mostTaken(settings: ModelSettings, order: ModelOrder): number | null {
  const windows = order.steps.map((step) => offerOf(settings, step.service, step.model)?.window)
  return windows.every((window) => typeof window === 'number') && windows.length > 0 ? Math.min(...windows) : null
}

export function OrderWindow({ order }: { readonly order: ModelOrder }) {
  const { shown, editable } = useModels()
  // Nobody answers an order without a window, and the card says that.
  if (typeof order.window !== 'number') return null
  const trigger = say(`컨텍스트 ${tokenWords(order.window)}`, `Context ${tokenWords(order.window)}`)
  if (!editable) return html`<span className="mdl-quiet tnum">${trigger}</span>`
  const most = mostTaken(shown, order)
  const narrow = narrowest(shown, order)
  const cap = shown.contextCap
  return html`
    <${WindowChoice}
      label=${say(`「${order.name}」 순서의 컨텍스트`, `Context of “${order.name}”`)}
      trigger=${trigger}
      value=${order.contextLimit ?? null}
      openLabel=${typeof cap === 'number'
        ? say(`전체 상한 따르기 · ${tokenWords(cap)}`, `Same as all orders · ${tokenWords(cap)}`)
        : say('받을 수 있는 만큼', 'As much as they take')}
      sizes=${most === null ? [] : [most]}
      note=${narrow && say(
        `${narrow.index + 1}번 ${narrow.model} 모델이 ${tokenWords(narrow.window)} 토큰까지만 받아서 순서 전체가 거기에 맞춥니다.`,
        `Number ${narrow.index + 1}, ${narrow.model}, takes only ${tokenWords(narrow.window)} tokens, so the whole order keeps to that.`,
      )}
      onPick=${(tokens: number | null) => { void modelsLine.add(setOrderWindow(order.name, tokens)) }}
    />
  `
}

/** The windows of the models the orders call: the sizes at which a limit starts to matter. */
function sizesInUse(settings: ModelSettings): readonly number[] {
  const windows = settings.orders.flatMap((order) => order.steps.flatMap((step) => offerOf(settings, step.service, step.model)?.window ?? []))
  return [...new Set(windows)].sort((a, b) => a - b)
}

export function ContextCap() {
  const { shown, editable } = useModels()
  const cap = shown.contextCap ?? null
  const trigger = cap === null
    ? say('컨텍스트 상한 없음', 'No context limit')
    : say(`컨텍스트 상한 ${tokenWords(cap)}`, `Context limit ${tokenWords(cap)}`)
  if (!editable) return html`<span className="mdl-quiet tnum">${trigger}</span>`
  return html`
    <${WindowChoice}
      label=${say('모든 순서의 컨텍스트 상한', 'Context limit for all orders')}
      trigger=${trigger}
      value=${cap}
      openLabel=${say('상한 없음', 'No limit')}
      sizes=${sizesInUse(shown)}
      note=${say('따로 정하지 않은 순서에 모두 적용합니다.', 'It holds for every order with no limit of its own.')}
      onPick=${(tokens: number | null) => { void modelsLine.add(setContextCap(tokens)) }}
    />
  `
}
