/** Makes an order: press the models in the order they are called, and save. It takes the name of the first one, and its card can be renamed. */

import { useId, useState, type SyntheticEvent } from 'react'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { movesSaid } from './context-drop'
import { landed } from './dragging'
import type { Edit } from './edit'
import { useOpener } from './inline-field'
import { followingJobs, orderNamed, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { newOrder, newOrderFor } from './order-edits'
import { useAreHeld, type Save } from './saving'
import type { StepDraft } from './step-draft'
import { StepEditor } from './step-editor'
import { useInSight } from './use-in-sight'
import { releasedWords } from './who-uses-edits'
import { readTokens, say, tokenText, tokenWords, usersWords } from './words'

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

/** How much its models read at once. Left empty, the size that is set for every order goes for it too. */
function WindowField({ text, isWrong, onType }: { readonly text: string; readonly isWrong: boolean; readonly onType: (text: string) => void }) {
  const { contextCap } = useModels().stored
  const areHeld = useAreHeld()
  const id = useId()
  const open = typeof contextCap === 'number' ? tokenWords(contextCap) : say('받을 수 있는 만큼', 'as much as they take')
  return html`
    <div className="mdl-labelled">
      <label className="mdl-label" htmlFor=${id}>${say('순서의 컨텍스트', 'Context of the order')}</label>
      <input
        id=${id} className="ap-input mdl-tokens" type="text" autoComplete="off" value=${text} readOnly=${areHeld}
        placeholder=${open} title=${say(`비우면 ${open}`, `Left empty: ${open}`)} aria-invalid=${isWrong ? 'true' : undefined}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => onType(event.currentTarget.value)}
      />
      ${isWrong && html`<span className="ap-field-error" role="alert">${say('200k, 1M, 262144처럼 적어 주세요.', 'Write it like 200k, 1M or 262144.')}</span>`}
    </div>
  `
}

/** Who goes by an order once it is made: nobody yet, every Keeper, or one of them alone. */
export type NewOrderUsers = 'nobody' | 'everybody' | { readonly keeper: string }

/** What making it does, and to whom. */
function UsersOfNew({ name, users, edit }: { readonly name: string; readonly users: NewOrderUsers; readonly edit: Edit }) {
  const { stored } = useModels()
  const { orders, keepers } = stored
  const makes = say(`「${name}」 순서를 만듭니다.`, `Makes “${name}”.`)
  if (typeof users === 'object') {
    return html`<p className="mdl-hint">${makes} ${say(`${users.keeper} Keeper만 이 순서를 씁니다. 다른 Keeper는 그대로입니다.`, `Only ${users.keeper} uses it. The other Keepers stay as they are.`)}</p>`
  }
  // The first order is everybody's: the server takes no settings without a default order.
  if (users === 'nobody' && orders.length > 0) {
    return html`<p className="mdl-hint">${makes}${keepers.length > 0 && ` ${say('Keeper는 지금 순서를 그대로 씁니다.', 'Keepers stay on the orders they use now.')}`}</p>`
  }
  if (keepers.length === 0) {
    return html`<p className="mdl-hint">${makes} ${say('아직 Keeper가 없습니다. 따로 정하지 않은 Keeper와 내부 작업은 모두 이 순서를 쓰게 됩니다.', 'There is no Keeper yet. Every Keeper and internal job without a choice of its own will use this order.')}</p>`
  }
  const served = usersWords(keepers.length, followingJobs(stored).length)
  const released = releasedWords(stored, false)
  return html`
    <p className="mdl-hint">
      ${makes}${served && ` ${say(`${served.ko} 모두 이 순서를 씁니다.`, `It is used by ${served.en}.`)}`}
      ${released && ` ${resolveCopy(released)}`}
      ${movesSaid(stored, edit).map((words) => html`<span key=${words.en} className="mdl-reach mdl-drop" data-tone="rest"> ${resolveCopy(words)}</span>`)}
    </p>
  `
}

export function NewOrder({ users, onClose, onMade, onSaved }: {
  readonly users: NewOrderUsers
  readonly onClose: () => void
  readonly onMade: (name: string) => void
  /** It is saved, and not for one Keeper, which would show where it went. */
  readonly onSaved: (name: string) => void
}) {
  const { stored } = useModels()
  const keeper = typeof users === 'object' ? users.keeper : null
  const giveBack = useOpener()
  const card = useInSight<HTMLElement>(keeper ?? '')
  const close = () => {
    onClose()
    giveBack()
  }
  const [size, setSize] = useState('')
  /** The name it was sent with when no answer came. It can still be made, and keeps the name so that the next press does not make another. */
  const [sent, setSent] = useState<string | null>(null)
  const isMade = sent !== null && orderNamed(stored, sent) !== undefined
  const window = readTokens(size)
  const isSizeWrong = size.trim() !== '' && window === null
  const everybody = users === 'everybody' || stored.orders.length === 0
  const nameOf = (drafts: readonly StepDraft[]) => sent ?? freeName(stored, drafts[0]?.model ?? '')
  const making = (drafts: readonly StepDraft[]) => {
    const form = { name: nameOf(drafts), drafts, window }
    return keeper === null ? newOrder(stored, { ...form, everybody }) : newOrderFor(stored, form, keeper)
  }
  return html`
    <article ref=${card} className="mdl-card" data-testid="models-new-order">
      <${StepEditor}
        label=${users === 'everybody' ? say('모든 Keeper의 모델', 'Models for all Keepers') : say('새 순서', 'New order')}
        first=${[]}
        many=${true}
        caller=${{ kind: 'order', name: sent ?? '' }}
        isReady=${!isMade && !isSizeWrong}
        reach=${() => null}
        saveLabel=${users === 'everybody' ? say('모든 Keeper에 적용', 'Apply to all Keepers') : say('만들기', 'Make it')}
        onLimit=${(tokens: number) => setSize(tokenText(Math.min(tokens, window ?? tokens)))}
        foot=${(drafts: readonly StepDraft[]) => html`
          <${WindowField} text=${size} isWrong=${isSizeWrong} onType=${setSize} />
          ${isMade
            ? html`<p className="ap-field-error" role="alert">${say(`「${sent}」 순서는 이미 만들어졌습니다.`, `“${sent}” has been made already.`)}</p>`
            : html`<${UsersOfNew} name=${nameOf(drafts)} users=${users} edit=${making(drafts)} />`}
        `}
        onClose=${close}
        edit=${making}
        onSave=${(edit: Edit, save: Save) => {
          const made = edit.target.kind === 'order' ? edit.target.order : ''
          onMade(made)
          save(edit, () => {
            close()
            if (keeper === null) onSaved(made)
            else landed.value = { keeper, focus: true }
          }, () => setSent(made))
        }}
      />
    </article>
  `
}
