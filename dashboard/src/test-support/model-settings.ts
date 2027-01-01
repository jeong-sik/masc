import type {
  ModelAccount, ModelCall, ModelJob, ModelKeeper, ModelOffer, ModelOrder, ModelService, ModelSettings, ModelStep,
} from '../workspaces/models/model-types'
import type { ModelsView } from '../workspaces/models/models-view'

/** Model settings for tests. The names are made up. */

export function makeCall(account: string, standing: ModelCall['standing'], enabled = true): ModelCall {
  return { account, enabled, standing }
}

export function makeStep(service: string, model: string, over: Partial<ModelStep> = {}): ModelStep {
  return { service, model, effort: null, thinking: null, ownAccounts: null, request: [], window: 200_000, calls: [], refusal: null, ...over }
}

export function makeOrder(name: string, steps: readonly ModelStep[], over: Partial<ModelOrder> = {}): ModelOrder {
  return {
    name,
    contextLimit: null,
    window: 200_000,
    steps,
    answersNow: { step: 0, account: 'a' },
    resumesAt: null,
    spareUnreached: [],
    takesSpare: true,
    goesOnToSpare: false,
    ...over,
  }
}

export function makeJob(name: string, steps: readonly ModelStep[], over: Partial<ModelJob> = {}): ModelJob {
  return { name, description: null, required: false, enabled: true, maxOutputTokens: null, followsDefault: false, steps, lacks: null, answersNow: null, resumesAt: null, ...over }
}

export function makeAccount(name: string, place: number | null, over: Partial<ModelAccount> = {}): ModelAccount {
  return {
    name,
    label: name,
    place,
    enabled: true,
    billing: 'SUBSCRIPTION',
    login: null,
    loginCommand: null,
    sameLoginAs: [],
    scopeId: null,
    routeRevision: `route-${name}`,
    standing: { state: 'VERIFIED', cause: null, until: null },
    accountFactNotedAt: null,
    usage: [],
    maxConcurrent: null,
    listsModels: false,
    ...over,
  }
}

export function makeOffer(model: string, over: Partial<ModelOffer> = {}): ModelOffer {
  return { model, window: 200_000, efforts: ['low', 'high'], unverifiedEfforts: null, thinkingSwitch: false, takesTools: true, takesImages: null, makesImages: null, described: false, ...over }
}

export function makeService(name: string, accounts: readonly ModelAccount[], over: Partial<ModelService> = {}): ModelService {
  return { name, label: name, kind: 'CLIENT', start: 'FIRST', accounts, undecided: false, offers: [], unknownModelEfforts: null, ...over }
}

export function makeKeeper(name: string, order: string | null, over: Partial<ModelKeeper> = {}): ModelKeeper {
  return {
    name,
    order,
    followsDefault: false,
    next: null,
    nextAfter: [],
    resumesAt: null,
    skipped: [],
    lastAnswered: null,
    ...over,
  }
}

export function makeSettings(over: Partial<ModelSettings> = {}): ModelSettings {
  return {
    generatedAt: '2026-12-22T04:05:00Z',
    revision: 'r1',
    running: true,
    changedRevision: null,
    refusal: null,
    contextCap: 400_000,
    defaultOrder: 'main',
    spareOrder: null,
    orders: [],
    services: [],
    keepers: [],
    jobs: [],
    media: [],
    patches: [],
    ...over,
  }
}

/** Three steps with a value of each kind, for tests of what a change keeps. */
export const sol = makeStep('codex', 'sol', { effort: 'medium', ownAccounts: ['b', 'a'], request: [{ key: 'seed', valueJson: '7' }] })
export const opus = makeStep('claude', 'opus', { effort: 'high' })
export const glm = makeStep('glm', 'glm', { request: [{ key: 'temperature', valueJson: '0.2' }] })

/** Two orders with those steps, a service whose accounts are in order, and a Keeper on each order. */
export function makeExample(over: Partial<ModelSettings> = {}): ModelSettings {
  return makeSettings({
    orders: [makeOrder('main', [sol, opus, glm]), makeOrder('review', [opus])],
    services: [makeService('codex', [makeAccount('a', 0), makeAccount('b', 1), makeAccount('c', null)])],
    keepers: [makeKeeper('planner', 'main', { followsDefault: true }), makeKeeper('reviewer', 'review')],
    ...over,
  })
}

/** What the parts of the screen draw from, for one part drawn by itself. */
export function makeView(stored: ModelSettings, over: Partial<ModelsView> = {}): ModelsView {
  return {
    stored, shown: stored, now: 0, mayChange: true, isBehind: false, isBlocked: false, canChange: true, isUnheard: false, change: () => true,
    fileChanged: new AbortController().signal,
    onNavigate: () => {}, ...over,
  }
}
