/** The accounts, one card for each service. The services nobody uses are folded away. */

import { useEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { areRanked, everyStep, type ModelAccount, type ModelService, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { useNoteSpot } from './save-note'
import { ServiceCard } from './service-card'
import { isAccountFound, sought } from './sought'
import { isUncalled } from './standing-words'
import { counted, say } from './words'

const isUnused = (settings: ModelSettings, account: ModelAccount): boolean => !account.enabled || isUncalled(settings, account)

/** Neither a step nor a person has anything to do with it: no step names it, and it does not ask in which order its accounts go. */
const isLeftAlone = (settings: ModelSettings, service: ModelService): boolean =>
  !service.undecided && service.accounts.every((account) => isUnused(settings, account))
  && !everyStep(settings).some((step) => step.service === service.name)

export function Accounts({ linked }: {
  /** The account a link on another screen led to. */
  readonly linked?: string | undefined
}) {
  const { shown, mayChange } = useModels()
  const noteSpot = useNoteSpot()
  const [all, setAll] = useState(false)
  // Nothing goes away under the hands of a person: what was connected or let go here stays in sight. Before the first
  // order nothing is called yet, and all of them are what there is to see.
  const [foldedAtFirst] = useState(() => {
    const alone = shown.services.filter((service) => isLeftAlone(shown, service))
    return new Set(alone.length < shown.services.length ? alone.flatMap(({ accounts }) => accounts).map(({ name }) => name) : [])
  })
  const list = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (linked === undefined) return
    const row = list.current?.querySelector<HTMLElement>(`[data-account="${CSS.escape(linked)}"]`)
    row?.scrollIntoView({ block: 'center' })
    row?.querySelector<HTMLElement>('button')?.focus({ preventScroll: true })
  }, [linked])
  // A service stays in sight when it has to say that a change was not saved, or when a link led to it.
  const speaks = ({ name, accounts }: ModelService) =>
    noteSpot === `service ${name}` || accounts.some((account) => account.name === linked || noteSpot === `account ${account.name}`)
  const ranked = shown.services.filter(areRanked)
  const folded = shown.services.filter((service) =>
    isLeftAlone(shown, service) && service.accounts.every(({ name }) => foldedAtFirst.has(name)) && !speaks(service))
  const looks = sought.value
  const isFound = (service: ModelService) =>
    looks === null || speaks(service) || service.accounts.some(({ name }) => isAccountFound(looks, shown, name))
  const listed = shown.services.filter((service) => !folded.includes(service))
  const alsoListed = folded.filter((service) => all || (looks !== null && isFound(service)))
  return html`
    <section className="mdl-services" hidden=${looks !== null && !shown.services.some(isFound)} aria-labelledby="mdl-accounts-title">
      <header className="mdl-section-head">
        <h2 id="mdl-accounts-title" tabIndex=${-1}>${say('함께 쓰는 모델 계정', 'Shared model accounts')}</h2>
        ${ranked.length > 0 && html`<p className="mdl-hint">${ranked.some(({ start }) => start === 'BY_KEEPER')
          ? say('한 계정이 안 되면 다음 계정을 씁니다.', 'When one cannot answer, the next one is used.')
          : say('위에 있는 계정부터 쓰고, 안 되면 다음 계정을 씁니다.', 'The one on top is used first. When it cannot answer, the next one is.')}${mayChange && ` ${say('끌어서 순서를 바꿉니다.', 'Drag them to change the order.')}`}</p>`}
      </header>
      <div className="mdl-service-list" ref=${list}>
        ${[...listed, ...alsoListed].map((service) => html`<${ServiceCard} key=${service.name} service=${service} isHidden=${!isFound(service)} linked=${linked} />`)}
      </div>
      ${folded.length > 0 && looks === null && html`
        <button type="button" className="mdl-fold" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
          ${all ? say('쓰지 않는 제공자 접기', 'Hide the services nothing uses') : say(`쓰지 않는 제공자 ${folded.length}개 보기`, `Show ${counted(folded.length, 'service')} nothing uses`)}
        </button>
      `}
    </section>
  `
}
