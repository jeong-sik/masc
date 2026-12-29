/** Where else a model changes when a save writes something down of it: that is of the model, and not of the step it is chosen in. */

import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import type { Change } from './changes'
import type { Edit } from './edit'
import { offerOf, type Caller, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { callerSpot, placesOfModel, type ModelPlace } from './parts'
import type { ModelRef } from './step-draft'
import { listWords, placeWords, say } from './words'

export type Fact = 'size' | 'tools' | 'efforts' | 'images'

function descriptionOf(before: ModelSettings, edit: Edit | null, { service, model }: ModelRef) {
  const drawn = edit?.draw(before)
  if (!edit || !drawn) return undefined
  return edit.changes(drawn, before).find((change): change is Extract<Change, { change: 'describe_model' }> =>
    change.change === 'describe_model' && change.service === service && change.model === model)
}

/** What the save writes of the model that is not so already. */
export function writtenOf(before: ModelSettings, edit: Edit | null, { service, model }: ModelRef): readonly Fact[] {
  return changedFacts(before, { service, model }, descriptionOf(before, edit, { service, model }))
}

function changedFacts(before: ModelSettings, { service, model }: ModelRef, description: ReturnType<typeof descriptionOf>): readonly Fact[] {
  if (!description) return []
  const offer = offerOf(before, service, model)
  const { max_context: size, tools_support: tools, efforts, images_support: images } = description
  return [
    ...(size !== null && size !== offer?.window ? ['size'] as const : []),
    ...(tools !== undefined && tools !== offer?.takesTools ? ['tools'] as const : []),
    ...(efforts !== undefined ? ['efforts'] as const : []),
    ...(images !== undefined && images !== offer?.takesImages ? ['images'] as const : []),
  ]
}

function factWords(fact: Fact): BilingualCopy {
  switch (fact) {
    case 'size':
      return { ko: '컨텍스트 크기', en: 'context size' }
    case 'tools':
      return { ko: '도구 쓰기', en: 'tools' }
    case 'efforts':
      return { ko: '설정한 추론 강도', en: 'configured effort levels' }
    case 'images':
      return { ko: '이미지 읽기', en: 'images' }
  }
}

/** `here` is where the model is chosen, `null` when that is everywhere it goes. */
export function AlsoChanged({ edit, model, here }: { readonly edit: Edit | null; readonly model: ModelRef; readonly here: Caller | null }) {
  const { stored } = useModels()
  const isHere = ({ in: at }: ModelPlace) => here !== null && callerSpot(at) === callerSpot(here)
  const places = placesOfModel(stored, model.service, model.model).filter((place) => !isHere(place))
  const description = descriptionOf(stored, edit, model)
  const levels = description?.efforts?.join(', ')
  const facts = places.length === 0 ? [] : changedFacts(stored, model, description).map(factWords)
  const names = listWords(places.map((place) => resolveCopy(placeWords(place.in))))
  const notice = facts.length > 0 && html`<p className="mdl-reach" data-testid="models-also-changed">${say(
    `${model.model} 모델에 적는 값(${facts.map(({ ko }) => ko).join(', ')})은 ${names}에도 들어갑니다.`,
    `What is written down of ${model.model} (${facts.map(({ en }) => en).join(', ')}) goes for ${names} too.`,
  )}</p>`
  return html`
    ${levels && html`<p className="mdl-hint" data-testid="models-effort-declaration">${say(
      `${model.model} 모델에서 ${levels} 강도를 허용하도록 저장합니다. 실제 지원 여부는 확인되지 않았습니다.`,
      `Saving ${levels} as allowed efforts for ${model.model}. Provider support is unverified.`,
    )}</p>`}
    ${notice}
  `
}
