/** Opening the forms of the second bar, and giving the patch on the rack the name typed in one. */

import { nextUniqueSlug, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { RackForms } from './patchbay-rack-forms'

export interface NamingSteps {
  /** Each opens its form, unless another form holds typed text. */
  readonly openNewPatch: () => void
  readonly openNewGroup: () => void
  readonly openRename: () => void
  readonly applyRename: () => void
}

export function namingSteps(input: {
  readonly forms: RackForms
  readonly draft: PatchbayPatch | null
  readonly takenPatchIds: readonly string[]
  readonly edit: (updater: (prev: PatchbayPatch) => PatchbayPatch) => void
  /** Puts down what the second bar shows now. */
  readonly putAwayBars: () => void
  readonly onRefused: (reason: string) => void
}): NamingSteps {
  const { forms, draft, onRefused } = input
  const opening = (open: () => void) => () => {
    if (forms.keepBeforeMove({ keepsEntries: true })) return
    input.putAwayBars()
    open()
  }
  return {
    openNewPatch: opening(() => {
      const suggestion = nextUniqueSlug('patch', input.takenPatchIds)
      forms.setNewPatch({ suggestion, slug: suggestion })
    }),
    openNewGroup: opening(forms.openNewGroup),
    openRename: opening(() => {
      if (draft !== null) forms.openRename(draft)
    }),
    applyRename: () => {
      const { rename } = forms
      if (rename === null) return
      if (draft?.id !== rename.patchId) {
        onRefused('이름을 바꾸던 패치가 사라졌습니다. 입력을 복사하고 취소해 주세요.')
        return
      }
      const name = rename.name.trim()
      if (name === '') {
        onRefused('패치 이름을 적어 주세요')
        return
      }
      input.edit((prev) => ({ ...prev, name, description: rename.description.trim() }))
      forms.closeRename()
    },
  }
}
