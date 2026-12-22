import type { ModelAccount, ModelJob, ModelKeeper, ModelOrder, ModelService, ModelSettings, ModelStep } from '../workspaces/models/model-types'

/** Model settings for tests. The names are made up. */

export function makeStep(service: string, model: string, over: Partial<ModelStep> = {}): ModelStep {
  return { service, model, effort: null, thinking: null, ownAccounts: null, request: [], window: 200_000, calls: [], refusal: null, ...over }
}

export function makeOrder(name: string, steps: readonly ModelStep[], over: Partial<ModelOrder> = {}): ModelOrder {
  return { name, contextLimit: null, window: 200_000, steps, answersNow: { step: 0, account: 'a' }, resumesAt: null, fusionSeats: [], spareUnreached: [], ...over }
}

export function makeJob(name: string, steps: readonly ModelStep[], over: Partial<ModelJob> = {}): ModelJob {
  return { name, required: false, enabled: true, maxOutputTokens: null, followsDefault: false, steps, lacks: null, answersNow: null, resumesAt: null, ...over }
}

export function makeAccount(name: string, place: number | null, over: Partial<ModelAccount> = {}): ModelAccount {
  return {
    name,
    label: name,
    place,
    enabled: true,
    billing: 'SUBSCRIPTION',
    login: null,
    sameLoginAs: [],
    standing: { state: 'VERIFIED', cause: null, until: null },
    accountFactNotedAt: null,
    usage: [],
    maxConcurrent: null,
    ...over,
  }
}

export function makeService(name: string, accounts: readonly ModelAccount[], over: Partial<ModelService> = {}): ModelService {
  return { name, label: name, kind: 'CLIENT', start: 'FIRST', accounts, undecided: false, offers: [], ...over }
}

export function makeKeeper(name: string, order: string | null, over: Partial<ModelKeeper> = {}): ModelKeeper {
  return { name, order, followsDefault: false, next: null, resumesAt: null, skipped: [], lastAnswered: null, ...over }
}

export function makeSettings(over: Partial<ModelSettings> = {}): ModelSettings {
  return {
    generatedAt: '2026-12-22T04:05:00Z',
    revision: 'r1',
    changedRevision: null,
    contextCap: 400_000,
    defaultOrder: 'main',
    spareOrder: null,
    orders: [],
    services: [],
    keepers: [],
    jobs: [],
    media: [],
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
