/** Puts one model in the place of another, everywhere at once. The places are listed before anything is saved. */

import { useState, type SyntheticEvent } from 'react'
import { DialogOverlay } from '../../components/common/dialog'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import { placesOfModel, type ModelPlace } from './edit'
import { EntryNote } from './entry-note'
import { ModelPicker } from './model-picker'
import { canServe, everyStep, followersOf, keepersOf, offerOf, serviceNamed, type ModelOffer, type ModelSettings, type StepUse } from './model-types'
import { modelsLine } from './models-read'
import { restingOn, useModels } from './models-view'
import { replaceModel, type ModelRef } from './settings-edits'
import { asksWindow, takesEffort, withModel, type StepDraft } from './step-draft'
import { DescribeField } from './step-fields'
import { chainWords, counted, effortWords, leftBehindWords, say, seatWords } from './words'

interface UsedModel extends ModelRef {
  readonly places: readonly ModelPlace[]
}

/** The models some step calls, the most used first. */
function modelsInUse(settings: ModelSettings): readonly UsedModel[] {
  const seen = new Map(everyStep(settings).map((step) => [`${step.service} ${step.model}`, { service: step.service, model: step.model }]))
  return [...seen.values()]
    .map((ref) => ({ ...ref, places: placesOfModel(settings, ref.service, ref.model) }))
    .sort((a, b) => b.places.length - a.places.length)
}

const useOf = ({ in: at }: ModelPlace): StepUse => (at.kind === 'seat' ? at.seat : at.kind)

const placeName = (place: ModelPlace): string =>
  place.in.kind === 'seat'
    ? resolveCopy(seatWords(place.in.seat).name)
    : `${resolveCopy(chainWords(place.in))} ${say(`${place.in.step + 1}번`, `number ${place.in.step + 1}`)}`

/** The segment that leaves each step what it has, and the one that leaves the effort to the service. */
const KEEP = 'keep'
const UP_TO_SERVICE = ''

function Places({ used, draft, effort }: { readonly used: UsedModel; readonly draft: StepDraft | null; readonly effort: string }) {
  const { shown } = useModels()
  const offer = draft && offerOf(shown, draft.service, draft.model)
  const orders = [...new Set(used.places.flatMap((place) => (place.in.kind === 'order' ? [place.in.name] : [])))]
  const keepers = orders.flatMap((order) => keepersOf(shown, order)).length
  const jobs = orders.flatMap((order) => followersOf(shown, order)).length
  return html`
    <div className="mdl-labelled">
      <span className="mdl-label">${say(`바뀌는 곳 ${used.places.length}`, `Changes in ${used.places.length}`)}</span>
      <ul className="mdl-places">
        ${used.places.map((place) => {
          const refuses = effort === KEEP && draft !== null && place.effort !== null && !takesEffort(offer ?? undefined, place.effort)
          return html`
            <li key=${JSON.stringify(place.in)} data-tone=${refuses ? 'refused' : undefined}>
              <span>${placeName(place)}</span>
              ${place.effort && html`<span className="mdl-step-manner">${place.effort}</span>`}
              ${place.request.map((value) => html`<span key=${value.key} className="mdl-step-manner">${value.key} ${value.valueJson}</span>`)}
              ${refuses && html`<span>${say('새 모델이 받지 않는 강도입니다. 아래에서 고르세요.', 'The new model does not take this effort. Choose one below.')}</span>`}
            </li>
          `
        })}
      </ul>
      ${keepers > 0 && html`<p className="mdl-hint">${say(`이 순서들을 Keeper ${keepers}명이 씁니다.`, `These orders serve ${counted(keepers, 'Keeper')}.`)}</p>`}
      ${jobs > 0 && html`<p className="mdl-hint">${say(`순서를 따르는 내부 작업 ${jobs}개도 같이 바뀝니다.`, `It changes for ${counted(jobs, 'internal job')} that ${jobs === 1 ? 'follows' : 'follow'} the default order too.`)}</p>`}
    </div>
  `
}

export function ReplaceModel({ onClose }: { readonly onClose: () => void }) {
  const { shown, entries } = useModels()
  const [from, setFrom] = useState<ModelRef | null>(null)
  const [draft, setDraft] = useState<StepDraft | null>(null)
  const [effort, setEffort] = useState<string>(KEEP)
  const [dropsValues, setDropsValues] = useState(false)
  const [isSaving, setIsSaving] = useState(false)
  const inUse = modelsInUse(shown)
  const used = inUse.find((model) => model.service === from?.service && model.model === from.model) ?? null
  const uses = used?.places.map(useOf) ?? []
  const offer = draft ? offerOf(shown, draft.service, draft.model) : undefined
  const entry = from ? restingOn(entries, { kind: 'model', service: from.service, model: from.model }) : undefined
  const isSameService = draft !== null && draft.service === from?.service
  const isSame = isSameService && draft.model === from.model
  const values = used?.places.flatMap((place) => place.request) ?? []
  const isUnsaid = draft !== null && asksWindow(shown, draft) && draft.described === null
  const isRefused = effort === KEEP && draft !== null && used?.places.some((place) => place.effort !== null && !takesEffort(offer, place.effort)) === true
  const canSave = used !== null && draft !== null && !isSame && !isUnsaid && !isRefused && !isSaving

  const save = async () => {
    if (!canSave) return
    setIsSaving(true)
    const state = await modelsLine.add(replaceModel(used, draft, {
      ...(effort !== KEEP && { effort: effort === UP_TO_SERVICE ? null : effort }),
      ...(dropsValues && isSameService && { request: null }),
    }))
    setIsSaving(false)
    if (state.kind === 'saved') onClose()
  }
  const chooseFrom = ({ service, model, places }: UsedModel) => {
    setFrom({ service, model })
    setDropsValues(false)
    if (!draft) return
    // Other places ask other things of the new model, and it may not serve there.
    const cannot = offer !== undefined && places.some((place) => !canServe(offer, useOf(place)))
    setDraft(cannot ? null : withModel(shown, null, draft.service, draft.model))
  }
  return html`
    <${DialogOverlay} labelledBy="mdl-replace-title" overlayClass="mdl-overlay" panelClass="mdl-dialog" onClose=${onClose}>
      <form onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        void save()
      }}>
        <header className="mdl-card-head">
          <h2 id="mdl-replace-title">${say('모델 바꾸기', 'Replace a model')}</h2>
          <span className="mdl-gap" />
          <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${onClose}><${ShellIcon} name="x" size=${14} /></button>
        </header>
        <div className="mdl-replace">
          <div className="mdl-labelled">
            <span className="mdl-label">${say('지금 쓰는 모델', 'In use now')}</span>
            <div className="mdl-options ap-scroll-shadow" role="group" aria-label=${say('지금 쓰는 모델', 'In use now')}>
              ${inUse.map((model) => html`
                <button
                  key=${`${model.service} ${model.model}`} type="button" className="mdl-option" data-testid="models-replace-from"
                  aria-pressed=${model === used ? 'true' : 'false'}
                  onClick=${() => chooseFrom(model)}
                >
                  <span className="mdl-option-name">${model.model}</span>
                  <span className="mdl-option-side">${serviceNamed(shown, model.service)?.label ?? model.service} · ${say(`${model.places.length}곳`, counted(model.places.length, 'place'))}</span>
                </button>
              `)}
            </div>
          </div>
          <span className="mdl-then" aria-hidden="true"><${ShellIcon} name="chevron" size=${16} /></span>
          <div className="mdl-labelled">
            <span className="mdl-label">${say('새 모델', 'New model')}</span>
            <${ModelPicker}
              takes=${(entry: ModelOffer) => uses.every((use) => canServe(entry, use))}
              isPicked=${(service: string, model: string) => draft?.service === service && draft.model === model}
              onPick=${(service: string, model: string) => {
                setDraft(withModel(shown, null, service, model))
                setEffort(KEEP)
              }}
            />
          </div>
        </div>
        ${draft && asksWindow(shown, draft) && html`
          <${DescribeField}
            key=${`${from?.service}/${from?.model}/${draft.service}/${draft.model}`} draft=${draft} uses=${uses} onChange=${setDraft}
          />
        `}
        ${used && html`<${Places} used=${used} draft=${draft} effort=${effort} />`}
        ${used && draft && offer?.efforts?.length !== 0 && html`
          <div className="mdl-labelled">
            <span className="mdl-label">${say('추론 강도', 'Effort')}</span>
            <${SegmentedControl}
              className="mdl-choices" ariaLabel=${say('추론 강도', 'Effort')} value=${effort} onChange=${setEffort}
              options=${[
                { value: KEEP, label: say('지금 그대로', 'As it is') },
                { value: UP_TO_SERVICE, label: resolveCopy(effortWords(null)) },
                ...(offer?.efforts ?? []).map((name) => ({ value: name, label: name })),
              ]}
            />
          </div>
        `}
        ${values.length > 0 && draft && !isSameService && html`<p className="mdl-hint">${leftBehindWords(values)}</p>`}
        ${values.length > 0 && isSameService && html`
          <div className="mdl-labelled">
            <span className="mdl-label">${say('함께 보내는 값', 'Sent along')}</span>
            <${SegmentedControl}
              className="mdl-choices" ariaLabel=${say('함께 보내는 값', 'Sent along')} value=${dropsValues ? 'drop' : KEEP}
              onChange=${(next: string) => setDropsValues(next !== KEEP)}
              options=${[{ value: KEEP, label: say('지금 그대로', 'As it is') }, { value: 'drop', label: say('빼기', 'Drop them') }]}
            />
          </div>
        `}
        ${isSame && html`<p className="ap-field-error" role="alert">${say('같은 모델입니다. 다른 모델을 고르세요.', 'That is the same model. Choose another one.')}</p>`}
        ${entry && html`<${EntryNote} entry=${entry} />`}
        <div className="mdl-editor-acts">
          <span className="mdl-acts-end">
            <button type="button" className="btn-ghost" onClick=${onClose}>${say('취소', 'Cancel')}</button>
            <button type="submit" className="btn-primary" disabled=${!canSave}>${used ? say(`${used.places.length}곳 모두 바꾸기`, `Replace in all ${used.places.length}`) : say('모두 바꾸기', 'Replace all')}</button>
          </span>
        </div>
      </form>
    <//>
  `
}
