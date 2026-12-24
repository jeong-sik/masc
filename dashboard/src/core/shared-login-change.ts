/**
 * What the server says of a login that several Keepers use, after a change to who uses it. A share request and a
 * finished login both answer in this shape.
 */

import { isRecord } from '../lib/type-guards'

export interface SharedLoginChange {
  /** Every Keeper that uses the login now. */
  readonly keepers: readonly string[]
  /** The chosen ones that do not. */
  readonly notAdded: readonly string[]
  /** What did not go through, in the server's words. */
  readonly problems: readonly string[]
}

export const strings = (raw: unknown): readonly string[] =>
  Array.isArray(raw) ? raw.filter((value): value is string => typeof value === 'string') : []

export function decodeSharedLoginChange(raw: unknown): SharedLoginChange {
  const answer = isRecord(raw) ? raw : {}
  const withoutTools = Array.isArray(answer.without_tools) ? answer.without_tools.filter(isRecord) : []
  return {
    keepers: strings(answer.keepers),
    notAdded: strings(answer.not_added),
    problems: [
      ...strings([answer.stopped, answer.tools_problem]),
      ...withoutTools.map(row => `${String(row.keeper)}: 도구 목록을 받지 못함, ${String(row.reason)}`),
    ],
  }
}

/** What to tell of a change that did not go through whole; null when it did. */
export function sharingProblem(change: SharedLoginChange): string | null {
  const reasons = change.problems.join(' · ')
  if (change.notAdded.length > 0) return `붙지 못한 Keeper: ${change.notAdded.join(', ')}${reasons && ` (${reasons})`}`
  return reasons || null
}
