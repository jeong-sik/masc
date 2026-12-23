/** What the list of models shows: those each service offers, those an account said it has when it was asked, and the typed name itself. */

import { resolveCopy } from '../../lib/copy'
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

/** Said of the models an account has that do not serve. `count` of them were found. */
function unfitWords(count: number, use: StepUse): string {
  const models = `찾은 모델 ${count}개`
  switch (use) {
    case 'order':
      return say(`${models}는 도구를 쓰지 못합니다.`, `The ${counted(count, 'model')} found cannot use tools.`)
    case 'job':
      return say(`${models}는 이 일을 할 수 없습니다.`, `The ${counted(count, 'model')} found cannot do this.`)
    case 'reads_images':
      return say(`${models}는 그림을 읽지 못합니다.`, `The ${counted(count, 'model')} found cannot read images.`)
    case 'makes_images':
      return say(`${models}는 그림을 만들지 못합니다.`, `The ${counted(count, 'model')} found cannot make images.`)
  }
}

const plain = (text: string): string => text.toLowerCase().replace(/[-._]/g, '')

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

/** What two accounts say of one model, as far as both let a call go: either of them can be the one that answers. */
function bothSay(one: ListedModel, other: ListedModel): ListedModel {
  const both = (a: boolean | null, b: boolean | null) => (a === false || b === false ? false : a === null || b === null ? null : true)
  return {
    model: one.model,
    window: one.window === null || other.window === null ? one.window ?? other.window : Math.min(one.window, other.window),
    takesTools: both(one.takesTools, other.takesTools),
    takesImages: both(one.takesImages, other.takesImages),
    efforts: one.efforts && other.efforts && one.efforts.filter((effort) => other.efforts?.includes(effort)),
    thinkingSwitch: one.thinkingSwitch && other.thinkingSwitch,
  }
}

/** The accounts of the service that have said they have the model, and what they say of it. */
function saidOf({ accounts }: ModelService, listings: Listings, model: string): { readonly foundOn: readonly string[]; readonly said: ListedModel | null } {
  const each = accounts.flatMap(({ name }) => {
    const listing = listings.get(name)
    const listed = listing?.kind === 'listed' ? listing.models.find((entry) => entry.model === model) : undefined
    return listed ? [{ name, listed }] : []
  })
  const [first, ...rest] = each.map(({ listed }) => listed)
  return { foundOn: each.map(({ name }) => name), said: first ? rest.reduce(bothSay, first) : null }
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
    // Of those the service lists too, the list above leaves out what does not serve.
    const unfit = listing.models.map((listed) => known(service, listings, listed.model) ?? asOffer(listed)).filter((offer) => !serves(offer, uses))
    const lacking = uses.find((use) => unfit.every((offer) => !canServe(offer, use))) ?? 'job'
    const rows = fit
      .filter(({ model }) => finds(query, service, model))
      .map((listed): ModelRow => ({
        kind: 'model', id: rowId(service.name, listed.model), label: listed.model, service: service.name, model: listed.model,
        window: listed.window, listed, foundOn: saidOf(service, listings, listed.model).foundOn, isTyped: false, after: id,
      }))
    const { ko, en } = accountName(settings, name)
    return {
      id,
      head: say(`${ko} 계정에서 찾은 모델`, `Found on ${en}`),
      rows,
      note: fit.length === 0 && unfit.length > 0 ? unfitWords(unfit.length, lacking)
        : fit.length === 0 ? say('위의 목록에 없는 모델은 없습니다.', 'It has none that is not on the list above.')
        : rows.length === 0 ? say(`찾은 모델 ${fit.length}개 가운데 맞는 것이 없습니다.`, `None of the ${fit.length} found matches.`) : null,
    }
  })
}

/** What a service, or an account of it that was asked, says of a model by its very name. */
function known(service: ModelService, listings: Listings, model: string): ModelOffer | undefined {
  return service.offers.find((offer) => offer.model === model)
    ?? foundIn(service, listings).flatMap(({ models }) => models).filter((listed) => listed.model === model).map(asOffer)[0]
}

/** The services that list a model that cannot do what one is wanted for. */
export const unfitServices = (services: readonly ModelService[], listings: Listings, model: string, uses: readonly StepUse[]): readonly ModelService[] =>
  services.filter((service) => {
    const offer = known(service, listings, model)
    return offer !== undefined && !serves(offer, uses)
  })

/** The models that match, and at the end the typed text itself through each service that does not list it: it may still take it. */
export function groupsFor(settings: ModelSettings, now: number, listings: Listings, query: string, uses: readonly StepUse[]): readonly Group[] {
  const { services } = settings
  const typed = query.trim()
  const others = typed.length < 2 || /\s/.test(typed) ? [] : services.filter((service) => !known(service, listings, typed))
  return [
    ...services.flatMap((service) => offered(service, now, listings, query, uses)),
    ...services.flatMap((service) => more(settings, service, listings, query, uses)),
    ...(others.length === 0 ? [] : [{
      id: '',
      head: say('목록에 없는 이름으로 부르기', 'Call it by this name'),
      rows: others.map(({ name, label }): ModelRow => ({
        kind: 'model', id: `?${name}`, label: say(`${label} 서비스로`, `Through ${label}`), service: name, model: typed, window: null, isTyped: true, after: null,
      })),
      note: null,
    }]),
  ]
}
