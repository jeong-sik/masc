/** A worker opts into the question form through a closed action variant. No
 * installation names, prompt text or event-name guesses select a workflow. */
import { followKind, journalAt, offersBrief, offersControls, readBrief, readControls, readOriginal, readPlans, replanKind, replanLimit, replanSchema, sameAction, sameBrief, type Brief, type Controls, type Original, type Plans } from './addon-workshop-contract'
import { isRecord } from '../../lib/type-guards'
import { hostRequest, modelWaits, type ModelWait } from './addon-host-wait'
import type { LaneAddonInstanceRow } from './types'

type Json = Record<string, unknown>
type Scope = 'external_review_only' | 'external_review_and_submit'
export interface WorkshopOffer {
  readonly scope: Scope
  readonly title: string
  readonly intro: string
  readonly example: string | null
  readonly max: number
  readonly otherActions: Json | null
  readonly planning?: boolean
  readonly controls?: boolean
  readonly replanLimit?: number
}

function line(raw: unknown): string | null {
  return typeof raw === 'string' && raw.trim() ? raw : null
}

export function workshopOffer(schema: Json | null): WorkshopOffer | null {
  if (!schema || schema.type !== 'object' || !Array.isArray(schema.oneOf) || 'properties' in schema) return null
  const variants = schema.oneOf.filter(isRecord)
  if (variants.length !== schema.oneOf.length) return null
  const candidates = variants.filter(v => isRecord(v.properties) && isRecord(v.properties.kind)
    && v.properties.kind.const === 'ask')
  const v = candidates[0]
  if (candidates.length !== 1 || !v || v.type !== 'object' || v.additionalProperties !== false
      || !Array.isArray(v.required) || !isRecord(v.properties)
      || !['topic', 'confirm', 'kind'].every(name => (v.required as unknown[]).includes(name))
      || v.required.length !== 3) return null
  const { topic, confirm, kind } = v.properties
  const planning = 'brief' in v.properties && offersBrief(v.properties.brief)
  if (Object.keys(v.properties).length !== (planning ? 4 : 3)) return null
  if (!isRecord(kind) || kind.type !== 'string' || !isRecord(topic) || topic.type !== 'string'
      || 'enum' in topic || 'const' in topic || topic.minLength !== 1
      || typeof topic.maxLength !== 'number' || !Number.isSafeInteger(topic.maxLength) || topic.maxLength < 1
      || !isRecord(confirm) || confirm.type !== 'string' || 'const' in confirm || !Array.isArray(confirm.enum)
      || confirm.enum.length !== 2 || !confirm.enum.includes('decline')) return null
  const scope = confirm.enum.find(item => item !== 'decline')
  if (scope !== 'external_review_only' && scope !== 'external_review_and_submit') return null
  const follow = variants.filter(item => isRecord(item.properties) && isRecord(item.properties.kind)
    && item.properties.kind.const === followKind)
  const controls = follow.length === 1 && offersControls(follow[0], scope)
  const replan = variants.filter(item => isRecord(item.properties) && isRecord(item.properties.kind)
    && item.properties.kind.const === replanKind)
  const limit = planning && controls && replan.length === 1 ? replanLimit(replan[0]) : undefined
  const remaining = variants.filter(item => {
    if (item === v || (controls && item === follow[0])) return false
    const id = isRecord(item.properties) && isRecord(item.properties.kind) ? item.properties.kind.const : null
    return !planning || !controls || !isWorkshopCommand(id)
  })
  return {
    scope, planning, controls, ...(limit && { replanLimit: limit }),
    title: line(topic.title) ?? '뭐가 궁금하세요?', intro: line(v.title) ?? '궁금한 내용을 질문으로 남겨 보세요.',
    max: topic.maxLength, example: line(topic.description),
    otherActions: remaining.length ? { ...schema, oneOf: remaining } : null,
  }
}

// These variants belong to the lead and the scheduler once a typed workshop owns the same actions.
export const isWorkshopCommand = (kind: unknown) => typeof kind === 'string'
  && ['plans', 'open', 'again', 'suggest_revision', 'stop', 'card', 'poll', followKind, replanKind].includes(kind)

/** Every value a member's schema spells out, as `const`, `enum` or a `oneOf` of either. */
function spelledValues(property: Json): readonly unknown[] {
  const branches = Array.isArray(property.oneOf) ? property.oneOf.filter(isRecord) : []
  return [property, ...branches].flatMap(item => [item.const, ...(Array.isArray(item.enum) ? item.enum : [])])
}

/** A generic form must never default an external review decision, including
 * when an older or newer worker advertises an unsupported consent shape. */
export function carriesReviewConsent(schema: Json | null): boolean {
  if (!schema) return false
  if (isRecord(schema.properties)) {
    const { kind, topic, confirm } = schema.properties
    if (isRecord(confirm)) {
      if (spelledValues(confirm).some(isReviewScope)) return true
      if (topic && isRecord(kind) && spelledValues(kind).includes('ask')) return true
    }
  }
  return [schema.oneOf, schema.anyOf, schema.allOf].some(branches => Array.isArray(branches)
    && branches.some(branch => isRecord(branch) && carriesReviewConsent(branch)))
}

export function isReviewScope(value: unknown): boolean {
  return typeof value === 'string' && value.startsWith('external_review_')
}

export const costNote = '질문과 검토 자료가 외부 모델로 전달될 수 있고 사용료가 발생할 수 있습니다. 정확한 비용은 작업량에 따라 다릅니다.'
export function submissionNote(scope: Scope): string {
  return scope === 'external_review_and_submit'
    ? '서비스에 질문과 결과를 전송하고, 결과물이 공개될 수 있습니다. 검수에서 반려돼도 미리보기 파일과 수정 내역이 서버에 전송될 수 있습니다.'
    : '서버 제출을 꺼 두었습니다. 진행 기록과 결과물이 외부 서비스에 올라가지 않으며 게시되지 않습니다.'
}

export const steps = ['intake', 'plan', 'make', 'review', 'result'] as const
const stages = ['waiting', 'assigned', 'processing', 'checking', 'repair', 'blocked', 'closed'] as const
const milestones = ['started', 'review', 'repair', 'filed'] as const
const deliveryStates = ['pending', 'reserved', 'posted', 'queued'] as const
export const previewSchema = 'masc.lane.workshop.preview.v1'
// Bound private page replies before allocating decoded bytes.
export const MAX_PREVIEW_BASE64 = 4 * 1024 * 1024
const checkStates = ['pending', 'passed', 'failed', 'unknown'] as const
const uploads = ['pending', 'uploaded', 'not_submitted', 'unconfirmed', 'disabled'] as const
const publications = ['published', 'unconfirmed', 'none'] as const
export interface WorkshopDelivery {
  readonly service: 'enabled' | 'disabled'
  readonly page: boolean
  readonly gate: typeof checkStates[number]
  readonly review: typeof checkStates[number]
  readonly upload: typeof uploads[number]
  readonly publication: typeof publications[number]
  readonly job: string | null
  readonly previewBytes?: number
  readonly serviceRun?: string
}
export interface Round {
  readonly kind: 'gate' | 'review'
  readonly ok: boolean
  readonly steps: number
  readonly failed: number
}

function readRounds(value: unknown): readonly Round[] | undefined {
  if (!Array.isArray(value) || value.length === 0) return
  const rounds: Round[] = []
  for (const row of value) {
    if (!isRecord(row) || (row.kind !== 'gate' && row.kind !== 'review') || typeof row.ok !== 'boolean'
      || typeof row.steps !== 'number' || !Number.isSafeInteger(row.steps) || row.steps < 0
      || typeof row.failed_steps !== 'number' || !Number.isSafeInteger(row.failed_steps)
      || row.failed_steps < 0 || row.failed_steps > row.steps || (row.ok && row.failed_steps > 0)) return
    rounds.push({ kind: row.kind, ok: row.ok, steps: row.steps, failed: row.failed_steps })
  }
  return rounds
}

export interface Progress {
  readonly hostRequest?: ReturnType<typeof hostRequest>
  readonly modelWait?: ModelWait
  readonly awaiting?: { port: string; since: number }
  readonly controls?: Controls
  readonly journal?: number
  readonly suggested?: boolean
  readonly brief?: Brief
  readonly plans?: Plans
  readonly original?: Original
  readonly comparisonRun?: string
  readonly saveAndPause?: boolean
  readonly opinionSaved?: boolean
  readonly askId?: string
  readonly views?: number
  readonly rounds?: readonly Round[]
  readonly preview?: string
  readonly delivery?: WorkshopDelivery
  readonly deliveryUnreadable?: boolean
  readonly deliveryConflict?: boolean
  readonly step: typeof steps[number]
  readonly kind: typeof stages[number]
  readonly headline: string
  readonly detail: string
  readonly failed: boolean
  readonly href: string | null
  readonly discord: { milestone: typeof milestones[number]; delivery: typeof deliveryStates[number] } | null
}
export interface WorkshopRun {
  readonly id: string
  readonly topic: string
  readonly scope: Scope | 'conflict' | null
  readonly observedAt: number
  readonly progress: Progress
}

function reportedScope(fields: Json): WorkshopRun['scope'] {
  const workshop = isRecord(fields.workshop) ? fields.workshop : null
  const wire = isRecord(workshop?.delivery) ? workshop.delivery : null
  const delivery = {
    service: (['enabled', 'disabled'] as const).find(value => value === wire?.service),
    upload: uploads.find(value => value === wire?.upload),
    publication: publications.find(value => value === wire?.publication),
  }
  const sent = fields.publication === 'published' || fields.publication === 'uploaded' || fields.publication === 'unconfirmed'
  const submitted = sent || delivery.upload === 'uploaded' || delivery.upload === 'unconfirmed' || delivery.publication === 'published'
  if (fields.dry === true || delivery.service === 'disabled')
    return submitted || fields.dry === false || delivery.service === 'enabled' ? 'conflict' : 'external_review_only'
  if (fields.dry === false || submitted || delivery.service === 'enabled') return 'external_review_and_submit'
  return workshop && 'delivery' in workshop ? 'conflict' : null
}

export function sameTopic(a: string, b: string) {
  return a.trim().normalize('NFC') === b.trim().normalize('NFC')
}

export function matchesQuestion(row: WorkshopRun, request: QuestionRequest) {
  return !row.progress.deliveryUnreadable && sameTopic(row.topic, request.action.topic) &&
    sameBrief(row.progress.brief, request.action.brief) &&
    (row.scope === request.action.confirm || (row.scope === null && row.progress.kind !== 'closed'))
}

function publicLink(value: unknown): string | null {
  if (typeof value !== 'string') return null
  try {
    const url = new URL(value)
    return url.protocol === 'https:' && !url.username && !url.password ? url.href : null
  } catch {
    return null
  }
}

// Service settings describe where work can go. Only the receipt can confirm
// that a result arrived or was published. Never turn a job URL into a page.
function readDelivery(raw: unknown, fields: Json, published: boolean): WorkshopDelivery | undefined {
  if (!isRecord(raw) || (raw.service !== 'enabled' && raw.service !== 'disabled')
    || typeof raw.page !== 'boolean') return
  const gate = checkStates.find(value => value === raw.gate)
  const review = checkStates.find(value => value === raw.review)
  const upload = uploads.find(value => value === raw.upload)
  const publication = publications.find(value => value === raw.publication)
  if (!gate || !review || !upload || !publication) return
  const sent = upload === 'uploaded' || upload === 'unconfirmed'
  if ((raw.service === 'disabled') !== (upload === 'disabled') || (sent && fields.dry === true)) return
  // Compare both ways. In particular, never describe a reported upload as
  // "not submitted" just because the inner receipt is out of date.
  if ((publication !== 'none') !== sent) return
  // A disabled service paired with a transfer is an explicit scope
  // conflict. Preserve that fact for reportedScope rather than guessing.
  if (upload === 'disabled') return { service: raw.service, page: raw.page, gate, review, upload, publication, job: null }
  if ((publication === 'published') !== published) return
  switch (fields.publication) {
    case 'published':
      if (!published || upload !== 'uploaded') return
      break
    case 'uploaded':
      if (upload !== 'uploaded') return
      break
    case 'unconfirmed':
      if (upload !== 'unconfirmed') return
      break
    case 'not_submitted':
      if (upload !== 'not_submitted') return
      break
    case null: case undefined:
      if (sent) return
      break
    default: return
  }
  if (publication === 'published' && (!published || upload !== 'uploaded' || !raw.page
    || gate === 'failed' || review === 'failed')) return
  const job = sent ? publicLink(raw.job_url) : null
  // A saved local document and a successful transfer can coexist with a report-only upload.
  const bytes = raw.preview_bytes
  const file = upload === 'uploaded' && fields.dry === false && raw.page && job &&
    typeof bytes === 'number' && Number.isSafeInteger(bytes) && bytes > 0 ? { previewBytes: bytes } : {}
  const serviceRun = publicLink(raw.run_url)
  return { service: raw.service, page: raw.page, gate, review, upload, publication, job, ...file,
    ...(serviceRun && serviceRun !== job ? { serviceRun } : {}) }
}

// A job receipt and a passing review are independent facts. Decode the
// declared result code on both the observed row and the retained receipt.
function failureTitle(status: unknown): string | null {
  switch (status) {
    case 'gate-fail': return '자동 검사를 통과하지 못했습니다'
    case 'review-fail': return '완성본 검수를 통과하지 못했습니다'
    case 'agent-fail': return '담당자가 작업을 마치지 못했습니다'
    case 'no-page': return '페이지가 만들어지지 않았습니다'
    case 'patch-fail': return '제출 파일을 준비하지 못했습니다'
    case 'base-fail': return '제작 전 검사에서 멈췄습니다'
    case 'slug-lost': return '제작 권한을 확인할 수 없습니다'
    case 'runner-error': return '실행 중 오류로 작업이 멈췄습니다'
    case 'held': return '확인이 필요해 작업이 보류되었습니다'
    default: return null
  }
}

function progressOf(fields: Json): (Progress & Pick<WorkshopRun, 'scope'>) | null {
  const raw = fields.workshop
  if (!isRecord(raw) || raw.schema !== 'masc.lane.workshop.v1') return null
  const step = steps.find(key => key === raw.step)
  const kind = stages.find(key => key === raw.kind)
  const headline = line(raw.headline)
  const detail = line(raw.detail)
  if (!step || !kind || !headline || !detail || (kind === 'closed' && step !== 'result')) return null
  const dc = isRecord(raw.discord) ? raw.discord : null
  const milestone = milestones.find(key => key === dc?.milestone)
  const discord = deliveryStates.find(key => key === dc?.delivery)
  const failure = kind === 'closed' ? failureTitle(fields.status) : null
  const published = kind === 'closed' && (fields.status === 'ok' || !('status' in fields))
    && fields.publication === 'published' && fields.dry === false
  const delivery = readDelivery(raw.delivery, fields, published)
  const preview = delivery?.page !== false && isRecord(raw.preview) && raw.preview.schema === previewSchema && typeof raw.preview.revision === 'string'
    && /^[a-f0-9]{64}$/.test(raw.preview.revision) ? raw.preview.revision : undefined
  const count = isRecord(raw.preview) ? raw.preview.view_count : undefined
  const views = typeof count === 'number' && Number.isSafeInteger(count) && count > 0 ? count : undefined
  const scope = reportedScope(fields)
  const brief = readBrief(raw.brief)
  const local = { step, kind, failed: failure !== null, brief,
    original: readOriginal(raw.original), comparisonRun: line(raw.comparison_run) ?? undefined,
    saveAndPause: raw.written_reply === 'save_and_pause',
    opinionSaved: raw.opinion_saved === true,
    preview: count === undefined || views ? preview : undefined, views, scope, rounds: readRounds(raw.rounds),
    deliveryUnreadable: 'delivery' in raw && !delivery,
    discord: milestone && discord ? { milestone, delivery: discord } : null }
  // Keep local work and the independent review visible, even in history.
  // The server receipt and local setting disagree about what was sent.
  if (scope === 'conflict') return { ...local, deliveryConflict: true, href: null, headline: failure ?? '제출 상태 확인 필요',
    detail: '제출 설정과 전송 기록이 다릅니다. 서버 작업 기록에서 전송 여부를 확인해 주세요.' }
  const url = published && (!('delivery' in raw) || delivery?.publication === 'published') ? publicLink(raw.public_url) : null
  const plans = readPlans(raw.plans)
  const matchingDelivery = delivery && fields.dry === (delivery.service === 'disabled')
  const planId = kind === 'waiting' && step === 'intake' && plans?.choice === null && brief?.mode === 'propose'
    && matchingDelivery && !delivery.page && delivery.publication === 'none' && !raw.ask_id ? line(raw.plan_id) : null
  const askId = kind === 'waiting' && delivery?.page && delivery.gate === 'passed' && delivery.review === 'passed'
    && delivery.publication !== 'published' && !raw.plan_id ? line(raw.ask_id) : null
  const pending = raw.awaiting
  const awaiting = kind === 'waiting' && isRecord(pending) && typeof pending.port === 'string'
    && typeof pending.since === 'number' && pending.since > 0 && Number.isFinite(new Date(pending.since * 1000).getTime())
    ? { port: pending.port, since: pending.since } : undefined
  const journal = journalAt(raw.journal)
  const suggested = isRecord(raw.journal) && raw.journal.suggested === true
  const offered = matchingDelivery && (raw.brief === undefined || brief)
    ? readControls(raw.controls) : undefined
  // Only a written pause on an unselected proposal has a private opinion
  // to edit. A skip, delivery failure or any live decision keeps its own UI.
  const replanRevision = offered && !offered.inConversation && offered.operations.includes('show_plans')
    && fields.stage === 'planning' && kind === 'waiting' && step === 'intake'
    && local.saveAndPause && local.opinionSaved && plans?.choice === null && brief?.mode === 'propose'
    && !('plan_id' in raw) && !('ask_id' in raw) && !('journal' in raw)
    && delivery && !delivery.page && delivery.publication === 'none'
    && isRecord(raw.replan) && raw.replan.schema === replanSchema && raw.replan.sequence === offered.sequence
    ? brief.revision : undefined
  const controls = offered && (journal === undefined || journal === offered.sequence)
    ? { ...offered, ...(local.saveAndPause && raw.can_compare === true && { canCompare: true }),
      ...(replanRevision && { replanRevision }) } : undefined
  const request = kind === 'waiting' && !askId && !planId && !awaiting ? hostRequest(raw.host_request) : undefined
  return { ...local, hostRequest: request, headline: failure ?? headline, delivery, ...(askId || planId ? { askId: askId ?? planId! } : {}), controls, journal, suggested, plans, awaiting,
    detail: failure && !delivery ? `${detail} · ${headline}` : detail,
    href: url !== delivery?.job && url !== delivery?.serviceRun ? url : null }
}

export function workshopRuns(instance: string, rows: readonly Json[], host?: LaneAddonInstanceRow): WorkshopRun[] {
  const runs = new Map<string, WorkshopRun>()
  const ambiguous = new Set<string>()
  for (const row of rows) {
    if (row.kind !== 'value' || typeof row.lane_id !== 'string' || !row.lane_id.startsWith(`${instance}/`) ||
        typeof row.observed_at !== 'number' || !Number.isFinite(row.observed_at) || !isRecord(row.fields)) continue
    const fields = row.fields
    const id = line(fields.run)
    const topic = line(fields.topic)
    if (!id || row.subject_id !== id || !topic || ambiguous.has(id)) continue
    const progress = progressOf(fields)
    if (!progress) continue
    if (runs.has(id)) {
      // Two distinct rows claiming the same run cannot resolve this request.
      runs.delete(id)
      ambiguous.add(id)
    } else {
      runs.set(id, { id, topic, scope: progress.scope, observedAt: row.observed_at, progress })
    }
  }
  const sorted = [...runs.values()].sort((a, b) => b.observedAt - a.observedAt)
  if (!host || host.instance_id !== instance || host.incarnation !== instance) return sorted
  const waits = modelWaits(host, sorted.flatMap(({ progress }) => progress.hostRequest ? [progress.hostRequest.id] : []))
  return sorted.map(run => {
    const { hostRequest: request } = run.progress
    if (!request) return run
    const match = waits.get(request.id)
    if (!match) return run
    const { label, until } = match
    const { deadline } = request
    const atRisk = until !== null && deadline !== null && until >= deadline
    return { ...run, progress: { ...run.progress, modelWait: { label, until, deadline, atRisk } } }
  })
}

export interface QuestionRequest {
  readonly instance_id: string
  readonly expected_incarnation: string
  readonly request_id: string
  readonly action: { readonly kind: 'ask'; readonly topic: string; readonly confirm: Scope; readonly brief?: Brief }
}
export type QuestionReceipt =
  | { state: 'queued' | 'running' | 'unverified' }
  | { state: 'rejected'; reason: string }
  | { state: 'unknown'; run: string | null }
  | { state: 'confirmed'; run: string; reused: boolean; archived: Progress | null; ended: boolean }

function rejection(raw: unknown) {
  switch (raw) {
    case 'scope_changed': return '제출 설정이 바뀌었습니다. 설정을 새로 읽고 확인해 주세요.'
    case 'already_in_progress_or_submitted': return '다른 대화에서 같은 작업을 진행했습니다. 원래 대화에서 확인해 주세요.'
    case 'catalog_unavailable': return '제작 선택지를 불러오지 못했습니다. 연결을 확인한 뒤 다시 시도하세요.'
    case 'invalid_brief': return '제작 선택지가 바뀌었거나 맞지 않습니다. 목록을 새로 읽은 뒤 표현과 목표를 확인하세요.'
    case 'different_brief': return '같은 질문을 다른 조건으로 맡긴 작업이 있습니다. 진행 상황에서 해당 작업에 수정 요청을 남기세요.'
    case 'invalid_topic': return '질문 길이와 내용을 확인해 주세요.'
    case 'invalid_space': return '페이지를 만들 공간이 설정되지 않았습니다. Add-on 설정을 확인하세요.'
    default: return '요청을 시작하지 못했습니다. Add-on 연결과 실행 기록을 확인해 주세요.'
  }
}

export function readReceipt(raw: unknown, request: QuestionRequest): QuestionReceipt {
  const unverified = { state: 'unverified' } as const
  if (!isRecord(raw) || raw.instance_id !== request.instance_id || raw.incarnation !== request.expected_incarnation ||
      raw.request_id !== request.request_id || !sameAction(raw.action, request.action)) return unverified
  const result = isRecord(raw.result) ? raw.result : null
  const run = line(result?.run)
  const archived = result && progressOf(result)
  if (result && (raw.state === 'confirmed' || raw.state === 'outcome_unknown')) {
    // A starting question may have no receipt. A malformed progress envelope
    // must not turn an explicit, unreadable delivery into an absent one.
    const unreadable = archived ? archived.deliveryUnreadable
      : isRecord(result.workshop) && 'delivery' in result.workshop
    const reported = archived ? archived.scope : reportedScope(result)
    if (unreadable || (archived && !sameBrief(archived.brief, request.action.brief)) ||
        (archived?.brief && typeof result.topic !== 'string') ||
        (reported && reported !== request.action.confirm) ||
        ('topic' in result && (typeof result.topic !== 'string' || !sameTopic(result.topic, request.action.topic)))) return unverified
  }
  switch (raw.state) {
    case 'queued': case 'running': return { state: raw.state }
    case 'failed_before_effect': return { state: 'rejected', reason: rejection(result?.refused) }
    case 'outcome_unknown': return { state: 'unknown', run }
    case 'confirmed': return run && result
      ? { state: 'confirmed', run, reused: result.reused === true, ended: result.stage === 'filed',
          archived }
      : unverified
    default: return unverified
  }
}
