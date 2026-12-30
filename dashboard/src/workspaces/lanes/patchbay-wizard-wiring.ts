/** The patch writes the trigger setup wizard asks of the rack: a cable, a first save and a switch-on. */

import { signalReader } from '../../patchbay/patchbay-output-fields'
import { useRef, type RefObject } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { recordSavedPatch } from './patchbay-cable-activity'
import type { CableFocus } from './patchbay-cable-focus'
import { forgetUnwiredHidden } from './patchbay-hidden-modules'
import {
  canConnectJacks,
  createEmptyPatch,
  newCable,
  nextUniqueSlug,
  patchRequiresOperatorAuthority,
  rejectReasonCode,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbaySnapshot,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { storedOnRack, type RackDraft } from './patchbay-rack-draft'
import { clonePatch } from './patchbay-rack-helpers'
import type { RackExits } from './patchbay-rack-moves'
import type { RackSnapshot } from './patchbay-rack-snapshot'
import type { PatchSaves } from './patchbay-rack-save'
import type { RackSync } from './patchbay-rack-sync'
import { savePatchDocument, saveRefusalMessage, type RackWrites } from './patchbay-rack-writes'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import type { SignalPreview } from './patchbay-signal-preview'
import type {
  WizardPatchActionOutcome,
  WizardPatchActionTarget,
  WizardPatchTarget,
  WizardWireOutcome,
} from './patchbay-wizard-wire'

/** What the wizard's writes read of the rack. They read it when they run, not when their button was drawn. */
interface WizardRack {
  readonly snapshot: PatchbaySnapshot | null
  readonly loading: boolean
  readonly loadError: string | null
  readonly draft: PatchbayPatch | null
  readonly dirty: boolean
  readonly isNew: boolean
  readonly saving: boolean
  readonly hasFormInput: boolean
  readonly cables: readonly PatchbayCable[]
  readonly utilities: readonly PatchbayUtility[]
  readonly gateContext: GateEvalContext
  readonly peerEnabledPatches: readonly PatchbayPatch[]
  readonly takenPatchIds: readonly string[]
  readonly isAdmin: boolean
  readonly owned: boolean
  /** A preset or a walkthrough is on the rack. */
  readonly inSandbox: boolean
  /** The reader may write the patch, and it is a real one. */
  readonly writable: boolean
  readonly conflict: boolean
}

export interface WizardWiring {
  /** The patch a cable of the wizard would go into. */
  readonly target: WizardPatchTarget
  /** Wires a cable the wizard made into the patch on the rack, and saves the patch when nothing else in it is unsaved. */
  readonly wire: (fromJack: string, toJack: string) => Promise<WizardWireOutcome>
  /** Saves the patch the wizard wired a cable into, or switches the saved one on. */
  readonly finalize: (mode: 'save_draft' | 'activate', target: WizardPatchActionTarget) => Promise<WizardPatchActionOutcome>
}

function targetOf(rack: WizardRack): WizardPatchTarget {
  const { snapshot, draft, hasFormInput } = rack
  if (rack.loading) return { kind: 'loading' }
  if (rack.conflict || snapshot === null || rack.loadError !== null || (draft === null && hasFormInput)) return { kind: 'unavailable' }
  if (draft === null) return { kind: 'create', id: nextUniqueSlug('trigger-flow', rack.takenPatchIds) }
  return {
    kind: rack.dirty || rack.isNew || hasFormInput ? 'draft' : 'saved',
    id: draft.id, name: draft.name, enabled: draft.enabled,
  }
}

/** The patch with the cable in it: the saved one, or a new one that is on. */
function withCable(draft: PatchbayPatch | null, added: PatchbayCable, takenPatchIds: readonly string[]): PatchbayPatch {
  const base = draft === null
    ? { ...createEmptyPatch(nextUniqueSlug('trigger-flow', takenPatchIds)), enabled: true }
    : clonePatch(draft)
  const wired = { ...base, cables: [...base.cables, added] }
  return { ...wired, operatorAuthority: patchRequiresOperatorAuthority(wired) }
}

type WriteResult =
  | { readonly ok: true; readonly saved: PatchbayPatch }
  | { readonly ok: false; readonly message: string }

export function useWizardWiring(input: {
  readonly rack: WizardRack
  readonly onConflict: PatchSaves['onWizardConflict']
  readonly transport: PatchbayTransport
  readonly mountedRef: RefObject<boolean>
  readonly store: RackSnapshot
  readonly desk: RackDraft
  readonly focus: CableFocus
  readonly writes: RackWrites
  readonly sync: RackSync
  readonly exits: RackExits
  readonly preview: SignalPreview
  readonly edit: (updater: (prev: PatchbayPatch) => PatchbayPatch) => void
}): WizardWiring {
  const { transport, mountedRef, store, desk, focus, writes, sync, exits, preview } = input
  const latestRef = useRef(input.rack)
  latestRef.current = input.rack

  const writeInProgress = (rack: WizardRack) => rack.saving || writes.inFlightRef.current

  /** `onSaved` runs before another write or read may start. */
  const write = async (
    patch: PatchbayPatch,
    isNew: boolean,
    say: { readonly sessionEnded: string; readonly idTaken: (id: string) => string },
    onSaved: (saved: PatchbayPatch) => void,
  ): Promise<WriteResult> => {
    writes.inFlightRef.current = true
    sync.dropOverlapping()
    const startEpoch = currentSessionEpoch()
    writes.setSaving(true)
    writes.setNotice(null)
    try {
      const sent = patch.editBase?.current?.revision
      const res = await savePatchDocument(transport, patch, isNew)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return { ok: false, message: say.sessionEnded }
      if (!res.ok) return { ok: false, message: res.error.message }
      switch (res.value.kind) {
        case 'saved': {
          // Abort any overlapping read that began before the save, ahead of releasing the save guard.
          sync.dropOverlapping()
          const saved = res.value.patch
          forgetUnwiredHidden(saved)
          onSaved(saved)
          return { ok: true, saved }
        }
        case 'already_exists':
          sync.readNow()
          return { ok: false, message: say.idTaken(res.value.id) }
        case 'revision_conflict':
          input.onConflict(patch, res.value.id, sent, startEpoch)
          return { ok: false, message: '패치 버전이 변경되어 저장하지 않았습니다. 마법사를 닫고 랙에서 저장본을 확인하세요.' }
        case 'validation_failure':
        case 'authority_denied':
        case 'walk_refused':
        case 'storage_failure':
          return { ok: false, message: saveRefusalMessage(res.value) }
      }
    } finally {
      writes.inFlightRef.current = false
      if (mountedRef.current) writes.setSaving(false)
    }
  }

  /** The answer to the save carries the layout of the patch, so the stages draw it without asking again. */
  const putSaved = (saved: PatchbayPatch) => {
    const stored = storedOnRack(saved)
    desk.laidOutRef.current = stored.draft
    desk.put(stored)
  }

  const wire = async (fromJack: string, toJack: string): Promise<WizardWireOutcome> => {
    const rack = latestRef.current
    const { draft, snapshot, cables, utilities } = rack
    if (rack.loading || snapshot === null) {
      return { state: 'skipped', reason: 'Patchbay 목록을 아직 불러오는 중이라 자동 케이블 연결을 건너뛰었습니다.' }
    }
    if (!rack.writable) {
      return { state: 'skipped', reason: '읽기 전용 또는 미리보기 상태라 자동 케이블 연결을 건너뛰었습니다.' }
    }
    if (writeInProgress(rack)) {
      return { state: 'failed', message: '다른 패치 저장이 진행 중입니다. 잠시 뒤 다시 시도해 주세요.' }
    }
    if (draft === null && rack.hasFormInput) {
      return { state: 'skipped', reason: '입력 중인 폼이 있어 자동 케이블 연결을 건너뛰었습니다.' }
    }
    const isWired = (cable: PatchbayCable) => cable.fromJack === fromJack && cable.toJack === toJack
    if (draft !== null && cables.some(isWired)) {
      const stored = rack.isNew ? undefined : snapshot.patches.find((p) => p.id === draft.id && p.cables.some(isWired))
      return {
        state: 'already_wired',
        patchId: draft.id,
        patchName: draft.name || draft.id,
        patchEnabled: (stored ?? draft).enabled,
        unsavedDraft: stored === undefined,
        fromJack,
        toJack,
      }
    }
    const check = canConnectJacks(fromJack, toJack, utilities, cables, {
      isAdmin: rack.isAdmin,
      owned: rack.owned,
      peerEnabledPatches: rack.peerEnabledPatches,
    })
    if (!check.ok) return { state: 'failed', message: rejectReasonCode(check.reason) }
    const added = newCable(cables, fromJack, toJack, { fields: signalReader(snapshot)(fromJack, { cables, utilities }) })

    // Never silently save unrelated unsaved edits.
    if (draft !== null && (rack.dirty || rack.isNew || rack.hasFormInput)) {
      input.edit((prev) => ({ ...prev, cables: [...prev.cables, added] }))
      focus.selectCable(added.id)
      preview.flash(added, { id: draft.id, cables: [...cables, added], utilities }, rack.gateContext)
      return { state: 'draft_added', patchId: draft.id, patchName: draft.name || draft.id, fromJack, toJack }
    }

    const result = await write(withCable(draft, added, rack.takenPatchIds), draft === null, {
      sessionEnded: '세션이 변경되어 케이블 저장 결과를 반영하지 않았습니다.',
      idTaken: (id) => `패치 ID "${id}"이(가) 이미 존재해 목록을 새로고침했습니다. Patchbay에서 직접 연결해 주세요.`,
    }, (saved) => {
      store.update((prev) => prev && { ...prev, patches: recordSavedPatch(prev.patches, saved) })
      const now = latestRef.current
      if (now.dirty || now.isNew || now.inSandbox) return
      if (now.draft !== draft && now.draft?.id !== (draft?.id ?? saved.id)) return
      putSaved(saved)
      focus.selectCable(added.id)
      preview.flash(added, saved, now.gateContext)
    })
    if (!result.ok) return { state: 'failed', message: result.message }
    const { saved } = result
    return {
      state: 'saved',
      patchId: saved.id,
      patchName: saved.name || saved.id,
      patchEnabled: saved.enabled,
      fromJack,
      toJack,
    }
  }

  const finalize = async (
    mode: 'save_draft' | 'activate',
    target: WizardPatchActionTarget,
  ): Promise<WizardPatchActionOutcome> => {
    const rack = latestRef.current
    const { draft } = rack
    if (rack.conflict) return { ok: false, message: '마법사를 닫고 랙에서 변경된 저장본을 확인하세요.' }
    if (!rack.writable) return { ok: false, message: '읽기 전용 상태에서는 패치를 변경할 수 없습니다.' }
    if (draft === null) return { ok: false, message: '현재 열린 패치가 없습니다.' }
    if (target.patchId !== undefined && draft.id !== target.patchId) {
      return { ok: false, message: 'Patchbay에서 다른 패치로 전환되었습니다. 해당 패치를 연 뒤 저장·활성화해 주세요.' }
    }
    if (!draft.cables.some((c) => c.fromJack === target.fromJack && c.toJack === target.toJack)) {
      return { ok: false, message: '현재 패치에서 방금 연결한 케이블이 제거되었거나 되돌려졌습니다.' }
    }
    if (rack.hasFormInput) {
      return { ok: false, message: '패치베이에서 입력 중인 이름, 그룹 또는 승인 규칙을 먼저 적용하거나 취소해 주세요.' }
    }
    if (mode === 'activate' && (rack.dirty || rack.isNew)) {
      return { ok: false, message: '저장되지 않은 패치 변경 사항이 있습니다. 먼저 패치를 저장해 주세요.' }
    }
    if (writeInProgress(rack)) {
      return { ok: false, message: '다른 패치 저장이 진행 중입니다. 잠시 뒤 다시 시도해 주세요.' }
    }
    const candidate = clonePatch(draft)
    const result = await write(
      mode === 'activate' ? { ...candidate, enabled: true } : candidate,
      mode === 'save_draft' && rack.isNew,
      {
        sessionEnded: '세션이 변경되어 패치 저장 결과를 반영하지 않았습니다.',
        idTaken: (id) => `패치 ID "${id}"이(가) 이미 존재해 목록을 새로고침했습니다.`,
      },
      (saved) => {
        store.update((prev) => prev && {
          ...prev,
          patches: prev.patches.some((p) => p.id === saved.id)
            ? prev.patches.map((p) => (p.id === saved.id ? saved : p))
            : [...prev.patches, saved],
        })
        const now = latestRef.current
        if (now.draft === draft && !now.inSandbox) {
          putSaved(saved)
          exits.dropMove()
        } else if (now.draft?.id === saved.id) desk.markStored()
      },
    )
    if (!result.ok) return result
    const { saved } = result
    return { ok: true, patchId: saved.id, patchName: saved.name || saved.id, patchEnabled: saved.enabled }
  }

  return { target: targetOf(input.rack), wire, finalize }
}
