/** How much a model reads at once: the window of one order, or the limit that holds for all of them. */

import { ChevronDown } from 'lucide-react'
import { useEffect, useId, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { PopoverMenu, type PopoverMenuControls } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { isSubmitEnter } from '../../lib/keyboard'
import { offerOf, type ModelOrder, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { setContextCap, setOrderWindow } from './order-edits'
import { FormNote } from './save-note'
import { SaveButton, useSaving, type Save } from './saving'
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
  readonly onPick: (tokens: number | null, save: Save, close: () => void) => void
}

function Sizes({ value, openLabel, sizes, note, onPick, close }: WindowChoiceProps & PopoverMenuControls) {
  const { canChange } = useModels()
  const saving = useSaving()
  const [picked, setPicked] = useState(value)
  const [text, setText] = useState('')
  const inputId = useId()
  const input = useRef<HTMLInputElement>(null)
  // The popover has taken the focus itself by now. On a touch screen the field would raise the keyboard over the sizes.
  useEffect(() => {
    if (matchMedia('(pointer: fine)').matches) input.current?.focus({ preventScroll: true })
  }, [])
  const typed = readTokens(text)
  const listed = [...new Set([...sizes, value, picked])].flatMap((size) => size ?? []).sort((a, b) => a - b)
  const pick = (tokens: number | null) => {
    if (!canChange) return
    setPicked(tokens)
    if (tokens === value) close()
    else onPick(tokens, saving.save, close)
  }
  return html`
    <p className="mdl-hint">${say('컨텍스트는 모델이 한 번에 읽는 양입니다.', 'The context is how much a model reads at once.')}</p>
    <div className="mdl-toggles">
      <button type="button" className="mdl-toggle" aria-pressed=${picked === null ? 'true' : 'false'} aria-disabled=${!canChange} onClick=${() => pick(null)}>${openLabel}</button>
      ${listed.map((size) => html`
        <button
          key=${size} type="button" className="mdl-toggle tnum"
          aria-pressed=${size === picked ? 'true' : 'false'} aria-disabled=${!canChange} onClick=${() => pick(size)}
        >
          ${tokenWords(size)}
        </button>
      `)}
    </div>
    <div className="mdl-pop-row">
      <label htmlFor=${inputId}>${say('직접 적기', 'Another size')}</label>
      <input
        ref=${input} id=${inputId} className="ap-input mdl-tokens" type="text" autoComplete="off" placeholder="200k" value=${text} readOnly=${saving.isOut}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => setText(event.currentTarget.value)}
        onKeyDown=${(event: KeyboardEvent) => {
          if (!isSubmitEnter(event)) return
          event.preventDefault()
          if (typed !== null) pick(typed)
        }}
      />
      <${SaveButton} saving=${saving} label=${say('정하기', 'Set')} canSave=${typed !== null} isSmall=${true} onPress=${() => pick(typed)} />
    </div>
    ${note && html`<p className="mdl-hint">${note}</p>`}
    <${FormNote} saving=${saving} />
  `
}

function WindowChoice(props: WindowChoiceProps) {
  return html`
    <${PopoverMenu}
      role="dialog" align="right" fitViewport=${true} ariaLabel=${props.label}
      triggerLabel=${props.trigger} triggerIcon=${html`<${ChevronDown} className="mdl-step-opens" size=${14} aria-hidden="true" />`}
      triggerClassName="mdl-quiet tnum" popoverClassName="mdl-pop"
    >${({ close }: PopoverMenuControls) => html`<${Sizes} ...${props} close=${close} />`}<//>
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

const asOthers = ({ contextCap }: ModelSettings): string => typeof contextCap === 'number'
  ? say(`기본 상한 따르기 · ${tokenWords(contextCap)}`, `The default limit · ${tokenWords(contextCap)}`)
  : say('받을 수 있는 만큼', 'As much as they take')

export function OrderWindow({ order }: { readonly order: ModelOrder }) {
  const { shown, mayChange } = useModels()
  // Nobody answers an order without a window, and the card says that.
  if (typeof order.window !== 'number') return null
  const trigger = say(`컨텍스트 ${tokenWords(order.window)}`, `Context ${tokenWords(order.window)}`)
  if (!mayChange) return html`<span className="mdl-quiet tnum">${trigger}</span>`
  const most = mostTaken(shown, order)
  const narrow = narrowest(shown, order)
  return html`
    <${WindowChoice}
      label=${say(`「${order.name}」 순서의 컨텍스트`, `Context of “${order.name}”`)}
      trigger=${trigger}
      value=${order.contextLimit ?? null}
      openLabel=${asOthers(shown)}
      sizes=${most === null ? [] : [most]}
      note=${narrow && say(
        `${narrow.index + 1}번 ${narrow.model} 모델이 ${tokenWords(narrow.window)} 토큰까지만 받아서 순서 전체가 거기에 맞춥니다.`,
        `Number ${narrow.index + 1}, ${narrow.model}, takes only ${tokenWords(narrow.window)} tokens, so the whole order keeps to that.`,
      )}
      onPick=${(tokens: number | null, save: Save, close: () => void) => save(setOrderWindow(order.name, tokens), close)}
    />
  `
}

/** The windows of the models the orders call: the sizes at which a limit starts to matter. */
function sizesInUse(settings: ModelSettings): readonly number[] {
  return settings.orders.flatMap((order) => order.steps.flatMap((step) => offerOf(settings, step.service, step.model)?.window ?? []))
}

export function ContextCap() {
  const { shown, mayChange } = useModels()
  const cap = shown.contextCap ?? null
  const trigger = cap === null
    ? say('기본 컨텍스트 상한 없음', 'No default context limit')
    : say(`기본 컨텍스트 상한 ${tokenWords(cap)}`, `Default context limit ${tokenWords(cap)}`)
  if (!mayChange) return html`<span className="mdl-quiet tnum">${trigger}</span>`
  return html`
    <${WindowChoice}
      label=${trigger}
      trigger=${trigger}
      value=${cap}
      openLabel=${say('상한 없음', 'No limit')}
      sizes=${sizesInUse(shown)}
      note=${say('따로 정하지 않은 순서와 내부 작업에 적용합니다.', 'It holds for internal jobs and for every order with no limit of its own.')}
      onPick=${(tokens: number | null, save: Save, close: () => void) => save(setContextCap(tokens), close)}
    />
  `
}
