// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import type { MultiAccountIntegration, PersonModel } from '../runtime/types'
import { everyEffort } from './account-check'
import { AccountCheckForm } from './account-check-form'
import { checkOffer, type CheckOffer } from './account-check-offer'

const MODELS: readonly PersonModel[] = [
  { model: 'levels', efforts: ['low', 'high'], thinkingSwitch: false },
  { model: 'switch', efforts: [], thinkingSwitch: true },
  { model: 'plain', efforts: [], thinkingSwitch: false },
  { model: 'unsaid', efforts: null, thinkingSwitch: false },
]

const SERVICE = { integration_id: 'river', display_name: 'River API', connect: ['key'] }
const service = (models: readonly PersonModel[]): MultiAccountIntegration => ({ ...SERVICE, models, calls: 'allowed' })
const offering = (models: readonly PersonModel[]) => checkOffer(SERVICE.integration_id, [service(models)])

afterEach(cleanup)

function openForm(offer: CheckOffer) {
  const onCheck = vi.fn()
  const view = render(html`<${AccountCheckForm} offer=${offer} onCheck=${onCheck} onClose=${() => undefined} />`)
  const selects = () => [...view.container.querySelectorAll('select')]
  const optionsOf = (select: HTMLSelectElement | undefined) => [...select?.options ?? []].map((option) => option.value)
  const pick = (index: number, value: string) => fireEvent.change(selects()[index]!, { target: { value } })
  const submit = () => fireEvent.submit(view.container.querySelector('form')!)
  return { ...view, onCheck, selects, optionsOf, pick, submit }
}

describe('AccountCheckForm', () => {
  it('offers only what the chosen model takes, and sends null for what nobody chose', () => {
    const form = openForm(offering(MODELS))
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
    const form = openForm(offering(MODELS))
    form.pick(0, 'unsaid')
    const effort = form.selects()[1]
    expect(form.optionsOf(effort)).toEqual(['', ...everyEffort])
    expect(form.container.querySelector(`[id="${effort?.getAttribute('aria-describedby')}"]`)).not.toBeNull()
  })

  it('has nothing to send where there is no model, and tells the three reasons apart', () => {
    const offers = {
      unread: checkOffer(SERVICE.integration_id, null),
      service_gone: checkOffer('taken-out', [service(MODELS)]),
      no_model: offering([]),
    }
    const said = Object.entries(offers).map(([why, offer]) => {
      expect(offer).toEqual({ kind: 'none', why })
      const form = openForm(offer)
      expect(form.container.querySelector('form')).toBeNull()
      const words = form.container.querySelector('[role="status"]')?.textContent
      form.unmount()
      return words
    })
    expect(new Set(said).size).toBe(said.length)
  })
})
