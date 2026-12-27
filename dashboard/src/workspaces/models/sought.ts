/**
 * What a person looks for on the Models screen: some words of an order, a model, a Keeper, an account or a job. What
 * does not have them all is hidden and not taken down, so what is open in it is still there once the words are gone.
 */

import { signal } from '@preact/signals-react'
import { flushSync } from 'react-dom'
import { ownSteps, patchesOf, serviceNamed, walksAnOrder, type ModelJob, type ModelMediaSeat, type ModelSettings, type ModelStep } from './model-types'
import { jobWords, seatKindWords } from './words'

export interface Sought {
  readonly typed: string
  /** The settings it was typed at. What was found then stays while a person changes it, until other words are typed. */
  readonly at: ModelSettings
}

/** `null` while nothing is looked for. */
export const sought = signal<Sought | null>(null)

const wordsOf = (typed: string): readonly string[] => typed.toLowerCase().split(/\s+/).filter((word) => word !== '')

export function seek(typed: string, at: ModelSettings): void {
  sought.value = wordsOf(typed).length === 0 ? null : { typed, at }
}

/** Shows everything again, before a person is led to something that may be hidden. */
export function showEverything(): void {
  if (sought.peek() !== null) flushSync(() => { sought.value = null })
}

type Text = string | null | undefined

/** Whether every word is in one of the texts. */
export function hasWords({ typed }: Sought, texts: readonly Text[]): boolean {
  const text = texts.filter(Boolean).join('\n').toLowerCase()
  return wordsOf(typed).every((word) => text.includes(word))
}

/** What a step is known by: its model and effort, its service, and the accounts it is called through. */
export function stepTexts(settings: ModelSettings, { service: name, model, effort, calls }: ModelStep): readonly Text[] {
  const service = serviceNamed(settings, name)
  return [model, effort, service?.label ?? name, ...calls.map(({ account }) => service?.accounts.find((entry) => entry.name === account)?.label ?? account)]
}

/** The words of a list and those of one of its steps count together: `review high` finds the step on `high` of `review`. */
const hasInList = (looks: Sought, settings: ModelSettings, names: readonly Text[], steps: readonly ModelStep[]): boolean =>
  hasWords(looks, names) || steps.some((step) => hasWords(looks, [...names, ...stepTexts(settings, step)]))

/** Whether it is found in the settings as they are, or was when the words were typed. */
const inEither = (looks: Sought, now: ModelSettings, isIn: (settings: ModelSettings) => boolean): boolean => isIn(now) || isIn(looks.at)

/** `names` are those the order has had since the screen was opened. */
export const isOrderFound = (looks: Sought, now: ModelSettings, names: readonly string[]): boolean =>
  inEither(looks, now, (settings) => settings.orders.some((order) => names.includes(order.name) && hasInList(
    looks, settings, [
      order.name,
      ...settings.keepers.flatMap((keeper) => (keeper.order === order.name ? [keeper.name] : [])),
      ...patchesOf(settings, order.name).map(({ name }) => name),
    ], order.steps,
  )))

export const isAccountFound = (looks: Sought, now: ModelSettings, name: string): boolean =>
  inEither(looks, now, ({ services }) => services.some(({ label, accounts }) =>
    accounts.some((account) => account.name === name && hasWords(looks, [label, account.label, account.login]))))

/** A job is found by its name in either language. */
export function isJobFound(looks: Sought, now: ModelSettings, { name }: ModelJob): boolean {
  const { ko, en } = jobWords(name).name
  return inEither(looks, now, (settings) => settings.jobs.some((job) => job.name === name && hasInList(looks, settings, [ko, en, job.description], ownSteps(job))))
}

export function isSeatFound(looks: Sought, now: ModelSettings, { seat: kind }: ModelMediaSeat): boolean {
  const { ko, en } = seatKindWords(kind).name
  return inEither(looks, now, (settings) => settings.media.some(({ seat, step }) => seat === kind && hasInList(looks, settings, [ko, en], step ? [step] : [])))
}

/** Whether one of the Keepers on no order is found. */
export const isUnassignedFound = (looks: Sought, now: ModelSettings): boolean =>
  inEither(looks, now, ({ keepers }) => keepers.some((keeper) => !walksAnOrder(keeper) && hasWords(looks, [keeper.name])))
