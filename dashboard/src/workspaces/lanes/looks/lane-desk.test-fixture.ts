/** Made-up flows, and a server that keeps them, for the tests of the hand. */

import { expect, vi } from 'vitest'
import { ok } from '../../../lib/result'
import { inJack, outJack } from '../../../lib/patchbay-address'
import { createEmptyPatch, newCable, type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot } from '../../../patchbay/patchbay-model'
import type { PatchbayTransport, SavePatchOutcome } from '../../../patchbay/patchbay-relay'
import { createLaneMoves } from './lane-hand'
import { keeperInbox } from './lane-line'

export const DESK = 'addon:desk/atlas'
export const DRAFT = outJack(DESK, 'draft')
export const FILED = outJack(DESK, 'filed')
export const TEAM_ALL = inJack('group:team', 'broadcast')
export const inbox = keeperInbox

export function line(id: string, from: string, to: string, more: Partial<PatchbayCable> = {}): PatchbayCable {
  return { ...newCable([], from, to), id, ...more }
}

const shared = { owner: null, editable: true, deletable: true } as const

export function flow(id: string, cables: readonly PatchbayCable[], more: Partial<PatchbayPatch> = {}): PatchbayPatch {
  return { ...createEmptyPatch(id, `${id} 이름`), enabled: true, revision: `${id}@1`, access: shared, cables, ...more }
}

export const ownedBy = (accountId: string, reader = 'me'): Partial<PatchbayPatch> =>
  ({ access: { owner: { id: accountId, mine: accountId === reader }, editable: accountId === reader, deletable: true } })

/** Reads back what a save sends, as the server does. */
export function readDocument(id: string, toml: string): PatchbayPatch {
  const [head = '', ...tables] = toml.split('[[cables]]')
  const field = (table: string, key: string): unknown => {
    const raw = new RegExp(`^${key} = (.*)$`, 'm').exec(table)?.[1]
    return raw === undefined ? null : JSON.parse(raw)
  }
  const text = (table: string, key: string) => String(field(table, key))
  const wakes = { now: 'NOW', steer: 'STEER', at_tick: 'AT_TICK', carry: 'CARRY' } as const
  const wakeOf = (raw: string) => {
    if (raw === 'now' || raw === 'steer' || raw === 'at_tick' || raw === 'carry') return wakes[raw]
    throw new Error(`wake ${raw}`)
  }
  return {
    ...createEmptyPatch(id, text(head, 'name')),
    enabled: field(head, 'enabled') === true, operatorAuthority: field(head, 'operator_authority') === true,
    cables: tables.map((table) => {
      const gate = field(table, 'gate')
      return line(text(table, 'id'), text(table, 'from'), text(table, 'to'), {
        wake: wakeOf(text(table, 'wake')), whenFilter: text(table, 'when'),
        excludeActor: field(table, 'exclude_actor') === true, gate: gate === null ? null : String(gate),
      })
    }),
  }
}

export interface Who {
  readonly isAdmin?: boolean
  readonly canWrite?: boolean
  /** Whose each personal Keeper is. */
  readonly owners?: Readonly<Record<string, string>>
}

/** `kim` and `min` sit in the group `team`. The person who reads is `me`. */
export function desk(flows: readonly PatchbayPatch[], who: Who = {}) {
  const stored = new Map(flows.map((patch) => [patch.id, patch]))
  let edits = 1
  const snapshot = (): PatchbaySnapshot => ({
    groups: [{
      id: 'team', name: '검토팀', description: '', instructions: '', goals: [], requiredIdentities: [],
      members: [{ name: 'kim', status: 'IDLE' }, { name: 'min', status: 'STOPPED' }], outJacks: [], checks: [], checkRuns: null,
    }],
    patches: [...stored.values()], refusedGroups: [], unresolvedKeepers: [], refusedPatches: [], shutGuestPaths: [],
    templates: [], refusedTemplates: [], availableTools: [], availableAddons: [],
    outJacks: [DRAFT, FILED].map((jack) => ({ jack, produced: true })), goalThroughput: { linkedGoalIds: [] },
    passageReadError: null, passageUnreadQueues: [], passageOldestAt: null, passageUnreadableLines: null,
  })
  let patches = snapshot()
  const write = (patch: PatchbayPatch) => {
    edits += 1
    const saved = { access: shared, ...patch, revision: `${patch.id}@${edits}` }
    stored.set(patch.id, saved)
    return saved
  }
  const savePatch = vi.fn<PatchbayTransport['savePatch']>(async (id, toml, createOnly, revision) => {
    const outcome = (): SavePatchOutcome => {
      const now = stored.get(id)
      if (createOnly && now !== undefined) return { kind: 'already_exists', id }
      if (!createOnly && now?.revision !== revision) return { kind: 'revision_conflict', id }
      const access = now?.access ?? (who.isAdmin === false ? ownedBy('me').access : shared)
      return { kind: 'saved', patch: write({ ...readDocument(id, toml), access }) }
    }
    return ok(outcome())
  })
  const deletePatch = vi.fn<PatchbayTransport['deletePatch']>(async (id, revision) => {
    if (stored.get(id)?.revision !== revision) return ok({ kind: 'revision_conflict', id })
    stored.delete(id)
    return ok({ kind: 'deleted', id })
  })
  const loadSnapshot = vi.fn<PatchbayTransport['loadSnapshot']>(async () => ok(snapshot()))
  const transport: PatchbayTransport = {
    savePatch, deletePatch, loadSnapshot,
    saveGroup: vi.fn<PatchbayTransport['saveGroup']>(), deleteGroup: vi.fn<PatchbayTransport['deleteGroup']>(),
  }
  const moves = createLaneMoves(transport, 'me')
  const keepers = new Set(['kim', 'min', 'lee', 'park', ...Object.keys(who.owners ?? {})])
  let readable = true
  const tell = () => moves.know({
    patches, isAdmin: who.isAdmin ?? true, canWrite: who.canWrite ?? true, keeperOwners: new Map(Object.entries(who.owners ?? {})),
    keepers: new Set(keepers),
  })
  const reread = async () => {
    if (!readable) return false
    patches = snapshot()
    tell()
    return true
  }
  const cutOff = () => { readable = false }
  /** A look goes on the stage. The answer takes it off. */
  const join = () => { tell(); return moves.join(reread) }
  const leave = join()

  /** Holds the next save on its way until the answer is called. The server gets it only then. */
  const holdSave = (): (() => void) => {
    const send = savePatch.getMockImplementation()
    let letGo = () => {}
    const held = new Promise<void>((resolve) => { letGo = resolve })
    savePatch.mockImplementationOnce(async (...args) => {
      await held
      if (send === undefined) throw new Error('no fake')
      return send(...args)
    })
    return () => letGo()
  }
  const answer = (...ids: string[]) => { moves.question.peek()?.answer(ids) }
  const optionIds = () => moves.question.peek()?.options.map((option) => option.id)
  const said = () => moves.words.peek().at(-1) ?? null
  const settled = () => vi.waitFor(() => { expect(said()).not.toBeNull() })
  const lines = (id: string) => stored.get(id)?.cables.map((cable) => [cable.id, cable.fromJack, cable.toJack, cable.wake])
  return {
    moves, transport, stored, savePatch, deletePatch, loadSnapshot, reread, cutOff, join, leave, holdSave, write, answer, optionIds, settled, said, lines, keepers,
    read: () => patches,
  }
}
