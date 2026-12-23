/**
 * Has a plugin write down who reviews in its roles. A list follows the models that were saved for its reviewers, or were
 * taken back. Each plugin has one thing out at a time, and it outlives the panel: what became of it stands there when it
 * is opened again.
 */

import { signal } from '@preact/signals-react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import type { Edit } from '../models/edit'
import { modelsLine } from '../models/models-read'
import type { Seat } from './addon-role-edit'
import { isApart, teamOf, votersOf, wordsOf } from './addon-role-plan'
import { loadRoles, saveVoters, type Owner } from './addon-role-store'

interface Sent {
  readonly roles: readonly string[]
  /** Whether a person asked for it. What follows a save has to read first whether there is a list to write. */
  readonly isAsked: boolean
  /** Goes up when the plugin was told something: what it has is to be read again. */
  readonly round: number
  readonly isOut: boolean
  /** Why the plugin did not write it down. */
  readonly trouble: string | null
}

/** The last thing each plugin was sent, by its installation. */
export const lastSent = signal<ReadonlyMap<string, Sent>>(new Map())
const running = new Map<string, Promise<void>>()

export function sendLists({ target: { installationId }, epoch }: Owner, what: Pick<Sent, 'roles' | 'isAsked'>, write: () => Promise<void>): void {
  const put = (sent: Sent) => {
    if (isEpochCurrent(epoch)) lastSent.value = new Map(lastSent.peek()).set(installationId, sent)
  }
  running.set(installationId, (running.get(installationId) ?? Promise.resolve()).then(async () => {
    if (!isEpochCurrent(epoch)) return
    const round = lastSent.peek().get(installationId)?.round ?? 0
    put({ ...what, round, isOut: true, trouble: null })
    const trouble = await write().then(() => null, wordsOf)
    put({ ...what, round: round + 1, isOut: false, trouble })
  }))
}

/** Writes down what the server calls now for the roles where one of these reviewers is on the list with something else. */
async function catchUp(owner: Owner, seats: readonly string[]): Promise<void> {
  const reading = await loadRoles(owner)
  const { panel, admitted } = reading
  const lists = panel.roles.flatMap((role) => {
    if (!panel.plan[role.id]?.some((voter) => seats.includes(voter.output) && isApart([voter], admitted))) return []
    // One that cannot be a team is left as it is, and the panel says why.
    const voters = votersOf(role, teamOf(panel, role), reading)
    return voters.ok ? [[role.id, voters.value] as const] : []
  })
  if (lists.length > 0) await saveVoters(owner, reading, new Map(lists))
}

/** By what the edit is about: that stays the same thing when the edit is sent once more with something else in it. */
const followed = new WeakMap<Edit['target'], { readonly owner: Owner; readonly seats: readonly Seat[] }>()

/**
 * Has the lists follow a change of some reviewers, whenever it is saved and when it is taken back. Whether they are on a
 * list is seen by then: a role can be pinned after its model was saved, and before that is taken back.
 */
export function followSave({ target }: Edit, owner: Owner, seats: readonly Seat[]): void {
  followed.set(target, { owner, seats })
}

/** The save that was followed last, and whether it had been taken back. Closing the line about it announces it once more. */
let last = ''
modelsLine.undo.subscribe((saved) => {
  if (saved === null || (saved.outcome !== null && saved.outcome.kind !== 'saved')) return
  const now = `${saved.id} ${saved.outcome === null ? 'saved' : 'taken back'}`
  const follows = now === last ? undefined : followed.get(saved.edit.target)
  last = now
  if (!follows) return
  const { owner, seats } = follows
  sendLists(owner, { roles: seats.map(({ role }) => role.id), isAsked: false }, () => catchUp(owner, seats.flatMap(({ role, index }) => role.seats[index] ?? [])))
})
sessionEpoch.subscribe(() => { lastSent.value = new Map() })
