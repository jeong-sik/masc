/** Puts one model in the place of another, everywhere at once. The places are listed before anything is saved. */

import { useState, type SyntheticEvent } from 'react'
import { DialogOverlay } from '../../components/common/dialog'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import { AlsoChanged } from './also-changed'
import { ContextDrops } from './context-drop'
import { asOffer } from './model-groups'
import { ModelPicker } from './model-picker'
import {
  canServe, everyStep, followersOf, keepersOf, offerOf, serviceNamed, useOf, type ModelSettings, type StepUse,
} from './model-types'
import { useModels } from './models-view'
import { placesOfModel, type ModelPlace } from './parts'
import { foundApartAt, mergedBy, replaceModel } from './replace-edit'
import { FormNote } from './save-note'
import { Fields, SaveButton, useSaving } from './saving'
import {
  ALL_EFFORTS, howItThinks, isDescribedByHand, needsListing, readyFor, takesEffort, withKnownTools, withModel, withWanted, type ModelRef, type StepDraft, type Thinks,
  type Wanted,
} from './step-draft'
import { DescribeField, foundWords, passedWords } from './step-fields'
import { accountsLeftWords, counted, effortWords, leftBehindWords, listWords, NO_EFFORT, placeWords, say, seatWords } from './words'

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

const placeName = (place: ModelPlace): string =>
  resolveCopy(place.in.kind === 'seat' ? seatWords(place.in.seat).name : placeWords(place.in))

/** The segment that leaves each step what it has, and the one that leaves the effort to the service. */
const KEEP = 'keep'
const UP_TO_SERVICE = ''

/** Whether a step would keep an effort the new model does not take. */
const keepsRefused = (thinks: Thinks | null, { step }: ModelPlace): boolean =>
  thinks !== null && typeof step.effort === 'string' && !takesEffort(thinks, step.effort)

function Places({ used, thinks, keeps }: {
  readonly used: UsedModel
  /** How the new model thinks, once one is chosen. */
  readonly thinks: Thinks | null
  /** Whether each step keeps the effort it has. */
  readonly keeps: boolean
}) {
  const { stored } = useModels()
  const orders = [...new Set(used.places.flatMap((place) => (place.in.kind === 'order' ? [place.in.name] : [])))]
  const keepers = orders.flatMap((order) => keepersOf(stored, order)).length
  const jobs = orders.flatMap((order) => followersOf(stored, order)).length
  return html`
    <div className="mdl-labelled">
      <span className="mdl-label">${say(`바뀌는 곳 ${used.places.length}`, `Changes in ${used.places.length}`)}</span>
      <ul className="mdl-places">
        ${used.places.map((place) => {
          const refuses = keeps && keepsRefused(thinks, place)
          return html`
            <li key=${JSON.stringify(place.in)} data-tone=${refuses ? 'refused' : undefined}>
              <span>${placeName(place)}</span>
              ${place.step.effort && html`<span className="mdl-step-manner">${place.step.effort}</span>`}
              ${place.step.request.map((value) => html`<span key=${value.key} className="mdl-step-manner">${value.key} ${value.valueJson}</span>`)}
              ${refuses && html`<span>${say('새 모델이 지원하지 않는 추론 강도입니다. 아래에서 선택하세요.', 'The new model does not support this reasoning effort. Choose one below.')}</span>`}
            </li>
          `
        })}
      </ul>
      ${keepers > 0 && html`<p className="mdl-hint">${say(`이 순서들을 Keeper ${keepers}명이 씁니다.`, `These orders serve ${counted(keepers, 'Keeper')}.`)}</p>`}
      ${jobs > 0 && html`<p className="mdl-hint">${say(`순서를 따르는 내부 작업 ${jobs}개도 같이 바뀝니다.`, `It changes for ${counted(jobs, 'internal job')} that ${jobs === 1 ? 'follows' : 'follow'} the default order too.`)}</p>`}
    </div>
  `
}

/** Says of a model that was found on some accounts which of the changed steps call none of them. */
function FoundOnPlaces({ places, draft }: { readonly places: readonly ModelPlace[]; readonly draft: StepDraft }) {
  const { stored } = useModels()
  const words = foundWords(stored, draft)
  const apart = places.map((place) => ({ place, how: foundApartAt(stored, place, draft) }))
  const names = listWords(apart.filter(({ how }) => how === 'calls_none').map(({ place }) => placeName(place)))
  return html`
    ${names !== '' && html`<p className="mdl-reach">${say(
      `${words.ko} 계정에서 찾은 모델인데, 이 계정을 호출하지 않는 단계가 있습니다: ${names}.`,
      `The model was found on ${words.en}, and these steps do not call that: ${names}.`,
    )}</p>`}
    ${apart.some(({ how }) => how === 'calls_others') && html`<p className="mdl-hint">${passedWords(words)}</p>`}
  `
}

/** What the button does. The model that was chosen can be out of sight in the list by then. */
function replaceWords(count: number, to: StepDraft | null): string {
  const [where, places] = count === 0 ? ['모두 ', 'all'] : count === 1 ? ['', '1 place'] : [`${count}곳 모두 `, `all ${count}`]
  return to === null
    ? say(`${where}바꾸기`, `Replace in ${places}`)
    : say(`${to.model} 모델로 ${where}바꾸기`, `Replace with ${to.model} in ${places}`)
}

export function ReplaceModel({ onClose }: { readonly onClose: () => void }) {
  const { stored } = useModels()
  const saving = useSaving()
  const [from, setFrom] = useState<ModelRef | null>(null)
  /** The new model as the person left it. */
  const [chosen, setChosen] = useState<StepDraft | null>(null)
  const [chosenEffort, setEffort] = useState<string>(KEEP)
  const [dropsValues, setDropsValues] = useState(false)
  const inUse = modelsInUse(stored)
  const used = inUse.find((model) => model.service === from?.service && model.model === from.model) ?? null
  const places = used?.places ?? []
  // Most models are called by an order, so until one is chosen on the left the list shows what an order takes.
  const uses: readonly StepUse[] = used ? places.map((place) => useOf(place.in)) : ['order']
  const expired = chosen && needsListing(stored, chosen)
  const draft = chosen && !expired ? withKnownTools(stored, chosen) : null
  const offer = draft ? offerOf(stored, draft.service, draft.model) : undefined
  const thinks = draft && howItThinks(stored, draft)
  const takesNone = thinks?.efforts?.length === 0
  // One without efforts can still have a switch, and no effort is how that is off. All the steps are written alike, so
  // it is kept only where every one of them can keep what it has.
  const isCleared = takesNone && places.some((place) => keepsRefused(thinks, place))
  const effort = !takesNone ? chosenEffort : isCleared ? UP_TO_SERVICE : KEEP
  const isSameService = draft !== null && draft.service === from?.service
  const isSame = isSameService && draft.model === from.model
  const values = places.flatMap((place) => place.step.request)
  const isRefused = effort === KEEP && places.some((place) => keepsRefused(thinks, place))
  const accounts = places.flatMap(({ step }) => step.ownAccounts ?? [])
    .map((name) => serviceNamed(stored, from?.service ?? '')?.accounts.find((account) => account.name === name)?.label ?? name)
  const edit = used && draft && !isSame
    ? replaceModel(stored, used, draft, {
        ...(effort !== KEEP && { effort: effort === UP_TO_SERVICE ? null : effort }),
        ...(dropsValues && isSameService && { request: null }),
      })
    : null
  const merged = edit ? mergedBy(edit, stored) : 0
  const canSave = edit !== null && !isRefused && draft !== null && readyFor(stored, draft, uses)

  const chooseFrom = saving.field(({ service, model, places: next }: UsedModel) => {
    setFrom({ service, model })
    setDropsValues(false)
    // Other places ask other things of the new model, and it may not serve there.
    const candidate = offer ?? (draft?.listed ? asOffer(draft.listed) : undefined)
    if (candidate && next.some((place) => !canServe(candidate, useOf(place.in)))) setChosen(null)
  })
  return html`
    <${DialogOverlay} labelledBy="mdl-replace-title" overlayClass="mdl-overlay" panelClass="mdl-dialog" onClose=${onClose}>
      <form onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (canSave) saving.save(edit, onClose)
      }}>
        <header className="mdl-card-head">
          <h2 id="mdl-replace-title">${say('모든 곳에서 모델 바꾸기', 'Replace a model everywhere')}</h2>
          <span className="mdl-gap" />
          <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${onClose}><${ShellIcon} name="x" size=${14} /></button>
        </header>
        <${Fields} saving=${saving}>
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
                    <span className="mdl-option-side">${serviceNamed(stored, model.service)?.label ?? model.service} · ${say(`${model.places.length}곳`, counted(model.places.length, 'place'))}</span>
                  </button>
                `)}
              </div>
            </div>
            <span className="mdl-then" aria-hidden="true"><${ShellIcon} name="chevron" size=${16} /></span>
            <div className="mdl-labelled">
              <span className="mdl-label">${say('새 모델', 'New model')}</span>
              <${ModelPicker}
                uses=${uses}
                calls=${used ? [used.service] : []}
                isPicked=${(service: string, model: string) => draft?.service === service && draft.model === model}
                onPick=${saving.field((ref: ModelRef, wanted: Wanted) => {
                  setChosen(withWanted(withModel(stored, null, ref), wanted))
                  setEffort(wanted.effort ?? KEEP)
                })}
              />
            </div>
          </div>
          ${chosen && !expired && isDescribedByHand(offer) && html`
            <${DescribeField} key=${`${chosen.service}/${chosen.model}`} draft=${chosen} uses=${uses} onChange=${saving.field(setChosen)} />
          `}
          ${used && html`<${Places} used=${used} thinks=${thinks} keeps=${draft !== null && effort === KEEP} />`}
          ${isCleared && html`
            <p className="mdl-hint" data-tone="rest">${say('새 모델은 추론 강도 설정을 지원하지 않아 비웁니다.', 'The new model does not support reasoning effort, so it is left out.')}</p>
          `}
          ${isCleared && thinks.thinkingSwitch && places.some(({ step }) => step.effort === NO_EFFORT) && html`
            <p className="mdl-hint" data-tone="rest">${say('사고 모드를 꺼 둔 단계도 비웁니다. 바꾼 뒤에 다시 끄세요.', 'Steps with thinking off lose that too. Turn it off again afterwards.')}</p>
          `}
          ${thinks && !thinks.thinkingSwitch && places.some(({ step }) => typeof step.thinking === 'boolean') && html`
            <p className="mdl-hint" data-tone="rest">${say('새 모델은 사고 모드를 켜고 끌 수 없어 그 설정을 비웁니다.', 'Thinking cannot be switched for the new model, so that setting is left out.')}</p>
          `}
          ${used && draft && !takesNone && html`
            <div className="mdl-labelled">
              <span className="mdl-label">${say('추론 강도', 'Effort')}</span>
              <${SegmentedControl}
                className="mdl-choices" ariaLabel=${say('추론 강도', 'Effort')} value=${effort} onChange=${saving.field(setEffort)}
                options=${[
                  { value: KEEP, label: say('지금 그대로', 'As it is') },
                  { value: UP_TO_SERVICE, label: resolveCopy(effortWords(null)) },
                  ...(thinks?.efforts ?? ALL_EFFORTS).map((name) => ({ value: name, label: name })),
                ]}
              />
            </div>
          `}
          ${offer?.unverifiedEfforts && html`<p className="mdl-hint">${say(
            `설정에서 허용한 강도는 ${offer.unverifiedEfforts.join(', ')}입니다. 교체에 필요한 강도도 미확인 값으로 추가할 수 있습니다.`,
            `Local allowance includes ${offer.unverifiedEfforts.join(', ')}. A replacement can add other unverified levels.`,
          )}</p>`}
          ${merged > 0 && html`<p className="mdl-hint">${merged === 1
            ? say('똑같아지는 단계 하나가 합쳐집니다.', 'One step comes to be the same as another, so the two are made one.')
            : say(`똑같아지는 단계 ${merged}개가 합쳐집니다.`, `${merged} steps come to be the same as others, so they are made one.`)}</p>`}
          ${accounts.length > 0 && draft && !isSameService && html`<p className="mdl-hint" data-tone="rest">${accountsLeftWords(accounts)}</p>`}
          ${values.length > 0 && draft && !isSameService && html`<p className="mdl-hint" data-tone="rest">${leftBehindWords(values)}</p>`}
          ${values.length > 0 && isSameService && html`
            <div className="mdl-labelled">
              <span className="mdl-label">${say('요청 옵션', 'Request options')}</span>
              <${SegmentedControl}
                className="mdl-choices" ariaLabel=${say('요청 옵션', 'Request options')} value=${dropsValues ? 'drop' : KEEP}
                onChange=${saving.field((next: string) => setDropsValues(next !== KEEP))}
                options=${[{ value: KEEP, label: say('지금 그대로', 'As it is') }, { value: 'drop', label: say('제거', 'Drop them') }]}
              />
            </div>
          `}
          ${expired && html`<p className="ap-field-error" role="alert">${say(
            '설정이 바뀌었습니다. 새 목록에서 모델을 다시 선택하세요.', 'Settings changed. Choose the model again from the new list.',
          )}</p>`}
          ${isSame && html`<p className="ap-field-error" role="alert">${say('같은 모델입니다. 다른 모델을 선택하세요.', 'That is the same model. Choose another one.')}</p>`}
        <//>
        ${draft && html`<${FoundOnPlaces} places=${places} draft=${draft} />`}
        ${draft && html`<${AlsoChanged} edit=${edit} model=${draft} here=${null} />`}
        <${ContextDrops} edit=${edit} />
        <${FormNote} saving=${saving} />
        <div className="mdl-editor-acts">
          <span className="mdl-acts-end">
            <button type="button" className="btn-ghost" onClick=${onClose}>${say('취소', 'Cancel')}</button>
            <${SaveButton}
              saving=${saving} canSave=${canSave}
              label=${replaceWords(places.length, draft)}
            />
          </span>
        </div>
      </form>
    <//>
  `
}
