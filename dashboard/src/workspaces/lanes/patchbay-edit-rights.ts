/** What the reader may change on the rack as it stands, and what they are told when they may not. */

import type { PatchbayPractice } from '../../routes/paths'
import { patchRequiresOperatorAuthority, type PatchbayAccess, type PatchbayPatch } from './patchbay-model'
import type { PatchbayPreset } from './patchbay-presets'
import { VIEW_MODE_EDIT_NOTE } from './patchbay-rack-helpers'

export interface EditRights {
  readonly access: PatchbayAccess | undefined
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
  readonly access: PatchbayAccess | undefined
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
  const { draft, access, inWalkthrough, viewing, canWrite, loading } = input
  const operatorOnly = draft !== null && !input.isAdmin
    && (access ? !access.editable && draft.operatorAuthority : patchRequiresOperatorAuthority(draft))
  // For a bound preset the displayed jacks are examples, not an editable draft.
  const bindingPreview = input.preset !== null && input.preset.outputBinding !== null
  const editable = access ? access.editable : !operatorOnly
  const readOnly = draft === null || (!inWalkthrough && (!canWrite || !editable || bindingPreview))
  const canDelete = draft !== null && canWrite && !inWalkthrough && input.preset === null
    && (access ? access.deletable : !readOnly)
  // With no patch yet, the first cable starts an unsaved one.
  const canStartDraft = draft === null && canWrite && !inWalkthrough && input.patchesRead && !loading
  const permitsEdit = !readOnly || canStartDraft
  const shownReason = () => {
    if (bindingPreview) return '출력 예시입니다. 이 프리셋 적용에서 실제 출력을 고른 뒤 저장한 패치를 편집하세요.'
    if (input.practice !== null) return '케이블을 선택해 신호 경로를 확인하세요. 코스 1에서 직접 연결할 수 있습니다.'
    if (permitsEdit) return VIEW_MODE_EDIT_NOTE
    if (!canWrite && !inWalkthrough) return '읽기 전용입니다. 연결을 바꾸려면 쓰기 권한이 필요합니다.'
    if (operatorOnly) return '운영자 전용 패치입니다. 관리자만 연결을 바꿀 수 있습니다.'
    if (access?.editable === false) return '이 패치는 읽기 전용입니다.'
    return loading ? '패치를 불러오는 중입니다.' : '패치를 불러오지 못했습니다. 새로고침 뒤 다시 시도해 주세요.'
  }
  return {
    access,
    canDelete,
    operatorOnly,
    readOnly,
    shapeLocked: readOnly || viewing,
    blockedReason: permitsEdit && !viewing ? null : shownReason(),
  }
}
