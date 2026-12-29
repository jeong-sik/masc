/** What the rack opens with, and the unsaved patch it keeps for the next time it opens. */

import { useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { PatchbayPractice } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import {
  forgetUnsavedPatch, keepUnsavedPatch, unsavedPatch, type NewApprovalRule, type NewPatchJudge, type UnsavedPatch,
} from '../../patchbay/patchbay-drafts'
import type { PatchbayPatch, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import type { PatchOnRack, RackDraft } from './patchbay-rack-draft'
import { clonePatch, NO_PATCHES } from './patchbay-rack-helpers'
import { BASIC_HANDOFF_TRACK, createHandoffExample, createWalkthroughSandboxPatch } from './patchbay-walkthrough'

/** The patch that was being edited when the rack was last left, read once per mount. */
export function useRestoredPatch(practice: PatchbayPractice | null): UnsavedPatch | undefined {
  const [restored] = useState(() => practice === null ? unsavedPatch() : undefined)
  return restored
}

/** Use the same selection for a list supplied on mount and one read later.
 *  A rule belongs only to its saved patch. If that patch is gone, honor the link. */
export function selectSavedPatch(
  patches: readonly PatchbayPatch[], targetId: string | null, asked: string | null,
) {
  const listed = (id: string | null) => id === null ? undefined : patches.find((p) => p.id === id)
  const selected = listed(targetId)
  const addressed = asked === targetId ? selected : listed(asked)
  return { selected, addressed, opened: selected ?? addressed ?? patches[0] ?? null }
}

/** A restored draft with edits of its own keeps the rack even when its saved copy is gone. */
export function firstOnRack(
  { practice, restored, initialSnapshot, requestedPatchId = null }: {
    readonly practice: PatchbayPractice | null
    readonly restored: UnsavedPatch | undefined
    readonly initialSnapshot: PatchbaySnapshot | undefined
    readonly requestedPatchId: string | null | undefined
  },
): PatchOnRack {
  const listed = initialSnapshot?.patches ?? NO_PATCHES
  const restorePatch = restored !== undefined && (
    restored.pending?.patchEdited !== false || initialSnapshot === undefined
    || (restored.pending.judge !== undefined && !listed.some(p => p.id === restored.patch.id))
  )
  const patch = restorePatch
    ? restored.patch
    : selectSavedPatch(listed, restored?.patch.id ?? null, requestedPatchId).opened
  const drawn = (): PatchbayPatch | null => {
    switch (practice) {
      case 'course-1':
        return createWalkthroughSandboxPatch(BASIC_HANDOFF_TRACK, [])
      case 'example':
        return createHandoffExample()
      case 'it-studio':
        return null
      case null:
        return patch === null ? null : clonePatch(patch)
    }
  }
  return {
    patchId: patch?.id ?? (initialSnapshot === undefined ? requestedPatchId : null),
    draft: drawn(),
    dirty: restored?.pending?.patchEdited ?? (restored !== undefined),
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
  readonly pendingRule: NewApprovalRule | undefined
  readonly pendingJudge: NewPatchJudge | undefined
  /** A pending form on an otherwise clean patch must wait for its saved copy. */
  readonly snapshot: PatchbaySnapshot | null
  readonly requestedPatchId: string | null | undefined
}): void {
  const { practice, inSandbox, restored, pendingRule, pendingJudge, snapshot, requestedPatchId } = input
  const { draft, dirty, isNew } = input.desk
  const [openedIn] = useState(currentSessionEpoch)
  useEffect(() => {
    if (practice !== null || inSandbox || !isEpochCurrent(openedIn)) return
    if (draft !== null && (dirty || pendingRule || pendingJudge)) {
      const pending = pendingRule || pendingJudge ? {
        ...(pendingRule && { rule: pendingRule }), ...(pendingJudge && { judge: pendingJudge }), patchEdited: dirty,
      } : undefined
      keepUnsavedPatch(draft, isNew, pending)
    } else forgetUnsavedPatch()
  }, [draft, dirty, isNew, inSandbox, practice, pendingRule, pendingJudge, openedIn])
  const told = useRef(false)
  useEffect(() => {
    if (restored === undefined || told.current) return
    const formOnly = restored.pending?.patchEdited === false
    if (formOnly && snapshot === null) return
    told.current = true
    const name = restored.patch.name || restored.patch.id
    const fields = [restored.pending?.rule && '승인 규칙', restored.pending?.judge && '심판'].filter(Boolean).join('과 ')
    if (formOnly && !snapshot?.patches.some((patch) => patch.id === restored.patch.id)) {
      pushShellToast(restored.pending?.judge
        ? `‘${name}’ 패치가 목록에 없습니다. 입력 중이던 ${fields}을 이 탭에 보관합니다.`
        : `‘${name}’ 패치를 목록에서 찾을 수 없어 입력 중이던 ${fields}을 버렸습니다.`, 'info')
      return
    }
    const other = requestedPatchId != null && requestedPatchId !== restored.patch.id
      ? ' 고른 패치는 열지 않았습니다. 다른 패치를 열려면 패치 선택에서 골라 주세요.' : ''
    const form = fields ? ` 입력 중이던 ${fields}은 아직 패치에 추가되지 않았습니다.` : ''
    pushShellToast(`‘${name}’의 초안을 다시 열었습니다.${form}${other}`, 'info')
  }, [restored, snapshot, requestedPatchId])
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
