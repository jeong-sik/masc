import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeOrder, makeService, makeSettings, makeView } from '../../test-support/model-settings'
import type { ModelOrder, ModelService, ModelUsage } from './model-types'
import { ModelsContext } from './models-view'
import { ServiceCard } from './service-card'
import { heardWords, windowName } from './usage-lines'
import { jobWords } from './words'

afterEach(cleanup)

describe('the card of a service', () => {
  const draw = (service: ModelService, orders: readonly ModelOrder[], mayChange = true) => {
    const stored = makeSettings({ services: [service], orders })
    const { container } = render(html`<${ModelsContext.Provider} value=${makeView(stored, { mayChange, canChange: mayChange })}><${ServiceCard} service=${service} /><//>`)
    return { numbers: container.querySelectorAll('.mdl-account-no').length, notes: container.querySelectorAll('.mdl-note').length }
  }
  const undecided = makeService('codex', [makeAccount('a', null), makeAccount('b', null)], { undecided: true })

  it('numbers the accounts only when somebody has put them in order', () => {
    expect(draw(makeService('codex', [makeAccount('a', 0), makeAccount('b', 1)]), [makeOrder('main', [])])).toEqual({ numbers: 2, notes: 0 })
    expect(draw(undecided, [makeOrder('main', [])])).toEqual({ numbers: 0, notes: 1 })
  })

  it('asks for one before the first order too, which would be refused, but only of somebody who can answer', () => {
    expect(draw(undecided, [])).toEqual({ numbers: 0, notes: 1 })
    expect(draw(undecided, [], false)).toEqual({ numbers: 0, notes: 0 })
  })
})

describe('the allowance of an account', () => {
  const line = (over: Partial<ModelUsage>): ModelUsage => ({
    window: 'FIVE_HOUR', minutes: null, label: null, usedFraction: 0.5, remaining: null, currency: null, resetsAt: null, observedAt: 0, ...over,
  })
  const at = (day: number, hour: number) => new Date(2026, 11, day, hour).getTime() / 1000

  it('tells two limits of the same length apart', () => {
    expect(new Set([line({ label: 'gemini-5h' }), line({ label: '3p-5h' }), line({})].map(windowName)).size).toBe(3)
  })

  it('says when it was heard once that day is over, and of which lines when it is not all of them', () => {
    const today = line({ observedAt: at(23, 0) })
    const yesterday = line({ window: 'SEVEN_DAY', observedAt: at(22, 23) })
    expect(heardWords([today], at(23, 1))).toEqual([])
    const [ofAll] = heardWords([yesterday], at(23, 1))
    const [ofOne] = heardWords([today, yesterday], at(23, 1))
    expect(ofAll).toBeDefined()
    expect(ofOne).toBe(`${ofAll}: ${windowName(yesterday)}`)
  })
})

it('names the job of an Add-on by what follows the last slash, as the server does', () => {
  const [judge, rank] = ['acme/score/judge', 'acme/score/rank'].map(jobWords)
  expect([judge?.name.en, rank?.name.en]).toEqual(['judge', 'rank'])
  expect(judge?.about?.en).toContain('acme/score')
})
