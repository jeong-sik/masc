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
import { AlsoChanged } from './also-changed'
import { ContextDrops } from './context-drop'
import { isHeldBy, type Edit } from './edit'
import { ModelPicker } from './model-picker'
import { servicesOf, useOf, type Caller } from './model-types'
import { useModels } from './models-view'
import { FormNote } from './save-note'
import { Fields, SaveButton, useSaving, type Save } from './saving'
import {
  alsoChanged, isSameManner, mannerLost, mannerOf, needsListing, readyFor, withAdded, withDraft, withKnownTools, withModel, withWanted, type ModelRef, type StepDraft, type Wanted,
} from './step-draft'
import { StepFields } from './step-fields'
import { useInSight } from './use-in-sight'
import { GONE, leftBehindWords, mannerLostWords, modelWords, say } from './words'

export interface StepEditorProps {
  readonly label: string
  readonly first: readonly StepDraft[]
  readonly many: boolean
  /** How many steps stand before the ones that are added. */
  readonly from?: number
  /**
   * What saving this changes for whom, in one sentence, `null` when there is nothing to add. `at` counts from 0 within the
   * drafts, and `isShared` says that the model itself changes for others too.
   */
  readonly reach: (at: number, isShared: boolean) => string | null
  readonly saveLabel: string
  /** Where the steps stand. The list is narrowed to the models that can do what they are called for there. */
  readonly caller: Caller
  readonly head?: ReactNode
  /** What goes for all of the drafts, once there are any. */
  readonly foot?: (drafts: readonly StepDraft[]) => ReactNode
  /** Hears of a size that was typed after a model whose own is known: it goes for the order that is made. */
  readonly onLimit?: (tokens: number) => void
  /** What else can be done with what is edited. */
  readonly acts?: (save: Save) => ReactNode
  /** `false` while what stands around the steps, such as a name, cannot be saved. */
  readonly isReady?: boolean
  /** The change that saving the drafts makes. What it does to an order is said before. */
  readonly edit: (drafts: readonly StepDraft[]) => Edit | null
  readonly onSave: (edit: Edit, save: Save) => void
  readonly onClose: () => void
}

function Picked({ drafts, unfinished, from, at, takesLimit, onAt, onDrop }: {
  readonly drafts: readonly StepDraft[]
  /** Those that something is still to be said of. */
  readonly unfinished: readonly number[]
  readonly from: number
  readonly at: number
  readonly takesLimit: boolean
  readonly onAt: (index: number) => void
  readonly onDrop: (index: number) => void
}) {
  if (drafts.length === 0) {
    return html`
      <p className="mdl-hint">${say('호출할 차례대로 모델을 누르세요.', 'Press the models in the order they should be called.')}</p>
      <p className="mdl-hint">${takesLimit
        ? say('추론 강도와 컨텍스트는 이름 뒤에 적어도 됩니다. 예: sol high 200k', 'Reasoning effort and context can be typed after the name, as in: sol high 200k')
        : say('추론 강도는 이름 뒤에 적어도 됩니다. 예: sol high', 'Reasoning effort can be typed after the name, as in: sol high')}</p>
    `
  }
  const left = unfinished.filter((index) => index !== at).map((index) => from + index + 1)
  return html`
    <ol className="mdl-picked">
      ${drafts.map((draft, index) => html`
        <li key=${index} data-on=${index === at ? 'true' : undefined}>
          <button type="button" className="mdl-picked-name" aria-pressed=${index === at ? 'true' : 'false'} onClick=${() => onAt(index)}>
            <span className="mdl-toggle-no tnum">${from + index + 1}</span>${resolveCopy(modelWords(draft))}
            ${unfinished.includes(index) && html`<span className="mdl-dot" data-tone="rest" aria-hidden="true" /><span className="sr-only">${say(' 덜 적음', ' not finished')}</span>`}
          </button>
          <button type="button" className="mdl-value-drop" aria-label=${say(`${draft.model} 제거`, `Take out ${draft.model}`)} onClick=${() => onDrop(index)}>
            <${ShellIcon} name="x" size=${11} />
          </button>
        </li>
      `)}
    </ol>
    ${left.length > 0 && html`<p className="mdl-hint" role="status">${say(
      `${left.join(', ')}번 모델은 아직 덜 적었습니다. 눌러서 마저 적으세요.`,
      `Number ${left.join(', ')} is not finished yet. Press it to fill in the rest.`,
    )}</p>`}
  `
}

/** Why the server goes past the step that is being changed, as it is saved now. The reason is the server's own sentence. */
export function Misfit({ reason }: { readonly reason: string }) {
  return html`
    <div className="mdl-misfit">
      <p className="mdl-stuck">${say('지금 설정으로는 호출하지 못해 건너뜁니다. 이유는 이렇습니다.', 'It cannot be called as it is set, so it is skipped. This is why:')}</p>
      <p className="mdl-hint">${reason}</p>
    </div>
  `
}

export function StepEditor(props: StepEditorProps) {
  const { many, from = 0, isReady = true } = props
  const uses = [useOf(props.caller)]
  const { stored } = useModels()
  const saving = useSaving()
  const [begun] = useState(props.first)
  const [drafts, setDrafts] = useState(begun)
  const [at, setAt] = useState(0)
  const draft = drafts[at]
  /** How hard the one step was told to think, by its settings or here. A model that does not take it leaves it for the next one. */
  const [asked, setAsked] = useState(() => mannerOf(begun[0]))
  /** The drafts as they would be saved. */
  const ready = drafts.map((entry) => withKnownTools(stored, entry))
  const expired = drafts.flatMap((entry, index) => (needsListing(stored, entry) ? [index] : []))
  const readyDraft = expired.includes(at) ? undefined : ready[at]
  const unfinished = ready.flatMap((entry, index) => (expired.includes(index) || readyFor(stored, entry, uses) ? [] : [index]))
  const form = useInSight<HTMLFormElement>(draft ? `${draft.service} ${draft.model}` : '')

  const change = saving.field((next: StepDraft) => {
    if (draft && !isSameManner(next, draft)) setAsked(mannerOf(next))
    setDrafts(withDraft(drafts, at, next))
  })
  const pick = saving.field((ref: ModelRef, wanted: Wanted) => {
    const { service, model } = ref
    if (wanted.limit !== null) props.onLimit?.(wanted.limit)
    if (many) {
      setDrafts(withAdded(stored, drafts, ref, wanted))
      return setAt(drafts.length)
    }
    if (draft?.service === service && draft.model === model && !needsListing(stored, draft)) {
      return wanted.effort === null && wanted.window === null ? undefined : change(withWanted(draft, wanted))
    }
    // Back at the model it came from, a step is what it was. Back at the service, it has its accounts and values again.
    const [was] = props.first
    if (was?.service === service && was.model === model) {
      const back = withWanted(was, wanted)
      setAsked(mannerOf(back))
      return setDrafts([back])
    }
    const before = [draft, was].find((entry) => entry?.service === service) ?? draft ?? null
    const next = withWanted(withModel(stored, before && { ...before, ...asked }, ref), wanted)
    if (wanted.effort !== null) setAsked(mannerOf(next))
    setDrafts([next])
  })
  const drop = saving.field((index: number) => {
    setDrafts(drafts.filter((_, i) => i !== index))
    setAt(Math.max(0, at > index || at === drafts.length - 1 ? at - 1 : at))
  })
  const canSave = isReady && drafts.length > 0 && expired.length === 0 && unfinished.length === 0
  const edit = drafts.length > 0 && expired.length === 0 ? props.edit(ready) : null
  // What moves a step, or takes it out, is saved with the press: there is nothing to save or to cancel while the settings
  // have what is chosen. What a person has begun to say of a model is not in it until all of it is said.
  const isUntouched = !many && expired.length === 0 && (drafts === begun || unfinished.length === 0) && (edit === null || isHeldBy(stored, edit))
  const reach = readyDraft && props.reach(at, alsoChanged(stored, readyDraft, props.caller).length > 0)
  const isSaid = saving.unsaved?.why.kind === 'gone' && resolveCopy(saving.unsaved.edit.gone ?? GONE) === reach
  const lost = many || !draft || expired.includes(at) ? null : mannerLost(asked, draft)
  const leftBehind = many ? [] : props.first.flatMap((entry) => (draft && entry.service !== draft.service ? entry.request : []))

  return html`
    <form
      ref=${form} className="mdl-editor" aria-label=${props.label} data-testid="models-step-editor"
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (canSave && edit) props.onSave(edit, saving.save)
      }}
      onKeyDown=${(event: KeyboardEvent) => {
        if (event.key !== 'Escape' || !isUnmodifiedKeyDown(event)) return
        event.preventDefault()
        event.stopPropagation()
        props.onClose()
      }}
    >
      <${Fields} saving=${saving}>${props.head}<//>
      <div className="mdl-editor-cols">
        <${Fields} saving=${saving}>
          <${ModelPicker}
            uses=${uses}
            calls=${[...servicesOf(stored, props.caller), ...drafts.map(({ service }) => service)]}
            takesLimit=${props.onLimit !== undefined}
            isPicked=${(service: string, model: string) => drafts.some((entry) => entry.service === service && entry.model === model)}
            onPick=${pick}
          />
        <//>
        <div className="mdl-editor-side">
          <${Fields} saving=${saving}>
            ${many && html`<${Picked} drafts=${drafts} unfinished=${unfinished} from=${from} at=${at} takesLimit=${props.onLimit !== undefined} onAt=${setAt} onDrop=${drop} />`}
            ${expired.length > 0 && html`<p role="alert" className="ap-field-error">${many ? say(
              `설정이 바뀌었습니다. ${expired.map((i) => from + i + 1).join(', ')}번 모델을 빼고 새 목록에서 다시 선택하세요.`,
              `Settings changed. Remove model ${expired.map((i) => from + i + 1).join(', ')} and choose again from the new list.`,
            ) : say('설정이 바뀌었습니다. 새 목록에서 모델을 다시 선택하세요.', 'Settings changed. Choose the model again from the new list.')}</p>`}
            ${draft && !expired.includes(at) && html`<${StepFields} draft=${draft} use=${useOf(props.caller)} onChange=${change} />`}
            ${lost && html`<p className="mdl-hint" data-tone="rest">${mannerLostWords(lost)}</p>`}
            ${leftBehind.length > 0 && html`<p className="mdl-hint" data-tone="rest">${leftBehindWords(leftBehind)}</p>`}
            ${drafts.length > 0 && expired.length === 0 && props.foot?.(ready)}
          <//>
          ${readyDraft && html`<${AlsoChanged} edit=${edit} model=${readyDraft} here=${props.caller} />`}
          <${ContextDrops} edit=${edit} />
          ${reach && !isSaid && html`<p className="mdl-reach">${reach}</p>`}
          <${FormNote} saving=${saving} />
          <div className="mdl-editor-acts">
            ${props.acts?.(saving.save)}
            <span className="mdl-acts-end">
              <button type="button" className="btn-ghost" onClick=${props.onClose}>${isUntouched ? say('닫기', 'Close') : say('취소', 'Cancel')}</button>
              ${!isUntouched && html`<${SaveButton} saving=${saving} label=${props.saveLabel} canSave=${canSave} />`}
            </span>
          </div>
        </div>
      </div>
    </form>
  `
}
