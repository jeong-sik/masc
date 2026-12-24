/** What the rack opens with, and the unsaved patch it keeps for the next time it opens. */

import { useEffect, useRef, useState, type RefObject } from 'react'
import type { PatchbayPractice } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import { forgetUnsavedPatch, keepUnsavedPatch, unsavedPatch, type UnsavedPatch } from './patchbay-drafts'
import type { PatchbayPatch, PatchbaySnapshot } from './patchbay-model'
import type { PatchOnRack, RackDraft } from './patchbay-rack-draft'
import { clonePatch } from './patchbay-rack-helpers'
import { BASIC_HANDOFF_TRACK, createHandoffExample, createWalkthroughSandboxPatch } from './patchbay-walkthrough'

const NO_PATCHES: readonly PatchbayPatch[] = []

/** The patch that was being edited when the rack was last left, read once per mount. */
export function useRestoredPatch(practice: PatchbayPractice | null): UnsavedPatch | undefined {
  const [restored] = useState(() => practice === null ? unsavedPatch() : undefined)
  return restored
}

/** The rack mounts each time the patchbay view opens, so the patch the address names is its first selection.
 *  A restored draft keeps the rack. */
export function firstOnRack(
  { practice, restored, initialSnapshot, requestedPatchId = null }: {
    readonly practice: PatchbayPractice | null
    readonly restored: UnsavedPatch | undefined
    readonly initialSnapshot: PatchbaySnapshot | undefined
    readonly requestedPatchId: string | null | undefined
  },
): PatchOnRack {
  const listed = initialSnapshot?.patches ?? NO_PATCHES
  const drawn = (): PatchbayPatch | null => {
    switch (practice) {
      case 'course-1':
        return createWalkthroughSandboxPatch(BASIC_HANDOFF_TRACK, [])
      case 'example':
        return createHandoffExample()
      case 'it-studio':
        return null
      case null: {
        const patch = restored?.patch ?? listed.find((p) => p.id === requestedPatchId) ?? listed[0]
        return patch === undefined ? null : clonePatch(patch)
      }
    }
  }
  return {
    patchId: restored?.patch.id ?? requestedPatchId ?? listed[0]?.id ?? null,
    draft: drawn(),
    dirty: restored !== undefined,
    isNew: restored?.isNew ?? false,
  }
}

/** Keeps the edits of the rack for the next time it opens, and says so when it opened with some. */
export function useKeptEdits(input: {
  readonly practice: PatchbayPractice | null
  readonly desk: RackDraft
  /** A preset preview or a walkthrough is on. The patch it set aside stays the one kept. */
  readonly inSandbox: boolean
  readonly restored: UnsavedPatch | undefined
  /** The patch the address asked for, until a read opened it. */
  readonly askedPatchIdRef: RefObject<string | null>
}): void {
  const { practice, inSandbox, restored, askedPatchIdRef } = input
  const { draft, dirty, isNew } = input.desk
  useEffect(() => {
    if (practice !== null || inSandbox) return
    if (draft !== null && dirty) keepUnsavedPatch(draft, isNew)
    else forgetUnsavedPatch()
  }, [draft, dirty, isNew, inSandbox, practice])
  useEffect(() => {
    if (restored === undefined) return
    const asked = askedPatchIdRef.current
    const name = restored.patch.name || restored.patch.id
    pushShellToast(
      asked !== null && asked !== restored.patch.id
        ? `저장하지 않은 패치 ${name} 을 다시 열었습니다. 고른 패치는 열지 않았습니다. 패치 선택에서 고르면 저장할지 버릴지 묻습니다.`
        : `저장하지 않은 패치 ${name} 을 다시 열었습니다. 저장 버튼으로 반영할 수 있습니다.`,
      'info',
    )
  }, [restored, askedPatchIdRef])
}

/** Tells the page which saved patch the rack shows, so back, a reload and a copied link return to it.
 *  The browser history is outside the rack, so an effect keeps it in step once the patches are read. */
export function useShownPatchReport(input: {
  readonly patchesRead: boolean
  readonly shownSavedPatchId: string | null
  readonly onChange: ((patchId: string | null) => void) | undefined
}): void {
  const { patchesRead, shownSavedPatchId } = input
  const onChangeRef = useRef(input.onChange)
  onChangeRef.current = input.onChange
  useEffect(() => {
    if (patchesRead) onChangeRef.current?.(shownSavedPatchId)
  }, [patchesRead, shownSavedPatchId])
}
