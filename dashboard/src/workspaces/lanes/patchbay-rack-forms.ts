/** The forms of the rack: renaming a patch, a new patch, a new group, a new walk and a new Keeper. */

import { useCallback, useEffect, useRef, useState, type RefObject } from 'react'
import { deepestActiveElement } from '../../lib/focus-scope'
import { pushShellToast } from '../../shell/shell-state'
import type { PatchbayPatch } from '../../patchbay/patchbay-model'
import {
  hasGroupInput,
  hasNewPatchInput,
  hideGroupForm,
  type GroupForm,
  type NewPatchForm,
} from './patchbay-rack-helpers'

export interface RenameForm {
  /** The patch the form was opened for. Another one can be on the rack by now. */
  readonly patchId: string
  readonly name: string
  readonly description: string
}

/** The form owns the fields the user has typed. Untouched ones still come from the latest copy of the patch. */
interface Renaming {
  readonly initial: Pick<PatchbayPatch, 'id' | 'name' | 'description'>
  readonly name?: string
  readonly description?: string
}

const EMPTY_GROUP: GroupForm['fields'] = { id: '', name: '', goals: '' }

export interface RackForms {
  /** The first field of the form that is open. */
  readonly inputRef: RefObject<HTMLInputElement | null>
  /** The second bar shows a form. */
  readonly naming: boolean
  /** A form holds input that has not reached the patch or its dirty flag. */
  readonly hasInput: boolean
  /** A cable or rename can leave the approval forms open on the same patch. */
  readonly keepBeforeMove: (options?: { keepsEntries: true }) => boolean
  readonly hasPendingEntry: boolean
  readonly pendingRuleField: (field: HTMLSelectElement | null) => void
  /** Returns to an entry that would otherwise be lost or left out of the save. */
  readonly keepEntry: () => boolean
  /** Closes the forms of the second bar. Typed text of a new patch or group is kept. */
  readonly putAway: () => void

  readonly rename: RenameForm | null
  readonly openRename: (patch: Pick<PatchbayPatch, 'id' | 'name' | 'description'>) => void
  readonly typeRename: (fields: { readonly name?: string; readonly description?: string }) => void
  readonly closeRename: () => void

  readonly newPatch: NewPatchForm | null
  readonly setNewPatch: (form: NewPatchForm | null) => void

  /** The fields of the new group's form while it is open. Only an operator opens it. */
  readonly newGroup: GroupForm['fields'] | null
  /** A form put away with typed text in it waits to be opened again. */
  readonly holdsGroupDraft: boolean
  readonly openNewGroup: () => void
  readonly typeNewGroup: (fields: GroupForm['fields']) => void
  readonly closeNewGroup: () => void
  readonly putAwayNewGroup: () => void
  /** Clears the form that held `submitted`. One the user typed in or opened since stays. */
  readonly finishNewGroup: (submitted: GroupForm['fields']) => void

  /** The patch whose new-walk form is open. */
  readonly walkFor: string | null
  readonly openWalk: (patchId: string | null) => void
  readonly closeWalk: () => void

  readonly creatingKeeper: boolean
  readonly setCreatingKeeper: (open: boolean) => void
}

export function useRackForms(input: {
  readonly isAdmin: boolean
  readonly draft: PatchbayPatch | null
  readonly hasPendingRule: boolean
  readonly pendingJudge: (() => void) | undefined
  readonly closePopover: () => void
}): RackForms {
  const { isAdmin, draft } = input
  const [newPatch, setNewPatchState] = useState<NewPatchForm | null>(null)
  const [renaming, setRenaming] = useState<Renaming | null>(null)
  const [groupForm, setGroupForm] = useState<GroupForm | null>(null)
  const [walkFor, openWalk] = useState<string | null>(null)
  const [creatingKeeper, setCreatingKeeper] = useState(false)
  const newGroup = isAdmin && groupForm?.open ? groupForm.fields : null
  const naming = renaming !== null || newPatch !== null || newGroup !== null
  const openerRef = useRef<HTMLElement | null>(null)
  const wasNamingRef = useRef(false)
  const captureOpener = useCallback(() => {
    if (wasNamingRef.current || openerRef.current !== null) return
    const active = deepestActiveElement()
    if (active instanceof HTMLElement && active !== document.body && active !== document.documentElement) {
      openerRef.current = active
    }
  }, [])
  useEffect(() => {
    const wasNaming = wasNamingRef.current
    wasNamingRef.current = naming
    if (!wasNaming || naming) return
    const opener = openerRef.current
    openerRef.current = null
    if (!opener?.isConnected) return
    const active = deepestActiveElement()
    if (!active || !active.isConnected || active === document.body || active === document.documentElement) {
      opener.focus()
    }
  }, [naming])
  const setNewPatch = useCallback((form: NewPatchForm | null) => {
    if (form !== null) captureOpener()
    setNewPatchState(form)
  }, [captureOpener])

  const renameBase = renaming !== null && draft?.id === renaming.initial.id ? draft : renaming?.initial
  const renameName = renaming?.name ?? renameBase?.name ?? ''
  const renameDescription = renaming?.description ?? renameBase?.description ?? ''

  const inputRef = useRef<HTMLInputElement>(null)
  // A field can be between mounts. Only the selection decides whether
  // a save or a move would leave the rule behind.
  const { hasPendingRule } = input
  const ruleField = useRef<HTMLSelectElement | null>(null)
  const pendingRuleField = useCallback((field: HTMLSelectElement | null) => {
    ruleField.current = field
  }, [])
  const hasText = (renaming !== null && (renameName !== renameBase?.name || renameDescription !== renameBase?.description))
    || hasNewPatchInput(newPatch)
    || (newGroup !== null && hasGroupInput(newGroup))
  const hasPendingEntry = hasPendingRule || input.pendingJudge !== undefined
  const keepEntry = () => {
    if (!hasPendingRule && input.pendingJudge) {
      input.closePopover()
      input.pendingJudge()
      pushShellToast('입력 중인 심판을 초안에 추가하거나 작성을 취소해 주세요.', 'info')
      return true
    }
    if (!hasPendingRule) return false
    input.closePopover()
    const section = ruleField.current?.closest('details')
    if (section) section.open = true
    ruleField.current?.focus()
    pushShellToast('입력 중인 승인 규칙에서 「패치에 추가」 또는 「취소」를 선택해 주세요.', 'info')
    return true
  }
  useEffect(() => {
    if (isAdmin) return
    setGroupForm(null)
    setCreatingKeeper(false)
  }, [isAdmin])

  const putAway = useCallback(() => {
    // The server can withdraw a preview while the user is naming a different patch.
    setNewPatchState((form) => hasNewPatchInput(form) ? form : null)
    setGroupForm(hideGroupForm)
    setRenaming(null)
  }, [])
  const closeRename = useCallback(() => setRenaming(null), [])
  const closeNewGroup = useCallback(() => setGroupForm(null), [])
  const closeWalk = useCallback(() => openWalk(null), [])

  return {
    inputRef,
    naming,
    hasInput: hasText || hasPendingEntry,
    hasPendingEntry,
    pendingRuleField,
    keepEntry,
    // Only the form's own submit or cancel decides what happens to typed input.
    keepBeforeMove: options => {
      if (!hasText) return !options?.keepsEntries && keepEntry()
      input.closePopover()
      inputRef.current?.focus()
      const action = newPatch !== null ? '만들기' : newGroup !== null ? '그룹 저장' : '적용'
      pushShellToast(`입력한 내용이 있습니다. 먼저 「${action}」 또는 「취소」를 선택해 주세요.`, 'info')
      return true
    },
    putAway,

    rename: renaming === null
      ? null
      : { patchId: renaming.initial.id, name: renameName, description: renameDescription },
    openRename: ({ id, name, description }) => {
      captureOpener()
      setRenaming({ initial: { id, name, description } })
    },
    typeRename: (fields) => setRenaming((prev) => (prev === null ? null : { ...prev, ...fields })),
    closeRename,

    newPatch,
    setNewPatch,

    newGroup,
    holdsGroupDraft: groupForm?.open === false,
    openNewGroup: () => {
      captureOpener()
      setGroupForm((form) => ({ open: true, fields: form?.fields ?? EMPTY_GROUP }))
    },
    typeNewGroup: (fields) => setGroupForm({ open: true, fields }),
    closeNewGroup,
    putAwayNewGroup: () => setGroupForm(hideGroupForm),
    finishNewGroup: (submitted) => setGroupForm((current) => (current?.fields === submitted ? null : current)),

    walkFor,
    openWalk,
    closeWalk,

    creatingKeeper,
    setCreatingKeeper,
  }
}
