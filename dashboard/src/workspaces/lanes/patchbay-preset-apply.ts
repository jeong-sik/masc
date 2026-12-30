/** Applying a preset: what the sheet asks, what a press on 적용 would save, and the writes in order. */

import { useCallback, useEffect, useRef, useState, type RefObject } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { mergeApprovalRules } from './patchbay-approval-rules'
import { recordSavedPatch } from './patchbay-cable-activity'
import { storedTarget, type OverwriteBlock } from './patchbay-edit-rights'
import { sameEffectFilter } from '../../patchbay/patchbay-effect-filter'
import { sameGate } from '../../patchbay/patchbay-gate'
import { forgetUnwiredHidden } from './patchbay-hidden-modules'
import {
  encodeFilterExpr,
  judgesToolCalls,
  nextUniqueSlug,
  parseFilterExpr,
  parseOutJack,
  renderPatchToml,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayJudge,
  type PatchbayPatch,
} from '../../patchbay/patchbay-model'
import { usePresetOutputs } from './patchbay-preset-outputs'
import { presetRoster, type PresetRoster } from './patchbay-preset-roles'
import type { PatchbayPreset } from './patchbay-presets'
import { storedOnRack, type RackDraft } from './patchbay-rack-draft'
import { formatPartialAppliedSuffix, mergeGroupAndRoleProgress } from './patchbay-rack-helpers'
import type { RackSandbox } from './patchbay-rack-sandbox'
import type { RackSnapshot } from './patchbay-rack-snapshot'
import type { RackSync } from './patchbay-rack-sync'
import { saveRefusalMessage, type RackWrites } from './patchbay-rack-writes'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { pushShellToast } from '../../shell/shell-state'

/** What to do when a saved patch has the preset's id: save a copy that is switched off, or replace it. */
type PresetSaveMode = 'new' | 'overwrite'

export interface PresetSheetState {
  readonly opened: boolean
  readonly goalChoices: ReadonlyMap<string, string>
  readonly selectGoal: (slot: string, goalId: string) => void
  readonly mode: PresetSaveMode
  readonly setMode: (mode: PresetSaveMode) => void
  /** The group each Keeper goes to, by Keeper name. */
  readonly choices: ReadonlyMap<string, string>
  readonly setChoices: (next: (previous: ReadonlyMap<string, string>) => ReadonlyMap<string, string>) => void
  readonly progress: string | null
  readonly setProgress: (progress: string | null) => void
  readonly error: string | null
  readonly setError: (error: string | null) => void
  readonly panelRef: RefObject<HTMLDivElement | null>
  /** Opens the sheet with nothing chosen. */
  readonly open: () => void
  /** Does nothing while a write is under way. */
  readonly close: () => void
  /** Closes the sheet and forgets its answers. Stable. */
  readonly reset: () => void
}

export function usePresetSheetState(saving: boolean): PresetSheetState {
  const [opened, setOpened] = useState(false)
  const [goalChoices, setGoalChoices] = useState<ReadonlyMap<string, string>>(new Map())
  const [mode, setMode] = useState<PresetSaveMode>('new')
  const [choices, setChoices] = useState<ReadonlyMap<string, string>>(new Map())
  const [progress, setProgress] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const panelRef = useRef<HTMLDivElement>(null)
  const reset = useCallback(() => {
    setOpened(false)
    setGoalChoices(new Map())
    setMode('new')
    setError(null)
    setProgress(null)
  }, [])
  const close = useCallback(() => {
    if (saving) return
    setOpened(false)
    setError(null)
  }, [saving])
  return {
    opened,
    goalChoices,
    selectGoal: (slot, goalId) => setGoalChoices(previous => new Map(previous).set(slot, goalId)),
    mode,
    setMode,
    choices,
    setChoices,
    progress,
    setProgress,
    error,
    setError,
    panelRef,
    open: () => {
      reset()
      setChoices(new Map())
      setOpened(true)
    },
    close,
    reset,
  }
}

interface Change<T> {
  readonly before: T
  readonly after: T
}

interface ToolCableChange {
  readonly keeper: string
  readonly calls: Change<string> | null
  readonly gate: Change<string | null> | null
  readonly judge: Change<string | null> | null
}

export interface PresetPlan {
  readonly goalSlots: ReadonlyMap<string, string>
  readonly goalTitles: ReadonlyMap<string, string>
  /** What a press on 적용 saves. Null until all required bindings have been chosen. */
  readonly patch: PatchbayPatch | null
  /** The saved patch that has the preset's id. */
  readonly target: NonNullable<PatchbayPatch['editBase']>['current']
  readonly copyId: string
  /** Why overwriting the original is not offered. */
  readonly copyOnly: 'held-draft' | OverwriteBlock | null
  readonly savesCopy: boolean
  /** The approval rules of the replaced patch. They stay, ahead of the preset's own. */
  readonly keptRules: NonNullable<PatchbayPatch['outsideText']>
  /** The judges of the replaced patch that the save writes differently, because the patch on the rack has its own
   *  with the same id. */
  readonly replacedJudges: readonly PatchbayJudge[]
  /** The cables that take tool calls to the judges of the replaced patch. They stay with those judges, but for the
   *  cable of a Keeper whose tool calls the patch on the rack takes itself: a Keeper has one. */
  readonly keptToolCables: readonly PatchbayCable[]
  /** Stored cables whose choice of calls, gate or judge changes on overwrite. */
  readonly replacedToolCables: readonly ToolCableChange[]
}

/** The preset's cables, then the kept ones. A kept cable whose id the preset uses takes a free one. */
function withKeptCables(own: readonly PatchbayCable[], kept: readonly PatchbayCable[]): readonly PatchbayCable[] {
  const cables = [...own]
  for (const cable of kept) {
    const ids = cables.map((one) => one.id)
    cables.push(ids.includes(cable.id) ? { ...cable, id: nextUniqueSlug('cable', ids) } : cable)
  }
  return cables
}

/** A template's named Goal filter is a role for a workspace Goal. Resolve
 * equal filters together, and leave manual edits and non-Goal filters alone.
 * Missing selections must block the whole write, including group assignments. */
function bindGoalFilters(template: PatchbayPatch, raw: PatchbayPatch,
  titles: ReadonlyMap<string, string>, choices: ReadonlyMap<string, string>) {
  const declared = new Set(template.cables.map(cable => cable.whenFilter))
  const slots = new Map<string, string>()
  let blocked = false
  const cables = raw.cables.map(cable => {
    if (!declared.has(cable.whenFilter)) return cable
    const filter = parseFilterExpr(cable.whenFilter)
    if (filter.kind !== 'goal') return cable
    const selected = choices.get(filter.value)
    const id = selected !== undefined && titles.has(selected) ? selected : ''
    slots.set(filter.value, id)
    const whenFilter = encodeFilterExpr({ ...filter, value: id })
    if (whenFilter === null) {
      blocked = true
      return cable
    }
    return { ...cable, whenFilter }
  })
  return { slots, blocked, patch: slots.size === 0 ? raw : { ...raw, enabled: false, cables } }
}

/** The sheet and the save share one plan. The Add-on jacks of a template that binds its outputs are examples until
 *  the user chooses a running installation and its outputs; `outputBlocked` says they have not yet. */
function planPreset(input: {
  readonly goalTitles: ReadonlyMap<string, string>
  readonly goalChoices: ReadonlyMap<string, string>
  readonly preset: PatchbayPreset
  readonly draft: PatchbayPatch | null
  readonly boundPatch: PatchbayPatch | null
  readonly outputBlocked: boolean
  readonly heldDraftId: string | undefined
  readonly listed: PatchbayPatch | undefined
  readonly takenPatchIds: readonly string[]
  readonly mode: PresetSaveMode
}): PresetPlan {
  const { preset, draft, heldDraftId, takenPatchIds } = input
  const { id } = preset.patch
  const shown = draft !== null && draft.id === id ? draft : null
  const target = shown?.editBase?.current ?? null
  const copyOnly = id === heldDraftId ? 'held-draft'
    : target === null ? null : storedTarget(input.listed).block
  const savesCopy = copyOnly !== null || (target !== null && input.mode === 'new')
  const keptRules = savesCopy ? [] : target?.outsideText ?? []
  const binding = bindGoalFilters(preset.patch, input.boundPatch ?? shown ?? preset.patch,
    input.goalTitles, input.goalChoices)
  const raw = binding.patch
  const ownJudges = new Map((raw.judges ?? []).map((judge) => [judge.id, judge]))
  const storedJudges = savesCopy ? [] : target?.judges ?? []
  const replacedJudges = storedJudges.filter((stored) => {
    const own = ownJudges.get(stored.id)
    return own !== undefined && (own.order !== stored.order || own.instructions !== stored.instructions)
  })
  const ownToolCables = new Map(raw.cables.filter(judgesToolCalls).map((cable) => [cable.fromJack, cable]))
  const storedToolCables = savesCopy ? [] : (target?.cables ?? []).filter(judgesToolCalls)
  const keptToolCables: PatchbayCable[] = []
  const replacedToolCables: ToolCableChange[] = []
  for (const stored of storedToolCables) {
    const own = ownToolCables.get(stored.fromJack)
    if (own === undefined) {
      keptToolCables.push(stored)
      continue
    }
    const calls = sameEffectFilter(stored.whenFilter, own.whenFilter)
      ? null : { before: stored.whenFilter, after: own.whenFilter }
    const gate = sameGate(stored.gate, own.gate) ? null : { before: stored.gate, after: own.gate }
    const judge = (stored.judge ?? null) === (own.judge ?? null)
      ? null : { before: stored.judge ?? null, after: own.judge ?? null }
    if (calls || gate || judge) {
      const source = parseOutJack(stored.fromJack)?.owner
      const keeper = source?.kind === 'keeper' ? source.name : stored.fromJack
      replacedToolCables.push({ keeper, calls, gate, judge })
    }
  }
  const copyId = nextUniqueSlug(id, heldDraftId ? [...takenPatchIds, heldDraftId] : takenPatchIds)

  const patch = (): PatchbayPatch | null => {
    if (input.outputBlocked || binding.blocked) return null
    if (!savesCopy) {
      // The judges of the replaced patch stay too, but for one whose id the preset gives to its own.
      const keptJudges = storedJudges.filter((judge) => !ownJudges.has(judge.id))
      if (keptRules.length === 0 && keptJudges.length === 0 && keptToolCables.length === 0) return raw
      return {
        ...raw,
        ...(keptRules.length > 0 && { outsideText: mergeApprovalRules(keptRules, raw.outsideText ?? []) }),
        ...(keptJudges.length > 0 && { judges: [...keptJudges, ...raw.judges ?? []] }),
        ...(keptToolCables.length > 0 && { cables: withKeptCables(raw.cables, keptToolCables) }),
      }
    }
    const base = raw.name.trim() || preset.patch.name || id
    const name = base.endsWith('(사본)') ? base : `${base} (사본)`
    return { ...raw, id: copyId, name, enabled: false, access: undefined, editBase: undefined }
  }
  return {
    goalSlots: binding.slots, goalTitles: input.goalTitles,
    patch: patch(), target, copyId, copyOnly, savesCopy, keptRules, replacedJudges, keptToolCables, replacedToolCables,
  }
}

interface Seat {
  readonly keeperName: string
  readonly groupId: string
}

/** The groups and seats the server took before the patch was saved or a write failed. */
interface PresetProgress {
  readonly groups: readonly PatchbayGroup[]
  readonly seats: readonly Seat[]
}

type PresetWriteResult =
  /** The rack was closed during a write. */
  | { readonly kind: 'left' }
  | { readonly kind: 'saved'; readonly patch: PatchbayPatch; readonly written: PresetProgress }
  | {
      readonly kind: 'failed'
      readonly message: string
      /** What a toast puts before the message. Null for no toast. */
      readonly toastLead: string | null
      /** A refusal of the chosen revision also cancels permission to overwrite it. */
      readonly recovery: 'keep' | 'refresh' | 'revisionConflict'
      readonly written: PresetProgress
    }

/** Writes a preset: its missing groups, the chosen seats, then the patch. Each write that the server took stays. */
async function writePreset(job: {
  readonly transport: PatchbayTransport
  readonly patch: PatchbayPatch
  readonly creating: boolean
  readonly revision: string | undefined
  /** Null leaves the groups alone. */
  readonly roster: PresetRoster | null
  readonly assignsKeepers: boolean
  readonly stopReason: () => string | null
  readonly mountedRef: RefObject<boolean>
  readonly onProgress: (text: string) => void
}): Promise<PresetWriteResult> {
  const { transport, patch, roster, mountedRef, onProgress } = job
  const groups: PatchbayGroup[] = []
  const seats: Seat[] = []
  const written = { groups, seats }
  const failed = (message: string, toastLead: string | null = null): PresetWriteResult =>
    ({ kind: 'failed', message, toastLead, recovery: 'keep', written })
  const interrupted = (): PresetWriteResult | null => {
    const message = job.stopReason()
    return message === null ? null : { kind: 'failed', message, toastLead: null, recovery: 'refresh', written }
  }

  for (const [i, spec] of (roster?.creating ?? []).entries()) {
    const stop = interrupted()
    if (stop) return stop
    onProgress(`그룹 생성 중 (${i + 1}/${roster?.creating.length})…`)
    const res = await transport.saveGroup({
      id: spec.id,
      createOnly: true,
      name: spec.name,
      description: spec.description,
      instructions: spec.instructions,
      goals: spec.goals,
      requiredIdentities: spec.requiredIdentities,
      checks: spec.checks,
    })
    if (!mountedRef.current) return { kind: 'left' }
    if (!res.ok) return failed(`${spec.name}: ${res.error.message}`)
    if (res.value.kind !== 'saved') return failed(`${spec.name}: ${res.value.reason}`)
    groups.push(res.value.group)
  }

  const moves = job.assignsKeepers ? roster?.moves ?? [] : []
  for (const [i, [keeperName, groupId]] of moves.entries()) {
    const stop = interrupted()
    if (stop) return stop
    if (transport.setKeeperGroup === undefined) return failed('Keeper 배정 API가 준비되지 않았습니다')
    onProgress(`Keeper 배정 중 (${i + 1}/${moves.length})…`)
    const res = await transport.setKeeperGroup(keeperName, groupId)
    if (!mountedRef.current) return { kind: 'left' }
    if (!res.ok) return failed(`${keeperName}: ${res.error.message}`)
    if (res.value.kind !== 'updated') return failed(`${keeperName}: ${res.value.reason}`)
    seats.push({ keeperName, groupId })
  }

  const stop = interrupted()
  if (stop) return stop
  onProgress('패치 저장 중…')
  const res = await transport.savePatch(patch.id, renderPatchToml(patch), job.creating, job.revision)
  if (!mountedRef.current) return { kind: 'left' }
  if (!res.ok) return failed(res.error.message, '프리셋 저장 오류: ')
  switch (res.value.kind) {
    case 'saved':
      return { kind: 'saved', patch: res.value.patch, written }
    case 'already_exists':
      return failed(`${res.value.id}은(는) 이미 저장돼 있어 덮어쓰지 않았습니다. 새로고침으로 목록을 다시 읽은 뒤 적용해 주세요.`, '')
    case 'revision_conflict':
      return {
        kind: 'failed', recovery: 'revisionConflict', toastLead: null, written,
        message: '저장본이 변경되어 패치를 덮어쓰지 않았습니다. 갱신된 목록에서 대상과 적용 방법을 다시 확인하세요.',
      }
    case 'validation_failure':
    case 'authority_denied':
    case 'walk_refused':
    case 'storage_failure':
      return failed(saveRefusalMessage(res.value), '')
  }
}

export interface PresetApplication {
  /** Null while no preset is on the rack. */
  readonly plan: PresetPlan | null
  /** The running installation whose outputs feed the patch. Null for a preset that binds none. */
  readonly outputs: ReturnType<typeof usePresetOutputs>
  /** The preset binds the outputs of an installation, and they are not chosen yet. */
  readonly outputBlocked: boolean
  /** Null for a reader who may not change groups, and until the groups are read. */
  readonly roster: PresetRoster | null
  readonly groupReadBlocked: boolean
  /** A patch of the workspace sends a personal Keeper nothing. */
  readonly isPersonal: (keeperName: string) => boolean
  readonly apply: (assignsKeepers: boolean) => Promise<void>
}

export function usePresetApplication(input: {
  readonly goalTitles: ReadonlyMap<string, string>
  readonly sheet: PresetSheetState
  readonly store: RackSnapshot
  readonly desk: RackDraft
  readonly sandbox: RackSandbox
  readonly writes: RackWrites
  readonly sync: RackSync
  readonly transport: PatchbayTransport
  readonly mountedRef: RefObject<boolean>
  readonly epoch: number
  readonly isAdmin: boolean
  readonly canWrite: boolean
  readonly keeperNames: readonly string[]
  readonly personalKeepers: ReadonlySet<string> | undefined
  readonly canJoinGroup: (keeperName: string) => boolean
  readonly takenPatchIds: readonly string[]
  /** Leaves the preview. The patch it set aside comes back. */
  readonly exitPreset: () => void
}): PresetApplication {
  const { sheet, store, desk, sandbox, writes, sync, transport, mountedRef, isAdmin, canJoinGroup } = input
  const { snapshot } = store
  const goalTitles = useRef(input.goalTitles)
  useEffect(() => { goalTitles.current = input.goalTitles }, [input.goalTitles])
  const { saving } = writes
  const { preset } = sandbox
  const shown = sheet.opened && isAdmin ? preset : null
  const outputs = usePresetOutputs(shown, snapshot?.availableAddons ?? [], input.epoch, saving, (groups) =>
    sheet.setChoices((previous) => new Map([...previous].filter(([, group]) => groups.has(group)))))
  const bindsOutputs = preset !== null && preset.outputBinding !== null
  const outputBlocked = bindsOutputs && (!outputs?.patch || outputs.stale)
  const setAside = sandbox.setAside()
  const plan = preset === null ? null : planPreset({
    goalTitles: input.goalTitles,
    goalChoices: sheet.goalChoices,
    preset,
    draft: desk.draft,
    boundPatch: outputs?.patch ?? null,
    outputBlocked,
    heldDraftId: setAside?.dirty ? setAside.draft?.id : undefined,
    listed: snapshot?.patches.find(patch => patch.id === preset.patch.id),
    takenPatchIds: input.takenPatchIds,
    mode: sheet.mode,
  })
  // An overwrite choice expires on a withdrawal. A later listing cannot choose it again for the reader.
  const { setMode } = sheet
  useEffect(() => {
    if (plan?.copyOnly != null) setMode('new')
  }, [plan?.copyOnly, setMode])
  const isPersonal = (name: string) => bindsOutputs && input.personalKeepers?.has(name) === true
  const roster = shown !== null && snapshot !== null
    ? presetRoster(snapshot.groups, snapshot.refusedGroups, outputs?.groups ?? shown.groups,
        input.keeperNames, (name) => canJoinGroup(name) && !isPersonal(name), sheet.choices)
    : null
  const groupReadBlocked = isAdmin && (roster === null || roster.unread.length > 0)

  const settle = () => {
    // An older read can also finish *after* the write. Invalidate it
    // synchronously and replay it as a background update after rendering.
    if (sync.dropOverlapping()) sync.readAfterWrite()
    writes.setSaving(false)
    sheet.setProgress(null)
  }

  const apply = async (assignsKeepers: boolean) => {
    if (preset === null || plan === null || plan.patch === null || !input.canWrite || saving || groupReadBlocked
      || sync.duringApplyRef.current) return
    if (assignsKeepers && roster?.invalid.length) return
    const { patch, target } = plan
    const creating = target === null || plan.savesCopy
    const revision = !creating && target.id === patch.id ? target.revision : undefined
    if (!creating && !revision) {
      sheet.setError('기존 패치의 버전을 읽지 못했습니다. 목록을 새로고침한 뒤 다시 열어 주세요.')
      return
    }
    // All the sheet's controls become disabled during a write.
    sheet.panelRef.current?.focus({ preventScroll: true })
    writes.setSaving(true)
    sheet.setError(null)
    writes.setNotice(null)
    // Never turn a submitted overwrite into a copy mid-apply. Stop after any accepted group or seat,
    // even if a second read restores access before its receipt arrives.
    const outputChange = '설치 또는 그 출력이 바뀌었거나 확인되지 않아 적용을 멈췄습니다. 연결과 배정을 다시 확인하세요.'
    let withdrawal: string | null = null
    sync.duringApplyRef.current = (read) => {
      if (withdrawal !== null) return
      if (!creating) {
        const listed = read?.patches.find(p => p.id === patch.id)
        if (storedTarget(listed).block !== null || listed?.revision !== revision) {
          withdrawal = read === null
            ? '목록을 읽지 못해 덮어쓰기를 멈췄습니다. 목록을 다시 읽고 원본을 확인해 주세요.'
            : '원본이나 편집 권한이 바뀌어 덮어쓰기를 멈췄습니다. 목록에서 원본을 확인해 주세요.'
          setMode('new')
          return
        }
      }
      if (outputs && (!read || !outputs.stillCurrent(read.availableAddons))) withdrawal = outputChange
    }
    let result: PresetWriteResult
    try {
      result = await writePreset({
        transport, patch, creating, revision, roster, assignsKeepers, mountedRef,
        stopReason: () => {
          if (!isEpochCurrent(input.epoch)) return '세션이 바뀌어 적용을 멈췄습니다.'
          for (const goalId of plan.goalSlots.values()) {
            if (!goalTitles.current.has(goalId)) return '선택한 목표를 확인할 수 없어 적용을 멈췄습니다.'
          }
          return withdrawal ?? (outputs && !outputs.stillCurrent() ? outputChange : null)
        },
        onProgress: sheet.setProgress,
      })
    } finally {
      sync.duringApplyRef.current = null
    }
    if (result.kind === 'left') return
    const { groups, seats } = result.written

    if (result.kind === 'failed') {
      if (result.recovery === 'revisionConflict') sheet.setMode('new')
      if (result.recovery !== 'keep') sync.readAfterWrite()
      if (groups.length > 0 || seats.length > 0) {
        store.update((prev) => prev && { ...prev, groups: mergeGroupAndRoleProgress(prev.groups, groups, seats) })
      }
      // A later external move must not turn an accepted assignment back
      // into a pending write on retry.
      if (seats.length > 0) {
        sheet.setChoices((previous) => {
          const next = new Map(previous)
          for (const { keeperName, groupId } of seats) {
            if (next.get(keeperName) === groupId) next.delete(keeperName)
          }
          return next
        })
      }
      settle()
      const message = `${result.message}${formatPartialAppliedSuffix(groups.length, seats.length)}`
      sheet.setError(message)
      writes.setNotice(message)
      if (result.toastLead !== null) pushShellToast(`${result.toastLead}${message}`, 'error')
      return
    }

    settle()
    forgetUnwiredHidden(result.patch)
    store.update((prev) => prev && {
      ...prev,
      groups: mergeGroupAndRoleProgress(prev.groups, groups, seats),
      patches: recordSavedPatch(prev.patches, result.patch),
    })
    if (sandbox.setAside()?.dirty) {
      input.exitPreset()
      pushShellToast(`${preset.shortLabel} 적용 완료 · 편집하던 패치로 돌아왔습니다.`, 'success')
      return
    }
    sandbox.leavePreset()
    sheet.reset()
    desk.put(storedOnRack(result.patch))
    pushShellToast(`프리셋 적용됨: ${preset.shortLabel}`, 'success')
  }

  return { plan, outputs, outputBlocked, roster, groupReadBlocked, isPersonal, apply }
}
