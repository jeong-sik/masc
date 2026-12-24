import {
  fetchRuntimeTomlConfig, previewRuntimeTomlConfig, RuntimeTomlRevisionConflict,
  RuntimeTomlSaveRejected, saveRuntimeTomlConfig,
} from '../../api/dashboard-runtime'
import { resourceCache } from '../../core/resource-cache'
import { announceRuntimeTomlWriteUncertain, runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import { isJsonRecord } from '../../lib/wire-decode'
import { modulesOf, rackOf, type RackModule } from './addon-rack'
import { fetchLaneAddonsRelay } from './lane-addons-relay'
import {
  isServingWorker, loadRuntimeResolved, RUNTIME_RESOLVED_KEY, RUNTIME_RESOLVED_NOTICES,
  RUNTIME_RESOLVED_TTL_MS, type RuntimeResolvedPayload, type RuntimeReviewModelFamily,
} from './types'
import {
  assignment, blockedReason, buildModelIdentityIndex, decodePanel, manualRoles, samePlan,
  type Distribution, type ModelIdentityIndex, type ReviewPanel, type ReviewPlan, type RoleRuntime,
} from './addon-role-plan'
import { clientsNeedingAccountLimit, missingLimits, readRoles, sameSlots, writeRoles, RoleError, type RoleRoute } from './addon-role-toml'
import { callOperator, currentAdmin } from './addon-operator'

export { currentAdmin }
export function roleTarget(module: RackModule) {
  const { installationId, runId, instance, wiring } = module
  if (!module.declared || !module.enabled || !module.live || !installationId || !runId || module.workerHidden
    || module.application !== 'applied' || module.reasons.length || !instance || !isServingWorker(instance)
    || instance.run_id !== runId || !wiring?.ok || !wiring.value.exactOutputs.length) return null
  const outputs = wiring.value.exactOutputs
  const address = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation }
  return { installationId, address, outputs, key: JSON.stringify([installationId, runId, address, module.sourceRevision, instance.revision, outputs]) }
}
export type RoleTarget = NonNullable<ReturnType<typeof roleTarget>>

export interface RoleSnapshot {
  readonly path: string
  readonly revision: string
  readonly generation: number
  readonly source: string
  readonly panel: ReviewPanel
  readonly routes: ReadonlyMap<string, RoleRoute>
  readonly catalog: readonly RoleRuntime[]
  readonly reviewModelFamilies: readonly RuntimeReviewModelFamily[]
  readonly identities: ModelIdentityIndex
  readonly unspecifiedModels: ReadonlySet<string>
  readonly admitted: ReadonlyMap<string, readonly string[]>
}

function stale(): never {
  throw new RoleError('설정이나 플러그인이 바뀌었습니다. 다시 읽고 확인해 주세요.')
}

export { RoleError }

function assertActive(session: Session, generation?: number) {
  if (session.signal.aborted || !currentAdmin(session.epoch)
    || (generation !== undefined && generation !== runtimeTomlSourceGeneration.peek())) stale()
}

export interface Session { readonly target: RoleTarget; readonly epoch: number; readonly signal: AbortSignal }

async function operator(session: Session, body: Record<string, unknown>) {
  assertActive(session)
  const result = await callOperator(session.epoch, session.signal, session.target.address, body)
  assertActive(session)
  if (!result) throw new RoleError('관리자 연결을 확인할 수 없습니다. 다시 읽어 주세요.')
  return result
}

async function rawPanelFor(session: Session, save?: { expected_revision: string; plan: ReviewPlan }): Promise<unknown | null> {
  if (!save) {
    const { schema } = await operator(session, { mode: 'describe' })
    const tool = isJsonRecord(schema) && isJsonRecord(schema.properties) ? schema.properties.tool : undefined
    if (!isJsonRecord(tool) || !Array.isArray(tool.enum) || !tool.enum.includes('review_panel_v1')) {
      return null
    }
  }
  const reply = await operator(session, { mode: 'invoke', arguments: {
    tool: 'review_panel_v1', arguments: save ? { operation: 'save', ...save } : { operation: 'read' },
  } })
  if (reply.status !== 'confirmed') throw new RoleError('플러그인에서 팀 구성을 확인하지 못했습니다. 다시 읽어 주세요.')
  return reply.result
}

function reviewCatalogOf(resolved: RuntimeResolvedPayload) {
  const catalog = resolved.review_model_catalog
  if (!catalog) stale()
  const reviewModelFamilies = catalog.families
  const unspecifiedModels = new Set(catalog.unspecified_models.map(m => m.trim().toLowerCase()))
  const identities = buildModelIdentityIndex(reviewModelFamilies, resolved.runtimes)
  return { reviewModelFamilies, unspecifiedModels, identities }
}

/** Titles for Patchbay signals do not require the administrator's raw runtime file. */
export async function loadOutputLabels(session: Session) {
  const [raw, resolved] = await Promise.all([
    rawPanelFor(session),
    resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, loadRuntimeResolved, {
      ttlMs: RUNTIME_RESOLVED_TTL_MS,
      topics: RUNTIME_RESOLVED_NOTICES,
      reason: 'mount',
    }),
  ])
  assertActive(session)
  if (raw === null) return manualRoles(session.target.outputs).outputs
  if (resolved.kind !== 'value') stale()
  const { identities, unspecifiedModels } = reviewCatalogOf(resolved.data)
  return decodePanel(raw, session.target.outputs, identities, unspecifiedModels).outputs
}

async function confirmInstallation(session: Session) {
  const addons = await fetchLaneAddonsRelay({ signal: session.signal })
  if (!addons.ok || !addons.value.configuration?.complete) stale()
  const live = modulesOf(rackOf(addons.value, [])).find(m => m.installationId === session.target.installationId)
  if (!live || roleTarget(live)?.key !== session.target.key) stale()
}

function admittedRoutes(target: RoleTarget, resolved: RuntimeResolvedPayload) {
  if (resolved.exact_lanes.state !== 'read') throw new RoleError('현재 실행할 수 있는 모델 목록을 확인하지 못했습니다.')
  const routes = new Map(resolved.exact_lanes.lanes.map(l => [l.id, l.runtime_ids]))
  return new Map(target.outputs.map(k => [k, routes.get(target.installationId + '/' + k) ?? []]))
}

export async function loadRoles(session: Session): Promise<RoleSnapshot> {
  const generation = runtimeTomlSourceGeneration.peek()
  const check = () => assertActive(session, generation)
  check()
  const [source, resolved, rawPanel] = await Promise.all([
    fetchRuntimeTomlConfig({ signal: session.signal, beforeDispatch: check, checkLoaded: true }),
    loadRuntimeResolved(session.signal), rawPanelFor(session),
  ])
  check()
  if (!source.ok || !source.path || !resolved.ok || source.path !== resolved.value.config_path) stale()
  if (!source.matches_loaded_config) {
    throw new RoleError('저장된 설정 파일과 서버가 쓰는 설정이 다릅니다. 모델 화면에서 바뀐 파일을 읽은 뒤 여기서 다시 읽으세요.')
  }
  const { reviewModelFamilies, unspecifiedModels, identities } = reviewCatalogOf(resolved.value)
  const panel = rawPanel === null
    ? manualRoles(session.target.outputs)
    : decodePanel(rawPanel, session.target.outputs, identities, unspecifiedModels)
  const needsLimit = clientsNeedingAccountLimit(source.source_text, resolved.value.runtimes)
  const admitted = admittedRoutes(session.target, resolved.value)
  const catalog: RoleRuntime[] = resolved.value.runtimes.map(rt => {
    if (!rt.review_model || typeof rt.credential_ready !== 'boolean') stale()
    return {
      ...rt,
      credential_ready: rt.credential_ready,
      review_model: rt.review_model,
      needsAccountLimit: needsLimit.has(rt.id),
    }
  })
  return {
    path: source.path, revision: source.source_revision, generation, source: source.source_text, panel,
    routes: readRoles(source.source_text, session.target.installationId, session.target.outputs, admitted),
    catalog,
    reviewModelFamilies,
    identities,
    unspecifiedModels,
    admitted,
  }
}

function validateDraft(base: RoleSnapshot, draft: Distribution, target: RoleTarget, reconcile: ReadonlySet<string>, pinChanges: ReadonlySet<string>) {
  const choice = assignment(base.panel, base.routes, draft, base.catalog, reconcile, pinChanges)
  if (!choice.changed || choice.problems.length) throw new RoleError(choice.problems[0] ?? '변경사항이 없습니다.')
  const selected = choice.edits.flatMap(row => row.slots)
  const limits = missingLimits(base.source, base.catalog.filter(rt => selected.includes(rt.id)), base.catalog)
  return { ...choice, limits, source: writeRoles(base.source, target.installationId, target.outputs, choice.edits, limits) }
}

export async function previewRoles(session: Session, base: RoleSnapshot, draft: Distribution, reconcile: ReadonlySet<string>,
  pinChanges: ReadonlySet<string> = new Set()) {
  const proposed = validateDraft(base, draft, session.target, reconcile, pinChanges)
  const check = () => assertActive(session, base.generation)
  check()
  const result = await previewRuntimeTomlConfig(proposed.source, { beforeDispatch: check })
  check()
  if (!result.ok || !result.can_save || !result.validation.valid || result.runtime_validation || result.exact_output_warnings.length) {
    throw new RoleError('이 조합은 서버 설정 검사를 통과하지 못했습니다. 다른 연결이나 모델을 골라 주세요.')
  }
  return proposed
}

export type RolePreview = Awaited<ReturnType<typeof previewRoles>>

function sameChoices(base: RoleSnapshot, snapshot: RoleSnapshot, proposed: RolePreview) {
  const identity = (rt: RoleRuntime) => [
    rt.model, rt.provider_id, rt.binding_table_key, rt.declared_reasoning_effort, rt.exact_slot_kind, rt.supports_image_input,
    rt.exact_body_deadline_missing, rt.credential_state, rt.credential_ready, rt.max_output_tokens, rt.is_local,
    rt.review_model.model_identity, rt.review_model.display_label, rt.review_model.effective_effort,
    rt.review_model.is_antigravity, rt.review_model.status,
  ]
  if (base.panel.singleModelGuard !== snapshot.panel.singleModelGuard) return false
  return proposed.active.every(row => {
    const role = snapshot.panel.roles.find(r => r.id === row.primary)
    const initial = base.panel.roles.find(r => r.id === row.primary)
    if (!role || !initial || role.images !== initial.images || !sameSlots(role.seats, initial.seats)) return false
    const reserve = snapshot.routes.get(row.output)?.budget ?? snapshot.routes.get(row.primary)?.budget
    return row.slots.every(id => {
      const before = base.catalog.find(rt => rt.id === id)
      const after = snapshot.catalog.find(rt => rt.id === id)
      return !!before && !!after && !blockedReason(after, role, reserve, row.inUse)
        && JSON.stringify(identity(before)) === JSON.stringify(identity(after))
    })
  })
}

function verifyBindings(base: RoleSnapshot, snapshot: RoleSnapshot, proposed: RolePreview) {
  return base.path === snapshot.path && proposed.source === snapshot.source && sameChoices(base, snapshot, proposed)
    && proposed.active.every(row => sameSlots(row.slots, snapshot.admitted.get(row.output) ?? []))
}

/** One guarded write per owner. A runtime receipt never stands in for the
 * worker's independent consent to increase or decrease the number of voters. */
export async function saveRoles(session: Session, base: RoleSnapshot, preview: RolePreview) {
  let generation = base.generation
  const check = () => assertActive(session, generation)
  check()
  const [, current] = await Promise.all([confirmInstallation(session), loadRoles(session)])
  check()
  if (current.revision !== base.revision || current.source !== base.source || current.path !== base.path
    || current.panel.revision !== base.panel.revision || !samePlan(base.panel.plan, current.panel.plan)
    || !sameChoices(base, current, preview)) stale()
  let runtimeChanged = false
  if (base.source !== preview.source) {
    let dispatched = false
    try {
      const receipt = await saveRuntimeTomlConfig(preview.source, base.revision, {
        expectedSourcePath: base.path, beforeDispatch: () => { check(); dispatched = true },
        onCommitted: () => { generation = runtimeTomlSourceGeneration.peek() },
      })
      runtimeChanged = true
      const registry = receipt.application.exact_output_registry
      if (receipt.commit.durability === 'unconfirmed' || receipt.application.routing.requires_restart
        || registry.status !== 'applied' || receipt.commit.warnings.length) {
        throw new RoleError('설정은 저장됐지만 적용을 확인하지 못했습니다. 팀 구성을 바꾸지 않았습니다.')
      }
    } catch (error) {
      if (!dispatched || error instanceof RuntimeTomlRevisionConflict) stale()
      if (error instanceof RuntimeTomlSaveRejected) throw new RoleError('서버가 모델 변경을 거부했습니다. 설정을 다시 읽어 주세요.')
      if (error instanceof RoleError) throw error
      announceRuntimeTomlWriteUncertain()
      throw new RoleError('모델 저장 여부가 불확실합니다. 다시 읽고 확인해 주세요.')
    }
  }
  try {
    check()
    let read = runtimeChanged ? await loadRoles(session) : current
    if (!verifyBindings(base, read, preview) || read.panel.revision !== base.panel.revision) stale()
    if (preview.changePanel) {
      check()
      if (!base.panel.revision) stale()
      const savedRaw = await rawPanelFor(session, { expected_revision: base.panel.revision, plan: preview.plan })
      if (savedRaw === null) stale()
      const saved = decodePanel(savedRaw, session.target.outputs, read.identities, read.unspecifiedModels)
      if (!samePlan(saved.plan, preview.plan) || saved.revision === base.panel.revision) stale()
      read = await loadRoles(session)
      if (read.panel.revision !== saved.revision) stale()
    }
    check()
    if (!samePlan(read.panel.plan, preview.plan) || !verifyBindings(base, read, preview)) stale()
    return read
  } catch {
    throw new RoleError(runtimeChanged
      ? '모델 경로는 저장됐지만 전체 배정을 확인하지 못했습니다. 다시 읽어 팀 구성을 확인해 주세요.'
      : '팀 설정을 확인하지 못했습니다. 다시 읽어 저장 결과를 확인해 주세요.')
  }
}
