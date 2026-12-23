/** The steps that nobody would answer without one account. They go with it when it is disconnected. */

import { accountsFor, type ModelSettings, type ModelStep } from './model-types'
import { everyPlace, type ModelPlace } from './parts'

/**
 * Whether only this account answers a step. It is read off the accounts of the service: the calls of an image seat name
 * just the one it calls now.
 *
 * Of an account that is off, only the server knows whether a step that names no account goes with it. It names such a
 * step when it turns the change down.
 */
export function answersAlone(settings: ModelSettings, account: string): (step: ModelStep) => boolean {
  return ({ service, ownAccounts }) => {
    const called = accountsFor(settings, service, ownAccounts)
    const mine = called.find(({ name }) => name === account)
    if (!mine) return false
    return ownAccounts?.length === 1 || (mine.enabled && called.every((one) => one === mine || !one.enabled))
  }
}

export function placesOnlyOf(settings: ModelSettings, account: string): readonly ModelPlace[] {
  const isAlone = answersAlone(settings, account)
  return everyPlace(settings).filter(({ step }) => isAlone(step))
}
