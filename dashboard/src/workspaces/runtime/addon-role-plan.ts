/**
 * Who reviews in each role of a plugin, as the plugin keeps it (`masc.lane.review-panel.v1`). The models themselves are
 * the steps of internal jobs, one for each seat, and are read and saved like those of any other job.
 */

import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { err, ok, type Result } from '../../lib/result'
import { isJsonRecord } from '../../lib/wire-decode'
import { CANNOT_JUDGE, EFFORT_NOT_TAKEN, say } from '../models/words'
import type { RuntimeResolution, RuntimeReviewModelFamily, RuntimeReviewModelStatus } from './types'

/** What went wrong, in words for the person. */
export class RoleError extends Error {}

export const wordsOf = (error: unknown): string => (error instanceof RoleError
  ? error.message
  : say('플러그인의 검수 역할을 읽지 못했습니다. 플러그인과 서버 연결을 확인하세요.', 'Could not read the roles of the plugin. Check the plugin and the connection to the server.'))

export interface ReviewRole {
  readonly id: string
  readonly title: string
  readonly task: string
  /** `null` where the plugin does not say. */
  readonly images: boolean | null
  /** Whether its images come in one message, which is all an official client can take. `null` where the plugin does not say. */
  readonly singleUserMessage: boolean | null
  readonly seats: readonly string[]
  readonly limited?: boolean
}
export interface Voter {
  readonly pinned?: true
  readonly output: string
  readonly model: string
  readonly slots: readonly string[]
}
export type ReviewPlan = Readonly<Record<string, readonly Voter[]>>
export interface ReviewPanel {
  readonly singleModelGuard?: true
  readonly revision: string | null
  readonly roles: readonly ReviewRole[]
  readonly outputs: ReadonlyMap<string, string>
  readonly plan: ReviewPlan
}

/** Nobody knows what an older plugin sends, so its models have to take pictures too. */
export const takesPictures = (role: ReviewRole): boolean => role.images !== false

/** Why the server says that a call cannot review. */
export type Unfit = Extract<RuntimeReviewModelStatus, 'model_unsupported' | 'effort_invalid'>

/** The calls the server makes for each seat now, in their order. The plugin writes down their ids as they are. */
export type Admitted = ReadonlyMap<string, readonly { readonly id: string; readonly model: string; readonly unfit: Unfit | null }[]>

/** What the server says of the models: which it calls, which of all its calls cannot review, and what their names mean. */
export interface Called {
  readonly admitted: Admitted
  /** By `callKey`. The server judges a call once some step of the settings makes it. */
  readonly unfit: ReadonlyMap<string, Unfit>
  readonly names: ModelNames
}

export const callKey = (account: string, model: string, effort: string | null | undefined): string => JSON.stringify([account, model, effort ?? null])

/** Why the server says that a step cannot review, whichever of its accounts it says it of. */
export const unfitOf = ({ unfit }: Pick<Called, 'unfit'>, { model, effort }: { readonly model: string; readonly effort: string | null | undefined }, accounts: readonly string[]): Unfit | null =>
  accounts.map((account) => unfit.get(callKey(account, model, effort))).find((why) => why !== undefined) ?? null

/** In the words the Models screen has for the same. */
export function unfitWords(unfit: Unfit): BilingualCopy {
  switch (unfit) {
    case 'model_unsupported':
      return CANNOT_JUDGE
    case 'effort_invalid':
      return EFFORT_NOT_TAKEN
  }
}

/** How many models review in a role. All of them have to agree. */
export interface Team {
  readonly size: number
  /** One model, which the plugin writes down with each commission. */
  readonly pinned: boolean
}

export function manualRoles(names: readonly string[]): ReviewPanel {
  return { revision: null, outputs: new Map(), plan: {}, roles: names.map(id => ({
    id, title: id, task: say('이 역할에 요청할 모델을 고르세요.', 'Choose the model this role asks.'), images: null, singleUserMessage: null, seats: [id],
  })) }
}

function invalid(): never {
  throw new RoleError(say(
    '플러그인의 검수 설정을 읽을 수 없습니다. 설치한 버전과 역할 목록을 확인하세요.',
    'Could not make out the review settings of the plugin. Check its version and its list of roles.',
  ))
}
const label = (x: unknown): x is string => typeof x === 'string' && !!x.trim()
const strings = (x: unknown): x is string[] => Array.isArray(x) && x.length > 0 && x.every(label)
const name = (x: string) => /^[a-z][a-z0-9_]*$/.test(x) && x !== 'constructor' && x !== 'prototype'

/** Which model an id is. One vote is one API model, whatever the account, and an effort can be part of the id. */
export type ModelIdentityIndex = ReadonlyMap<string, string>
export type ModelLabelIndex = ReadonlyMap<string, string>

/** What the server says of the names of models. */
export interface ModelNames {
  readonly identities: ModelIdentityIndex
  /** The names that leave the choice to the provider, so that nobody can say which model judged. */
  readonly unspecified: ReadonlySet<string>
}

const bare = (model: string): string => model.trim().toLowerCase()

export function buildModelIdentityIndex(
  families: readonly RuntimeReviewModelFamily[],
  runtimes: readonly RuntimeResolution[] = [],
): ModelIdentityIndex {
  const index = new Map<string, string>()
  for (const family of families) {
    const identity = bare(family.model_identity)
    if (!identity) continue
    index.set(identity, identity)
    for (const variant of family.variant_model_ids) {
      const key = bare(variant)
      if (key) index.set(key, identity)
    }
  }
  for (const rt of runtimes) {
    const model = bare(rt.model)
    const identity = rt.review_model && bare(rt.review_model.model_identity)
    if (model && identity) index.set(model, identity)
  }
  return index
}

export function buildModelLabelIndex(runtimes: readonly RuntimeResolution[]): ModelLabelIndex {
  const labels = new Map<string, string>()
  for (const rt of runtimes) {
    const model = bare(rt.model)
    const display = rt.review_model?.display_label
    if (model && display && !labels.has(model)) labels.set(model, display)
  }
  return labels
}

export function modelIdentity(model: string, index?: ModelIdentityIndex): string {
  const id = bare(model)
  return index?.get(id) ?? id
}

export function modelLabelForId(model: string, labels?: ModelLabelIndex): string {
  return labels?.get(bare(model)) ?? model
}

const namesNoModel = (model: string, { unspecified }: ModelNames): boolean => unspecified.has(bare(model))

export function decodePanel(raw: unknown, approved: readonly string[], names: ModelNames): ReviewPanel {
  if (!isJsonRecord(raw) || raw.protocol !== 'masc.lane.review-panel.v1' || raw.agreement !== 'all'
    || !label(raw.revision) || !Array.isArray(raw.roles) || !raw.roles.length
    || !isJsonRecord(raw.plan) || !isJsonRecord(raw.outputs)) return invalid()
  const taken = new Set<string>()
  const declared = raw.roles.map((r: unknown): ReviewRole => {
    if (!isJsonRecord(r) || !label(r.id) || !label(r.title) || !label(r.task)
      || typeof r.images !== 'boolean' || !strings(r.seats) || r.id !== r.seats[0]
      || (Object.hasOwn(r, 'single_user_message') && typeof r.single_user_message !== 'boolean')) return invalid()
    for (const key of r.seats) {
      if (!name(key) || taken.has(key)) return invalid()
      taken.add(key)
    }
    return { id: r.id, title: r.title, task: r.task, images: r.images, seats: r.seats,
      singleUserMessage: typeof r.single_user_message === 'boolean' ? r.single_user_message : null }
  })
  const outputs = new Map<string, string>()
  for (const [key, value] of Object.entries(raw.outputs)) {
    if (!label(value)) return invalid()
    outputs.set(key, value)
  }
  const plan: Record<string, Voter[]> = {}
  for (const [id, value] of Object.entries(raw.plan)) {
    const role = declared.find(r => r.id === id)
    if (!role || !Array.isArray(value) || !value.length || value.length > role.seats.length) return invalid()
    const pinned = value.length === 1
    if (pinned && raw.single_model_guard !== true) return invalid()
    const models = new Set<string>()
    const slots = new Set<string>()
    plan[id] = value.map((v: unknown, i): Voter => {
      if (!isJsonRecord(v) || !label(v.output) || role.seats[i] !== v.output || !label(v.model) || !strings(v.slots)) return invalid()
      if (pinned ? v.pinned !== true || namesNoModel(v.model, names) : Object.hasOwn(v, 'pinned')) return invalid()
      const model = modelIdentity(v.model, names.identities)
      if (models.has(model)) return invalid()
      models.add(model)
      for (const slot of v.slots) {
        if (slots.has(slot)) return invalid()
        slots.add(slot)
      }
      return { output: v.output, model: v.model, slots: v.slots, ...(pinned ? { pinned: true as const } : {}) }
    })
  }
  // Validate existing enrollment against the worker's contract, then restrict
  // all edits to the consecutive seats granted to this installation. Missing
  // permissions must never implicitly drop a voter from a running team.
  const roles = declared.map(r => {
    const gap = r.seats.findIndex(key => !approved.includes(key))
    return gap < 0 ? r : { ...r, seats: r.seats.slice(0, gap), limited: true }
  }).filter(r => r.seats.length || Object.hasOwn(plan, r.id))
  if (!roles.length) return invalid()
  return { revision: raw.revision, outputs, roles, plan, ...(raw.single_model_guard === true ? { singleModelGuard: true as const } : {}) }
}

export function samePlan(a: ReviewPlan, b: ReviewPlan) {
  return Object.keys(a).length === Object.keys(b).length && Object.entries(a).every(([id, votes]) =>
    votes.length === b[id]?.length && votes.every((v, i) => {
      const peer = b[id]?.[i]
      return peer && v.pinned === peer.pinned && v.output === peer.output && v.model === peer.model && sameSlots(v.slots, peer.slots)
    }))
}

export const teamOf = (panel: ReviewPanel, role: ReviewRole): Team => {
  const saved = panel.plan[role.id]
  return { size: saved?.length ?? 1, pinned: saved?.[0]?.pinned === true }
}

/** Whether the plugin holds its reviews to the models it wrote down. A single one that is not pinned goes by the job. */
export const isBound = ({ size, pinned }: Team): boolean => size > 1 || pinned

/** Whether the plugin wrote down something else than what the server calls now. The reviews of the role wait until both agree. */
export function isApart(saved: readonly Voter[], admitted: Admitted): boolean {
  return saved.some(({ output, model, slots }) => {
    const calls = admitted.get(output) ?? []
    return !sameSlots(slots, calls.map(({ id }) => id)) || calls.some((call) => call.model !== model)
  })
}

/** The teams a role can have here. */
export const teamsOf = ({ singleModelGuard }: ReviewPanel, { seats }: ReviewRole): readonly Team[] =>
  seats.flatMap((_, index) => [
    { size: index + 1, pinned: false },
    ...(index === 0 && singleModelGuard ? [{ size: 1, pinned: true }] : []),
  ])

/** What the plugin has to write down for a team, `null` for one it holds to nothing, or why it cannot be one. */
export function votersOf(role: ReviewRole, team: Team, { admitted, names }: Called): Result<readonly Voter[] | null, string> {
  if (team.size > role.seats.length) return err(say('인원을 다시 고르세요.', 'Choose how many review.'))
  if (!isBound(team)) return ok(null)
  const voters: Voter[] = []
  for (const [index, output] of role.seats.slice(0, team.size).entries()) {
    const calls = admitted.get(output) ?? []
    const [first] = calls
    if (!first) return err(say(`${index + 1}번 검수자가 지금 부를 모델이 없습니다.`, `Reviewer ${index + 1} has no model to call now.`))
    if (namesNoModel(first.model, names)) {
      return err(say(
        `${first.model}은(는) 어느 모델이 답할지 정하지 않는 이름입니다. 모델 이름을 고르세요.`,
        `${first.model} does not say which model answers. Choose one by its name.`,
      ))
    }
    const unfit = calls.find((call) => call.unfit !== null)?.unfit
    if (unfit) return err(`${say(`${index + 1}번 검수자`, `Reviewer ${index + 1}`)}: ${resolveCopy(unfitWords(unfit))}`)
    if (calls.some(({ model }) => model !== first.model)) {
      return err(say(
        `검수자 한 명은 한 모델이어야 합니다. ${index + 1}번에서 예비로 둔 다른 모델을 빼세요.`,
        `One reviewer is one model. Take out the others that number ${index + 1} falls back on.`,
      ))
    }
    if (voters.some(({ model }) => modelIdentity(model, names.identities) === modelIdentity(first.model, names.identities))) {
      return err(say(
        '검수자마다 다른 모델을 고르세요. 계정이나 추론 강도만 다르면 같은 모델입니다.',
        'Choose a different model for each reviewer. Another account or effort is still the same model.',
      ))
    }
    voters.push({ output, model: first.model, slots: calls.map(({ id }) => id), ...(team.pinned && { pinned: true as const }) })
  }
  return ok(voters)
}

function sameSlots(a: readonly string[], b: readonly string[]): boolean {
  return a.length === b.length && a.every((slot, index) => slot === b[index])
}
