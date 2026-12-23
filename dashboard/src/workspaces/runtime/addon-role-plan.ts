import { isJsonRecord } from '../../lib/wire-decode'
import { sameSlots, type RoleRoute, type RouteEdit } from './addon-role-toml'
import type { RuntimeResolution, RuntimeReviewModel, RuntimeReviewModelFamily } from './types'

export type RoleRuntime = RuntimeResolution & {
  readonly credential_ready: boolean
  readonly review_model: RuntimeReviewModel
  readonly needsAccountLimit?: boolean
}

export type ModelIdentityIndex = ReadonlyMap<string, string>
export type ModelLabelIndex = ReadonlyMap<string, string>

export interface ReviewRole {
  readonly id: string
  readonly title: string
  readonly task: string
  /** Without input metadata offer only a path that can also take picture conversations. */
  readonly images: boolean | null
  /** A picture CLI can carry one user message, including all its attached images. */
  readonly singleUserMessage?: boolean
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
export type Distribution = ReadonlyMap<string, readonly (readonly string[])[]>

export function manualRoles(names: readonly string[]): ReviewPanel {
  return { revision: null, outputs: new Map(), plan: {}, roles: names.map(id => ({
    id, title: id, task: '이 역할에 요청할 모델을 고르세요.', images: null, seats: [id],
  })) }
}

function invalid(): never {
  throw new Error('플러그인의 검수 설정을 읽을 수 없습니다. 설치된 버전과 역할 목록을 확인해 주세요.')
}
const label = (x: unknown): x is string => typeof x === 'string' && !!x.trim()
const strings = (x: unknown): x is string[] => Array.isArray(x) && x.length > 0 && x.every(label)
const name = (x: string) => /^[a-z][a-z0-9_]*$/.test(x) && x !== 'constructor' && x !== 'prototype'

export function buildModelIdentityIndex(
  families: readonly RuntimeReviewModelFamily[],
  runtimes: readonly RuntimeResolution[] = [],
): ModelIdentityIndex {
  const index = new Map<string, string>()
  for (const family of families) {
    const identity = family.model_identity.trim().toLowerCase()
    if (!identity) continue
    index.set(identity, identity)
    for (const variant of family.variant_model_ids) {
      const key = variant.trim().toLowerCase()
      if (key) index.set(key, identity)
    }
  }
  for (const rt of runtimes) {
    const model = rt.model.trim().toLowerCase()
    const identity = rt.review_model?.model_identity.trim().toLowerCase()
    if (model && identity) index.set(model, identity)
  }
  return index
}

export function buildModelLabelIndex(runtimes: readonly RuntimeResolution[]): ModelLabelIndex {
  const labels = new Map<string, string>()
  for (const rt of runtimes) {
    const model = rt.model.trim().toLowerCase()
    const display = rt.review_model?.display_label
    if (model && display && !labels.has(model)) labels.set(model, display)
  }
  return labels
}

export function modelIdentity(model: string, index?: ModelIdentityIndex): string {
  const id = model.trim().toLowerCase()
  return index?.get(id) ?? id
}

export function runtimeModelIdentity(rt: Pick<RoleRuntime, 'review_model'>): string {
  return rt.review_model.model_identity
}

export function decodePanel(
  raw: unknown,
  approved: readonly string[],
  identities: ModelIdentityIndex,
  unspecifiedModels: ReadonlySet<string>,
): ReviewPanel {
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
      singleUserMessage: r.single_user_message === true }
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
      if (pinned ? v.pinned !== true || unspecifiedModels.has(v.model.trim().toLowerCase()) : Object.hasOwn(v, 'pinned')) return invalid()
      const model = modelIdentity(v.model, identities)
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

export function distribution(panel: ReviewPanel, routes: ReadonlyMap<string, RoleRoute>): Distribution {
  return new Map(panel.roles.map(role => {
    const saved = panel.plan[role.id]
    const voters = saved?.map((vote, i) =>
      i < role.seats.length ? routes.get(vote.output)?.slots ?? [] : vote.slots)
    return [role.id, voters ?? [routes.get(role.id)?.slots ?? []]]
  }))
}

/** One that is `inUse` is not refused for an account that cannot answer now: the server calls the others, and lists it. */
export function blockedReason(rt: RoleRuntime, role: ReviewRole, reserve?: number, inUse = false): string | null {
  switch (rt.review_model.status) {
    case 'model_unspecified':
      return '모델 이름 미지정'
    case 'model_unsupported':
      return 'AGY에서 검수에 쓸 수 없는 모델이에요.'
    case 'effort_invalid':
      return '이 모델의 추론 강도 설정을 확인해 주세요.'
    case 'eligible':
      break
  }
  if (!rt.exact_slot_kind) return '요청 경로 미확인'
  if (rt.needsAccountLimit) return '계정 동시 실행 한도 미설정'
  if (role.images !== false) {
    if (rt.supports_image_input !== true) return '그림 입력 불가'
    if (rt.exact_slot_kind === 'cli' && !role.singleUserMessage) return 'CLI로 검수하려면 질문과 그림을 한 메시지로 보내야 해요.'
  }
  if (rt.exact_slot_kind === 'http' && rt.exact_body_deadline_missing !== false) return '응답 제한 시간 미설정'
  if (!inUse) {
    if (!rt.credential_ready) return '연결 확인 필요'
    if (rt.standing.state === 'blocked' || rt.standing.state === 'blocked_account') return '현재 사용 중지'
  }
  if (reserve && rt.max_output_tokens && reserve > rt.max_output_tokens) return '출력 한도 부족'
  return null
}

export function shortModelLabel(rt: Pick<RoleRuntime, 'review_model'>): string {
  return rt.review_model.display_label
}

export function modelLabel(rt: Pick<RoleRuntime, 'review_model'>): string {
  return (rt.review_model.is_antigravity ? 'AGY · ' : '') + rt.review_model.display_label
}

export function modelLabelForId(model: string, labels?: ModelLabelIndex): string {
  return labels?.get(model.trim().toLowerCase()) ?? model
}

export function connectionLabel(rt: RoleRuntime) {
  return modelLabel(rt) + (rt.exact_slot_kind === 'cli' ? ' · CLI' : rt.is_local ? ' · 로컬 주소' : ' · API')
}

export interface ModelChoice {
  readonly id: string
  readonly label: string
  readonly runtime: RoleRuntime
  readonly alternatives: RoleRuntime[]
}

export function modelChoices(catalog: readonly RoleRuntime[], role: ReviewRole, reserve?: number) {
  const choices = new Map<string, ModelChoice>()
  for (const rt of catalog) {
    if (blockedReason(rt, role, reserve)) continue
    const key = JSON.stringify([
      rt.model,
      rt.review_model.effective_effort,
      rt.exact_slot_kind,
      rt.is_local,
      rt.review_model.is_antigravity,
    ])
    const label = connectionLabel(rt)
    const entry = choices.get(key)
    if (entry) entry.alternatives.push(rt)
    else choices.set(key, { id: key, label, runtime: rt, alternatives: [rt] })
  }
  const groups = [...choices.values()]
  const counts = new Map<string, number>()
  for (const g of groups) counts.set(g.label, (counts.get(g.label) ?? 0) + 1)
  return groups.map(g => counts.get(g.label) === 1 ? g : { ...g, label: g.label + ' · ' + g.runtime.model })
    .sort((a, b) => a.label.localeCompare(b.label, 'ko'))
}

export function assignment(
  panel: ReviewPanel, routes: ReadonlyMap<string, RoleRoute>, draft: Distribution,
  catalog: readonly RoleRuntime[], reconcile: ReadonlySet<string> = new Set(), pinChanges: ReadonlySet<string> = new Set(),
) {
  const index = new Map(catalog.map(rt => [rt.id, rt]))
  const initial = distribution(panel, routes)
  const edits: RouteEdit[] = []
  /** What the roles call once this is saved. The connections that are `inUse` were taken as the server lists them. */
  const active: (RouteEdit & { readonly inUse: boolean })[] = []
  const pinnedRoles = new Set<string>()
  const plan: Record<string, readonly Voter[]> = { ...panel.plan }
  const problems: string[] = []
  for (const role of panel.roles) {
    const voters = draft.get(role.id) ?? []
    const original = initial.get(role.id)!
    // Show the operator's choice even when an empty or unknown slot cannot yet produce a voter.
    const wasPinned = panel.plan[role.id]?.[0]?.pinned === true
    const pinned = voters.length === 1 && !!panel.singleModelGuard && wasPinned !== pinChanges.has(role.id)
    if (pinned) pinnedRoles.add(role.id)
    const reapprove = reconcile.has(role.id) && !!panel.plan[role.id]
    if (pinned === wasPinned && !reapprove && voters.length === original.length && voters.every((s, i) => sameSlots(s, original[i]!))) continue
    if (!voters.length || voters.length > role.seats.length) return invalid()
    // Adopting the connections in use writes the team only, so an order may stay as it is.
    if (!reapprove && role.seats.slice(0, Math.max(voters.length, original.length)).some(key => routes.get(key)?.order)) {
      problems.push(role.title + '의 단계별 모델 순서는 모델 화면에서 바꾸세요.')
      continue
    }
    const team = voters.length > 1
    const group: Voter[] = []
    if (team || pinned) plan[role.id] = group
    else delete plan[role.id]
    const distinct = new Set<string>()
    for (const [i, slots] of voters.entries()) {
      const output = role.seats[i]!
      const saved = routes.get(output)
      const dirty = !sameSlots(slots, saved?.slots ?? [])
      const inUse = reapprove && !dirty
      const prefix = role.title + (team ? ' ' + (i + 1) : '') + ' · '
      active.push({ output, primary: role.id, slots, inUse })
      if (saved?.enabled === false) problems.push(prefix + '사용 중지된 경로입니다.')
      const head = index.get(slots[0] ?? '')
      if (!head || !slots.length) { problems.push(prefix + '모델을 골라 주세요.'); continue }
      if (new Set(slots).size !== slots.length) problems.push(prefix + '같은 연결을 두 번 쓸 수 없습니다.')
      for (const id of slots) {
        const item = index.get(id)
        if (!item) { problems.push(prefix + '현재 없는 연결입니다.'); continue }
        const reason = blockedReason(item, role, saved?.budget ?? routes.get(role.id)?.budget, inUse)
        if (reason) problems.push(prefix + modelLabel(item) + ' · ' + reason)
        if ((team || pinned) && item.model !== head.model) problems.push(prefix + '한 표의 대체 연결에는 같은 모델만 넣을 수 있습니다.')
      }
      if (team || pinned) {
        const key = runtimeModelIdentity(head)
        if (distinct.has(key)) problems.push(role.title + '에는 서로 다른 모델을 골라 주세요. 계정과 추론 강도만 다르면 한 표입니다.')
        distinct.add(key)
        group.push({ output, slots, model: head.model, ...(pinned ? { pinned: true as const } : {}) })
      }
      if (dirty) edits.push({ output, primary: role.id, slots })
    }
  }
  const changePanel = !samePlan(panel.plan, plan)
  return { edits, active, plan, pinnedRoles, changePanel, problems: [...new Set(problems)], changed: changePanel || edits.length > 0 }
}
