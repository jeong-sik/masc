/** Says which steps go with an account, before a person agrees to that. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { useModels } from './models-view'
import { emptied } from './only-steps'
import type { ModelPlace } from './parts'
import { modelWords, placeWords, say } from './words'

/** Another list is another question. What stands under this key is drawn anew with it, and so is not pressed for the list before. */
export const keyOf = (places: readonly ModelPlace[]): string => JSON.stringify(places.map((place) => place.in))

/** `bare` are the orders it would leave without a step, which cannot be agreed to. */
export function LostSteps({ places, bare }: { readonly places: readonly ModelPlace[]; readonly bare: readonly string[] }) {
  const { stored } = useModels()
  const [first, ...more] = places
  if (!first) return null
  const [place, model] = [placeWords(first.in), modelWords(first.step)]
  return html`
    <div className="mdl-note-more" role="alert" data-testid="models-account-lost">
      ${bare.length > 0
        ? bare.map((order) => html`<p key=${order}>${say(
            `「${order}」 순서에 부를 모델이 하나도 안 남습니다. 다른 모델을 먼저 넣으세요.`,
            `This would leave “${order}” without a model that can be called. Add another one first.`,
          )}</p>`)
        : html`
          ${more.length === 0
            ? html`<p>${say(
                `${place.ko} ${model.ko}도 같이 빠집니다. 이 계정만 부르는 칸입니다.`,
                `${model.en}, ${place.en}, goes with it. Only this account answers it.`,
              )}</p>`
            : html`
              <p>${say(`이 계정만 부르는 칸 ${places.length}개도 같이 빠집니다.`, `The ${places.length} steps that only this account answers go with it.`)}</p>
              <ul className="mdl-places">
                ${places.map(({ in: at, step }) => html`
                  <li key=${JSON.stringify(at)}><span>${resolveCopy(placeWords(at))}</span><span className="mdl-step-manner">${resolveCopy(modelWords(step))}</span></li>
                `)}
              </ul>
            `}
          ${emptied(stored, 'job', places).length > 0 && html`<p>${say('칸이 다 없어진 작업은 기본 순서를 따릅니다.', 'A job without steps goes by the default order.')}</p>`}
          ${places.some(({ in: at }) => at.kind === 'seat') && html`<p>${say('비게 된 그림 자리는 MASC가 고릅니다.', 'MASC picks a model for an empty image seat.')}</p>`}
        `}
    </div>
  `
}
