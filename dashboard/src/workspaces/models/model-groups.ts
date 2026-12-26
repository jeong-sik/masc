/** What the list of models shows: those each service offers, those an account said it has when it was asked, and the typed name itself. */

import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import type { ListedModel } from './connect/listed-models'
import type { Listing, Listings } from './listings'
import { canServe, type ModelAccount, type ModelOffer, type ModelService, type ModelSettings, type StepUse } from './model-types'
import { serviceTrouble } from './standing-words'
import type { ModelRef } from './step-draft'
import { accountName, billingWords, counted, say } from './words'

export interface ModelRow extends ModelRef {
  readonly kind: 'model'
  readonly id: string
  readonly label: string
  /** How much it reads at once, `null` when nobody has said. */
  readonly window: number | null
  /** Nobody lists it: a person typed it. */
  readonly isTyped: boolean
  /** The row whose place it has, for a model that was found by pressing that. */
  readonly after: string | null
}

/** An account that can be asked for more. */
export interface MoreRow {
  readonly kind: 'more'
  readonly id: string
  readonly account: string
  /** Why the last try found nothing. */
  readonly listing: Exclude<Listing, { readonly kind: 'listed' }> | null
}

export type Row = ModelRow | MoreRow

export interface Group {
  readonly id: string
  readonly head: string | null
  readonly rows: readonly Row[]
  /** Said in the place of rows that are not there. */
  readonly note: string | null
}

/** Whether a model can do everything it is wanted for. */
const serves = (offer: ModelOffer, uses: readonly StepUse[]): boolean => uses.every((use) => canServe(offer, use))

/** Said of models that do not serve. `which` they are has its particle already. */
function cannotWords({ ko, en }: BilingualCopy, use: StepUse): string {
  switch (use) {
    case 'order':
      return say(`${ko} 도구를 쓰지 못합니다.`, `${en} cannot use tools.`)
    case 'job':
      return say(`${ko} 이 일을 할 수 없습니다.`, `${en} cannot do this.`)
    case 'reads_images':
      return say(`${ko} 이미지를 읽지 못합니다.`, `${en} cannot read images.`)
    case 'makes_images':
      return say(`${ko} 이미지를 만들지 못합니다.`, `${en} cannot make images.`)
  }
}

/** The use that none of them serves, which says the most of why they are left out. */
const lackOf = (offers: readonly ModelOffer[], uses: readonly StepUse[]): StepUse => uses.find((use) => offers.every((offer) => !canServe(offer, use))) ?? 'job'

export const plain = (text: string): string => text.toLowerCase().replace(/[-._]/g, '')

function finds(query: string, service: ModelService, model: string): boolean {
  const text = plain(`${model} ${service.name} ${service.label}`)
  return query.split(/\s+/).every((word) => text.includes(plain(word)))
}

/** A model of a service that cannot answer now can be put in all the same, and that is said before. */
function serviceHead(service: ModelService, now: number): string {
  const billings = [...new Set(service.accounts.map((account) => account.billing))].map((billing) => resolveCopy(billingWords(billing)))
  const trouble = serviceTrouble(service, now)
  return [service.label, ...billings, ...(trouble ? [resolveCopy(trouble)] : [])].join(' · ')
}

/** What an account said of a model, in the shape of an offer. What it does not say, the person is asked once the model is chosen. */
const asOffer = (listed: ListedModel): ModelOffer => ({ ...listed, takesTools: listed.takesTools ?? true, makesImages: null, described: false })

/** As the server has it for a step that can come to either account: where one of them does not say, no list is of both. A model that takes none on one takes none. */
const effortsOfBoth = (one: ListedModel['efforts'], other: ListedModel['efforts']): ListedModel['efforts'] =>
  one && other ? one.filter((effort) => other.includes(effort)) : (one ?? other)?.length === 0 ? [] : null

/** What two accounts say of one model, as far as both let a call go: either of them can be the one that answers. */
function bothSay(one: ListedModel, other: ListedModel): ListedModel {
  const both = (a: boolean | null, b: boolean | null) => (a === false || b === false ? false : a === null || b === null ? null : true)
  return {
    model: one.model,
    window: one.window === null || other.window === null ? one.window ?? other.window : Math.min(one.window, other.window),
    takesTools: both(one.takesTools, other.takesTools),
    takesImages: both(one.takesImages, other.takesImages),
    efforts: effortsOfBoth(one.efforts, other.efforts),
    thinkingSwitch: one.thinkingSwitch && other.thinkingSwitch,
  }
}

/** The accounts of the service that have the model, each with what it says of it. */
const sayingsOf = ({ accounts }: ModelService, listings: Listings, model: string): readonly { readonly name: string; readonly listed: ListedModel }[] =>
  accounts.flatMap(({ name }) => {
    const listing = listings.get(name)
    const listed = listing?.kind === 'listed' ? listing.models.find((entry) => entry.model === model) : undefined
    return listed ? [{ name, listed }] : []
  })

/** What all of them say of it together. */
function saidOf(service: ModelService, listings: Listings, model: string): { readonly foundOn: readonly string[]; readonly said: ListedModel | null } {
  const each = sayingsOf(service, listings, model)
  const [first, ...rest] = each.map(({ listed }) => listed)
  return { foundOn: each.map(({ name }) => name), said: first ? rest.reduce(bothSay, first) : null }
}

/** A model that some accounts cannot use for what it is wanted, while another one can. */
interface PartlyFit {
  readonly model: string
  readonly accounts: readonly string[]
  readonly lack: StepUse
}

function partlyFit(service: ModelService, listings: Listings, model: string, uses: readonly StepUse[]): PartlyFit | null {
  if (service.offers.some((offer) => offer.model === model)) return null
  const each = sayingsOf(service, listings, model)
  const cannot = each.filter(({ listed }) => !serves(asOffer(listed), uses))
  return cannot.length === 0 || cannot.length === each.length ? null
    : { model, accounts: cannot.map(({ name }) => name), lack: lackOf(cannot.map(({ listed }) => asOffer(listed)), uses) }
}

/** Models that the same accounts cannot use for the same reason are told together. */
function partlyWords(settings: ModelSettings, partly: readonly PartlyFit[]): readonly string[] {
  const reasonOf = ({ accounts, lack }: PartlyFit) => JSON.stringify([accounts, lack])
  return [...new Set(partly.map(reasonOf))].flatMap((reason) => {
    const those = partly.filter((one) => reasonOf(one) === reason)
    const [first] = those
    if (!first) return []
    const on = first.accounts.map((account) => accountName(settings, account))
    const [ko, en] = those.length === 1 ? [`${first.model} 모델은`, first.model] : [`모델 ${those.length}개는`, `${those.length} models`]
    return cannotWords({ ko: `${ko} ${on.map((name) => name.ko).join(', ')} 계정에서는`, en: `On the ${on.map((name) => name.en).join(', the ')}, ${en}` }, first.lack)
  })
}

interface Found {
  readonly account: ModelAccount
  readonly models: readonly ListedModel[]
}

/** The models each account has that nothing before it lists. */
function foundIn(service: ModelService, listings: Listings): readonly Found[] {
  const { accounts, offers } = service
  const known = new Set(offers.map(({ model }) => model))
  return accounts.flatMap((account): readonly Found[] => {
    const listing = listings.get(account.name)
    if (listing?.kind !== 'listed') return []
    const own = listing.models.filter(({ model }) => !known.has(model))
    for (const { model } of own) known.add(model)
    return [{ account, models: own.flatMap(({ model }) => saidOf(service, listings, model).said ?? []) }]
  })
}

const rowId = (service: string, model: string): string => `${service}/${model}`
const moreId = (account: string): string => `+${account}`

function offered(service: ModelService, now: number, listings: Listings, query: string, uses: readonly StepUse[]): readonly Group[] {
  const rows = service.offers
    .filter((offer) => serves(offer, uses) && finds(query, service, offer.model))
    .map(({ model, window }): ModelRow => {
      // One the service lists without its size. An account that was asked can have said it.
      const said = typeof window === 'number' ? null : saidOf(service, listings, model).said
      const listed = typeof said?.window === 'number' ? said : null
      return {
        kind: 'model', id: rowId(service.name, model), label: model, service: service.name, model, window: window ?? listed?.window ?? null, listed, isTyped: false, after: null,
      }
    })
  return rows.length > 0 ? [{ id: service.name, head: serviceHead(service, now), rows, note: null }] : []
}

/** Each account that can say more: the row that asks it, and what it said in the place of that. */
function more(settings: ModelSettings, service: ModelService, listings: Listings, query: string, uses: readonly StepUse[]): readonly Group[] {
  const found = foundIn(service, listings)
  return service.accounts.filter(({ enabled, listsModels }) => enabled && listsModels).map(({ name }): Group => {
    const id = moreId(name)
    const listing = listings.get(name) ?? null
    if (listing?.kind !== 'listed') return { id, head: null, rows: [{ kind: 'more', id, account: name, listing }], note: null }
    const own = found.find(({ account }) => account.name === name)?.models ?? []
    const fit = own.filter((listed) => serves(asOffer(listed), uses))
    const partly = listing.models.flatMap(({ model }) => partlyFit(service, listings, model, uses) ?? [])
    // Of those the service lists too, the list above leaves out what does not serve.
    const unfit = listing.models
      .filter(({ model }) => !partly.some((one) => one.model === model))
      .map((listed) => known(service, listings, listed.model) ?? asOffer(listed))
      .filter((offer) => !serves(offer, uses))
    // Told where the row of the model was before the other account was asked, and by an account that has nothing else to tell.
    const ownPartly = partly.filter(({ model }) => own.some((listed) => listed.model === model))
    const toTell = fit.length + ownPartly.length > 0 ? ownPartly : partly
    const count = fit.length + toTell.length
    const rows = fit
      .filter(({ model }) => finds(query, service, model))
      .map((listed): ModelRow => ({
        kind: 'model', id: rowId(service.name, listed.model), label: listed.model, service: service.name, model: listed.model,
        window: listed.window, listed, foundOn: saidOf(service, listings, listed.model).foundOn, isTyped: false, after: id,
      }))
    const { ko, en } = accountName(settings, name)
    const said = partlyWords(settings, toTell.filter(({ model }) => finds(query, service, model)))
    return {
      id,
      head: say(`${ko} 계정에서 찾은 모델`, `Found on the ${en}`),
      rows,
      note: said.length > 0 ? said.join(' ')
        : count === 0 && unfit.length > 0 ? cannotWords({ ko: `찾은 모델 ${unfit.length}개는`, en: `The ${counted(unfit.length, 'model')} found` }, lackOf(unfit, uses))
        : count === 0 ? say('위의 목록에 없는 모델은 없습니다.', 'It has none that is not on the list above.')
        : rows.length === 0 ? say(`찾은 모델 ${count}개 가운데 맞는 것이 없습니다.`, `None of the ${count} found matches.`) : null,
    }
  })
}

/** What a service, or an account of it that was asked, says of a model by its very name. */
function known(service: ModelService, listings: Listings, model: string): ModelOffer | undefined {
  return service.offers.find((offer) => offer.model === model)
    ?? foundIn(service, listings).flatMap(({ models }) => models).filter((listed) => listed.model === model).map(asOffer)[0]
}

/** The services that list a model that cannot do what one is wanted for, whichever account is called. */
export const unfitServices = (services: readonly ModelService[], listings: Listings, model: string, uses: readonly StepUse[]): readonly ModelService[] =>
  services.filter((service) => {
    const offer = known(service, listings, model)
    return offer !== undefined && !serves(offer, uses) && partlyFit(service, listings, model, uses) === null
  })

/** What stands before the first dash of a name. The models of one maker mostly share it. */
const family = (model: string): string | undefined => model.split('-', 1)[0]

function hasKinOf({ offers, accounts }: ModelService, listings: Listings, model: string): boolean {
  const heard = accounts.flatMap(({ name }) => {
    const listing = listings.get(name)
    return listing?.kind === 'listed' ? listing.models.map((listed) => listed.model) : []
  })
  return [...offers.map((offer) => offer.model), ...heard].some((name) => family(name) === family(model))
}

/**
 * The models that match, and at the end the typed text itself through each service that does not list it: it may still
 * take it. The first of those is what Enter chooses: a service of `calls` that has others of its family, any other of
 * `calls`, and only then the rest.
 */
export function groupsFor(
  settings: ModelSettings, now: number, listings: Listings, query: string, uses: readonly StepUse[], calls: readonly string[] = [],
): readonly Group[] {
  const { services } = settings
  const typed = query.trim()
  const kin = services.filter((service) => hasKinOf(service, listings, typed)).map(({ name }) => name)
  const near = [...calls.filter((name) => kin.includes(name)), ...calls, ...kin, ...services.map(({ name }) => name)]
  const others = typed.length < 2 || /\s/.test(typed) ? [] : services
    .filter((service) => !known(service, listings, typed))
    .sort((one, other) => near.indexOf(one.name) - near.indexOf(other.name))
  return [
    ...services.flatMap((service) => offered(service, now, listings, query, uses)),
    ...services.flatMap((service) => more(settings, service, listings, query, uses)),
    ...(others.length === 0 ? [] : [{
      id: '',
      head: say('목록에 없는 이름으로 호출하기', 'Call it by this name'),
      rows: others.map(({ name, label }): ModelRow => ({
        kind: 'model', id: `?${name}`, label: say(`${label} 제공자로`, `Through ${label}`), service: name, model: typed, window: null, isTyped: true, after: null,
      })),
      note: null,
    }]),
  ]
}
