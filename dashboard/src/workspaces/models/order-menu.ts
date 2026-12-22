/** What can be done with an order as a whole: its name, who uses it, and whether it is there at all. */

import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { InlineField, useOpener, type Reading } from './inline-field'
import { followersOf, keepersOf, orderNamed, type ModelOrder, type ModelSettings } from './model-types'
import { modelsLine } from './models-read'
import { isUsable, restingOn, useModels } from './models-view'
import { removeOrder, renameOrder } from './order-edits'
import { useAsDefault, useAsSpare, useForEverybody } from './who-uses-edits'
import { say, usersWords } from './words'

function isUsed(settings: ModelSettings, order: ModelOrder): boolean {
  return keepersOf(settings, order.name).length > 0 || settings.defaultOrder === order.name || order.fusionSeats.length > 0
}

/** Removes an order. What was changed of it and is not saved goes with it. */
async function remove(name: string, to: string | null): Promise<void> {
  const state = await modelsLine.add(removeOrder(name, to))
  if (state.kind !== 'saved') return
  for (const entry of restingOn(modelsLine.entries.peek(), { kind: 'order', order: name })) modelsLine.drop(entry.id)
}

export function OrderMenu({ order, onRename, onRemove }: {
  readonly order: ModelOrder
  readonly onRename: () => void
  /** Opens the question where its users go. An order nobody uses is removed at once. */
  readonly onRemove: () => void
}) {
  const { shown, entries } = useModels()
  const { name } = order
  const isDefault = shown.defaultOrder === name
  const isSpare = shown.spareOrder === name
  const isEverybodys = isDefault && shown.keepers.every((keeper) => keeper.followsDefault)
  // What is not saved belongs to the name there is, and would be lost with it.
  const isUnsaved = restingOn(entries, { kind: 'order', order: name }).length > 0
  const items: readonly PopoverMenuItem[] = [
    {
      id: 'rename',
      label: say('이름 바꾸기', 'Rename'),
      disabled: isUnsaved,
      description: isUnsaved ? say('저장하지 않은 변경을 먼저 끝내세요.', 'Save or discard your change first.') : undefined,
      onSelect: onRename,
    },
    ...(isEverybodys ? [] : [{
      id: 'everybody',
      label: say('모든 Keeper가 쓰기', 'Use for every Keeper'),
      separatorBefore: true,
      onSelect: () => { void modelsLine.add(useForEverybody(shown, name)) },
    }]),
    ...(isDefault ? [] : [{
      id: 'default',
      label: say('따로 정하지 않은 Keeper가 쓰기', 'Make it the default'),
      onSelect: () => { void modelsLine.add(useAsDefault(shown, name)) },
    }]),
    {
      id: 'spare',
      label: isSpare ? say('막혔을 때 쓰지 않기', 'Stop using it as the spare') : say('다른 순서가 막혔을 때 쓰기', 'Use when another order fails'),
      separatorBefore: isEverybodys && isDefault,
      onSelect: () => { void modelsLine.add(useAsSpare(isSpare ? null : name)) },
    },
    {
      id: 'remove',
      label: say('지우기', 'Remove'),
      danger: true,
      separatorBefore: true,
      onSelect: () => {
        if (isUsed(shown, order)) onRemove()
        else void remove(name, null)
      },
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
  const { shown } = useModels()
  const read = (text: string): Reading<string> => {
    const to = text.trim()
    if (to === '') return { ok: false, says: null }
    return to !== name && orderNamed(shown, to)
      ? { ok: false, says: say('이미 있는 이름입니다.', 'There is already an order with this name.') }
      : { ok: true, value: to }
  }
  return html`
    <${InlineField}
      label=${say('순서 이름', 'Name of the order')} first=${name} read=${read} onClose=${onClose}
      onSave=${(to: string) => {
        onRenamed(to)
        void modelsLine.add(renameOrder(name, to))
      }}
    />
  `
}

/** Asks where the users of an order go. The press that answers it also removes the order. */
export function OrderRemoval({ order, onClose }: { readonly order: ModelOrder; readonly onClose: () => void }) {
  const view = useModels()
  const { shown } = view
  const giveBack = useOpener()
  const users = usersWords(keepersOf(shown, order.name).length, followersOf(shown, order.name).length)
  const others = shown.orders.filter((other) => other.name !== order.name && isUsable(view, other.name))
  const isFixed = order.fusionSeats.length > 0
  const question = isFixed
    ? say(
        `Fusion의 ${order.fusionSeats.join(', ')} 자리가 이 순서를 씁니다. Fusion 설정에서 먼저 바꾸세요.`,
        `Fusion uses this order for ${order.fusionSeats.join(', ')}. Change that in the Fusion settings first.`,
      )
    : others.length === 0
      ? say('하나뿐인 순서라 지울 수 없습니다. 새 순서를 먼저 만드세요.', 'This is the only order. Make another one first.')
      : users !== null
        ? say(`${users.ko} 이 순서를 씁니다. 어느 순서로 옮길까요?`, `This order serves ${users.en}. Which order should they use?`)
        : say('따로 정하지 않은 Keeper는 이제 어느 순서를 쓸까요?', 'Which order should be the default from now on?')
  return html`
    <div className="mdl-note" role="group" aria-label=${say(`「${order.name}」 순서 지우기`, `Remove “${order.name}”`)}>
      <div className="mdl-note-text">
        <p>${question}</p>
        ${!isFixed && html`
          <div className="mdl-toggles">
            ${others.map((other) => html`
              <button key=${other.name} type="button" className="mdl-toggle" onClick=${() => {
                onClose()
                void remove(order.name, other.name)
              }}>${other.name}</button>
            `)}
          </div>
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
