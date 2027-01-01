import { signal } from '@preact/signals-react'
import { sessionEpoch } from '../core/auth'
import { unixSecondsToDate } from '../lib/format-time'
import { Schema as S } from '../lib/wire-schema'
import type { CablePassageLine } from './cable-passages'

// An operator can move a reference between views in this tab. A passage
// contains no trustworthy assignment, adoption, cost or live/test flag.
const identifier = S.NonEmptyString.pipe(S.filter<string>(s => s === s.trim()))
const digest = identifier.pipe(S.filter<string>(value => /^[0-9a-f]{64}$/.test(value)))
export const passageRef = S.Struct({
  event: digest,
  at: S.Finite.pipe(S.filter<number>(s => Number.isFinite(unixSecondsToDate(s).getTime()))),
  patchId: identifier,
  patchRevision: S.NullOr(digest),
  cableId: identifier,
  fromJack: identifier,
  toJack: identifier,
  keeper: S.NullOr(identifier),
  outcome: S.Literal('delivered', 'already_held', 'undelivered'),
})
export type PassageRef = typeof passageRef.Type

const decode = S.decodeUnknownResult(passageRef, { onExcessProperty: 'error' })
type Route = Pick<PassageRef, 'patchId' | 'cableId' | 'fromJack' | 'toJack'>

export function referenceOf({ patchId, cableId, fromJack, toJack }: Route, line: CablePassageLine) {
  // Never retain the subject, channel, refusal text, tools or turn history.
  const result = decode({
    patchId, cableId, fromJack, toJack, event: line.event?.ref, at: line.at,
    patchRevision: line.patchRevision ?? null, keeper: line.keeperName, outcome: line.outcome.kind,
  })
  return result.ok ? result.value : null
}

export function referenceKey(ref: PassageRef) {
  return JSON.stringify([ref.event, ref.at, ref.patchId, ref.cableId, ref.fromJack, ref.toJack, ref.keeper])
}

export const chosenPassage = signal<PassageRef | null>(null)
sessionEpoch.subscribe(() => { chosenPassage.value = null })
