// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import type { PersonModel } from '../runtime/types'
import { everyEffort } from './account-check'
import { AccountCheckForm } from './account-check-form'

const MODELS: readonly PersonModel[] = [
  { model: 'levels', efforts: ['low', 'high'], thinkingSwitch: false },
  { model: 'switch', efforts: [], thinkingSwitch: true },
  { model: 'plain', efforts: [], thinkingSwitch: false },
  { model: 'unsaid', efforts: null, thinkingSwitch: false },
]

afterEach(cleanup)

function openForm(models: readonly PersonModel[] | null) {
  const onCheck = vi.fn()
  const view = render(html`<${AccountCheckForm} models=${models} onCheck=${onCheck} onClose=${() => undefined} />`)
  const selects = () => [...view.container.querySelectorAll('select')]
  const optionsOf = (select: HTMLSelectElement | undefined) => [...select?.options ?? []].map((option) => option.value)
  const pick = (index: number, value: string) => fireEvent.change(selects()[index]!, { target: { value } })
  const submit = () => fireEvent.submit(view.container.querySelector('form')!)
  return { ...view, onCheck, selects, optionsOf, pick, submit }
}

describe('AccountCheckForm', () => {
  it('offers only what the chosen model takes, and sends null for what nobody chose', () => {
    const form = openForm(MODELS)
    expect(form.optionsOf(form.selects()[0])).toEqual(MODELS.map(({ model }) => model))
    expect(form.optionsOf(form.selects()[1])).toEqual(['', 'low', 'high'])
    form.submit()
    expect(form.onCheck).toHaveBeenLastCalledWith({ model: 'levels', effort: null, thinking: null })

    form.pick(1, 'high')
    form.submit()
    expect(form.onCheck).toHaveBeenLastCalledWith({ model: 'levels', effort: 'high', thinking: null })

    form.pick(0, 'switch')
    expect(form.selects()).toHaveLength(2)
    form.pick(1, 'off')
    form.submit()
    expect(form.onCheck).toHaveBeenLastCalledWith({ model: 'switch', effort: null, thinking: false })

    form.pick(0, 'plain')
    expect(form.selects()).toHaveLength(1)
    form.submit()
    expect(form.onCheck).toHaveBeenLastCalledWith({ model: 'plain', effort: null, thinking: null })
  })

  it('lets any effort be tried on a model nobody has named the efforts of, and says so', () => {
    const form = openForm(MODELS)
    form.pick(0, 'unsaid')
    const effort = form.selects()[1]
    expect(form.optionsOf(effort)).toEqual(['', ...everyEffort])
    expect(form.container.querySelector(`[id="${effort?.getAttribute('aria-describedby')}"]`)).not.toBeNull()
  })

  it('has nothing to send where the service has no model', () => {
    for (const models of [[], null]) {
      const form = openForm(models)
      expect(form.container.querySelector('form')).toBeNull()
      expect(form.container.querySelector('[role="status"]')).not.toBeNull()
      form.unmount()
    }
  })
})
