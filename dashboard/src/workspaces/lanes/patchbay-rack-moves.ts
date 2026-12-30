/** The steps from one patch to another: opening, starting and previewing, and asking first when edits would be lost. */

import { useCallback, useState, type RefObject } from 'react'
import { pushShellToast } from '../../shell/shell-state'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import type { CableFocus } from './patchbay-cable-focus'
import {
  createEmptyPatch,
  isPanelSeat,
  patchFromTemplate,
  renderPatchToml,
  type PatchbayPatch,
  type PatchbayTemplate,
} from '../../patchbay/patchbay-model'
import type { PatchbayPreset } from './patchbay-presets'
import { storedOnRack, type RackDraft } from './patchbay-rack-draft'
import type { RackForms } from './patchbay-rack-forms'
import { clonePatch, type PendingMove } from './patchbay-rack-helpers'
import type { LatestRack } from './patchbay-rack-save'
import type { RackSandbox } from './patchbay-rack-sandbox'
import type { RackSync } from './patchbay-rack-sync'
import type { RackWrites } from './patchbay-rack-writes'
import type { ShelfView } from './patchbay-shelf-view'
import { createWalkthroughSandboxPatch, type WalkthroughTrack } from './patchbay-walkthrough'

export interface RackExits {
  /** The step the reader is being asked about. */
  readonly pendingMove: PendingMove | null
  readonly ask: (move: PendingMove) => void
  /** Stable. */
  readonly dropMove: () => void
  /** Drops the question if it is still about `move`: the reader can have chosen another one since. */
  readonly dropMoveIf: (move: PendingMove | undefined) => void
  /** Puts down what the second bar shows: a cable, a flow, a form, a question. Stable. */
  readonly putAwayBars: () => void
  /** Leave a sandbox. The patch it set aside comes back as it was. Stable. */
  readonly exitPreset: () => void
  readonly exitWalkthrough: () => void
}

export function useRackExits(input: {
  readonly desk: RackDraft
  readonly sandbox: RackSandbox
  readonly focus: CableFocus
  readonly forms: RackForms
  readonly view: ShelfView
  readonly writes: RackWrites
  /** Closes the preset sheet and forgets what was chosen in it. Stable. */
  readonly resetPresetSheet: () => void
}): RackExits {
  const [pendingMove, setPendingMove] = useState<PendingMove | null>(null)
  const { resetPresetSheet } = input
  const { put, dropDelete } = input.desk
  const { leavePreset, leaveWalkthrough } = input.sandbox
  const { clear: clearCables, hoverFlow } = input.focus
  const { putAway: putAwayForms } = input.forms
  const { show: showShelf } = input.view
  const { setNotice } = input.writes

  const putAwayBars = useCallback(() => {
    clearCables()
    putAwayForms()
    setPendingMove(null)
  }, [clearCables, putAwayForms])
  const settle = useCallback(() => {
    dropDelete()
    hoverFlow(null)
    setNotice(null)
    putAwayBars()
  }, [dropDelete, hoverFlow, setNotice, putAwayBars])

  return {
    pendingMove,
    ask: setPendingMove,
    dropMove: useCallback(() => setPendingMove(null), []),
    dropMoveIf: (move) => setPendingMove((current) => (current === (move ?? null) ? null : current)),
    putAwayBars,
    exitPreset: useCallback(() => {
      const before = leavePreset()
      resetPresetSheet()
      settle()
      if (before !== null) put(before)
    }, [leavePreset, resetPresetSheet, settle, put]),
    exitWalkthrough: useCallback(() => {
      const before = leaveWalkthrough()
      settle()
      if (before === null) return
      put(before)
      showShelf(before.shelf)
    }, [leaveWalkthrough, settle, put, showShelf]),
  }
}

export interface RackMoves {
  /** Opens the patch the reader picked, or asks first. */
  readonly select: (patchId: string) => void
  /** Opens `patch` as a patch no one has saved yet. */
  readonly startNew: (patch: PatchbayPatch) => void
  readonly createFromForm: () => void
  /** Like creating from the form, preserve the user's current edits until they decide. */
  readonly openRecipe: (patch: PatchbayPatch) => void
  readonly openTemplate: (template: PatchbayTemplate) => void
  readonly togglePreset: (preset: PatchbayPreset) => void
  readonly startWalkthrough: (track: WalkthroughTrack) => void
  /** Keeps the lesson's patch as a draft that is switched off. */
  readonly keepLesson: (lesson: PatchbayPatch) => void
  /** Carries out a step the reader was asked about. The edits on the rack are
   *  gone after it: saved first by the caller, or dropped. `alsoTaken` are
   *  patch ids taken since this screen was drawn: the id of a patch the
   *  caller has just saved. */
  readonly perform: (move: PendingMove, alsoTaken: readonly string[]) => void
}

export function rackMoves(input: {
  readonly desk: RackDraft
  readonly sandbox: RackSandbox
  readonly focus: CableFocus
  readonly forms: RackForms
  readonly view: ShelfView
  readonly writes: RackWrites
  readonly sync: RackSync
  readonly exits: RackExits
  readonly resetPresetSheet: () => void
  /** The rack holds unsaved edits outside a sandbox. */
  readonly editsOnRack: boolean
  /** A step can follow a save that took a while. */
  readonly latestRef: RefObject<LatestRack>
  readonly takenPatchIds: readonly string[]
}): RackMoves {
  const { desk, sandbox, focus, forms, view, writes, sync, exits, editsOnRack, latestRef, takenPatchIds } = input
  const { draft } = desk
  const onRack = { patchId: desk.patchId, draft, dirty: desk.dirty, isNew: desk.isNew }

  /** Leaves the sandbox when it set an edited patch aside, which puts that patch back on the rack. Null when it did not. */
  const returnToSetAside = () => {
    const setAside = sandbox.setAside()
    if (setAside === null || !setAside.dirty || setAside.draft === null) return null
    if (sandbox.presetId !== null) exits.exitPreset()
    if (sandbox.walkthroughId !== null) exits.exitWalkthrough()
    return { draft: setAside.draft, isNew: setAside.isNew }
  }

  /** Asks before a new patch replaces edits: those on the rack, or those a
   *  preview or a walkthrough set aside. True when the reader is being asked. */
  const askBeforeReplacing = (move: PendingMove): boolean => {
    if (returnToSetAside() === null && !editsOnRack) return false
    exits.ask(move)
    return true
  }

  const openStored = (patchId: string) => {
    const found = latestRef.current.patches.find((p) => p.id === patchId)
    if (!found) {
      writes.setNotice('열려던 패치가 목록에서 사라졌습니다. 다른 패치를 선택해 주세요.')
      return
    }
    sandbox.end()
    input.resetPresetSheet()
    desk.put(storedOnRack(found))
    forms.closeWalk()
    focus.hoverFlow(null)
    writes.setNotice(null)
    exits.putAwayBars()
  }

  const startNew = (patch: PatchbayPatch) => {
    sandbox.end()
    const fresh = {
      ...patch, access: undefined, revision: undefined, editBase: { current: null }, clearedOutsideText: false, clearedJudges: false,
    }
    desk.put({ patchId: patch.id, draft: { ...fresh, toml: renderPatchToml(fresh) }, dirty: true, isNew: true })
    forms.closeWalk()
    forms.setNewPatch(null)
    writes.setNotice(null)
    exits.putAwayBars()
  }

  /** Puts a server template on the rack as a patch no one has saved yet. It
   *  stays off until the reader turns it on: its module names are role seats. */
  const startFromTemplate = (template: PatchbayTemplate, alsoTaken: readonly string[]) => {
    const opened = patchFromTemplate(template, [...takenPatchIds, ...alsoTaken])
    startNew(opened)
    const hint = opened.utilities.some(isPanelSeat)
      ? '「모델 흐름」에서 모델 순서와 지시문, 수집 조건을 확인하세요. 결과를 받을 Keeper도 확인하세요.'
      : '모듈 이름은 역할 자리입니다. 실제 Keeper·그룹으로 바꾸고 켠 뒤 저장하세요.'
    pushShellToast(
      `템플릿 「${template.patch.name || template.templateId}」을 꺼진 초안 ${opened.id}(으)로 열었습니다. ${hint}`,
      'info',
    )
  }

  return {
    select: (patchId) => {
      if (forms.keepBeforeMove()) return
      const back = returnToSetAside()
      if (back !== null) {
        // The edited patch is back on the rack. Choosing that patch asks for no more; another one is asked about.
        if (back.isNew || patchId !== back.draft.id) exits.ask({ kind: 'open', patchId })
        return
      }
      if (editsOnRack) {
        if (desk.isNew || patchId !== draft?.id) exits.ask({ kind: 'open', patchId })
        return
      }
      openStored(patchId)
    },
    startNew,
    openRecipe: (patch) => {
      if (forms.keepBeforeMove() || askBeforeReplacing({ kind: 'new', patch })) return
      startNew(patch)
    },
    createFromForm: () => {
      if (forms.newPatch === null || forms.keepEntry()) return
      const slug = forms.newPatch.slug.trim().toLowerCase()
      if (!validatePatchSlug(slug)) {
        writes.setNotice('패치 ID는 영소문자·숫자·하이픈만 가능합니다')
        return
      }
      if (takenPatchIds.includes(slug)) {
        writes.setNotice(`이미 존재하는 패치: ${slug}`)
        return
      }
      const patch = createEmptyPatch(slug, slug)
      if (askBeforeReplacing({ kind: 'new', patch })) {
        forms.setNewPatch(null)
        return
      }
      startNew(patch)
    },
    // The menu item is off for a reader who cannot write. Edits are asked
    // about first, as before any other new patch.
    openTemplate: (template) => {
      if (forms.keepBeforeMove()) return
      if (askBeforeReplacing({ kind: 'template', template })) return
      startFromTemplate(template, [])
    },
    togglePreset: (preset) => {
      if (forms.keepBeforeMove()) return
      if (sandbox.presetId === preset.id) {
        exits.exitPreset()
        return
      }
      const shelfBefore = sandbox.enterPreset(preset.id, onRack)
      if (shelfBefore !== null) view.show(shelfBefore)
      const target = latestRef.current.patches.find((p) => p.id === preset.patch.id) ?? null
      desk.put({
        patchId: preset.patch.id,
        // Keep the target's rules and revision together across observer reads.
        draft: { ...clonePatch(preset.patch), editBase: { current: target } },
        dirty: false,
        isNew: target === null,
      })
      view.focusGoal(null)
      focus.hoverFlow(null)
      input.resetPresetSheet()
      writes.setNotice(null)
      exits.putAwayBars()
    },
    startWalkthrough: (track) => {
      if (forms.keepBeforeMove()) return
      if (sandbox.walkthroughId === track.id) {
        exits.exitWalkthrough()
        return
      }
      sandbox.enterWalkthrough(track.id, onRack, view)
      input.resetPresetSheet()
      const lesson = createWalkthroughSandboxPatch(track, latestRef.current.patches.map((p) => p.id))
      desk.put({ patchId: lesson.id, draft: lesson, dirty: false, isNew: true })
      view.show()
      focus.hoverFlow(null)
      writes.setNotice(null)
      exits.putAwayBars()
    },
    keepLesson: (lesson) => {
      // The sandbox never replaces the draft set aside without asking.
      const patch = { ...lesson, enabled: false }
      if (askBeforeReplacing({ kind: 'new', patch })) return
      startNew(patch)
      pushShellToast('연습 패치를 초안으로 남겼습니다. 저장 버튼으로 반영할 수 있습니다.', 'success')
    },
    perform: (move, alsoTaken) => {
      exits.dropMove()
      switch (move.kind) {
        case 'open':
          openStored(move.patchId)
          return
        case 'new':
          startNew(move.patch)
          return
        case 'template':
          startFromTemplate(move.template, alsoTaken)
          return
        case 'revert':
          if (draft === null) return
          // The list may predate the failed write. Keep the draft until a
          // fresh read succeeds, and only discard the exact edit confirmed.
          writes.setNotice(null)
          sync.readToDiscard(draft)
          return
      }
    },
  }
}
