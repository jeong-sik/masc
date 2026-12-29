/** What the reader may change on the rack as it stands, and what they are told when they may not. */

import type { PatchbayPractice } from '../../routes/paths'
import { patchRequiresOperatorAuthority, type PatchAuthoritySource, type PatchbayAccess, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PatchbayPreset } from './patchbay-presets'
import { VIEW_MODE_EDIT_NOTE } from './patchbay-rack-helpers'

export type OverwriteBlock = 'unlisted' | 'read-only'

export function samePatchAuthority(left: PatchAuthoritySource, right: PatchAuthoritySource): boolean {
  return left.access?.owner?.id === right.access?.owner?.id
    && patchRequiresOperatorAuthority(left) === patchRequiresOperatorAuthority(right)
}

/** Only the latest listing can grant rights to an existing file. An edit base records
 *  the version the user saw, even when the file is no longer in that listing. */
export function storedTarget(listed: PatchbayPatch | null | undefined) {
  const access = listed?.access
  const block: OverwriteBlock | null = listed == null ? 'unlisted' : access?.editable === false ? 'read-only' : null
  return { access, block, operatorAuthority: listed?.operatorAuthority }
}

/** Every operation on the document uses the revision this edit started on.
 * The latest listing can withhold an operation but cannot advance that revision. */
export function patchWriteBase(patch: PatchbayPatch, isNew: boolean) {
  const source = patch.editBase
  const base = source?.current
  const revision = base?.id === patch.id ? base.revision : undefined
  const creating = isNew && base == null
  if (!creating && !revision) return null
  return { source, base, revision, creating }
}

/** A plan or a previous version belongs to the file whose edit began here.
 * The same document bytes can be listed under another owner. */
export function currentPatchEdit(patch: PatchbayPatch, isNew: boolean, listed: PatchbayPatch | null) {
  const start = patchWriteBase(patch, isNew)
  if (!start) return null
  if (start.creating) return listed === null ? start : null
  if (!start.base || !listed || storedTarget(listed).block !== null || listed.id !== patch.id
    || listed.revision !== start.revision || !samePatchAuthority(start.base, listed)) return null
  return start
}

export interface EditRights {
  readonly access: PatchbayAccess | undefined
  /** A draft of a saved patch whose original is missing from the latest listing. */
  readonly unlisted: boolean
  /** Independent of editing: an operator can remove a patch another person owns. */
  readonly canDelete: boolean
  /** Only an operator may change the patch, and the reader is not one. */
  readonly operatorOnly: boolean
  /** Nothing of the patch can change, its name and its switch included. */
  readonly readOnly: boolean
  /** The shape of the patch and the workspace's groups cannot change: cables, modules, their settings and group
   *  members. 보기 locks them too. Its power switch and save button still work; they finish what 편집 began. */
  readonly shapeLocked: boolean
  /** Why no cable can be started. Null when one can. */
  readonly blockedReason: string | null
}

export function editRights(input: {
  readonly draft: PatchbayPatch | null
  /** Null for a local draft, a preview or an empty rack. */
  readonly target: ReturnType<typeof storedTarget> | null
  readonly preset: PatchbayPreset | null
  readonly inWalkthrough: boolean
  readonly practice: PatchbayPractice | null
  readonly viewing: boolean
  readonly isAdmin: boolean
  readonly canWrite: boolean
  /** The patches were read, so an empty rack has none. */
  readonly patchesRead: boolean
  readonly loading: boolean
}): EditRights {
  const { draft, target, inWalkthrough, viewing, canWrite, loading } = input
  const access = target?.access
  const unlisted = target?.block === 'unlisted'
  const operatorOnly = !unlisted && draft !== null && !input.isAdmin
    && (access ? !access.editable && target?.operatorAuthority === true : patchRequiresOperatorAuthority(draft))
  // For a bound preset the displayed jacks are examples, not an editable draft.
  const bindingPreview = input.preset !== null && input.preset.outputBinding !== null
  const editable = target?.block == null && !operatorOnly
  const readOnly = draft === null || (!inWalkthrough && (!canWrite || !editable || bindingPreview))
  const canDelete = draft !== null && canWrite && !inWalkthrough && input.preset === null
    && (access ? access.deletable : !readOnly)
  // With no patch yet, the first cable starts an unsaved one.
  const canStartDraft = draft === null && canWrite && !inWalkthrough && input.patchesRead && !loading
  const permitsEdit = !readOnly || canStartDraft
  const shownReason = () => {
    if (unlisted) {
      if (input.patchesRead) return '목록에 원본이 없습니다. 저장하지 않은 변경은 초안에 남아 있습니다.'
      return loading ? '패치 원본을 확인하고 있습니다.' : '목록을 읽지 못했습니다. 초안을 복사하거나 다시 읽어 주세요.'
    }
    if (bindingPreview) return '출력 예시입니다. 이 프리셋 적용에서 실제 출력을 고른 뒤 저장한 패치를 편집하세요.'
    if (input.practice !== null) return '케이블을 선택해 신호 경로를 확인하세요. 코스 1과 2에서 직접 연결할 수 있습니다.'
    if (permitsEdit) return VIEW_MODE_EDIT_NOTE
    if (!canWrite && !inWalkthrough) return '읽기 전용입니다. 연결을 바꾸려면 쓰기 권한이 필요합니다.'
    if (operatorOnly) return '운영자 전용 패치입니다. 관리자만 연결을 바꿀 수 있습니다.'
    if (access?.editable === false) return '이 패치는 읽기 전용입니다.'
    return loading ? '패치를 불러오는 중입니다.' : '패치를 불러오지 못했습니다. 새로고침 뒤 다시 시도해 주세요.'
  }
  return {
    access,
    unlisted,
    canDelete,
    operatorOnly,
    readOnly,
    shapeLocked: readOnly || viewing,
    blockedReason: permitsEdit && !viewing ? null : shownReason(),
  }
}
