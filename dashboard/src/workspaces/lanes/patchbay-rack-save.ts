/** Saving and deleting the patch on the rack. */

import { useState, type RefObject } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import { recordSavedPatch } from './patchbay-cable-activity'
import type { CableFocus } from './patchbay-cable-focus'
import { channelSelectionError } from '../../patchbay/patchbay-channel-filter'
import { writerDraft } from '../../patchbay/patchbay-writer-filter'
import { forgetUnwiredHidden, hiddenModulesByPatch, withoutPatch } from './patchbay-hidden-modules'
import { bringsOwnerMentions, carriesConnector, connectorRoute, renderPatchToml, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { currentPatchEdit } from './patchbay-edit-rights'
import { storedOnRack, type RackDraft } from './patchbay-rack-draft'
import type { RackForms } from './patchbay-rack-forms'
import { storageFailureMessage, type PendingMove } from './patchbay-rack-helpers'
import type { RackExits } from './patchbay-rack-moves'
import type { RackSnapshot } from './patchbay-rack-snapshot'
import type { RackSync } from './patchbay-rack-sync'
import { savePatchDocument, saveRefusalMessage, type RackWrites } from './patchbay-rack-writes'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { forgetPreviousSave, rememberReplaced } from './patchbay-revisions'
import type { WalkRefusal } from '../../patchbay/patchbay-walk-law'

/** The rack as it is drawn now. A write answers to one draft and one navigation, and the user can
 *  edit or cancel while it is on its way. */
export interface LatestRack {
  readonly draft: PatchbayPatch | null
  readonly pendingMove: PendingMove | null
  readonly hasFormInput: boolean
  readonly hasPendingEntry: boolean
  readonly patches: readonly PatchbayPatch[]
}

function channelProblem(cable: PatchbayCable, enabled: boolean): string | null {
  if (bringsOwnerMentions(cable)) return channelSelectionError(cable.whenFilter, 'owner')
  if (!carriesConnector(cable)) return null
  const route = connectorRoute(cable)
  // The store permits an unfinished route in a disabled patch. Writer
  // input still needs to be valid while the patch is off.
  if (enabled && !route) return '같은 Keeper의 커넥터 입력과 출력을 연결하세요.'
  const writer = writerDraft(cable.whenFilter)
  if (route?.kind === 'answer' && writer.mentions) return 'Slack 멘션 허용 목록은 메시지를 받는 연결에서만 지정할 수 있습니다.'
  return writer.error
}

export interface PatchSaves {
  /** A write against this edit base was rejected by the store. */
  readonly conflict: 'save' | 'delete' | null
  readonly onWizardConflict: (patch: PatchbayPatch, id: string, sent: string | undefined, epoch: number) => void
  /** Saves the draft. True permits leaving it for `move`: the same draft and
   *  the reader's original choice to move are both still current. */
  readonly save: (move?: PendingMove) => Promise<boolean>
  /** Asks for a second press first, then deletes the patch. A new patch is only dropped. */
  readonly remove: () => Promise<void>
  /** The walk laws the last save was refused for. They are about the draft that was sent: once it is edited or
   *  another patch is opened, there are none. */
  readonly walkRefusals: readonly WalkRefusal[]
}

export function usePatchSaves(input: {
  readonly transport: PatchbayTransport
  readonly mountedRef: RefObject<boolean>
  readonly latestRef: RefObject<LatestRack>
  readonly store: RackSnapshot
  readonly desk: RackDraft
  readonly focus: CableFocus
  readonly forms: RackForms
  readonly writes: RackWrites
  readonly sync: RackSync
  readonly exits: RackExits
  /** The patch on the rack is the reader's to change. */
  readonly canChange: boolean
  readonly canDelete: boolean
  /** A preset or a walkthrough is on the rack. */
  readonly inPreset: boolean
  readonly inWalkthrough: boolean
  readonly closePopover: () => void
  /** Opens a patch as one no one has saved yet. */
  readonly startNew: (patch: PatchbayPatch) => void
}): PatchSaves {
  const { transport, mountedRef, latestRef, store, desk, focus, forms, writes, sync, exits, canChange } = input
  const { draft, isNew } = desk
  const { saving, setSaving, setNotice, inFlightRef } = writes
  const [rejected, setRejected] = useState<{
    readonly operation: 'save' | 'delete'
    readonly source: NonNullable<PatchbayPatch['editBase']>
    readonly id: string
    readonly revision: string
    readonly epoch: number
  } | null>(null)
  // All edits of a document share its write base. A new document, even
  // under the same id, must never inherit this refusal or its actions.
  const conflict = rejected && isEpochCurrent(rejected.epoch) && draft?.id === rejected.id
    && draft.editBase === rejected.source && draft.editBase.current?.revision === rejected.revision
    ? rejected.operation : null
  const afterConflict = (
    operation: 'save' | 'delete', attempted: PatchbayPatch, id: string, sent: string | undefined, epoch: number,
  ) => {
    const source = attempted.editBase
    if (!isEpochCurrent(epoch) || !sent || !source || source.current?.id !== id || attempted.id !== id
      || source.current.revision !== sent || latestRef.current.draft?.editBase !== source) return false
    setRejected({ operation, source, id, revision: sent, epoch })
    desk.dropDelete()
    sync.readForComparison()
    return true
  }
  const [refused, setRefused] = useState<{
    readonly draft: PatchbayPatch
    readonly refusals: readonly WalkRefusal[]
  } | null>(null)
  const fail = (message: string, toast = message) => {
    writes.saveFailed(message)
    pushShellToast(toast, 'error')
    return false
  }

  const settleSaved = (saved: PatchbayPatch, move: PendingMove | undefined): boolean => {
    sync.replayOverlapping()
    forgetUnwiredHidden(saved)
    store.update((prev) => prev && { ...prev, patches: recordSavedPatch(prev.patches, saved) })
    const latest = latestRef.current
    if (latest.draft !== draft) {
      // The server owns the submitted version. Keep newer local edits,
      // including when this was the first save of a newly created patch.
      if (latest.draft?.id === saved.id) {
        desk.markStored()
        pushShellToast('저장 요청 뒤에 바꾼 내용은 초안에 남아 있습니다.', 'info')
      }
      exits.dropMoveIf(move)
      return false
    }
    desk.put(storedOnRack(saved))
    exits.dropMove()
    pushShellToast(
      saved.enabled
        ? `저장됨: ${saved.name || saved.id}`
        : `${saved.name || saved.id} 저장됨 · 꺼져 있습니다. 패치 활성화 스위치를 켜고 저장하세요.`,
      'success',
    )
    return move === undefined || (latest.pendingMove === move && !latest.hasFormInput)
  }

  const save = async (move?: PendingMove): Promise<boolean> => {
    if (draft === null || conflict || !canChange || input.inWalkthrough || saving || inFlightRef.current || forms.keepBeforeMove()) return false
    const previous = latestRef.current.patches.find((patch) => patch.id === draft.id)
    for (const cable of draft.cables) {
      const reason = channelProblem(cable, draft.enabled)
      if (reason === null) continue
      // Compare the exact documents the editor would send. The server
      // checks the typed cables and current authority under the store lock.
      if (!draft.enabled && previous?.enabled && currentPatchEdit(draft, isNew, previous)
        && renderPatchToml({ ...previous, enabled: false }) === renderPatchToml(draft)) break
      const error = `${cable.id} · ${reason}`
      focus.selectCable(cable.id)
      return fail(`저장하지 않았습니다. ${error}`)
    }
    inFlightRef.current = true
    input.closePopover()
    setSaving(true)
    setNotice(null)
    setRefused(null)
    const startEpoch = currentSessionEpoch()
    const replaced = draft.editBase?.current?.revision
    let res
    try {
      res = await savePatchDocument(transport, draft, isNew)
    } finally {
      inFlightRef.current = false
    }
    if (!mountedRef.current) return false
    setSaving(false)
    if (!isEpochCurrent(startEpoch)) return false
    if (!res.ok) return fail(res.error.message, `저장 오류: ${res.error.message}`)
    switch (res.value.kind) {
      case 'already_exists':
        // The id was taken after this screen last listed the patches, or by a
        // file it could not read. Nothing was written. The draft stays and
        // takes a free id, read from a fresh list.
        setSaving(true)
        sync.readForFreeId(res.value.id)
        return false
      case 'saved':
        if (res.value.patch.id === draft.id) rememberReplaced(previous, replaced, res.value.patch)
        return settleSaved(res.value.patch, move)
      case 'walk_refused':
        setRefused({ draft, refusals: res.value.refusals })
        return fail(saveRefusalMessage(res.value))
      case 'revision_conflict':
        if (afterConflict('save', draft, res.value.id, replaced, startEpoch)) {
          exits.dropMoveIf(move)
          return false
        }
        return fail(saveRefusalMessage(res.value))
      case 'validation_failure':
      case 'authority_denied':
      case 'storage_failure':
        return fail(saveRefusalMessage(res.value))
    }
  }

  const settleDeleted = (deletedId: string) => {
    forgetPreviousSave(deletedId)
    sync.replayOverlapping()
    // A patch saved later under the same id starts with every module shown.
    hiddenModulesByPatch.value = withoutPatch(hiddenModulesByPatch.peek(), deletedId)
    const latest = latestRef.current
    const remaining = latest.patches.filter((p) => p.id !== deletedId)
    store.update((prev) => prev && { ...prev, patches: remaining })
    if (latest.draft !== draft || latest.hasPendingEntry) {
      if (latest.draft?.editBase === draft?.editBase && latest.draft?.id === deletedId) {
        // The file is gone. Edits after the confirmation can only create
        // a fresh file, never replace one recreated in another tab.
        input.startNew(latest.draft)
        pushShellToast('패치를 삭제했습니다. 삭제를 요청한 뒤 바꾼 내용은 새 초안에 남아 있습니다.', 'info')
      }
      return
    }
    desk.put(storedOnRack(remaining[0] ?? null))
    exits.putAwayBars()
    pushShellToast(`삭제됨: ${deletedId}`, 'success')
  }

  const remove = async () => {
    if (draft === null || conflict || !input.canDelete || saving || inFlightRef.current || forms.keepEntry()) return
    if (input.inPreset) {
      exits.exitPreset()
      return
    }
    if (!desk.confirmsDelete) {
      desk.askDelete()
      return
    }
    desk.dropDelete()
    if (isNew) {
      desk.put(storedOnRack(latestRef.current.patches[0] ?? null))
      return
    }
    const base = draft.editBase?.current
    if (base?.id !== draft.id || !base.revision) {
      setNotice('삭제할 패치 버전을 읽지 못했습니다. 변경을 복사하고 다시 읽어 주세요.')
      return
    }
    setSaving(true)
    setNotice(null)
    const startEpoch = currentSessionEpoch()
    inFlightRef.current = true
    let res
    try {
      res = await transport.deletePatch(draft.id, base.revision)
    } finally {
      inFlightRef.current = false
      if (mountedRef.current) setSaving(false)
    }
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setNotice(res.error.message)
      return
    }
    switch (res.value.kind) {
      case 'deleted':
        settleDeleted(res.value.id)
        return
      case 'revision_conflict':
        if (!afterConflict('delete', draft, res.value.id, base.revision, startEpoch)) {
          setNotice('저장본이 변경되어 삭제하지 않았습니다. 새로고침 후 다시 확인하세요.')
        } else {
          pushShellToast('저장본이 변경되어 삭제하지 않았습니다. 최신 목록을 확인합니다.', 'error')
        }
        return
      case 'not_found':
        setNotice(`찾을 수 없음: ${res.value.id}`)
        return
      case 'authority_denied':
      case 'validation_failure':
        setNotice(res.value.reason)
        return
      case 'storage_failure':
        setNotice(storageFailureMessage(res.value.reason))
        return
    }
  }

  return {
    save, remove, conflict,
    onWizardConflict: (patch, id, sent, epoch) => { afterConflict('save', patch, id, sent, epoch) },
    walkRefusals: refused !== null && refused.draft === draft ? refused.refusals : [],
  }
}
