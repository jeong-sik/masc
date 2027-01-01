import { useLayoutEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { isEpochCurrent } from '../../../core/auth'
import type { Rehearse } from '../../../api/patchbay-plan-wire'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { useFocusScope } from '../../../lib/use-focus-scope'
import { renderPatchToml, type PatchbayPatch, type PatchbaySnapshot } from '../../../patchbay/patchbay-model'
import { useDialogWhileMounted } from '../patchbay-dialog'
import { currentPatchEdit } from '../patchbay-edit-rights'
import { RecipeBrowser, type BrowserProps } from './browser'
import { recipes } from './catalog'

export interface RecipeSheetProps extends Pick<BrowserProps, 'refresh' | 'keeperNow'> {
  readonly initialId?: string
  readonly epoch: number
  readonly snapshot: PatchbaySnapshot
  readonly draft: PatchbayPatch | null
  readonly isNew: boolean
  readonly canAppend: boolean
  readonly canWrite: boolean
  readonly account: string | null
  readonly rehearse?: Rehearse
  readonly isAdmin: boolean
  readonly taken: readonly string[]
  readonly blocked: string | null
  readonly apply: (patch: PatchbayPatch, append: boolean) => void
  readonly close: () => void
  readonly focusAfter: () => HTMLElement | null
}

/** A live reread may replace a saved draft while the person chooses endpoints.
 * A reader must explicitly reopen the sheet to append to a different version. */
function editable(props: RecipeSheetProps) {
  const draft = props.draft
  if (!draft || !props.canWrite || !props.canAppend) return null
  const stored = props.snapshot.patches.find(patch => patch.id === draft.id) ?? null
  const start = currentPatchEdit(draft, props.isNew, stored)
  if (!start) return null
  return {
    key: JSON.stringify([draft.id, start.revision, start.base?.access?.owner?.id, renderPatchToml(draft)]),
    revision: start.revision ?? null,
  }
}

export function RecipeSheet(props: RecipeSheetProps) {
  const { initialId, close } = props
  const missing = initialId !== undefined && !recipes.some(recipe => recipe.id === initialId)
  // An unknown deep link must never open the first recipe as a substitute.
  useLayoutEffect(() => {
    if (missing) close()
  }, [missing, close])
  return missing ? null : html`<${RecipeDialog} ...${props} />`
}

function RecipeDialog(props: RecipeSheetProps) {
  const dialog = useDialogWhileMounted(props.focusAfter)
  const panel = useRef<HTMLDivElement>(null)
  useFocusScope({
    containerRef: panel, restoreFocus: false,
    initialFocus: () => panel.current?.querySelector<HTMLElement>(
      props.initialId ? '.pb-recipe-detail h3' : 'input[type="search"]',
    ) ?? null,
  })
  const current = editable(props)
  const [origin] = useState(current?.key)
  const base = current && origin === current.key ? props.draft : null
  const [reading, setReading] = useState(false)
  const refresh = props.refresh && {
    ...props.refresh,
    busy: props.refresh.busy || reading,
    read: async () => {
      if (reading || props.refresh?.busy) return
      setReading(true)
      try { await props.refresh?.read() } finally { setReading(false) }
    },
  }
  const blocked = !props.canWrite ? '쓰기 권한이 필요합니다.'
    : props.blocked ?? (reading ? '출력과 활동 상태를 확인하고 있습니다.' : null)
  const taken = props.isNew && props.draft ? [...props.taken, props.draft.id] : props.taken
  const onDraft = (patch: PatchbayPatch, append: boolean) => {
    if (blocked || !isEpochCurrent(props.epoch)) return
    if (append ? !base || base.id !== patch.id : taken.includes(patch.id)) return
    props.apply(patch, append)
  }
  return html`
    <dialog ref=${dialog} className="pb-sheet-backdrop" role="dialog" aria-modal="true" aria-label="업무 조합"
      onKeyDown=${(event: ReactKeyboardEvent<HTMLDialogElement>) => {
        if (!isDismissEscape(event)) return
        event.stopPropagation()
        event.preventDefault()
        if (!event.repeat) props.close()
      }}
      onCancel=${(event: SyntheticEvent) => { event.preventDefault(); props.close() }}>
      <div ref=${panel} className="pb-recipe-panel" tabIndex=${-1}>
        <${RecipeBrowser} inventory=${props.snapshot} base=${base} taken=${taken} initialId=${props.initialId}
          trial=${props.account && props.rehearse ? {
            kind: 'server', account: props.account, rehearse: props.rehearse, revision: current?.revision ?? null,
          } : null}
          isAdmin=${props.isAdmin} canWrite=${props.canWrite} keeperNow=${props.keeperNow} refresh=${refresh}
          blocked=${blocked}
          onDraft=${onDraft} onClose=${props.close} />
      </div>
    </dialog>
  `
}
