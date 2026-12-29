/** What the list of models shows: those each service offers, those an account said it has when it was asked, and the typed name itself. */

import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import type { ListedModel } from './connect/listed-models'
import type { Listing, Listings } from './listings'
import { canServe, type ModelOffer, type ModelService, type ModelSettings, type StepUse } from './model-types'
import { serviceTrouble } from './standing-words'
import { howItThinks, takesEffort, type ModelRef, type Wanted } from './step-draft'
import { isEffort, readings, type Typed } from './typed-words'
import { roomWords } from './usage-lines'
import { accountName, billingWords, counted, say, tokenWords } from './words'

export interface ModelRow extends ModelRef {
  readonly kind: 'model'
  readonly id: string
  readonly label: string
  /** How much it reads at once, `null` when nobody has said. */
  readonly window: number | null
  /** What was typed after the name. */
  readonly wanted: Wanted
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

/** What is looked for. */
export interface Search {
  readonly typed: Typed
  /** Everything the model is wanted for. */
  readonly uses: readonly StepUse[]
  /** Whether a size typed after a model whose own is known goes for the order it is put in. */
  readonly takesLimit: boolean
}

/** The use that none of them serves, which says the most of why they are left out. */
const lackOf = (offers: readonly ModelOffer[], uses: readonly StepUse[]): StepUse => uses.find((use) => offers.every((offer) => !canServe(offer, use))) ?? 'job'

export const plain = (text: string): string => text.toLowerCase().replace(/[-._]/g, '')

/** Whether a word that can be an effort or a size is in the model's own name. An effort is only where it stands by itself, as in `claude-max`: the `max` of MiniMax names no model. */
const isOfTheName = (word: string, model: string): boolean =>
  isEffort(word) ? model.toLowerCase().split(/[^a-z0-9]+/).includes(word.toLowerCase()) : plain(model).includes(plain(word))

function finds({ name, doubtful }: Typed, service: ModelService, model: string): boolean {
  const text = plain(`${model} ${service.name} ${service.label}`)
  return name.split(/\s+/).every((word) => text.includes(plain(word))) && doubtful.every((word) => isOfTheName(word, model))
}

/** A model of a service that cannot answer now can be put in all the same, and that is said before. Of one that can, how much is left. */
function serviceHead(service: ModelService, now: number): string {
  const billings = [...new Set(service.accounts.map((account) => account.billing))].map((billing) => resolveCopy(billingWords(billing)))
  const trouble = serviceTrouble(service, now)
  const stands = trouble ? resolveCopy(trouble) : roomWords(service, now)
  return [service.label, ...billings, ...(stands ? [stands] : [])].join(' · ')
}

/** What an account said of a model, in the shape of an offer. What it does not say, the person is asked once the model is chosen. */
const asOffer = (listed: ListedModel): ModelOffer => ({ ...listed, unverifiedEfforts: null, takesTools: listed.takesTools ?? true, makesImages: null, described: false })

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

/** What an account says of a model it has. */
interface Saying {
  readonly name: string
  readonly listed: ListedModel
}

/**
 * A service with what it lists and what its accounts said, by the name of the model. It is made once for an answer:
 * an account can have hundreds of models, and a key press looks for each of them.
 */
export interface ServiceIndex {
  readonly service: ModelService
  readonly listings: Listings
  readonly offers: ReadonlyMap<string, ModelOffer>
  /** The accounts that have the model, each with what it says of it. */
  readonly sayings: ReadonlyMap<string, readonly Saying[]>
  /** The models each account has that nothing before it lists, by the name of the account. */
  readonly found: ReadonlyMap<string, readonly ListedModel[]>
}

/** The accounts that have a model, and what all of them say of it together. */
function saidOf({ sayings }: Pick<ServiceIndex, 'sayings'>, model: string): { readonly foundOn: readonly string[]; readonly said: ListedModel | null } {
  const each = sayings.get(model) ?? []
  const [first, ...rest] = each.map(({ listed }) => listed)
  return { foundOn: each.map(({ name }) => name), said: first ? rest.reduce(bothSay, first) : null }
}

/** The first of each name. */
const byName = <T extends { readonly model: string }>(models: readonly T[]): ReadonlyMap<string, T> =>
  new Map([...models].reverse().map((one) => [one.model, one]))

export const indexModels = (services: readonly ModelService[], listings: Listings): readonly ServiceIndex[] => services.map((service) => {
  const lists = service.accounts.flatMap(({ name }) => {
    const listing = listings.get(name)
    return listing?.kind === 'listed' ? [{ name, models: listing.models }] : []
  })
  const sayings = new Map<string, readonly Saying[]>()
  for (const { name, models } of lists) {
    for (const [model, listed] of byName(models)) sayings.set(model, [...(sayings.get(model) ?? []), { name, listed }])
  }
  const offers = byName(service.offers)
  const known = new Set(offers.keys())
  const found = new Map(lists.map(({ name, models }) => {
    const own = models.filter(({ model }) => !known.has(model))
    for (const { model } of own) known.add(model)
    return [name, own.flatMap(({ model }) => saidOf({ sayings }, model).said ?? [])]
  }))
  return { service, listings, offers, sayings, found }
})

/** A model that some accounts cannot use for what it is wanted, while another one can. */
interface PartlyFit {
  readonly model: string
  readonly accounts: readonly string[]
  readonly lack: StepUse
}

function partlyFit(index: ServiceIndex, model: string, uses: readonly StepUse[]): PartlyFit | null {
  if (index.offers.has(model)) return null
  const each = index.sayings.get(model) ?? []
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

const rowId = (service: string, model: string): string => `${service}/${model}`
const moreId = (account: string): string => `+${account}`
/** The group that says why a model which was named is not on the list. */
export const NOT_TAKEN = '!'

function wantedOf({ typed: { effort, window } }: Search, size: number | null): Wanted {
  return size === null ? { effort, window, limit: null } : { effort, window: null, limit: window }
}

function offered(index: ServiceIndex, now: number, search: Search): readonly Group[] {
  const { service } = index
  const rows = service.offers
    .filter((offer) => serves(offer, search.uses) && finds(search.typed, service, offer.model))
    .map(({ model, window, unverifiedEfforts }): ModelRow => {
      // A fresh account listing can supply a missing size or limit a local allowance.
      const said = typeof window === 'number' && !unverifiedEfforts ? null : saidOf(index, model).said
      const listed = typeof said?.window === 'number' || (unverifiedEfforts && said?.efforts) ? said : null
      const size = window ?? listed?.window ?? null
      return {
        kind: 'model', id: rowId(service.name, model), label: model, service: service.name, model, window: size, wanted: wantedOf(search, size), listed, isTyped: false, after: null,
      }
    })
  return rows.length > 0 ? [{ id: service.name, head: serviceHead(service, now), rows, note: null }] : []
}

const namesOf = (models: readonly { readonly model: string }[]): ReadonlySet<string> => new Set(models.map(({ model }) => model))

/** Each account that can say more: the row that asks it, and what it said in the place of that. */
function more(settings: ModelSettings, index: ServiceIndex, search: Search): readonly Group[] {
  const { service, listings, found } = index
  const { typed, uses } = search
  return service.accounts.filter(({ enabled, listsModels }) => enabled && listsModels).map(({ name }): Group => {
    const id = moreId(name)
    const listing = listings.get(name) ?? null
    if (listing?.kind !== 'listed') return { id, head: null, rows: [{ kind: 'more', id, account: name, listing }], note: null }
    const own = found.get(name) ?? []
    const fit = own.filter((listed) => serves(asOffer(listed), uses))
    const partly = listing.models.flatMap(({ model }) => partlyFit(index, model, uses) ?? [])
    const partlyNames = namesOf(partly)
    // Of those the service lists too, the list above leaves out what does not serve.
    const unfit = listing.models
      .filter(({ model }) => !partlyNames.has(model))
      .map((listed) => known(index, listed.model) ?? asOffer(listed))
      .filter((offer) => !serves(offer, uses))
    // Told where the row of the model was before the other account was asked, and by an account that has nothing else to tell.
    const ownNames = namesOf(own)
    const ownPartly = partly.filter(({ model }) => ownNames.has(model))
    const toTell = fit.length + ownPartly.length > 0 ? ownPartly : partly
    const count = fit.length + toTell.length
    const rows = fit
      .filter(({ model }) => finds(typed, service, model))
      .map((listed): ModelRow => ({
        kind: 'model', id: rowId(service.name, listed.model), label: listed.model, service: service.name, model: listed.model,
        window: listed.window, wanted: wantedOf(search, listed.window), listed, foundOn: saidOf(index, listed.model).foundOn, isTyped: false, after: id,
      }))
    const { ko, en } = accountName(settings, name)
    const said = partlyWords(settings, toTell.filter(({ model }) => finds(typed, service, model)))
    return {
      id,
      head: say(`${ko} 계정에서 찾은 모델`, `Found on the ${en}`),
      rows,
      note: listing.models.length === 0 ? say('이 계정에서 받은 모델 목록이 비어 있습니다.', 'This account returned an empty model list.')
        : said.length > 0 ? said.join(' ')
        : count === 0 && unfit.length > 0 ? cannotWords({ ko: `찾은 모델 ${unfit.length}개는`, en: `The ${counted(unfit.length, 'model')} found` }, lackOf(unfit, uses))
        : count === 0 ? say('위의 목록에 없는 모델은 없습니다.', 'It has none that is not on the list above.')
        : rows.length === 0 ? say(`찾은 모델 ${count}개 가운데 맞는 것이 없습니다.`, `None of the ${count} found matches.`) : null,
    }
  })
}

/** What a service, or an account of it that was asked, says of a model by its very name. */
function known(index: ServiceIndex, model: string): ModelOffer | undefined {
  const { said } = saidOf(index, model)
  return index.offers.get(model) ?? (said ? asOffer(said) : undefined)
}

/** The services that list a model that cannot do what one is wanted for, whichever account is called. */
export const unfitServices = (services: readonly ServiceIndex[], model: string, uses: readonly StepUse[]): readonly ModelService[] =>
  services.flatMap((index) => {
    const offer = known(index, model)
    return offer !== undefined && !serves(offer, uses) && partlyFit(index, model, uses) === null ? [index.service] : []
  })

/** What stands before the first dash of a name. The models of one maker mostly share it. */
const family = (model: string): string | undefined => model.split('-', 1)[0]

const hasKinOf = ({ offers, sayings }: ServiceIndex, model: string): boolean =>
  [...offers.keys(), ...sayings.keys()].some((name) => family(name) === family(model))

/** What was typed, read with the longest name that finds a model. */
export function readTyped(services: readonly ServiceIndex[], text: string): Typed {
  const [whole, ...shorter] = readings(text)
  const isNamed = (typed: Typed) =>
    services.some(({ service, offers, sayings }) => [...offers.keys(), ...sayings.keys()].some((model) => finds(typed, service, model)))
  return shorter.length === 0 ? whole : [whole, ...shorter].find(isNamed) ?? shorter.at(-1) ?? whole
}

/** Whether a model takes what was typed after its name. */
const takesWanted = (settings: ModelSettings, { typed, takesLimit }: Search, row: ModelRow): boolean =>
  (typed.effort === null || takesEffort(howItThinks(settings, row), typed.effort)) && (row.wanted.limit === null || takesLimit)

/** Whether the whole name of a model was typed, with or without its maker. */
function isNamedInFull({ name }: Typed, model: string): boolean {
  const full = model.toLowerCase()
  return name.toLowerCase().split(/\s+/).some((word) => word === full || word === full.split('/').at(-1))
}

/** Why a model that was named is not on the list. */
function notTakenWords(settings: ModelSettings, { typed }: Search, row: ModelRow): string {
  const { efforts } = howItThinks(settings, row)
  if (typed.effort !== null && !takesEffort(howItThinks(settings, row), typed.effort)) {
    return efforts && efforts.length > 0
      ? say(`${row.model} 모델이 지원하는 추론 강도는 ${efforts.join(', ')}입니다.`, `${row.model} supports these reasoning efforts: ${efforts.join(', ')}.`)
      : say(`${row.model} 모델은 추론 강도를 정할 수 없습니다.`, `${row.model} does not support reasoning effort.`)
  }
  const size = row.window === null ? '' : tokenWords(row.window)
  return say(
    `${row.model} 모델의 컨텍스트는 ${size}입니다. 더 적게 쓰는 것은 순서의 컨텍스트에서 정합니다.`,
    `The context of ${row.model} is ${size}. How much of it is used is set on the order.`,
  )
}

/**
 * The models that match, and at the end the typed name itself through each service that does not list it: it may still
 * take it. The first of those is what Enter chooses: a service of `calls` that has others of its family, any other of
 * `calls`, and only then the rest.
 *
 * In place of a model that does not take what was typed after its name nothing else is offered, as Enter would choose
 * it. When that model was named in full, this goes for those with a longer name too.
 */
export function groupsFor(
  settings: ModelSettings, now: number, services: readonly ServiceIndex[], search: Search, calls: readonly string[] = [],
): readonly Group[] {
  const { typed } = search
  const listed = [
    ...services.flatMap((index) => offered(index, now, search)),
    ...services.flatMap((index) => more(settings, index, search)),
  ]
  const passed = listed.flatMap(({ rows }) => rows).filter((row): row is ModelRow => row.kind === 'model' && !takesWanted(settings, search, row))
  const inFull = passed.find(({ model }) => isNamedInFull(typed, model))
  const isLeft = (row: Row) => row.kind === 'more' || (!passed.includes(row) && (!inFull || isNamedInFull(typed, row.model)))
  const left = listed.map((group) => ({ ...group, rows: group.rows.filter(isLeft) })).filter(({ rows, note }) => rows.length > 0 || note !== null)
  const [first] = inFull ? [inFull] : passed
  if (first) {
    const isGone = !left.some(({ rows }) => rows.some(({ kind }) => kind === 'model'))
    return isGone ? [{ id: NOT_TAKEN, head: null, rows: [], note: notTakenWords(settings, search, first) }, ...left] : left
  }
  const kin = services.filter((index) => hasKinOf(index, typed.name)).map(({ service }) => service.name)
  const near = [...calls.filter((name) => kin.includes(name)), ...calls, ...kin, ...services.map(({ service }) => service.name)]
  const others = typed.name.length < 2 || /\s/.test(typed.name) ? [] : services
    .filter((index) => !known(index, typed.name))
    .map(({ service }) => service)
    .sort((one, other) => near.indexOf(one.name) - near.indexOf(other.name))
    .map(({ name, label }): ModelRow => ({
      kind: 'model', id: `?${name}`, label: say(`${label} 제공자로`, `Through ${label}`), service: name, model: typed.name, window: null,
      wanted: wantedOf(search, null), isTyped: true, after: null,
    }))
    .filter((row) => takesWanted(settings, search, row))
  return others.length === 0 ? left : [...left, { id: '', head: say('목록에 없는 이름으로 호출하기', 'Call it by this name'), rows: others, note: null }]
}
