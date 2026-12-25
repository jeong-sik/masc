import { fireEvent, render, screen, within } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { makeKeeper, makeOrder, makeSettings, makeView } from '../../../test-support/model-settings'
import { ModelsContext } from '../models-view'
import type { CallPlan, Picked, Placeable } from './connect-plan'
import { PlanLine } from './plan-line'

it('sets the orders nobody uses apart from the ones to put a new account into, and still takes one of them', () => {
  Element.prototype.scrollIntoView = vi.fn()
  const settings = makeSettings({
    defaultOrder: 'main',
    orders: ['left-behind', 'deep', 'main'].map((name) => makeOrder(name, [])),
    keepers: [makeKeeper('writer', 'deep')],
  })
  const first = { model: 'glm', effort: null }
  const placeable: Placeable = { service: 'glm', suggested: first, offers: [] }
  const plan: CallPlan = { kind: 'join', order: 'main', first }
  const onPick = vi.fn<(picked: Picked) => void>()
  render(html`
    <${ModelsContext.Provider} value=${makeView(settings)}>
      <${PlanLine} settings=${settings} placeable=${placeable} plan=${plan} turn=${null} picked=${null} onPick=${onPick} />
    <//>
  `)
  fireEvent.click(screen.getByRole('button'))

  const [order] = screen.getAllByRole('combobox')
  const apart = within(within(order!).getByRole('group')).getAllByRole('option')
  const names = (options: readonly HTMLElement[]) => options.map((option) => option.getAttribute('value'))
  expect(names(apart)).toEqual(['left-behind'])
  expect(names(within(order!).getAllByRole('option')).slice(0, 2)).toEqual(['main', 'deep'])

  fireEvent.change(order!, { target: { value: 'left-behind' } })
  expect(onPick).toHaveBeenCalledWith({ order: 'left-behind', first })
})
