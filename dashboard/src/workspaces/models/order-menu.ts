/** What can be done with an order as a whole: its name, who uses it, and whether it is there at all. */

import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { billingsOf, costWords, isAsking, stepsToAsk, type Asking } from './asking'
import type { Edit } from './edit'
import { InlineField, useOpener } from './inline-field'
import { followersOf, keepersOf, orderNamed, type ModelOrder } from './model-types'
import { useModels } from './models-view'
import { patchesAfterRemoval, patchesAfterRename, removeOrder, renameOrder, setTakesSpare } from './order-edits'
import { OrderToggles } from './order-toggles'
import type { Reading } from './readings'
import { releasedWords, useAsDefault, useAsSpare, useForEverybody } from './who-uses-edits'
import { say, usersWords } from './words'

export function OrderMenu({ order, asking, onRename, onRemove }: {
  readonly order: ModelOrder
  readonly asking: Asking
  readonly onRename: () => void
  /** Orders with no Keeper assignment or default role can be removed immediately. */
  readonly onRemove: () => void
}) {
  const { stored, shown, canChange, change } = useModels()
  const { name } = order
  const isDefault = shown.defaultOrder === name
  const needsTransfer = isDefault || keepersOf(shown, name).length > 0
  const isSpare = shown.spareOrder === name
  const isEverybodys = isDefault && shown.keepers.every((keeper) => keeper.followsDefault)
  const saves = (edit: Edit) => ({ disabled: !canChange, onSelect: () => { change(edit) } })
  const saved = orderNamed(stored, name)
  const released = releasedWords(stored, false)
  const patchesRenamed = patchesAfterRename(shown, name)
  const patchesLeft = patchesAfterRemoval(shown, name)
  const steps = saved ? stepsToAsk(saved) : []
  const items: readonly PopoverMenuItem[] = [
    ...(steps.length === 0 ? [] : [{
      id: 'ask', label: say('연결 테스트', 'Test'), description: costWords(steps.length, saved ? billingsOf(stored, saved) : []), disabled: isAsking(asking), onSelect: () => asking.ask(steps),
    }]),
    {
      id: 'rename', label: say('이름 변경', 'Rename'),
      description: patchesRenamed ? resolveCopy(patchesRenamed) : undefined,
      separatorBefore: steps.length > 0, onSelect: onRename,
    },
    ...(isEverybodys ? [] : [{
      id: 'everybody', label: say('모든 Keeper에 적용', 'Apply to all Keepers'), description: released ? resolveCopy(released) : undefined, separatorBefore: true, ...saves(useForEverybody(stored, name)),
    }]),
    ...(isDefault ? [] : [{
      id: 'default', label: say('기본 순서로 지정', 'Set as default order'), description: say('순서를 따로 정하지 않은 Keeper가 씁니다', 'For every Keeper without an order of its own'), ...saves(useAsDefault(stored, name)),
    }]),
    {
      id: 'spare',
      ...(isSpare
        ? { label: say('예비 순서 해제', 'Clear spare order') }
        : { label: say('예비 순서로 지정', 'Set as spare order'), description: say('한 순서의 모델이 모두 막히면 이 순서로 넘어옵니다', 'Used when no model of an order can answer') }),
      separatorBefore: isEverybodys && isDefault,
      ...saves(useAsSpare(isSpare ? null : name)),
    },
    // With no spare order there is nothing to choose, except to take the word back.
    ...(order.takesSpare && (isSpare || typeof shown.spareOrder !== 'string') ? [] : [{
      id: 'takes-spare',
      ...(order.takesSpare
        ? { label: say('예비 순서로 넘어가지 않기', 'Stay off the spare order'), description: say('모델이 모두 막히면 다른 순서를 쓰지 않고, 기다리거나 턴이 실패합니다', 'When no model can answer, its Keepers wait or the turn fails') }
        : { label: say('예비 순서로 넘어가기', 'Go on to the spare order') }),
      ...saves(setTakesSpare(name, !order.takesSpare)),
    }]),
    {
      id: 'remove',
      label: say('삭제', 'Remove'),
      description: patchesLeft ? resolveCopy(patchesLeft) : undefined,
      danger: true,
      separatorBefore: true,
      ...(needsTransfer ? { onSelect: onRemove } : saves(removeOrder(stored, name, null))),
    },
  ]
  return html`
    <${PopoverMenu}
      align="right" fitViewport=${true} items=${items}
      ariaLabel=${say(`「${name}」 순서 고치기`, `Change “${name}”`)}
      triggerLabel="" triggerIcon=${html`<${ShellIcon} name="more" size=${15} />`} triggerClassName="mdl-close"
    />
  `
}

/** The name of an order while it is being changed, in the place of the name. */
export function OrderRename({ name, onClose, onRenamed }: {
  readonly name: string
  readonly onClose: () => void
  readonly onRenamed: (to: string) => void
}) {
  const { stored } = useModels()
  const read = (text: string): Reading<string> => {
    const to = text.trim()
    if (to === '') return { ok: false, says: null }
    return to !== name && orderNamed(stored, to)
      ? { ok: false, says: say('이미 있는 이름입니다.', 'There is already an order with this name.') }
      : { ok: true, value: to }
  }
  return html`
    <${InlineField}
      label=${say('순서 이름', 'Name of the order')} first=${name} read=${read} onClose=${onClose}
      onSave=${(to: string, save: (edit: Edit) => void) => {
        onRenamed(to)
        save(renameOrder(stored, name, to))
      }}
    />
  `
}

/** Asks where the users of an order go. The press that answers it also removes the order. */
export function OrderRemoval({ order, onClose }: { readonly order: ModelOrder; readonly onClose: () => void }) {
  const { stored, shown, change } = useModels()
  const giveBack = useOpener()
  const users = usersWords(keepersOf(shown, order.name).length, followersOf(shown, order.name).length)
  const hasOthers = shown.orders.some(({ name }) => name !== order.name)
  const question = !hasOthers
    ? say('하나뿐인 순서라 삭제할 수 없습니다. 새 순서를 먼저 만드세요.', 'This is the only order. Make another one first.')
    : users !== null
      ? say(`${users.ko} 이 순서를 씁니다. 어느 순서로 옮기시겠습니까?`, `This order serves ${users.en}. Which order should they use?`)
      : say('따로 정하지 않은 Keeper는 이제 어느 순서를 쓰시겠습니까?', 'Which order should be the default from now on?')
  return html`
    <div className="mdl-note" role="group" aria-label=${say(`「${order.name}」 순서 삭제`, `Remove “${order.name}”`)}>
      <div className="mdl-note-text">
        <p>${question}</p>
        ${hasOthers && html`
          <${OrderToggles} without=${order.name} onPick=${(to: string) => { if (change(removeOrder(stored, order.name, to))) onClose() }} />
        `}
      </div>
      <div className="mdl-note-acts">
        <button type="button" className="btn-ghost btn-sm" autoFocus onClick=${() => {
          onClose()
          giveBack()
        }}>${say('그만두기', 'Cancel')}</button>
      </div>
    </div>
  `
}
