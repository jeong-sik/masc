/** Routing is by installation and run. An exact model output is not a Patchbay event. */
import { signalReader } from '../../patchbay/patchbay-output-fields'
import { inJack, moduleAddrKey } from '../../lib/patchbay-address'
import { unsavedPatch } from '../../patchbay/patchbay-drafts'
import {
  canConnectJacks, createEmptyPatch, newCable, nextUniqueSlug, parseInJack, parseOutJack,
  rejectReasonCode, renderPatchToml, repointed, wakeOptionsFor,
  type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { walkRefusalsMessage } from '../../patchbay/patchbay-walk-law'
import { modulesOf, rackOf, type RackModule } from './addon-rack'
import { fetchLaneAddonsRelay } from './lane-addons-relay'
import { isServingWorker, type LaneAddonsPayload } from './types'

export type TargetTransport = Pick<PatchbayTransport, 'loadSnapshot' | 'viewDraft' | 'savePatch'>

export function installedSource(module: RackModule) {
  const { installationId, runId, instance, wiring } = module
  if (!module.declared || !module.enabled || !installationId || !runId || !module.live
      || module.workerHidden || module.application !== 'applied' || module.reasons.length
      || !instance || !isServingWorker(instance) || instance.run_id !== runId || !wiring?.ok) return null
  const names = [...new Set([...wiring.value.outputs, ...module.webhookOutputs])]
    .filter(name => !wiring.value.exactOutputs.includes(name)).sort()
  if (!names.length) return null
  const address = moduleAddrKey({ kind: 'addon', runId, installationId })
  const key = JSON.stringify([address, instance.instance_id, instance.incarnation, instance.revision, module.sourceRevision, names])
  return { address, key, names, runId, installationId }
}

export type InstalledSource = NonNullable<ReturnType<typeof installedSource>>

export function outputsFor(source: InstalledSource, snapshot: PatchbaySnapshot) {
  const addon = snapshot.availableAddons.find(port => port.runId === source.runId && port.installationId === source.installationId)
  const outputs = new Map<string, string>()
  if (addon?.enabled) {
    for (const { jack, produced } of addon.outJacks) {
      const out = parseOutJack(jack)
      if (!produced || out?.owner.kind !== 'addon' || moduleAddrKey(out.owner) !== source.address
          || out.port.kind !== 'addon_output') continue
      const id = out.port.outputId
      if (addon.outputs.includes(id) && source.names.includes(id)) outputs.set(jack, id)
    }
  }
  return outputs
}

interface Destination {
  readonly jack: string
  readonly label: string
  readonly kind: 'personal' | 'team'
  readonly members: readonly string[] | null
}

// Shared patches cannot reach a person's Keeper, even indirectly via
// dispatch_one. The snapshot positively identifies the operator's Keepers
// through the walk host list. It gives no such owner proof for other names.
export function destinations(snapshot: PatchbaySnapshot, patch: PatchbayPatch): Destination[] {
  const hosts = new Set(snapshot.walkVocabulary?.hostKeepers)
  const allowed = new Set((snapshot.configuredKeeperNames ?? []).filter(name => patch.operatorAuthority || hosts.has(name)))
  const people = [...allowed].map((name): Destination => ({
    kind: 'personal', label: name, jack: inJack(moduleAddrKey({ kind: 'keeper', name }), 'inbox'), members: null,
  }))
  const teams = snapshot.groups.map((g): Destination => ({
    kind: 'team', label: g.name && snapshot.groups.some(other => other.id !== g.id && other.name === g.name)
      ? g.name + ' · ' + g.id : g.name || g.id, jack: inJack(moduleAddrKey({ kind: 'group', id: g.id }), 'dispatch_one'),
    members: g.members.map(member => member.name).filter(name => allowed.has(name)).sort(),
  }))
  return [...people, ...teams].filter(({ jack }) => isDispatch(jack))
}

export function isDispatch(jack: string) {
  const to = parseInJack(jack)
  return to?.target.kind === 'keeper' && to.port.kind === 'keeper_inbox'
    || to?.target.kind === 'group' && to.port.kind === 'group_dispatch_one'
}

export function related(snapshot: PatchbaySnapshot, source: InstalledSource, outputs: ReadonlyMap<string, string>) {
  return snapshot.patches.filter(p => p.cables.some(c => outputs.has(c.fromJack))
    || p.mounted?.includes(source.address) || p.bays?.some(b => b.modules.includes(source.address)))
}

export function blank(snapshot: PatchbaySnapshot, source: InstalledSource, title: string) {
  const reserved = [...snapshot.patches.map(p => p.id), ...snapshot.refusedPatches.map(f => f.idOrFile)]
  const pending = unsavedPatch()
  if (pending) reserved.push(pending.patch.id)
  const id = nextUniqueSlug(source.installationId, reserved)
  return createEmptyPatch(id, title + ' 담당자')
}

/** Never copy a gated route as an unconditional delivery. When the existing
 * recipients have different rules, the full editor must choose the rule. */
export function deliveryRule(base: PatchbayPatch | null, from: string) {
  const routes = base?.cables.filter(c => c.fromJack === from) ?? []
  const first = routes[0]
  if (!first) return { kind: 'new' } as const
  const { gate, whenFilter, wake, excludeActor } = first
  if (routes.some(c => !isDispatch(c.toJack) || c.gate !== gate || c.whenFilter !== whenFilter
    || c.wake !== wake || c.excludeActor !== excludeActor)) return { kind: 'complex' } as const
  return { kind: 'copy', rule: { gate, whenFilter, wake, excludeActor } } as const
}

export function retarget(snapshot: PatchbaySnapshot, patch: PatchbayPatch, base: PatchbayPatch | null, from: string, to: string, old?: PatchbayCable) {
  if (old) return { ...patch, cables: patch.cables.map(c => c.id === old.id ? repointed(c, to) : c) }
  const policy = deliveryRule(base, from)
  if (policy.kind === 'complex') return null
  // A replacement is a new connection even if an earlier row was removed
  // in this edit. Its passage history still belongs to that original row.
  const added = newCable([...(base?.cables ?? []), ...patch.cables], from, to, { fields: signalReader(snapshot)(from, patch) })
  return { ...patch, cables: [...patch.cables, policy.kind === 'copy' ? { ...added, ...policy.rule } : added] }
}

export function targetProblem(draft: PatchbayPatch, cable: PatchbayCable, snapshot: PatchbaySnapshot) {
  const peers = draft.enabled ? snapshot.patches.filter(p => p.id !== draft.id && p.enabled) : []
  if (peers.some(p => p.cables.some(c => c.fromJack === cable.fromJack && c.toJack === cable.toJack))) {
    return '다른 활성 Patch가 이미 이 신호를 같은 곳에 전달합니다.'
  }
  if (!wakeOptionsFor(cable).some(w => w.mode === cable.wake)) return '진행 중인 턴에 보내는 신호는 개인만 받을 수 있습니다.'
  const fits = canConnectJacks(cable.fromJack, cable.toJack, draft.utilities,
    draft.cables.filter(c => c.id !== cable.id), { isAdmin: true, peerEnabledPatches: peers })
  return fits.ok ? null : rejectReasonCode(fits.reason)
}

/** A write may have reached the server. Even a new patch must then be read
 * by the submitted ID instead of opening another blank draft. */
export type SaveNotice = { kind: 'refused' | 'reload' | 'read_back'; message: string }

type SaveResult =
  | { kind: 'saved'; snapshot: PatchbaySnapshot; patch: PatchbayPatch }
  | SaveNotice
  | { kind: 'cancelled' }

const stale: SaveResult = { kind: 'reload', message: '설치, 담당자 또는 Patch가 변경되어 저장하지 않았습니다. 다시 읽어 주세요.' }
const uncertain: SaveResult = { kind: 'read_back', message: '저장 결과를 확인하지 못했습니다. 다시 읽어 현재 연결을 확인해 주세요.' }
const recheck: SaveResult = {
  kind: 'read_back', message: 'Patch를 저장했지만 현재 설치와 담당자 연결을 확인할 수 없습니다. 다시 읽어 주세요.',
}
const cancelled: SaveResult = { kind: 'cancelled' }

function sameDocument(a: PatchbayPatch | undefined, b: PatchbayPatch) {
  return a?.id === b.id && renderPatchToml(a) === renderPatchToml(b)
}

function sameInstallation(source: InstalledSource, payload: LaneAddonsPayload) {
  const config = payload.configuration
  const declaration = config?.declarations.find(d => d.id === source.installationId)
  if (!config?.complete || declaration?.application.kind !== 'applied'
    || declaration.instance_id !== declaration.application.instance_id || declaration.run_id !== source.runId) return false
  const live = modulesOf(rackOf(payload, [])).find(m => m.installationId === source.installationId)
  return !!live && installedSource(live)?.key === source.key
}

function stillOffered(source: InstalledSource, initial: PatchbaySnapshot, fresh: PatchbaySnapshot,
  base: PatchbayPatch | null, draft: PatchbayPatch, phase: 'before' | 'after'): boolean {
  const initialOutputs = outputsFor(source, initial)
  const outputs = outputsFor(source, fresh)
  if (base?.cables.some(before => !draft.cables.some(c => c.id === before.id && c.toJack === before.toJack)
    && (!outputs.has(before.fromJack) || !isDispatch(before.toJack)))) return false
  const then = destinations(initial, draft)
  const now = destinations(fresh, draft)
  return draft.cables.every(c => {
    const kept = base?.cables.some(before => before.id === c.id && before.toJack === c.toJack)
    if (kept && (phase === 'before' || !initialOutputs.has(c.fromJack) || !isDispatch(c.toJack))) return true
    const old = then.find(d => d.jack === c.toJack)
    const current = now.find(d => d.jack === c.toJack)
    return outputs.has(c.fromJack) && !!current && current.members?.length !== 0
      && JSON.stringify(current) === JSON.stringify(old) && (kept || targetProblem(draft, c, fresh) === null)
  })
}

// Recheck recipients and the worker near dispatch, then let the server compare
// the original document revision under its lock before it replaces anything.
export async function saveTargets(
  transport: TargetTransport, source: InstalledSource, initial: PatchbaySnapshot,
  base: PatchbayPatch | null, draft: PatchbayPatch, signal: AbortSignal, active: () => boolean,
): Promise<SaveResult> {
  if (!active()) return cancelled
  if (!transport.viewDraft) return { kind: 'refused', message: '여기서는 연결을 검증할 수 없습니다. Patchbay에서 편집하세요.' }
  let state: 'checking' | 'sent' | 'saved' = 'checking'
  const inspect = () => Promise.all([fetchLaneAddonsRelay({ signal }), transport.loadSnapshot(signal)])
  try {
    const toml = renderPatchToml(draft)
    const check = await transport.viewDraft(draft.id, toml, signal)
    if (!active()) return cancelled
    if (!check.ok) return { kind: 'refused', message: '서버가 연결을 확인하지 못해 저장하지 않았습니다.' }
    if (check.value.kind === 'validation_failure') return { kind: 'refused', message: check.value.reason }
    const reviewed = check.value.patch
    if (!sameDocument(reviewed, draft)) return stale
    if (check.value.patch.selfRunningLoop?.length) {
      return { kind: 'refused', message: '이 연결은 작업을 계속 반복합니다. Patchbay에서 흐름을 확인하세요.' }
    }
    const [addons, fresh] = await inspect()
    if (!active()) return cancelled
    if (!addons.ok || !fresh.ok) return { kind: 'refused', message: '최신 설정을 읽지 못해 저장하지 않았습니다.' }
    const current = fresh.value.patches.find(p => p.id === draft.id)
    // An account can lose permission without the stored TOML changing.
    if (base && current && !current.access?.editable) {
      return {
        kind: 'reload',
        message: '이 패치를 편집할 수 없어 저장하지 않았습니다. 다시 읽으면 저장하지 않은 연결 변경이 사라집니다.',
      }
    }
    if ((base ? !base.revision || current?.revision !== base.revision || current.toml !== base.toml : !!current)
      || unsavedPatch()?.patch.id === draft.id
      || !sameInstallation(source, addons.value)
      || !stillOffered(source, initial, fresh.value, base, draft, 'before')) return stale
    state = 'sent'
    const result = base === null
      ? await transport.savePatch(draft.id, reviewed.toml, true)
      : await transport.savePatch(draft.id, reviewed.toml, false, base.revision)
    if (!active()) return cancelled
    if (!result.ok) return uncertain
    switch (result.value.kind) {
      case 'revision_conflict':
      case 'already_exists': return stale
      case 'walk_refused': return { kind: 'refused', message: walkRefusalsMessage(result.value.refusals) }
      case 'authority_denied': return { kind: 'refused', message: '이 Patch를 변경할 권한이 없습니다.' }
      case 'validation_failure': return { kind: 'reload', message: result.value.reason }
      case 'storage_failure': return uncertain
      case 'saved': {
        const receipt = result.value.patch
        if (!receipt.revision || receipt.toml !== reviewed.toml || !sameDocument(receipt, draft)) return uncertain
        state = 'saved'
        const [installed, after] = await inspect()
        if (!active()) return cancelled
        if (!after.ok || !installed.ok || !sameInstallation(source, installed.value)) return recheck
        const saved = after.value.patches.find(p => p.id === draft.id)
        if (saved?.revision !== receipt.revision || saved.toml !== reviewed.toml || !sameDocument(saved, draft)
          || !stillOffered(source, initial, after.value, base, draft, 'after')) return recheck
        return { kind: 'saved', snapshot: after.value, patch: saved }
      }
    }
  } catch {
    if (state === 'saved') return recheck
    return state === 'sent' ? uncertain : { kind: 'refused', message: '설정을 확인할 수 없어 저장하지 않았습니다.' }
  }
}
