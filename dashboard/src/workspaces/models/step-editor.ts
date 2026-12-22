/**
 * Where a step is chosen, in the card it belongs to. With `many`, each model
 * that is pressed is added to a list, so three of them are three presses and
 * one save.
 */

import { useState, type KeyboardEvent, type ReactNode, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import { ModelPicker } from './model-picker'
import { canServe, type ModelOffer, type StepUse } from './model-types'
import { useModels } from './models-view'
import { asksWindow, withModel, type StepDraft } from './step-draft'
import { StepFields } from './step-fields'
import { useInSight } from './use-in-sight'
import { leftBehindWords, modelWords, say } from './words'

export interface StepEditorProps {
  readonly label: string
  readonly first: readonly StepDraft[]
  readonly many: boolean
  /** What saving this changes for whom, in one sentence. `at` counts from 0 within the drafts. */
  readonly reach: (at: number) => string
  readonly saveLabel: string
  /** Narrows the list to the models that can do it. */
  readonly use: StepUse
  readonly head?: ReactNode
  readonly foot?: ReactNode
  readonly acts?: ReactNode
  /** `false` while what stands around the steps, such as a name, cannot be saved. */
  readonly isReady?: boolean
  readonly onSave: (drafts: readonly StepDraft[]) => void
  readonly onClose: () => void
}

function Picked({ drafts, at, onAt, onDrop }: {
  readonly drafts: readonly StepDraft[]
  readonly at: number
  readonly onAt: (index: number) => void
  readonly onDrop: (index: number) => void
}) {
  if (drafts.length === 0) return html`<p className="mdl-hint">${say('부를 차례대로 모델을 누르세요.', 'Press the models in the order they should be called.')}</p>`
  return html`
    <ol className="mdl-picked">
      ${drafts.map((draft, index) => html`
        <li key=${index} data-on=${index === at ? 'true' : undefined}>
          <button type="button" className="mdl-picked-name" aria-pressed=${index === at ? 'true' : 'false'} onClick=${() => onAt(index)}>
            <span className="mdl-toggle-no tnum">${index + 1}</span>${resolveCopy(modelWords(draft))}
          </button>
          <button type="button" className="mdl-value-drop" aria-label=${say(`${draft.model} 빼기`, `Take out ${draft.model}`)} onClick=${() => onDrop(index)}>
            <${ShellIcon} name="x" size=${11} />
          </button>
        </li>
      `)}
    </ol>
  `
}

/** Why the server goes past the step that is being changed, as it is saved now. The reason is the server's own sentence. */
export function Misfit({ reason }: { readonly reason: string }) {
  return html`
    <div className="mdl-misfit">
      <p className="mdl-stuck">${say('지금 설정으로는 부르지 못해 건너뜁니다. 이유는 이렇습니다.', 'It cannot be called as it is set, so it is skipped. This is why:')}</p>
      <p className="mdl-hint">${reason}</p>
    </div>
  `
}

export function StepEditor(props: StepEditorProps) {
  const { many, isReady = true } = props
  const { shown } = useModels()
  const [drafts, setDrafts] = useState(props.first)
  const [at, setAt] = useState(0)
  const draft = drafts[at]
  const form = useInSight<HTMLFormElement>(draft ? `${draft.service} ${draft.model}` : '')

  const pick = (service: string, model: string) => {
    if (!many) {
      // Back at the service it came from, a step has its accounts and values again.
      const before = [draft, ...props.first].find((entry) => entry?.service === service) ?? draft ?? null
      return setDrafts([withModel(shown, before, service, model)])
    }
    setDrafts([...drafts, withModel(shown, null, service, model)])
    setAt(drafts.length)
  }
  const drop = (index: number) => {
    setDrafts(drafts.filter((_, i) => i !== index))
    setAt(Math.max(0, at > index || at === drafts.length - 1 ? at - 1 : at))
  }
  const change = (next: StepDraft) => setDrafts(drafts.map((entry, index) => (index === at ? next : entry)))
  const unsaid = drafts.find((entry) => asksWindow(shown, entry) && entry.described === null)
  const canSave = isReady && drafts.length > 0 && unsaid === undefined
  const leftBehind = many ? [] : props.first.flatMap((entry) => (draft && entry.service !== draft.service ? entry.request : []))

  return html`
    <form
      ref=${form} className="mdl-editor" aria-label=${props.label} data-testid="models-step-editor"
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (canSave) props.onSave(drafts)
      }}
      onKeyDown=${(event: KeyboardEvent) => {
        if (event.key !== 'Escape' || !isUnmodifiedKeyDown(event)) return
        event.preventDefault()
        event.stopPropagation()
        props.onClose()
      }}
    >
      ${props.head}
      <div className="mdl-editor-cols">
        <${ModelPicker}
          takes=${(offer: ModelOffer) => canServe(offer, props.use)}
          isPicked=${(service: string, model: string) => drafts.some((entry) => entry.service === service && entry.model === model)}
          onPick=${pick}
        />
        <div className="mdl-editor-side">
          ${many && html`<${Picked} drafts=${drafts} at=${at} onAt=${setAt} onDrop=${drop} />`}
          ${draft && html`<${StepFields} draft=${draft} use=${props.use} onChange=${change} />`}
          ${leftBehind.length > 0 && html`<p className="mdl-hint">${leftBehindWords(leftBehind)}</p>`}
          ${props.foot}
          ${draft && html`<p className="mdl-reach">${props.reach(at)}</p>`}
          <div className="mdl-editor-acts">
            ${props.acts}
            <span className="mdl-acts-end">
              <button type="button" className="btn-ghost" onClick=${props.onClose}>${say('취소', 'Cancel')}</button>
              <button type="submit" className="btn-primary" disabled=${!canSave}>${props.saveLabel}</button>
            </span>
          </div>
        </div>
      </div>
    </form>
  `
}
