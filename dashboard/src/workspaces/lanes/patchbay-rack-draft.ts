/** The patch on the rack: which one is picked, the copy being edited, and whether it differs from the stored one. */

import { useCallback, useMemo, useRef, useState, type RefObject } from 'react'
import { renderPatchToml, type PatchbayPatch, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { currentPatchEdit } from './patchbay-edit-rights'
import { clonePatch } from './patchbay-rack-helpers'

export interface PatchOnRack {
  readonly patchId: string | null
  readonly draft: PatchbayPatch | null
  /** The copy holds edits that are not saved. */
  readonly dirty: boolean
  /** No file holds the patch yet. */
  readonly isNew: boolean
}

/** A stored patch as the rack opens it, or an empty rack. */
export const storedOnRack = (patch: PatchbayPatch | null): PatchOnRack => ({
  patchId: patch?.id ?? null,
  draft: patch === null ? null : clonePatch(patch),
  dirty: false,
  isNew: false,
})

export interface RackDraft extends PatchOnRack {
  /** Changes when opening a different patch. Reallocating a taken file id
   *  keeps the same document and its unsubmitted fields. */
  readonly documentNumber: number
  /** Puts another patch on the rack. A deletion that waits for its second press is off. */
  readonly put: (next: PatchOnRack) => void
  /** Takes a newer stored copy of the patch on the rack. */
  readonly follow: (stored: PatchbayPatch) => void
  readonly edit: (updater: (prev: PatchbayPatch) => PatchbayPatch) => void
  /** Takes a whole edited document as it is, its TOML text too. */
  readonly replace: (next: PatchbayPatch) => void
  /** A file holds the patch now, while the copy may hold later edits. */
  readonly markStored: () => void
  /** Gives the patch another id, because a file of another patch has `takenId`. */
  readonly takeId: (takenId: string, freeId: string) => void
  /** The next press on 삭제 deletes the patch. */
  readonly confirmsDelete: boolean
  readonly askDelete: () => void
  readonly dropDelete: () => void
  /** A first press confirms only the version that was on screen. */
  readonly dropDeleteUnlessListed: (next: PatchbaySnapshot) => void
  /** The document the server sent back with its layout, after a drop on the stages or a save from the wizard.
   *  The stages draw that very document without asking again. */
  readonly laidOutRef: RefObject<PatchbayPatch | null>
}

/** `fixed` is a patch the rack always shows instead of its own copy; undefined on a rack that can be edited. */
export function useRackDraft(
  initial: () => PatchOnRack, fixed: PatchbayPatch | null | undefined,
  comparable: readonly PatchbayPatch[] | undefined,
): RackDraft {
  const [first] = useState(initial)
  const [{ patchId, documentNumber }, setIdentity] = useState({ patchId: first.patchId, documentNumber: 0 })
  const [copy, setCopy] = useState(first.draft)
  const [startedNew, setStartedNew] = useState(first.isNew)
  const [dirty, setDirty] = useState(first.dirty)
  const [deleteTarget, setDeleteTarget] = useState<Pick<PatchbayPatch, 'id' | 'revision'> | null>(null)
  const laidOutRef = useRef<PatchbayPatch | null>(null)
  const draft = fixed === undefined ? copy : fixed
  const revision = draft?.editBase?.current?.revision
  // Only an exact undo on the same writable revision can return to clean.
  // A new draft or a save in flight still needs protection.
  const undone = useMemo(() => {
    if (!dirty || !draft || startedNew || !comparable) return null
    const stored = comparable.find(patch => patch.id === draft.id)
    if (!stored || !currentPatchEdit(draft, false, stored)) return null
    return renderPatchToml(draft) === renderPatchToml(stored) ? stored : null
  }, [dirty, draft, startedNew, comparable, revision])
  if (undone) {
    // Reset the whole document before drawing it. A stage drop can leave a
    // layout and a loop for the wire just removed, even with identical TOML.
    setCopy(clonePatch(undone))
    setDirty(false)
  }

  const dropDelete = useCallback(() => setDeleteTarget(null), [])
  const put = useCallback((next: PatchOnRack) => {
    setIdentity(current => current.patchId === next.patchId ? current
      : { patchId: next.patchId, documentNumber: current.documentNumber + 1 })
    setCopy(next.draft)
    setStartedNew(next.isNew)
    setDirty(next.dirty)
    setDeleteTarget(null)
  }, [])

  return {
    patchId,
    documentNumber,
    draft,
    dirty,
    isNew: startedNew && !draft?.editBase?.current,
    put,
    follow: (stored) => {
      setCopy(clonePatch(stored))
      setDirty(false)
    },
    edit: (updater) => {
      setCopy((prev) => {
        if (prev === null) return null
        const next = updater(prev)
        return { ...next, toml: renderPatchToml(next) }
      })
      setDirty(true)
      setDeleteTarget(null)
    },
    replace: (next) => {
      setCopy(next)
      setDirty(true)
    },
    markStored: () => setStartedNew(false),
    takeId: (takenId, freeId) => {
      setCopy((prev) => {
        if (prev?.id !== takenId) return prev
        const renamed = { ...prev, id: freeId, editBase: { current: null }, name: prev.name === takenId ? freeId : prev.name }
        return { ...renamed, toml: renderPatchToml(renamed) }
      })
      setIdentity(current => current.patchId === takenId ? { ...current, patchId: freeId } : current)
    },
    confirmsDelete: deleteTarget !== null && deleteTarget.id === draft?.id && deleteTarget.revision === revision,
    askDelete: () => {
      if (draft !== null) setDeleteTarget({ id: draft.id, revision })
    },
    dropDelete,
    dropDeleteUnlessListed: (next) => setDeleteTarget((target) => (target?.revision && !next.patches.some(
      (p) => p.id === target.id && p.revision === target.revision && p.access?.deletable !== false,
    ) ? null : target)),
    laidOutRef,
  }
}
