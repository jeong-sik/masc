/** The ways to another group that are not a line of the list: the menu beside a Keeper, and the head's places while one is dragged. */

import { useState, type DragEvent, type FormEvent, type SyntheticEvent } from 'react'
import { FolderPlus, GripVertical } from 'lucide-react'
import { kSlot } from '../../components/keeper-badge'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { keeperGroupLabel, type KeeperGroupName } from '../../lib/keeper-group'
import { PATCH_SLUG_MAX_LEN, validatePatchSlug } from '../lanes/patchbay-address'
import type { dragProps } from '../models/dragging'
import { groupIdFrom } from './keeper-group-moves'
import { rosterGroupKey } from './keeper-roster-groups'
import type { KeeperRosterItem } from './types'

/** The place that asks for a new group's name. No group has this key. */
export const NEW_GROUP_KEY = '::new'

/** The grip before a Keeper's line: the line can be dragged by it, and a press on it lists the groups. */
export function KeeperGroupMenu({ keeper, groups, drag, onPick, onNewGroup }: {
  readonly keeper: KeeperRosterItem
  readonly groups: readonly KeeperGroupName[]
  /** What makes the line itself one that can be dragged. */
  readonly drag: ReturnType<typeof dragProps>
  readonly onPick: (group: KeeperGroupName) => void
  readonly onNewGroup: () => void
}) {
  const [isOpen, setIsOpen] = useState(false)
  const items: readonly PopoverMenuItem[] = [
    { id: NEW_GROUP_KEY, label: '새 그룹…', icon: html`<${FolderPlus} size=${12} aria-hidden="true" />`, onSelect: onNewGroup },
    ...groups.map((group, at) => ({
      id: rosterGroupKey(group),
      label: keeperGroupLabel(group),
      icon: html`<span className=${`kp-roster-group-dot ${group === null ? '' : `kb-slot-${kSlot(group)}`}`.trim()} aria-hidden="true" />`,
      active: keeper.group === group,
      separatorBefore: at === 0,
      onSelect: () => onPick(group),
    })),
  ]
  return html`
    <span
      className="kp-roster-grip"
      data-group-key=${rosterGroupKey(keeper.group)}
      ...${drag}
      draggable=${drag.draggable && !isOpen}
      onDragStart=${(event: DragEvent<HTMLElement>) => {
        // The whole line follows the pointer, not the grip alone.
        const line = event.currentTarget.previousElementSibling
        if (line) {
          const at = line.getBoundingClientRect()
          event.dataTransfer.setDragImage(line, event.clientX - at.left, event.clientY - at.top)
        }
        drag.onDragStart(event)
      }}
    >
      <${PopoverMenu}
        align="left"
        fitViewport=${true}
        triggerClassName="kp-roster-more"
        triggerLabel=${html`<${GripVertical} size=${12} aria-hidden="true" />`}
        triggerTitle="끌어서 다른 그룹으로 옮기거나, 눌러서 고릅니다"
        ariaLabel=${`${keeper.name} 그룹 옮기기`}
        onOpenChange=${setIsOpen}
        items=${items}
      />
    </span>
  `
}

export function GroupDropPlaces({ over, takesNone }: { readonly over: string | null; readonly takesNone: boolean }) {
  const place = (key: string, words: string) => html`
    <div className="kp-roster-place" data-group-key=${key} data-drop=${over === key ? 'true' : undefined}>${words}</div>
  `
  return html`
    <div className="kp-roster-places" aria-hidden="true">
      ${place(NEW_GROUP_KEY, '새 그룹')}
      ${takesNone && place(rosterGroupKey(null), keeperGroupLabel(null))}
    </div>
  `
}

export function NewGroupForm({ keeper, onCreate, onClose }: {
  readonly keeper: string
  readonly onCreate: (group: string) => string | null
  readonly onClose: () => void
}) {
  const [typed, setTyped] = useState('')
  const [refusal, setRefusal] = useState<string | null>(null)
  const submit = (event: FormEvent) => {
    event.preventDefault()
    const group = groupIdFrom(typed)
    setRefusal(validatePatchSlug(group)
      ? onCreate(group)
      : '영문과 숫자로 쓰고, 하이픈은 글자 사이에 하나씩만 넣습니다.')
  }
  return html`
    <form
      className="kp-roster-places"
      data-testid="keeper-new-group"
      onSubmit=${submit}
      onKeyDown=${(event: KeyboardEvent) => {
        if (!isDismissEscape(event)) return
        event.stopPropagation()
        onClose()
      }}
    >
      <label className="kp-roster-new">
        <span><${FolderPlus} size=${14} aria-hidden="true" />${keeper}의 새 그룹</span>
        <input
          type="text"
          className="kp-input"
          autoFocus=${true}
          maxLength=${PATCH_SLUG_MAX_LEN}
          aria-invalid=${refusal !== null ? 'true' : undefined}
          value=${typed}
          onInput=${(event: SyntheticEvent<HTMLInputElement>) => {
            setTyped(event.currentTarget.value)
            setRefusal(null)
          }}
        />
      </label>
      ${refusal !== null && html`<p className="kp-roster-refusal" role="alert">${refusal}</p>`}
      <div className="kp-roster-new-actions">
        <button type="submit" className="btn-primary btn-compact" disabled=${typed.trim() === ''}>만들기</button>
        <button type="button" className="btn-ghost btn-compact" onClick=${onClose}>취소</button>
      </div>
    </form>
  `
}
