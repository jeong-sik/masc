/** What a fresh read of the patchbay does to the patch on the rack. */

import { useRef, useState, type RefObject } from 'react'
import { pushShellToast } from '../../shell/shell-state'
import { forgetUnsavedPatch } from '../../patchbay/patchbay-drafts'
import { nextFreePatchId, type PatchbayPatch, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { storedOnRack, type RackDraft } from './patchbay-rack-draft'
import { selectSavedPatch } from './patchbay-rack-restore'
import type { RackSandbox } from './patchbay-rack-sandbox'
import type { RackSnapshot } from './patchbay-rack-snapshot'
import type { RackWrites } from './patchbay-rack-writes'

export interface SnapshotLanding {
  /** Completed manual reloads since the last edit of the current draft. */
  readonly refreshCount: number
  readonly onRefreshed: (next: PatchbaySnapshot, discard: PatchbayPatch | undefined) => void
  readonly onAnnounced: (next: PatchbaySnapshot) => void
  readonly onTakenId: (takenId: string, listed: PatchbaySnapshot | null) => void
}

export interface SnapshotLandingInput {
  readonly store: RackSnapshot
  readonly desk: RackDraft
  readonly sandbox: RackSandbox
  readonly writes: RackWrites
  /** The rack was mounted with an unsaved patch and no snapshot. The load that follows fills in the rack around
   *  the patch and does not replace it. A refresh after that reads the saved patches again. */
  readonly awaitsFirstLoad: boolean
  /** The patch the page address asked for, until a read has answered it. */
  readonly askedPatchIdRef: RefObject<string | null>
  /** The rack holds unsaved edits outside a sandbox. */
  readonly editsOnRack: boolean
  readonly holdsInput: boolean
  readonly holdsJudge: boolean
  readonly takenPatchIds: readonly string[]
  readonly closePresetSheet: () => void
  readonly putAwayBars: () => void
}

export function useSnapshotLanding(input: SnapshotLandingInput): SnapshotLanding {
  const { store, desk, sandbox, writes, askedPatchIdRef, putAwayBars } = input
  const awaitsFirstLoadRef = useRef(input.awaitsFirstLoad)
  // Keep this receipt with the exact draft that survived. A floating
  // notification covers the refresh button and the selected connection.
  const [kept, setKept] = useState<{ draft: PatchbayPatch; count: number } | null>(null)
  if (kept && (kept.draft !== desk.draft || !input.editsOnRack || store.loadError !== null)) {
    setKept(null)
  }
  const recordRefresh = (draft: PatchbayPatch | null) => {
    // A second successful read must also change the live status.
    if (draft) setKept(last => ({ draft, count: last?.draft === draft ? last.count + 1 : 1 }))
  }
  const take = (next: PatchbaySnapshot) => {
    // Even when we keep unsaved edits, the first press only covers a
    // continuously deletable revision, whatever prompted the read.
    desk.dropDeleteUnlessListed(next)
    store.update(next)
    store.setLoadError(null)
  }

  // An unfinished form routes the initial refresh through onAnnounced.
  // Either path must consume the first read, without replacing the draft
  // or leaving its original URL request for a later refresh.
  const fillsRestoredRack = (next: PatchbaySnapshot) => {
    if (!awaitsFirstLoadRef.current) return false
    awaitsFirstLoadRef.current = false
    askedPatchIdRef.current = null
    take(next)
    return true
  }

  return {
    refreshCount: kept?.count ?? 0,
    onRefreshed: (next, discard) => {
      // A lost first-save response leaves a new draft even if this id is now on disk.
      const asked = discard?.id ?? askedPatchIdRef.current
      askedPatchIdRef.current = null
      if (discard) {
        forgetUnsavedPatch()
        awaitsFirstLoadRef.current = false
      } else if (fillsRestoredRack(next)) return
      if (!discard && input.editsOnRack) {
        take(next)
        recordRefresh(desk.draft)
        return
      }
      const setAside = sandbox.setAside()
      sandbox.end()
      input.closePresetSheet()
      take(next)
      if (setAside !== null && setAside.dirty && setAside.draft !== null) {
        // The refresh ends the preview. The edited patch it set aside comes back as it was.
        desk.put(setAside)
        putAwayBars()
        recordRefresh(setAside.draft)
        return
      }
      const targetId = discard?.id ?? setAside?.patchId ?? desk.patchId
      const { selected, addressed, opened } = selectSavedPatch(next.patches, targetId, asked)
      if (asked !== null && addressed === undefined) {
        pushShellToast(
          selected === undefined && opened !== null
            ? `목록에 ‘${asked}’ 패치가 없어 첫 패치를 열었습니다 (${opened.id}).`
            : `목록에 ‘${asked}’ 패치가 없습니다.`,
          discard ? 'info' : 'error',
        )
      } else if (discard) {
        pushShellToast(`서버에서 ‘${discard.id}’ 패치를 열었습니다. 저장된 내용을 확인하세요.`, 'info')
      }
      desk.put(storedOnRack(opened))
      putAwayBars()
    },

    // A change the server announces is read without a click. Unlike the
    // button, it leaves the rack as the reader has it and says nothing: a draft
    // the stored copy would replace stays, and so does what is selected. A saved
    // patch on the rack takes the stored copy, so its cables show what the
    // engine did last. A patch removed elsewhere gives way to the first one left.
    onAnnounced: (next) => {
      if (fillsRestoredRack(next)) return
      take(next)
      // A draft the stored copy must not replace: unsaved edits, a patch never
      // saved, a preset preview or a walkthrough.
      const held = input.editsOnRack || desk.isNew || sandbox.preset !== null || sandbox.walkthrough !== null
      if (held || writes.inFlightRef.current) return
      const stored = desk.patchId !== null ? next.patches.find((p) => p.id === desk.patchId) : undefined
      if (stored !== undefined) {
        desk.follow(stored)
        return
      }
      // Another patch must never inherit the unfinished instructions or
      // the Keeper and effect picked for this one. The rack offers cancel.
      if (input.holdsJudge) return
      desk.put(storedOnRack(next.patches[0] ?? null))
      // Keep unsubmitted fields, even if a concurrent delete removed their
      // owner. The rename form will not apply them to the replacement patch.
      if (!input.holdsInput) putAwayBars()
    },

    onTakenId: (takenId, listed) => {
      writes.setSaving(false)
      const usedIds = listed !== null
        ? [...listed.patches.map((p) => p.id), ...listed.refusedPatches.map((f) => f.idOrFile)]
        : input.takenPatchIds
      if (listed !== null) take(listed)
      const freeId = nextFreePatchId(takenId, usedIds)
      desk.takeId(takenId, freeId)
      const notice = `${takenId}은(는) 이미 저장돼 있어 덮어쓰지 않았습니다. 초안 ID를 ${freeId}(으)로 바꿨습니다. 저장을 다시 눌러 주세요.`
      writes.setNotice(notice)
      pushShellToast(notice, 'error')
    },
  }
}
