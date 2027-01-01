import { expect, it } from 'vitest'
import { makeAccount, makeOffer, makeOrder, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import type { ListedModel } from './connect/listed-models'
import type { Listings } from './listings'
import { exactModel, groupsFor, indexModels, NOT_TAKEN, readTyped, unfitServices, type Group, type ModelRow } from './model-groups'
import type { ModelAccount, ModelSettings, ModelUsage } from './model-types'
import { placesOfModel } from './parts'
import { foundApartAt } from './replace-edit'
import { foundApart, withModel } from './step-draft'

const model = (name: string, over: Partial<ListedModel> = {}): ListedModel =>
  ({ model: name, window: 200_000, takesTools: true, takesImages: null, efforts: null, thinkingSwitch: false, ...over })
const accounts = ['a', 'b'].map((name, place) => makeAccount(name, place, { listsModels: true }))
const settings = makeSettings({ services: [makeService('box', accounts, { kind: 'API', offers: [makeOffer('sol'), makeOffer('unsized', { window: null })] })] })
const heard = (...models: readonly (readonly ListedModel[])[]): Listings =>
  new Map(models.map((listed, index) => [accounts[index]?.name ?? '', { kind: 'listed', models: listed }]))
function groups(of: ModelSettings, listings: Listings, query = '', takesLimit = false): readonly Group[] {
  const services = indexModels(of.services, listings)
  return groupsFor(of, 0, services, { typed: readTyped(services, query), uses: ['order'], takesLimit })
}
const modelsIn = (found: readonly Group[]): readonly ModelRow[] => found.flatMap((group) => group.rows).flatMap((row) => (row.kind === 'model' ? [row] : []))
const rows = (listings: Listings): readonly ModelRow[] => modelsIn(groups(settings, listings))

it('lists a shared model once and keeps the common window unknown if one account omitted it', () => {
  const found = rows(heard([model('nova', { window: null })], [model('nova', { window: 128_000 }), model('sol')])).filter((row) => row.model === 'nova')
  expect(found).toMatchObject([{ window: null, listed: { window: null }, foundOn: ['a', 'b'] }])
  expect(rows(heard([model('nova')], [])).find((row) => row.model === 'nova')?.foundOn).toEqual(['a'])
})

it('takes of a model what both accounts let a call do, as either of them can answer it', () => {
  const says = (one: Partial<ListedModel>, other: Partial<ListedModel>) => rows(heard([model('nova', one)], [model('nova', other)])).flatMap(({ listed }) => listed ?? [])
  const full = { window: 200_000, takesTools: true, takesImages: true, efforts: ['low', 'high'], thinkingSwitch: true }
  expect(says(full, { ...full, window: 128_000, takesImages: false, efforts: ['high', 'max'], thinkingSwitch: false }))
    .toMatchObject([{ window: 128_000, takesTools: true, takesImages: false, efforts: ['high'], thinkingSwitch: false }])
  const silent = { ...full, takesTools: null, efforts: null, thinkingSwitch: false }
  expect(says(full, silent)).toMatchObject([{ takesTools: null, efforts: null }])
  // The server lets no effort go to one that has only a switch, whatever the other account takes.
  expect(says(silent, { ...full, efforts: [] })).toMatchObject([{ efforts: [], thinkingSwitch: false }])
})

it('says which account cannot use a model that another one can, and not that nobody can', () => {
  const listings = heard([model('nova'), model('other')], [model('nova', { takesTools: false }), model('mute', { takesTools: false })])
  const labelled = { ...settings, services: settings.services.map((service) => ({ ...service, accounts: service.accounts.map((account) => ({ ...account, label: `label-${account.name}` })) })) }
  const notes = (query: string) => groups(labelled, listings, query).map(({ id, note }) => [id, note?.match(/label-./g) ?? null])
  expect(rows(listings).map((row) => row.model)).not.toContain('nova')
  expect(notes('')).toEqual(expect.arrayContaining([['+a', ['label-b']], ['+b', ['label-b']]]))
  expect(notes('other')).toEqual(expect.arrayContaining([['+a', null]]))
  const elsewhere = (one: ListedModel[]) => groups(settings, heard(one, [model('nova', { takesTools: false })])).find(({ id }) => id === '+b')?.note
  // An account that has nothing but that model does not say that it has none.
  expect(elsewhere([model('nova')])).not.toBe(elsewhere([]))
  expect(elsewhere([model('nova')])).not.toBe(groups(settings, heard([], [])).find(({ id }) => id === '+b')?.note)
  const unfit = (name: string) => unfitServices(indexModels(settings.services, listings), name, ['order']).length
  expect([unfit('nova'), unfit('mute')]).toEqual([0, 1])
})

it('takes the size of a model its service lists without one from the account that says it', () => {
  expect(rows(heard([model('unsized', { window: 262_144 })])).filter((row) => row.model === 'unsized')).toMatchObject([{ window: 262_144, listed: { window: 262_144 } }])
})

it('tells an account whose models are left out of the list from one that has no other', () => {
  const plain = makeSettings({ services: [makeService('box', accounts, { kind: 'API', offers: [makeOffer('sol'), makeOffer('mute', { takesTools: false })] })] })
  const says = (name: string) => groups(plain, heard([model(name)])).find((group) => group.id === '+a')?.note
  expect(says('sol')).toBeTruthy()
  expect(says('mute')).toBeTruthy()
  expect(says('mute')).not.toBe(says('sol'))
})

it('looks up each model of a long list, and does not read the list again for each of them', () => {
  const reads = (count: number): number => {
    let seen = 0
    const long = Array.from({ length: count }, (_, place): ListedModel => ({ ...model(''), get model() { seen += 1; return `m-${place}` } }))
    groups(settings, heard(long, long), 'm-1')
    return seen
  }
  // A list twice as long takes twice the reads. One that is read again for each model takes four times as many, or eight.
  expect(reads(80)).toBeLessThan(3 * reads(40))
})

it('knows of a model found on an account whether the step calls that account', () => {
  const aside = makeSettings({ services: [makeService('box', [makeAccount('a', 0), makeAccount('b', null)], { kind: 'API' })] })
  const found = (...foundOn: readonly string[]) => withModel(aside, null, { service: 'box', model: 'nova', listed: model('nova'), foundOn })
  expect(foundApart(aside, found('b'))).toBe('calls_none')
  expect(foundApart(aside, { ...found('b'), accounts: ['b'] })).toBeNull()
  expect(foundApart(aside, { ...found('b'), accounts: ['a', 'b'] })).toBe('calls_others')
  expect(foundApart(aside, found('a', 'b'))).toBeNull()
})

it('knows it of each step a found model replaces another in: within a service a step keeps the accounts it names', () => {
  const aside = makeSettings({
    services: [makeService('box', [makeAccount('a', 0), makeAccount('b', null)], { kind: 'API' })],
    orders: [makeOrder('main', [['b'], ['a'], null].map((ownAccounts) => makeStep('box', 'sol', { ownAccounts })))],
  })
  const nova = withModel(aside, null, { service: 'box', model: 'nova', listed: model('nova'), foundOn: ['b'] })
  expect(placesOfModel(aside, 'box', 'sol').map((place) => foundApartAt(aside, place, nova))).toEqual([null, 'calls_none', 'calls_none'])
})

it('does not infer a service from the prefix of an offer or an account listing', () => {
  const three = makeSettings({ services: [
    makeService('claude', [makeAccount('one', 0)], { offers: [makeOffer('claude-opus-5-6')] }),
    makeService('codex', [makeAccount('two', 0)], { offers: [makeOffer('gpt-6.2-sol')] }),
    makeService('box', [makeAccount('three', 0)], { kind: 'API' }),
  ] })
  const through = (typed: string, listings: Listings = new Map()) =>
    modelsIn(groups(three, listings, typed)).filter((row) => row.isTyped).map((row) => row.service)
  const services = three.services.map(({ name }) => name)
  expect(through('gpt-nova-7')).toEqual(services)
  expect(through('llama-9', new Map([['three', { kind: 'listed', models: [model('llama-8')] }]]))).toEqual(services)
})

it('prefers a single literal name over a partial match and does not choose between services', () => {
  const offered = makeSettings({ services: [
    makeService('first', [], { offers: [makeOffer('nova-one'), makeOffer('sol')] }),
    makeService('second', [], { offers: [makeOffer('nova'), makeOffer('sol')] }),
  ] })
  const services = indexModels(offered.services, new Map())
  const direct = (name: string) => exactModel(groups(offered, new Map(), name), readTyped(services, name))
  expect(direct('nov')).toBeUndefined()
  expect(direct('nova')?.service).toBe('second')
  expect(direct('sol')).toBeUndefined()
  expect(direct('first sol')?.service).toBe('first')
})

const none: Listings = new Map()
const wide = makeSettings({ services: [
  makeService('claude', [makeAccount('one', 0)], { offers: [makeOffer('opus'), makeOffer('claude-max'), makeOffer('opus-1m')] }),
  makeService('MiniMax', [makeAccount('two', 0)], { offers: [makeOffer('m3', { efforts: ['max'] }), makeOffer('m3-mini', { efforts: ['low'] })] }),
  makeService('box', [makeAccount('three', 0)], { kind: 'API', offers: [makeOffer('unsized', { window: null })] }),
] })
/** The models on the list. The typed name itself, through services that do not list it, only where nothing else is found. */
function modelsOf(found: readonly Group[]): readonly ModelRow[] {
  const every = modelsIn(found)
  const listed = every.filter(({ isTyped }) => !isTyped)
  return listed.length > 0 ? listed : every
}

it.each<[string, string, readonly unknown[]]>([
  ['an effort and a size', 'opus HIGH 128k', [['claude/opus', 'high', null, 128_000], ['claude/opus-1m', 'high', null, 128_000]]],
  ['them the other way round', 'opus 128k high', [['claude/opus', 'high', null, 128_000], ['claude/opus-1m', 'high', null, 128_000]]],
  ['an effort that is in the name', 'claude max', [['claude/claude-max', null, null, null]]],
  ['a size that is in the name', 'opus 1m', [['claude/opus-1m', null, null, null]]],
  ['an effort that is only in the name of the service', 'm3 max', [['MiniMax/m3', 'max', null, null]]],
  ['the size of a model nobody knows it of', 'unsized 64k', [['box/unsized', null, 64_000, null]]],
  ['a name nobody lists', 'nova high 64k', [['?claude', 'high', 64_000, null], ['?MiniMax', 'high', 64_000, null], ['?box', 'high', 64_000, null]]],
  ['a version, which is no size', 'opus 5', []],
])('reads what is typed after a name: %s', (_, query, found) => {
  expect(modelsOf(groups(wide, none, query, true)).map((row) => [row.id, row.wanted.effort, row.wanted.window, row.wanted.limit])).toEqual(found)
})

it('offers nothing in the place of a model that does not take what was typed after its name, and says so', () => {
  // Enter would choose the longer name, or the same one through a service that never heard of it.
  const said = (query: string, takesLimit = false) => {
    const found = groups(wide, none, query, takesLimit)
    return [modelsOf(found).map(({ id }) => id), found.some(({ id, note }) => id === NOT_TAKEN && note !== null)]
  }
  expect(said('m3 low')).toEqual([[], true])
  expect(said('m3-mini low')).toEqual([['MiniMax/m3-mini'], false])
  // An order that stands has a context of its own.
  expect(said('opus 128k')).toEqual([[], true])
  expect(said('opus 128k', true)).toEqual([['claude/opus', 'claude/opus-1m'], false])
  // Not all of the name was typed, so those that take it are left.
  expect(said('mini low')).toEqual([['MiniMax/m3-mini'], false])
})

it('says over the models of a service how much is left of the account with the most, among those that can answer', () => {
  const used = (window: 'FIVE_HOUR' | 'SEVEN_DAY', usedFraction: number, resetsAt: number | null = null): ModelUsage =>
    ({ window, minutes: null, label: null, usedFraction, remaining: null, currency: null, resetsAt, observedAt: 0 })
  const head = (...own: readonly ModelAccount[]) =>
    groups(makeSettings({ services: [makeService('box', own, { offers: [makeOffer('sol')] })] }), new Map())[0]?.head
  const busy = makeAccount('busy', 0, { usage: [used('FIVE_HOUR', 0.1), used('SEVEN_DAY', 0.9)] })
  const free = makeAccount('free', 1, { usage: [used('FIVE_HOUR', 0.6), used('SEVEN_DAY', 0.2)] })
  expect(head(busy, free)).toMatch(/free.*60%/)
  expect(head(busy, { ...free, standing: { state: 'BLOCKED_ACCOUNT', cause: 'WINDOW', until: null } })).toMatch(/busy.*90%/)
  expect(head(busy, { ...free, place: null })).toMatch(/busy.*90%/)
  // What was used of a limit that is filled again by now, nobody knows.
  expect(head({ ...busy, usage: [used('FIVE_HOUR', 0.95, 0), used('SEVEN_DAY', 0.2)] })).toMatch(/20%/)
  expect(head(makeAccount('silent', 0))).not.toMatch(/%/)
})
