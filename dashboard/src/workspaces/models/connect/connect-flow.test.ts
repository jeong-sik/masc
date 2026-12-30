import { effect } from '@preact/signals-react'
import { act, fireEvent, render } from '@testing-library/react'
import { html } from '../../../lib/html'
import { expect, it, vi } from 'vitest'
import { fakeLineServer } from '../../../test-support/model-line'
import { makeAccount, makeKeeper, makeOrder, makeService, makeSettings, makeStep } from '../../../test-support/model-settings'
import type { ModelSettings, ModelStep } from '../model-types'
import { ModelsContext, type ModelsView } from '../models-view'
import { placesOnlyOf } from '../only-steps'
import { createSaveLine } from '../save-line'
import type { CheckEnd, StepAnswer } from './check-steps'
import type { connectAccount } from './connect-account'
import { createConnectFlow, type FlowServer } from './connect-flow'
import { RowResult } from './row-result'
import type { SignInEnd } from './sign-in'

const KEY = 'sk-made-up-0123456789'
const ROW = 'service/glm'
const FIRST = { model: 'glm-5.4', effort: 'high' }
const BY_KEY = { connecting: { service: 'glm', with: { key: KEY } }, plan: { kind: 'called', orders: ['main'] }, first: null } as const
const BEGIN = { ...BY_KEY, plan: { kind: 'begin', first: FIRST }, first: FIRST } as const
const DONE = {
  kind: 'done',
  value: { kind: 'saved', account: 'glm-2', revision: 'r2', orders: ['main'], jobs: [], seats: [], warnings: [] },
} as const

const glm = (...accounts: string[]): ModelStep =>
  makeStep('glm', 'glm-5.4', { effort: 'high', calls: accounts.map((account) => ({ account, enabled: true, standing: null })) })
const having = (revision: string, accounts: readonly string[], steps: readonly ModelStep[]): ModelSettings =>
  makeSettings({ revision, services: [makeService('glm', accounts.map((name, place) => makeAccount(name, place)))], orders: [makeOrder('main', steps)] })

const EMPTY = makeSettings({ defaultOrder: null, keepers: [makeKeeper('writer', null, { followsDefault: true })] })
const BEFORE = having('r1', ['glm-1'], [glm('glm-1')])
const AFTER = having('r2', ['glm-1', 'glm-2'], [glm('glm-1', 'glm-2')])

const savedKey = (sourceRevision: string) => ({
  sourceRevision, durabilityUnconfirmed: false, lockReleaseUnconfirmed: false,
})

/** A flow on the real save line. `connect` answers in turn, and the last answer again after that. */
function start(first: ModelSettings, connects: readonly (() => ReturnType<typeof connectAccount>)[], over: Partial<FlowServer> = {}) {
  const settings = fakeLineServer(first)
  const line = createSaveLine(settings)
  const waiting = [...connects]
  const server: FlowServer = {
    stored: settings.stored,
    reread: settings.reread,
    save: settings.save,
    line,
    connect: vi.fn(async () => {
      const answer = waiting.length > 1 ? waiting.shift() : waiting[0]
      if (!answer) throw new Error('the test did not say how this is answered')
      return answer()
    }),
    replaceKey: vi.fn(async () => ({ kind: 'done', value: savedKey('r2') }) as const),
    say: vi.fn(async () => null),
    check: vi.fn<FlowServer['check']>(async (steps, { onAnswer }): Promise<CheckEnd> => {
      const account = steps[0]?.firstAccount
      if (!account) throw new Error('test expected one named account')
      onAnswer({ at: 0, answer: { kind: 'answered', account, model: null, seconds: 1.8 } })
      return { kind: 'over' }
    }),
    signIn: vi.fn(async (): Promise<SignInEnd> => ({ kind: 'done', id: 'l1' })),
    ...over,
  }
  const onMissed = vi.fn()
  const onFailed = vi.fn()
  const flow = createConnectFlow(server, { onChanged: () => {}, onFailed, onMissed })
  return { settings, line, server, flow, onMissed, onFailed, row: () => flow.rows.value.get(ROW), sent: () => vi.mocked(server.connect).mock.calls }
}

/** The server connects the account, and its settings are these from then on. */
const connects = (to: () => { now: ModelSettings }, after: ModelSettings) => async () => {
  to().now = after
  const orders = after.orders.filter(order => order.steps.some(
    step => step.calls.some(call => call.account === DONE.value.account),
  )).map(order => order.name)
  return { kind: 'done', value: { ...DONE.value, revision: after.revision, orders } } as const
}

it('keeps a pasted key in the request alone, whatever comes back', async () => {
  const { settings, line, flow, row, sent } = start(BEFORE, [
    async () => ({ kind: 'refused', refusals: [{ code: 'key_refused' }] }),
    async () => ({ kind: 'failed', message: 'no answer' }),
    connects(() => settings, AFTER),
  ])
  const seen: string[] = []
  effect(() => { seen.push(JSON.stringify([[...flow.rows.value], line.now.value, line.told.value, line.unsaved.value])) })

  await flow.connect(ROW, BY_KEY)
  expect(row()?.outcome).toEqual({ kind: 'undone', act: 'connect', why: { kind: 'refused', refusals: [{ code: 'key_refused' }] } })
  await flow.connect(ROW, BY_KEY)
  await flow.connect(ROW, BY_KEY)
  await flow.replaceKey(ROW, 'glm-2', KEY)
  settings.saves(BEFORE)
  await flow.takeBack(ROW, [])

  expect(sent().map(([, connecting]) => connecting)).toEqual([BY_KEY.connecting, BY_KEY.connecting, BY_KEY.connecting])
  expect(row()).toEqual({ phase: { kind: 'idle' }, account: null, outcome: { kind: 'taken_back', warnings: [] }, finishedLogin: null })
  expect(seen.length).toBeGreaterThan(8)
  expect(seen.join()).not.toContain(KEY)
})

it.each(['receipt', 'lost reply'])('confirms the first connection before a model order exists (%s)', async (reply) => {
  const before = makeSettings({ revision: 'r1', running: false, defaultOrder: null, orders: [] })
  const after = {
    ...before, revision: 'r2', services: [makeService('glm', [makeAccount('glm-2', 0)])],
  }
  const receipt = connects(() => settings, after)
  const { settings, flow, row, server, sent } = start(before, [async () => {
    const done = await receipt()
    return reply === 'receipt' ? done : { kind: 'unheard', message: 'network' }
  }])

  const result = await flow.connect(ROW, { ...BY_KEY, plan: { kind: 'left_out' } })
  expect(sent().map(([, , changes]) => changes)).toEqual([[]])
  if (reply === 'lost reply') {
    expect(result).toBe('unconfirmed')
    expect(row()?.outcome).toMatchObject({ kind: 'perhaps', account: 'glm-2' })
    await flow.settle(ROW, true)
    expect(row()?.account?.connected).toMatchObject({ kind: 'confirmed_by_user' })
  } else {
    expect(result).toBe('accepted')
    expect(row()?.account?.connected).toMatchObject({ kind: 'saved' })
  }
  expect(row()?.account?.check).toEqual({ kind: 'nothing', revision: after.revision })
  expect(server.check).not.toHaveBeenCalled()
})

it('asks the new account by the whole step that calls it', async () => {
  const { settings, server, flow, row } = start(BEFORE, [connects(() => settings, AFTER)])
  await flow.connect(ROW, BY_KEY)

  expect(vi.mocked(server.check).mock.calls[0]?.[1].revision).toBe(AFTER.revision)
  expect(vi.mocked(server.check).mock.calls[0]?.[0]).toEqual([
    { firstAccount: 'glm-2', body: { service: 'glm', model: 'glm-5.4', effort: 'high', accounts: ['glm-2'] }, place: { kind: 'order', name: 'main', step: 0 } },
  ])
  expect(row()?.account?.check).toEqual({ kind: 'over', revision: AFTER.revision, heard: { selected: {
    revision: AFTER.revision, serviceName: 'glm', account: 'glm-2', scopeId: null,
  }, model: 'glm-5.4', answer: { kind: 'answered', account: 'glm-2', model: null, seconds: 1.8 } } })
})

const lateAnswers: StepAnswer[] = [
  { kind: 'answered', account: 'glm-1', model: null, seconds: 1 },
  { kind: 'silent', account: 'glm-1', why: 'key_refused', message: 'The old key failed', detail: null },
]

it.each(lateAnswers)('hides a late window retest from an earlier settings revision ($kind)', async answer => {
  let deliver!: () => void
  const check = vi.fn<FlowServer['check']>()
    .mockResolvedValueOnce({ kind: 'not_asked', message: 'Try again' })
    .mockImplementationOnce(async (_steps, { onAnswer }) => {
      await new Promise<void>(resolve => { deliver = resolve })
      onAnswer({ at: 0, answer })
      return { kind: 'over' }
    })
    .mockImplementation(async (_steps, { onAnswer }) => {
      onAnswer({ at: 0, answer: { kind: 'answered', account: 'glm-1', model: null, seconds: 1 } })
      return { kind: 'over' }
    })
  const { settings, flow, row } = start(BEFORE, [], { check })
  await flow.ask(ROW, 'glm-1')

  function Scene() {
    const stored = settings.held.value
    const view: ModelsView = {
      stored, shown: stored, now: 0, mayChange: true, isBehind: false,
      isBlocked: false, fileChanged: new AbortController().signal, canChange: true, isUnheard: false, change: () => false, onNavigate: () => {},
    }
    const state = row()
    return html`<${ModelsContext.Provider} value=${view}>
      ${state?.account && html`<${RowResult}
        flow=${flow} row=${ROW} state=${state} account=${state.account} label="GLM" connectable=${undefined}
      />`}
    <//>`
  }

  const view = render(html`<${Scene} />`)
  const retry = () => view.getByRole('button', { name: /다시 테스트|Test again/ })
  await act(async () => { fireEvent.click(retry()) })
  expect(check.mock.calls[1]?.[1].revision).toBe(BEFORE.revision)

  await act(async () => { settings.held.value = AFTER })
  await act(async () => { deliver() })
  expect(view.container.querySelector('.mdl-verdict')).toBeNull()

  await act(async () => { fireEvent.click(retry()) })
  expect(check.mock.calls[2]?.[1].revision).toBe(AFTER.revision)
  expect(view.container.querySelector('.mdl-verdict')?.getAttribute('data-tone')).toBe('ok')
})

it.each([
  ['old or missing reading', BEFORE],
  ['newer revision', { ...AFTER, revision: 'r3' }],
  ['settings that did not load', { ...AFTER, running: false }],
  ['a refused first account', { ...AFTER, running: false, orders: [], defaultOrder: null, refusal: 'refused' }],
  ['an unread first account', { ...AFTER, running: false, orders: [], defaultOrder: null, changedRevision: 'r3' }],
  ['a name also used on another service', { ...AFTER, services: [...AFTER.services, makeService('other', [makeAccount('glm-2', 0)])] }],
  ['unrelated account', having('r2', ['glm-1', 'another'], [glm('glm-1', 'another')])],
  ['different service', { ...AFTER, services: [makeService('other', [makeAccount('glm-2', 0)])] }],
  ['different callers', having('r2', ['glm-1', 'glm-2'], [glm('glm-1')])],
] as const)('does not spend a model call when the connection read shows %s', async (_reason, read) => {
  const { settings, server, flow, row, sent } = start(BEFORE, [async () => {
    settings.now = read
    return DONE
  }])
  expect(await flow.connect(ROW, BY_KEY)).toBe('unconfirmed')
  expect(sent()).toHaveLength(1)
  expect(server.check).not.toHaveBeenCalled()
  expect(row()).toMatchObject({ account: null, outcome: { kind: 'unheard', act: 'connect' } })
})

it('a reply naming a previously connected account cannot trigger an automatic check', async () => {
  const { settings, server, flow } = start(BEFORE, [async () => {
    settings.now = AFTER
    return { kind: 'done', value: { ...DONE.value, account: 'glm-1' } }
  }])
  expect(await flow.connect(ROW, BY_KEY)).toBe('unconfirmed')
  expect(server.check).not.toHaveBeenCalled()
})

it('asks again only on the settings where the person recognized the candidate', async () => {
  for (const changed of [true, false]) {
    const { settings, server, flow, row } = start(BEFORE, [async () => {
      settings.now = AFTER
      return { kind: 'unheard', message: '' }
    }])
    expect(await flow.connect(ROW, BY_KEY)).toBe('unconfirmed')
    expect(row()?.outcome?.kind).toBe('perhaps')
    if (changed) settings.now = { ...AFTER, revision: 'r3' }
    await flow.settle(ROW, true)
    expect(server.check).toHaveBeenCalledTimes(changed ? 0 : 1)
    if (changed) expect(row()?.outcome).toEqual({ kind: 'unheard', act: 'connect' })
    else expect(row()?.account?.connected).toEqual({ kind: 'confirmed_by_user' })
  }
})

it('matches an unplaced server by label even when its account ID differs', async () => {
  const blank = makeSettings({ running: false, defaultOrder: null })
  const local = makeAccount('own-server', 0, { label: 'Local', billing: 'LOCAL' })
  const saved = { ...blank, revision: 'r2', services: [makeService('own-server', [local], { kind: 'API' })] }
  const { settings, server, flow, row, onFailed } = start(blank, [async () => {
    settings.now = saved
    return { kind: 'done', value: { ...DONE.value, account: local.name, orders: [] } }
  }])
  const result = await flow.connect(ROW, {
    connecting: { label: local.label, with: { address: 'http://localhost:8080/v1', key: null } },
    plan: { kind: 'left_out' }, first: null,
  })
  expect(result).toBe('accepted')
  expect(onFailed).not.toHaveBeenCalled()
  expect(row()?.account).toMatchObject({ name: local.name, put: null, check: { kind: 'nothing', revision: 'r2' } })
  expect(server.check).not.toHaveBeenCalled()
})

it('makes the first order in the save that connects the first account, and not once somebody made one', async () => {
  const moved = { ...BEFORE, revision: 'r7' }
  const { settings, flow, row, sent } = start(EMPTY, [
    async () => {
      settings.now = moved
      return { kind: 'moved_on' }
    },
    connects(() => settings, AFTER),
  ])
  await flow.connect(ROW, BEGIN)

  expect(sent().map(([revision, , changes]) => [revision, changes])).toEqual([
    ['r1', [
      { change: 'set_order', order: 'main', steps: [{ service: 'glm', model: 'glm-5.4', effort: 'high' }], max_context: null },
      { change: 'set_default', order: 'main' },
    ]],
    ['r7', []],
  ])
  expect(row()?.account?.put).toBeNull()
})

it('asks whose a new account is when the answer was lost, and says nothing of it when the server said no', async () => {
  for (const [answer, isAsked] of [[{ kind: 'unheard', message: '' }, true], [{ kind: 'failed', message: 'not allowed' }, false]] as const) {
    const { settings, server, flow, row } = start(BEFORE, [async () => {
      settings.now = AFTER
      return answer
    }])
    // What may be connected already is not to be sent once more.
    expect(await flow.connect(ROW, BY_KEY)).toBe(isAsked ? 'unconfirmed' : 'rejected')

    expect(row()).toMatchObject({ account: null, outcome: isAsked ? { kind: 'perhaps', account: 'glm-2' } : { kind: 'undone', act: 'connect', why: answer } })
    expect(server.check).not.toHaveBeenCalled()
    await flow.settle(ROW, true)
    expect(row()?.account?.name).toBe(isAsked ? 'glm-2' : undefined)
  }
})

it('reports an unconfirmed connection when both the reply and settings read are lost', async () => {
  const { settings, flow, row, sent } = start(BEFORE, [async () => {
    settings.isAway = true
    return { kind: 'unheard', message: 'network' }
  }])
  settings.nextRead = () => Promise.resolve(null)

  expect(await flow.connect(ROW, BY_KEY)).toBe('unconfirmed')
  expect(row()?.outcome).toEqual({ kind: 'unheard', act: 'connect' })
  expect(sent()).toHaveLength(1)
})

it('signs in anew once the login it was to go on from is forgotten, and keeps a question when the person moves on', async () => {
  const busy = { kind: 'failed', message: 'busy' } as const
  const { settings, server, flow, row } = start(BEFORE, [async () => busy, async () => {
    settings.now = AFTER
    return { kind: 'unheard', message: '' }
  }])
  await flow.signIn(ROW, 'glm', BY_KEY)
  flow.forgetLogin(ROW)
  expect(row()).toMatchObject({ outcome: null, finishedLogin: null })
  await flow.signIn(ROW, 'glm', BY_KEY)
  expect(server.signIn).toHaveBeenCalledTimes(2)

  flow.leave()
  flow.forgetLogin(ROW)
  expect(row()?.outcome).toMatchObject({ kind: 'perhaps', account: 'glm-2' })
})

it('goes on from a login that was done when it is tried again, and signs in anew once that was turned down', async () => {
  const gone = { kind: 'refused', refusals: [{ code: 'login_not_finished' }] } as const
  const { settings, server, flow, row, sent, onFailed } = start(BEFORE, [
    async () => ({ kind: 'failed', message: 'busy' }),
    async () => gone,
    connects(() => settings, AFTER),
  ])
  await flow.signIn(ROW, 'glm', BY_KEY)
  expect(onFailed).toHaveBeenCalledTimes(1)
  await flow.signIn(ROW, 'glm', BY_KEY)
  expect(server.signIn).toHaveBeenCalledTimes(1)
  expect(sent().map(([, connecting]) => connecting)).toEqual([{ service: 'glm', with: { login: 'l1' } }, { service: 'glm', with: { login: 'l1' } }])

  await flow.signIn(ROW, 'glm', BY_KEY)
  expect(server.signIn).toHaveBeenCalledTimes(2)
  expect(row()).toMatchObject({ account: { name: 'glm-2' }, finishedLogin: null })
})

it.each([
  ['keeps the result unconfirmed while the settings are what they were', 'r1', { kind: 'unheard', act: 'replace_key' }, 0],
  ['does not verify a key on the strength of an unrelated edit', 'r2', { kind: 'unheard', act: 'replace_key' }, 0],
])('%s', async (_, revision, outcome, asked) => {
  const { settings, server, flow, row } = start(BEFORE, [], { replaceKey: async () => {
    settings.now = { ...BEFORE, revision }
    return { kind: 'unheard', message: '' }
  } })
  await flow.replaceKey(ROW, 'glm-1', KEY)

  expect(row()).toMatchObject({ phase: { kind: 'idle' }, outcome })
  expect(server.check).toHaveBeenCalledTimes(asked)
})

it('sends a key once for each press, on the settings the screen shows', async () => {
  const { settings, server, flow, row } = start(BEFORE, [], {
    replaceKey: vi.fn(async (revision: string) => (revision === 'r1' ? { kind: 'turned_down', message: 'moved on' } as const : { kind: 'done', value: savedKey('r2') } as const)),
  })
  const sentOn = () => vi.mocked(server.replaceKey).mock.calls.map(([revision]) => revision)
  settings.now = AFTER
  expect(await flow.replaceKey(ROW, 'glm-1', KEY)).toBe('rejected')
  expect(sentOn()).toEqual(['r1'])
  expect(row()?.outcome).toMatchObject({ kind: 'undone', act: 'replace_key', why: { kind: 'overtaken' } })

  expect(await flow.replaceKey(ROW, 'glm-1', KEY)).toBe('accepted')
  expect(sentOn()).toEqual(['r1', 'r2'])
  expect(server.check).toHaveBeenCalledTimes(1)
})

it.each([
  { ...savedKey('r2'), durabilityUnconfirmed: true },
  { ...savedKey('r2'), lockReleaseUnconfirmed: true },
  savedKey('r3'),
])('does not verify a different or unconfirmed saved revision %j', async value => {
  const { flow, server, row } = start(AFTER, [], { replaceKey: async () => ({ kind: 'done', value }) })
  expect(await flow.replaceKey(ROW, 'glm-1', KEY)).toBe('unconfirmed')
  expect(row()?.outcome).toMatchObject({ kind: 'key_warning', changed: value.sourceRevision !== AFTER.revision })
  expect(server.check).not.toHaveBeenCalled()
})

it.each([{ ...AFTER, running: false }, { ...AFTER, changedRevision: 'r3' }])(
  'skips a check on settings that are no longer running from the saved file', async current => {
    const stored = vi.fn(async () => current).mockResolvedValueOnce(AFTER)
    const { server, flow } = start(AFTER, [], { stored })
    expect(await flow.replaceKey(ROW, 'glm-1', KEY)).toBe('unconfirmed')
    expect(server.check).not.toHaveBeenCalled()
  },
)

it('checks with the settings that matched the receipt', async () => {
  let replaced = false
  const after = vi.fn(async () => AFTER)
  after.mockResolvedValueOnce(AFTER).mockResolvedValueOnce({ ...AFTER, revision: 'r3' })
  const { flow, server } = start(BEFORE, [], {
    stored: async () => replaced ? after() : BEFORE,
    replaceKey: async () => {
      replaced = true
      return { kind: 'done', value: savedKey('r2') }
    },
  })
  expect(await flow.replaceKey(ROW, 'glm-1', KEY)).toBe('accepted')
  expect(after).toHaveBeenCalledTimes(1)
  expect(server.check).toHaveBeenCalledTimes(1)
})

it('signs in to the login the screen shows', async () => {
  const living = (revision: string, scopeId: string): ModelSettings =>
    makeSettings({ revision, services: [makeService('claude-code', [makeAccount('claude', 0, { scopeId })])] })
  const { settings, server, flow } = start(living('r1', 'first'), [], {
    signIn: vi.fn(async (): Promise<SignInEnd> => ({ kind: 'failed', message: 'it is another one' })),
  })
  settings.now = living('r2', 'second')
  await flow.signInAgain(ROW, 'claude', settings.held.value)
  // The settings were read again after that, so pressing it once more is for what they say now.
  await flow.signInAgain(ROW, 'claude', settings.held.value)
  expect(vi.mocked(server.signIn).mock.calls.map(([who]) => who)).toEqual([
    { account: 'claude', scopeId: 'first', revision: 'r1' }, { account: 'claude', scopeId: 'second', revision: 'r2' },
  ])
})

it('does not ask or connect an account after an unheard login', async () => {
  const { server, flow, row, onFailed } = start(BEFORE, [], { signIn: async () => ({ kind: 'unheard' }) })
  await flow.signInAgain(ROW, 'glm-1', BEFORE)
  expect(row()).toMatchObject({ outcome: { kind: 'unheard', act: 'sign_in_again' }, account: null })
  expect(server.check).not.toHaveBeenCalled()
  await flow.signIn(ROW, 'glm', BY_KEY)
  expect(row()).toMatchObject({ outcome: { kind: 'unheard', act: 'sign_in' }, account: null })
  expect(server.connect).not.toHaveBeenCalled()
  // What is there to be found is looked for again, as the login may be among it.
  expect(onFailed).toHaveBeenCalledTimes(2)
})

it('calls only the selected account once after a confirmed login and fresh settings', async () => {
  const { server, flow, row } = start(BEFORE, [])
  await flow.signInAgain(ROW, 'glm-1', BEFORE)
  expect(server.check).toHaveBeenCalledTimes(1)
  expect(row()?.account?.check).toMatchObject({
    kind: 'over', heard: { answer: { kind: 'answered', account: 'glm-1' }, selected: { revision: BEFORE.revision } },
  })
})

it('cannot sign in from a stale, incomplete or missing row, or after closing during selection', async () => {
  for (const current of [null, EMPTY, AFTER, { ...BEFORE, running: false }, { ...BEFORE, changedRevision: 'r4' }]) {
    const { server, flow } = start(BEFORE, [], { stored: async () => current })
    await flow.signInAgain(ROW, 'glm-1', BEFORE)
    expect(server.signIn).not.toHaveBeenCalled()
    expect(server.check).not.toHaveBeenCalled()
  }
  const { server, flow } = start(BEFORE, [])
  const running = flow.signInAgain(ROW, 'glm-1', BEFORE)
  flow.close()
  await running
  expect(server.signIn).not.toHaveBeenCalled()
})

it('does not spend an allowance when a completed login cannot be matched to the current account', async () => {
  const different = makeSettings({
    revision: BEFORE.revision, services: [makeService('glm', [makeAccount('glm-1', 0, { scopeId: 'new' })])],
  })
  for (const current of [null, AFTER, different, { ...BEFORE, refusal: 'unavailable' }]) {
    const { server, flow, row } = start(BEFORE, [], { reread: async () => current })
    await flow.signInAgain(ROW, 'glm-1', BEFORE)
    expect(server.signIn).toHaveBeenCalledTimes(1)
    expect(server.check).not.toHaveBeenCalled()
    expect(row()?.account?.check.kind).toBe('unasked')
  }
})

it('does not substitute another account or accept a partial stream as proof', async () => {
  for (const interrupted of [true, false]) {
    const { flow, row } = start(BEFORE, [], {
      check: async (_steps, { onAnswer }) => {
        onAnswer({ at: 0, answer: { kind: 'answered', account: interrupted ? 'glm-1' : 'other', seconds: 1.8, model: null } })
        return interrupted ? { kind: 'cut_off' } : { kind: 'over' }
      },
    })
    await flow.signInAgain(ROW, 'glm-1', BEFORE)
    expect(row()?.account?.check.kind).toBe('cut')
  }
})

it('connects nothing by a login that was stopped, even if that ends well later', async () => {
  const ends: ((end: SignInEnd) => void)[] = []
  const { settings, flow, row, sent } = start(BEFORE, [connects(() => settings, AFTER)], {
    signIn: () => new Promise<SignInEnd>((resolve) => { ends.push(resolve) }),
  })
  const first = flow.signIn(ROW, 'glm', BY_KEY)
  flow.stopSignIn(ROW)
  expect(row()?.phase.kind).toBe('idle')
  const second = flow.signIn(ROW, 'glm', BY_KEY)
  ends[0]?.({ kind: 'done', id: 'late' })
  await first
  expect(row()?.phase.kind).toBe('signing_in')
  ends[1]?.({ kind: 'done', id: 'l2' })
  await second

  expect(sent().map(([, connecting]) => connecting)).toEqual([{ service: 'glm', with: { login: 'l2' } }])
})

it('writes nothing for a window that was closed, asks nothing of the account, and tells the screen what came to nothing', async () => {
  const refused = { kind: 'refused', refusals: [{ code: 'key_refused' }] } as const
  for (const [answer, tells] of [[DONE, []], [refused, [[ROW, { kind: 'undone', act: 'connect', why: refused }]]]] as const) {
    let land = () => {}
    const { server, flow, onMissed, sent } = start(BEFORE, [() => new Promise((resolve) => { land = () => resolve(answer) })])
    const connecting = flow.connect(ROW, BY_KEY)
    await vi.waitFor(() => { expect(sent()).toHaveLength(1) })
    flow.close()
    const before = flow.rows.value
    land()
    await connecting

    expect(flow.rows.value).toBe(before)
    expect(server.check).not.toHaveBeenCalled()
    expect(onMissed.mock.calls).toEqual(tells)
  }
})

it('takes the step out with the account only when it was put in here', async () => {
  const codex = makeStep('codex', 'sol', { calls: [{ account: 'codex-1', enabled: true, standing: null }] })
  const alone = having('r2', ['glm-2'], [codex])
  const { settings, flow } = start(having('r1', [], [codex]), [connects(() => settings, alone)])
  const leftOut = { ...BY_KEY, plan: { kind: 'left_out' } } as const

  await flow.connect(ROW, leftOut)
  settings.saves(having('r3', [], [codex]))
  await flow.takeBack(ROW, [])
  await flow.connect(ROW, leftOut)
  settings.saves(having('r4', ['glm-2'], [codex, glm('glm-2')]))
  await flow.place(ROW, { kind: 'join', order: 'main', first: FIRST })
  settings.saves(having('r5', [], [codex]))
  await flow.takeBack(ROW, placesOnlyOf(settings.now, 'glm-2'))

  expect(settings.sent.map(({ changes }) => changes)).toEqual([
    [{ change: 'disconnect_account', account: 'glm-2', with_steps: [] }],
    [{ change: 'set_order', order: 'main', steps: [{ service: 'codex', model: 'sol' }, { service: 'glm', model: 'glm-5.4', effort: 'high' }], max_context: null }],
    [{ change: 'disconnect_account', account: 'glm-2', with_steps: [{ order: 'main', step: 1 }] }],
  ])
})

it.each(['connect', 'place'] as const)('takes the step out that %s put in, where an account that was idle would go on being called by it', async (way) => {
  const codex = makeStep('codex', 'sol', { calls: [{ account: 'codex-1', enabled: true, standing: null }] })
  const joined = having('r3', ['glm-1', 'glm-2'], [codex, glm('glm-1', 'glm-2')])
  const join = { kind: 'join', order: 'main', first: FIRST } as const
  const { settings, flow } = start(having('r1', ['glm-1'], [codex]), [connects(() => settings, way === 'connect' ? joined : having('r2', ['glm-1', 'glm-2'], [codex]))])

  await flow.connect(ROW, { ...BY_KEY, plan: way === 'connect' ? join : { kind: 'left_out' } })
  if (way === 'place') {
    settings.saves(joined)
    await flow.place(ROW, join)
  }
  settings.saves(having('r4', ['glm-1'], [codex]))
  await flow.takeBack(ROW, [])

  expect(settings.sent.at(-1)?.changes).toEqual([
    { change: 'set_order', order: 'main', steps: [{ service: 'codex', model: 'sol' }], max_context: null },
    { change: 'disconnect_account', account: 'glm-2', with_steps: [] },
  ])
})

it('shows what the server says goes, by where it stands on the screen, and takes just that once it is agreed to', async () => {
  const codex = makeStep('codex', 'sol', { calls: [{ account: 'codex-1', enabled: true, standing: null }] })
  const other = makeStep('glm', 'glm-air', { ownAccounts: ['glm-2'] })
  const both = ['glm-1', 'glm-2']
  const { settings, flow, row } = start(having('r1', ['glm-1'], [codex]), [connects(() => settings, having('r2', both, [codex, glm(...both)]))])
  await flow.connect(ROW, { ...BY_KEY, plan: { kind: 'join', order: 'main', first: FIRST } })
  // Another account answers the step that was put in, so that one goes first, and what somebody added after it moves up.
  settings.held.value = settings.now = having('r3', both, [codex, glm(...both), other])
  settings.next(() => ({ kind: 'refused', refusals: [{ code: 'nobody_answers', place: { kind: 'order', name: 'main', step: 1 } }] }))
  await flow.takeBack(ROW, [])

  const outcome = row()?.outcome
  const lost = outcome?.kind === 'undone' ? outcome.lost : undefined
  expect(lost).toEqual({ on: 'r3', places: [{ in: { kind: 'order', name: 'main', step: 2 }, step: other }] })
  settings.saves(having('r4', ['glm-1'], [codex]))
  await flow.takeBack(ROW, lost?.places ?? [])
  expect(settings.sent.at(-1)?.changes).toEqual([
    { change: 'set_order', order: 'main', steps: [{ service: 'codex', model: 'sol' }, { service: 'glm', model: 'glm-air', accounts: ['glm-2'] }], max_context: null },
    { change: 'disconnect_account', account: 'glm-2', with_steps: [{ order: 'main', step: 1 }] },
  ])
})
