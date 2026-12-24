import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeOrder, makeService, makeSettings, makeStep, makeView } from '../../test-support/model-settings'
import { Accounts } from './accounts'
import { closeConnect, connectOpening } from './connect/opening'
import type { ModelOrder, ModelService, ModelStep, ModelUsage } from './model-types'
import { ModelsContext } from './models-view'
import { ServiceCard } from './service-card'
import { heardWords, windowName } from './usage-lines'
import { wayInWords } from './way-in'
import { jobWords } from './words'

afterEach(() => {
  cleanup()
  closeConnect()
})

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

  it('leads an account whose program is not on the computer to the window that shows how to install it', () => {
    const account = makeAccount('home', 0, { standing: { state: 'BLOCKED_ACCOUNT', cause: 'PROGRAM_MISSING', until: null } })
    const claude = makeService('claude-code', [account], { label: 'Claude Code' })
    draw(claude, [makeOrder('main', [])])
    fireEvent.click(screen.getByRole('button', { name: 'Claude Code가 이 컴퓨터에 없습니다' }))
    expect(connectOpening.value).toEqual({ service: 'claude-code', account: 'home' })
    expect(wayInWords(claude, account)).not.toContain('로그인')
  })
})

describe('the services', () => {
  const called = makeService('codex', [makeAccount('a', 0, { standing: { state: 'VERIFIED', cause: null, until: null } })])
  const idle = makeService('mistral', [makeAccount('b', 0, { standing: null })])
  const off = makeService('xai', [makeAccount('c', 0, { enabled: false, standing: null })])
  const page = (services: readonly ModelService[], steps: readonly ModelStep[] = []) => {
    const view = makeView(makeSettings({ services, orders: [makeOrder('main', steps)] }))
    return html`<${ModelsContext.Provider} value=${view}><${Accounts} /><//>`
  }
  const names = () => screen.getAllByTestId('models-service').map((card) => card.querySelector('h3')?.textContent)

  it('folds those nothing uses, but not while that is all of them', () => {
    const { unmount } = render(page([idle, called, off]))
    expect(names()).toEqual([called.label])
    fireEvent.click(screen.getByRole('button', { name: '쓰지 않는 서비스 2개 보기' }))
    expect(names()).toEqual([called.label, idle.label, off.label])
    unmount()
    const { rerender } = render(page([idle, off]))
    expect(names()).toEqual([idle.label, off.label])
    // The first order is made: what was there to see is not put away for it.
    rerender(page([called, idle, off]))
    expect(names()).toEqual([called.label, idle.label, off.label])
  })

  it('leaves in sight one that a person has to do something about', () => {
    const undecided = makeService('glm', [makeAccount('d', null, { standing: null }), makeAccount('e', null, { standing: null })], { undecided: true })
    render(page([called, undecided, off], [makeStep('xai', 'grok')]))
    expect(names()).toEqual([called.label, undecided.label, off.label])
  })

  it('keeps in sight what was connected or let go while the page was open', () => {
    const { rerender } = render(page([called, idle]))
    const another = makeService('mistral', [...idle.accounts, makeAccount('new', 1, { standing: null })])
    const letGo = makeService('codex', [makeAccount('a', 0, { standing: null })])
    rerender(page([called, another]))
    expect(names()).toEqual([called.label, another.label])
    rerender(page([letGo, idle]))
    expect(names()).toEqual([letGo.label])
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
