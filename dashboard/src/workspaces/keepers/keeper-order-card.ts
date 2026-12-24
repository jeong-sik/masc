/**
 * Which models answer a Keeper, among its settings. A press is saved at once, on the line the Models screen saves on, so
 * it stands apart from the fields that are written together with 「저장」.
 */

import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { Banner, Blocked } from '../models/blocked'
import { KeeperReason } from '../models/keeper-reason'
import { haltOf, type ModelKeeper } from '../models/model-types'
import { modelsRead } from '../models/models-read'
import { useModels } from '../models/models-view'
import { OldWays } from '../models/old-ways'
import { CardNote } from '../models/save-note'
import { UndoBar } from '../models/undo-bar'
import { assignKeepers } from '../models/who-uses-edits'
import { say } from '../models/words'
import { ModelParts } from './model-parts'
import { OrderChoices, type OrderChoice } from './order-choices'

function choiceOf({ order, followsDefault }: ModelKeeper): OrderChoice | null {
  if (followsDefault) return { kind: 'default' }
  return typeof order === 'string' ? { kind: 'order', name: order } : null
}

function KeeperOrder({ name }: { readonly name: string }) {
  const { shown, mayChange, canChange, change } = useModels()
  const keeper = shown.keepers.find((entry) => entry.name === name)
  if (!keeper) return html`<p>${say('모델 설정에서 이 Keeper를 찾지 못했습니다.', 'The model settings do not list this Keeper.')}</p>`
  if (shown.orders.length === 0) {
    if (keeper.outsideOrders) return html`<${OldWays} /><${KeeperReason} name=${name} />`
    return html`
      ${haltOf(shown) !== null && html`<${KeeperReason} name=${name} />`}
      <p>${say('아직 모델 순서가 없습니다. 모델 화면에서 먼저 만드세요.', 'There is no model order yet. Make one on the Models screen first.')}</p>
    `
  }
  return html`
    <${Blocked} />
    <${OrderChoices}
      settings=${shown} chosen=${choiceOf(keeper)} isDisabled=${!canChange}
      onChoose=${mayChange
        ? (choice: OrderChoice) => {
          const order = choice.kind === 'default' ? shown.defaultOrder : choice.name
          if (typeof order === 'string') change(assignKeepers([name], order))
        }
        : null}
    />
    <${CardNote} spot="foot" />
    <${KeeperReason} name=${name} />
    <${UndoBar} />
  `
}

function withoutSettings(trouble: string | null) {
  return trouble === null
    ? html`<p role="status">${say('모델 순서를 읽는 중입니다.', 'Reading the model orders.')}</p>`
    : html`<${Banner}
        text=${`${say('모델 순서를 읽지 못했습니다.', 'Could not read the model orders.')} ${trouble}`.trim()}
        action=${say('다시 읽기', 'Read again')} onAct=${() => { void modelsRead.refresh('manual') }}
      />`
}

export function KeeperOrderCard({ keeperName }: { readonly keeperName: string }) {
  return html`
    <section className="kp-card kp-models" aria-labelledby="keeper-order-title" data-testid="keeper-order-card">
      <div className="kp-card-head">
        <h3 id="keeper-order-title">${say('모델 순서', 'Model order')}</h3>
        <a className="kp-models-link" href=${`#${ROUTE.models}`}>${say('모델 화면에서 고치기', 'Change it on the Models screen')}</a>
      </div>
      <${ModelParts} without=${withoutSettings}><${KeeperOrder} name=${keeperName} /><//>
    </section>
  `
}
