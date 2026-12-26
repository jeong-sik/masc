/** Makes an order: press the models in the order they are called, and save. The name is filled in from the first one. */

import { useId, useState, type SyntheticEvent } from 'react'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { landed } from './dragging'
import type { Edit } from './edit'
import { useOpener } from './inline-field'
import { orderNamed, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { newOrder, newOrderFor } from './order-edits'
import { useAreHeld, type Save } from './saving'
import type { StepDraft } from './step-draft'
import { StepEditor } from './step-editor'
import { useInSight } from './use-in-sight'
import { releasedWords } from './who-uses-edits'
import { counted, readTokens, say, tokenWords } from './words'

/** What the first order there is is called, here as in the terminal. */
const FIRST_NAME = 'main'

/** A name no order has: the model's own, or that with a number. To the server, names that differ only in case are the same. */
function freeName(settings: ModelSettings, model: string): string {
  const taken = new Set(settings.orders.map((order) => order.name.toLowerCase()))
  const name = settings.orders.length === 0 ? FIRST_NAME : model.split('/').at(-1) ?? model
  const isFree = (entry: string) => !taken.has(entry.toLowerCase())
  if (isFree(name)) return name
  let nth = 2
  while (!isFree(`${name}-${nth}`)) nth += 1
  return `${name}-${nth}`
}

function NameField({ typed, isTaken, onType }: { readonly typed: string; readonly isTaken: boolean; readonly onType: (text: string) => void }) {
  const { stored } = useModels()
  const areHeld = useAreHeld()
  const id = useId()
  return html`
    <label htmlFor=${id}>${say('새 순서', 'New order')}</label>
    <input
      id=${id} className="ap-input" type="text" autoComplete="off" value=${typed} readOnly=${areHeld}
      placeholder=${stored.orders.length === 0
        ? say(`이름 (비우면 ${FIRST_NAME})`, `Name (left empty: ${FIRST_NAME})`)
        : say('이름 (비우면 첫 모델 이름)', 'Name (left empty: the first model)')}
      aria-invalid=${isTaken ? 'true' : undefined}
      onChange=${(event: SyntheticEvent<HTMLInputElement>) => onType(event.currentTarget.value)}
    />
  `
}

/** How much its models read at once. Left empty, the size that is set for every order goes for it too. */
function WindowField({ text, isWrong, onType }: { readonly text: string; readonly isWrong: boolean; readonly onType: (text: string) => void }) {
  const { contextCap } = useModels().stored
  const areHeld = useAreHeld()
  const id = useId()
  const open = typeof contextCap === 'number' ? tokenWords(contextCap) : say('받을 수 있는 만큼', 'as much as they take')
  return html`
    <label className="mdl-label" htmlFor=${id}>${say('컨텍스트', 'Context')}</label>
    <input
      id=${id} className="ap-input mdl-tokens" type="text" autoComplete="off" value=${text} readOnly=${areHeld}
      placeholder=${open} title=${say(`비우면 ${open}`, `Left empty: ${open}`)} aria-invalid=${isWrong ? 'true' : undefined}
      onChange=${(event: SyntheticEvent<HTMLInputElement>) => onType(event.currentTarget.value)}
    />
  `
}

function EverybodyField({ count, isFirst, isChosen, onChoose }: {
  readonly count: number
  /** The first order is everybody's: the server takes no settings without a default order. */
  readonly isFirst: boolean
  readonly isChosen: boolean
  readonly onChoose: (isChosen: boolean) => void
}) {
  const areHeld = useAreHeld()
  const released = releasedWords(useModels().stored, false)
  return html`
    ${isFirst
      ? html`<p className="mdl-hint">${say('모든 Keeper가 이 순서를 씁니다.', 'Every Keeper goes by it.')}</p>`
      : html`
        <label className="mdl-check">
          <input
            type="checkbox" checked=${isChosen}
            onChange=${(event: SyntheticEvent<HTMLInputElement>) => { if (!areHeld) onChoose(event.currentTarget.checked) }}
          />
          ${say(`모든 Keeper ${count}명이 이 순서를 씁니다`, `Use it for ${count === 1 ? 'your Keeper' : `all ${count} Keepers`}`)}
        </label>
      `}
    ${isChosen && released && html`<p className="mdl-hint">${resolveCopy(released)}</p>`}
  `
}

export function NewOrder({ keeper, onClose, onMade, onSaved }: {
  /** The Keeper that is to have it alone. `null` when it is made for no one in particular. */
  readonly keeper: string | null
  readonly onClose: () => void
  readonly onMade: (name: string) => void
  /** It is saved, for no one in particular: nothing else on the screen shows where it went. */
  readonly onSaved: (name: string) => void
}) {
  const { stored } = useModels()
  const giveBack = useOpener()
  const card = useInSight<HTMLElement>(keeper ?? '')
  const close = () => {
    onClose()
    giveBack()
  }
  const [typed, setTyped] = useState('')
  const [size, setSize] = useState('')
  const [isChosen, setIsChosen] = useState(false)
  const name = typed.trim()
  const isTaken = orderNamed(stored, name) !== undefined
  const window = readTokens(size)
  const isSizeWrong = size.trim() !== '' && window === null
  const count = stored.keepers.length
  const isFirst = stored.orders.length === 0
  const everybody = isFirst || isChosen
  const reach = (at: number, isShared: boolean): string | null => {
    // Whom it is for is said once, under the models.
    if (keeper !== null) return null
    if (count === 0) {
      return everybody
        ? say('아직 Keeper가 없습니다. 따로 정하지 않은 Keeper와 내부 작업은 모두 이 순서를 쓰게 됩니다.', 'There is no Keeper yet. Every Keeper and internal job without a choice of its own will use this order.')
        : null
    }
    if (!everybody) {
      return isShared
        ? say('저장한 뒤 Keeper를 끌어서 넣습니다.', 'Drag Keepers onto it once it is saved.')
        : say('저장한 뒤 Keeper를 끌어서 넣습니다. 지금 응답하는 모델은 그대로입니다.', 'Drag Keepers onto it once it is saved. What answers now stays the same.')
    }
    return at === 0
      ? say(`Keeper ${count}명이 이 모델을 먼저 호출합니다.`, `Called first for ${counted(count, 'Keeper')}.`)
      : say(`Keeper ${count}명이 앞의 모델이 안 될 때 이 모델을 호출합니다.`, `Called for ${counted(count, 'Keeper')} when the ones before it fail.`)
  }
  return html`
    <article ref=${card} className="mdl-card" data-testid="models-new-order">
      <${StepEditor}
        label=${say('새 순서', 'New order')}
        first=${[]}
        many=${true}
        caller=${{ kind: 'order', name }}
        isReady=${!isTaken && !isSizeWrong}
        reach=${reach}
        saveLabel=${say('만들기', 'Make it')}
        head=${html`
          <div className="mdl-new-name">
            <${NameField} typed=${typed} isTaken=${isTaken} onType=${setTyped} />
            <${WindowField} text=${size} isWrong=${isSizeWrong} onType=${setSize} />
            ${isTaken && html`<span className="ap-field-error" role="alert">${say('이미 있는 이름입니다.', 'There is already an order with this name.')}</span>`}
            ${isSizeWrong && html`<span className="ap-field-error" role="alert">${say('200k, 1M, 262144처럼 적어 주세요.', 'Write it like 200k, 1M or 262144.')}</span>`}
          </div>
        `}
        foot=${keeper !== null
          ? html`<p className="mdl-hint">${say(`${keeper} Keeper만 이 순서를 씁니다. 다른 Keeper는 그대로입니다.`, `Only ${keeper} uses it. The other Keepers stay as they are.`)}</p>`
          : count > 0 && html`<${EverybodyField} count=${count} isFirst=${isFirst} isChosen=${everybody} onChoose=${setIsChosen} />`}
        onClose=${close}
        edit=${(drafts: readonly StepDraft[]) => {
          const form = { name: name === '' ? freeName(stored, drafts[0]?.model ?? '') : name, drafts, window }
          return keeper === null ? newOrder(stored, { ...form, everybody }) : newOrderFor(stored, form, keeper)
        }}
        onSave=${(edit: Edit, save: Save) => {
          const made = edit.target.kind === 'order' ? edit.target.order : name
          onMade(made)
          // An order whose save was not heard of can still be made. It keeps its name then, so that the next press does not make another.
          save(edit, () => {
            close()
            if (keeper === null) onSaved(made)
            else landed.value = { keeper, focus: true }
          }, () => setTyped(made))
        }}
      />
    </article>
  `
}
