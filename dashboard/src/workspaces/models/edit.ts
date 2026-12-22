/**
 * One thing a person changed on the Models screen: how the settings look with
 * it, and what is sent to save it.
 *
 * `draw` works on whatever settings it is given and not on a copy taken when
 * the person acted. After a conflict the same edit is drawn on the settings
 * someone else saved, so what they changed elsewhere is kept.
 */

import type { BilingualCopy } from '../../lib/copy'
import { setOrder, setService, stepBody, type Change } from './changes'
import {
  orderNamed,
  ownSteps,
  seatName,
  serviceNamed,
  type ModelSettings,
  type ModelStep,
  type SeatName,
} from './model-types'

/** What an edit changes. Two edits of the same target cannot be saved apart from each other. */
export type Target =
  /** The steps and the window of one order. */
  | { readonly kind: 'order'; readonly order: string }
  /** The name of an order, or whether there is one. */
  | { readonly kind: 'order_name'; readonly order: string }
  | { readonly kind: 'job'; readonly job: string }
  | { readonly kind: 'seat'; readonly seat: SeatName }
  | { readonly kind: 'service'; readonly service: string }
  | { readonly kind: 'account'; readonly account: string }
  | { readonly kind: 'keepers'; readonly keepers: readonly string[] }
  | { readonly kind: 'default' }
  | { readonly kind: 'spare' }
  | { readonly kind: 'cap' }
  /** Every step that calls one model. */
  | { readonly kind: 'model'; readonly service: string; readonly model: string }

export interface Edit {
  readonly target: Target
  /** What the line at the foot of the screen says once it is saved. */
  readonly says: BilingualCopy
  /** `null` when what it changes is not there any more. */
  readonly draw: (settings: ModelSettings) => ModelSettings | null
  /** What to send, read off the settings with the edit drawn on them. `before` is the settings without it. */
  readonly changes: (drawn: ModelSettings, before: ModelSettings) => readonly Change[]
}

export function sameTarget(a: Target, b: Target): boolean {
  return JSON.stringify(a) === JSON.stringify(b)
}

/**
 * Whether a refused edit stays on the screen. A refusal of an order, a job or
 * a seat names one of the steps the person put there, so those steps have to
 * be there to say it at. Any other edit goes back and says why.
 */
export function staysWhenRefused(target: Target): boolean {
  switch (target.kind) {
    case 'order':
    case 'job':
    case 'seat':
      return true
    case 'order_name':
    case 'service':
    case 'account':
    case 'keepers':
    case 'default':
    case 'spare':
    case 'cap':
    case 'model':
      return false
  }
}

/** The part of the settings a target covers. Two settings with the same text here do not differ in it. */
export function partOf(target: Target, settings: ModelSettings): string {
  return JSON.stringify(readPart(target, settings) ?? null)
}

function readPart(target: Target, settings: ModelSettings): unknown {
  switch (target.kind) {
    case 'order': {
      const order = orderNamed(settings, target.order)
      return order && setOrder(order)
    }
    case 'order_name':
      return [
        settings.orders.some((order) => order.name === target.order),
        settings.defaultOrder === target.order,
        settings.spareOrder === target.order,
        settings.keepers.filter((keeper) => keeper.order === target.order).map((keeper) => keeper.name),
      ]
    case 'job': {
      const job = settings.jobs.find((entry) => entry.name === target.job)
      return job && [job.followsDefault, ownSteps(job).map(stepBody), job.enabled, job.maxOutputTokens ?? null]
    }
    case 'seat': {
      const step = settings.media.find((entry) => seatName(entry.seat) === target.seat)?.step
      return step && stepBody(step)
    }
    case 'service': {
      const service = serviceNamed(settings, target.service)
      return service && setService(service)
    }
    case 'account': {
      const account = settings.services.flatMap((service) => service.accounts).find((entry) => entry.name === target.account)
      return account && [account.enabled, account.label, account.maxConcurrent ?? null]
    }
    case 'keepers':
      return target.keepers.map((name) => {
        const keeper = settings.keepers.find((entry) => entry.name === name)
        return keeper && [name, keeper.followsDefault ? null : keeper.order ?? null]
      })
    case 'default':
      return [settings.defaultOrder ?? null, settings.keepers.filter((keeper) => !keeper.followsDefault).map((keeper) => keeper.name)]
    case 'spare':
      return settings.spareOrder
    case 'cap':
      return settings.contextCap
    case 'model':
      return placesOfModel(settings, target.service, target.model)
  }
}

export interface ModelPlace {
  readonly in: { readonly kind: 'order' | 'job'; readonly name: string; readonly step: number } | { readonly kind: 'seat'; readonly seat: SeatName }
  readonly effort: string | null
  readonly request: ModelStep['request']
}

/** Every step that calls one model, in the order the screen shows them. */
export function placesOfModel(settings: ModelSettings, service: string, model: string): readonly ModelPlace[] {
  const inChain = (kind: 'order' | 'job') => (chain: { readonly name: string; readonly steps: ModelSettings['orders'][number]['steps'] }) =>
    chain.steps.flatMap((step, index): ModelPlace[] =>
      step.service === service && step.model === model
        ? [{ in: { kind, name: chain.name, step: index }, effort: step.effort ?? null, request: step.request }]
        : [])
  return [
    ...settings.orders.flatMap(inChain('order')),
    ...settings.jobs.map((job) => ({ name: job.name, steps: ownSteps(job) })).flatMap(inChain('job')),
    ...settings.media.flatMap((entry): ModelPlace[] => {
      const seat = seatName(entry.seat)
      return seat !== null && entry.step?.service === service && entry.step.model === model
        ? [{ in: { kind: 'seat', seat }, effort: entry.step.effort ?? null, request: entry.step.request }]
        : []
    }),
  ]
}

/** What is saved together with an edit that cannot be saved without it. */
export type Addition = Pick<Edit, 'draw' | 'changes'>

/** An edit with an addition. Both are read off the same drawing, so what they send twice is sent once. */
export function withMore(edit: Edit, more: Addition): Edit {
  return {
    ...edit,
    draw: (settings) => {
      const drawn = edit.draw(settings)
      return drawn && more.draw(drawn)
    },
    changes: (drawn, before) => {
      const seen = new Set<string>()
      return [...edit.changes(drawn, before), ...more.changes(drawn, before)].filter((change) => {
        const text = JSON.stringify(change)
        if (seen.has(text)) return false
        seen.add(text)
        return true
      })
    },
  }
}

/** One edit that stands for two of the same target. */
export const both = (first: Edit, second: Edit): Edit => ({ ...withMore(first, second), target: second.target, says: second.says })
