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
import { isApart, RoleError, samePlan, teamOf, votersOf, wordsOf, type ReviewPanel, type ReviewRole, type Team, type Voter } from './addon-role-plan'
import { loadCalled, loadRoles, saveVoters, type Owner, type RoleReading } from './addon-role-store'

/** Lists on their way to a plugin. */
interface Lists {
  readonly roles: readonly string[]
  /** Whether a person asked for it. What follows a save has to read first whether there is a list to write. */
  readonly isAsked: boolean
}

/** The reviewers a plugin is to write down, by the role, with what was read of it. `null` for a role it is to hold to none. */
interface Drawn {
  readonly reading: RoleReading
  readonly voters: ReadonlyMap<string, readonly Voter[] | null>
}

/** A list of a role the plugin did not say it wrote down. */
interface Trouble {
  readonly why: string
  /** What was sent, or `undefined` where it did not come to that. */
  readonly voters: readonly Voter[] | null | undefined
}

interface Sent {
  /** `null` while nothing is out. */
  readonly out: Lists | null
  /** Goes up when the plugin was told something: what it has is to be read again. */
  readonly round: number
  /** What went wrong with the last list of a role, by the role. */
  readonly troubles: ReadonlyMap<string, Trouble>
}

/** What became of the lists each plugin was sent, by its installation. */
export const lastSent = signal<ReadonlyMap<string, Sent>>(new Map())
const running = new Map<string, Promise<void>>()

/** Why the plugin did not write down the last list of a role, or `null`. It may have written it down without an answer. */
export function troubleOf(sent: Sent | undefined, { plan, unreadable }: ReviewPanel, { id }: ReviewRole): string | null {
  const trouble = sent?.troubles.get(id)
  if (!trouble) return null
  const only = (voters: readonly Voter[] | null | undefined) => (voters ? { [id]: voters } : {})
  return !unreadable && trouble.voters !== undefined && samePlan(only(plan[id]), only(trouble.voters)) ? null : trouble.why
}

function sendLists(owner: Owner, what: Lists, draw: () => Promise<Drawn>): void {
  const { target: { installationId }, epoch } = owner
  const put = (sent: Sent) => {
    if (isEpochCurrent(epoch)) lastSent.value = new Map(lastSent.peek()).set(installationId, sent)
  }
  running.set(installationId, (running.get(installationId) ?? Promise.resolve()).then(async () => {
    if (!isEpochCurrent(epoch)) return
    const { round = 0, troubles } = lastSent.peek().get(installationId) ?? {}
    const others = [...(troubles ?? [])].filter(([role]) => !what.roles.includes(role))
    put({ out: what, round, troubles: new Map(others) })
    let voters: Drawn['voters'] = new Map()
    const write = async () => {
      const drawn = await draw()
      voters = drawn.voters
      if (voters.size > 0) await saveVoters(owner, drawn.reading, voters)
    }
    const why = await write().then(() => null, wordsOf)
    const added = why === null ? [] : what.roles.map((role) => [role, { why, voters: voters.get(role) }] as const)
    put({ out: null, round: round + 1, troubles: new Map([...others, ...added]) })
  }))
}

/**
 * Has the plugin write down these teams. The models are read once more for it, and the plugin refuses when somebody
 * changed its lists since they were read.
 */
export function assignTeams(owner: Owner, reading: RoleReading, teams: readonly (readonly [ReviewRole, Team])[]): void {
  sendLists(owner, { roles: teams.map(([{ id }]) => id), isAsked: true }, async () => {
    const called = await loadCalled(owner.target)
    return { reading, voters: new Map(teams.map(([role, team]) => {
      const now = votersOf(role, team, called)
      if (!now.ok) throw new RoleError(teams.length === 1 ? now.error : `「${role.title}」 ${now.error}`)
      return [role.id, now.value] as const
    })) }
  })
}

/** What the server calls now for the roles where one of these reviewers is on the list with something else. */
async function catchUp(owner: Owner, seats: readonly string[]): Promise<Drawn> {
  const reading = await loadRoles(owner)
  const { panel, admitted } = reading
  const lists = panel.roles.flatMap((role) => {
    if (!panel.plan[role.id]?.some((voter) => seats.includes(voter.output) && isApart([voter], admitted))) return []
    // One that cannot be a team is left as it is, and the panel says why.
    const voters = votersOf(role, teamOf(panel, role), reading)
    return voters.ok ? [[role.id, voters.value] as const] : []
  })
  return { reading, voters: new Map(lists) }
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
