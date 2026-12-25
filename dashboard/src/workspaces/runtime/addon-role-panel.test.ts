import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { defaultPatchbayTransport } from '../lanes/patchbay-relay'
import { makeAccount, makeStep } from '../../test-support/model-settings'
import type { ModelSettings } from '../models/model-types'
import { modelsLine, modelsRead } from '../models/models-read'
import { modulesOf, rackOf } from './addon-rack'
import { AddonRolePatch } from './addon-role-panel'
import { glm, installed, opus, sonnet, Studio } from './addon-role-panel.test-fixture'

beforeEach(() => { authSession.value = makeSignedInSession() })
afterEach(() => {
  cleanup()
  modelsLine.clear()
  resourceCache.clearAll()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

function mount(studio = new Studio(), { expanded = true, granted }: { readonly expanded?: boolean; readonly granted?: readonly string[] } = {}) {
  const calls: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: string, init?: RequestInit) => {
    const url = new URL(input, location.href)
    const operation = url.searchParams.get('operationName') ?? ''
    calls.push(operation || url.pathname)
    if (studio.gate && String(init?.body).includes('"save"')) await studio.gate
    if (init?.signal?.aborted) throw new DOMException('given up', 'AbortError')
    return Response.json(studio.deliver(url.pathname, operation, JSON.parse(String(init?.body ?? '{}'))) ?? {})
  }))
  if (granted) studio.worker = { ...installed, instances: installed.instances.map(instance => ({
    ...instance, package: { ...instance.package, exact_outputs: Object.fromEntries(granted.map(key => [key, {}])) },
  })) }
  const module = modulesOf(rackOf(studio.worker, []))[0]!
  render(html`<${AddonRolePatch} module=${module} epoch=${sessionEpoch.peek()} expanded=${expanded} />`)
  return { studio, calls }
}

const role = async (title: string) => within(await screen.findByRole('region', { name: title }))
const press = async (title: string, name: string | RegExp) => fireEvent.click((await role(title)).getByRole('button', { name }))
const pick = async (title: string, name: string) => fireEvent.click((await role(title)).getByRole('radio', { name }))
const assign = (title = '설계 검수') => press(title, `${title} 지금 모델로 배정`)
const canAssign = async (title = '설계 검수') =>
  (await role(title)).getByRole('button', { name: `${title} 지금 모델로 배정` }).getAttribute('aria-disabled') === 'false'
const says = async (text: string | RegExp, title = '설계 검수') => expect(await (await role(title)).findByText(text)).toBeTruthy()
const editor = async () => within(await screen.findByTestId('models-step-editor'))
/** Chooses a model in the form that is open, and saves it. */
async function choose(model: RegExp) {
  const form = await editor()
  fireEvent.click(form.getByRole('option', { name: model }))
  fireEvent.click(form.getByRole('button', { name: /^저장/ }))
}
const voter = (output: string, model: string) => ({ output, model })
const team = (studio = new Studio()) => {
  studio.give('outline_peer', [sonnet])
  studio.plan = { outline: [voter('outline', opus.model), voter('outline_peer', sonnet.model)] }
  return studio
}
const TWO = '검수자 2명을 정했습니다. 모두 통과시켜야 다음으로 넘어갑니다.'
const HELD = '모델이 바뀌어 검수가 멈춰 있습니다.'
const ASSIGNING = '검수자를 배정하는 중입니다.'
const fold = () => fireEvent.click(screen.getByRole('button', { name: /^모델 배정/ }))
/** Holds back every list that is sent, until it is called. */
function hold(studio: Studio): () => void {
  let open = () => {}
  studio.gate = new Promise((resolve) => { open = resolve })
  return open
}

it('saves the model of a single reviewer as the step of its job, and tells the plugin nothing', async () => {
  const { studio } = mount()
  await says('검수할 때마다 1번 검수자의 지금 모델을 부릅니다.')
  await press('설계 검수', /claude-opus-5-6/)
  expect((await editor()).getByText('다음 검수부터 이 모델을 부릅니다.')).toBeTruthy()
  await choose(/^claude-sonnet-5-6/)
  await waitFor(() => expect(studio.sent).toEqual([[
    { change: 'set_job', job: 'atlas/outline', steps: [{ service: 'claude-code', model: 'claude-sonnet-5-6', effort: 'high', accounts: ['a', 'b'] }] },
  ]]))
  expect((await screen.findByTestId('models-undo')).textContent).toContain('「설계 검수」 1번 검수자를 claude-sonnet-5-6 모델로 정했습니다.')
  expect(studio.wrote).toEqual(['models'])
})

it('saves the model of a second reviewer alone, and has the plugin write both down only when asked to', async () => {
  const { studio } = mount()
  await pick('설계 검수', '2명 모두 통과')
  await says('2번 검수자가 지금 부를 모델이 없습니다.')
  expect(await canAssign()).toBe(false)
  await press('설계 검수', '「설계 검수」 2번 검수자 모델 고르기')
  await choose(/^claude-sonnet-5-6/)
  await says('명단에는 없습니다.')
  expect(studio.sent).toEqual([[
    { change: 'set_job', job: 'atlas/outline_peer', steps: [{ service: 'claude-code', model: 'claude-sonnet-5-6' }], max_output_tokens: 32_768 },
  ]])
  expect(studio.wrote).toEqual(['models'])
  await waitFor(async () => expect(await canAssign()).toBe(true))
  await assign()
  await says(TWO)
  expect(studio.wrote).toEqual(['models', 'panel'])
  expect(studio.plan).toEqual({ outline: [voter('outline', opus.model), voter('outline_peer', sonnet.model)] })
  expect(await canAssign()).toBe(false)
})

it('has the list of a team follow the model that is saved for it, and follow it back', async () => {
  const { studio } = mount(team())
  const before = studio.plan
  await says(TWO)
  await press('설계 검수', /claude-sonnet-5-6/)
  fireEvent.click((await editor()).getByRole('option', { name: /^gemini-4-carbon-high/ }))
  expect((await editor()).getByText('다음 검수부터 이 모델을 부릅니다. 답을 기다리던 검수는 멈춥니다. 멈춘 의뢰를 다시 열면 이 모델이 처음부터 검수합니다.')).toBeTruthy()
  const open = hold(studio)
  await choose(/^gemini-4-carbon-high/)
  await says(ASSIGNING)
  expect(screen.queryByTestId('models-undo')).toBeNull()
  expect(await canAssign()).toBe(false)
  open()
  await says(TWO)
  expect(studio.wrote).toEqual(['models', 'panel'])
  expect(studio.plan).toEqual({ outline: [voter('outline', opus.model), voter('outline_peer', 'gemini-4-carbon-high')] })

  fireEvent.click(await screen.findByRole('button', { name: /^되돌리기/ }))
  await waitFor(() => expect(studio.wrote).toEqual(['models', 'panel', 'models', 'panel']))
  expect(studio.plan).toEqual(before)
  await says(TWO)
})

it('has the list follow when a model is taken back that was saved before the role was pinned', async () => {
  const studio = new Studio()
  studio.supportsPin = true
  mount(studio)
  await press('설계 검수', /claude-opus-5-6/)
  await choose(/^claude-sonnet-5-6/)
  await waitFor(() => expect(studio.wrote).toEqual(['models']))
  await pick('설계 검수', '1명, 모델 고정')
  await waitFor(async () => expect(await canAssign()).toBe(true))
  await assign()
  await says(/^이 모델로 고정했습니다/)
  fireEvent.click(await screen.findByRole('button', { name: /^되돌리기/ }))
  await waitFor(() => expect(studio.wrote).toEqual(['models', 'panel', 'models', 'panel']))
  expect(studio.plan).toEqual({ outline: [{ ...voter('outline', opus.model), pinned: true }] })
  await says(/^이 모델로 고정했습니다/)
})

it('has the list follow where somebody else made a team since the roles were read', async () => {
  const { studio } = mount(new Studio().give('outline_peer', [sonnet]))
  await says('검수할 때마다 1번 검수자의 지금 모델을 부릅니다.')
  studio.plan = { outline: [voter('outline', opus.model), voter('outline_peer', sonnet.model)] }
  await press('설계 검수', /claude-opus-5-6/)
  await choose(/^glm-6/)
  await says(TWO)
  expect(studio.wrote).toEqual(['models', 'panel'])
  expect(studio.plan).toEqual({ outline: [voter('outline', glm.model), voter('outline_peer', sonnet.model)] })
})

it('sends no list to a plugin that was started again after the model was saved', async () => {
  const { studio } = mount(team())
  await says(TWO)
  const before = studio.plan
  await press('설계 검수', /claude-sonnet-5-6/)
  studio.isRestarted = true
  await choose(/^gemini-4-carbon-high/)
  await waitFor(() => expect(screen.getByRole('alert').textContent).toContain('Add-on과 이어지지 않았습니다.'))
  expect(await canAssign()).toBe(false)
  expect(studio.wrote).toEqual(['models'])
  expect(studio.plan).toEqual(before)
})

it.each([
  ['still calls the model before', (settings: ModelSettings) => settings],
  ['calls nobody for a reviewer any more', (settings: ModelSettings) => ({ ...settings, jobs: settings.jobs.filter(({ name }) => name !== 'atlas/outline_peer') })],
])('writes no list down while the server %s', async (_, inUse) => {
  const { studio } = mount(team())
  await says(TWO)
  const before = studio.plan
  studio.inUse = inUse(studio.settings)
  await press('설계 검수', /claude-sonnet-5-6/)
  await choose(/^gemini-4-carbon-high/)
  await screen.findByTestId('models-undo')
  expect(studio.wrote).toEqual(['models'])
  expect(studio.plan).toEqual(before)
  // Once it calls the new model, a person can assign it.
  studio.inUse = undefined
  fold()
  fold()
  await says(HELD)
  await assign()
  await says(TWO)
  expect(studio.wrote).toEqual(['models', 'panel'])
})

it.each([
  ['a client', 'antigravity', 'gemini-4-carbon-high'],
  ['an API service', 'zai', 'glm-6'],
])('goes past what is said of the calls of an account of %s that takes no jobs', async (_, name, model) => {
  const studio = team()
  studio.settings = { ...studio.settings, services: studio.settings.services.map((service) => (service.name === name
    ? { ...service, accounts: [...service.accounts, makeAccount('for-keepers', 1, { takesJobs: false })] } : service)) }
  studio.inOrders = [{ account: 'for-keepers', model, status: 'effort_invalid' }]
  mount(studio)
  await press('설계 검수', /claude-sonnet-5-6/)
  await choose(new RegExp(`^${model}`))
  await waitFor(() => expect(studio.wrote).toEqual(['models', 'panel']))
  expect(studio.sent[0]).toEqual([{ change: 'set_job', job: 'atlas/outline_peer', steps: [{ service: name, model }] }])
})

it('assigns what the server calls when the button is pressed, and not what it called when the list was read', async () => {
  const { studio } = mount(new Studio().give('outline_peer', [sonnet]))
  await pick('설계 검수', '2명 모두 통과')
  await waitFor(async () => expect(await canAssign()).toBe(true))
  studio.give('outline_peer', [glm])
  await assign()
  await waitFor(() => expect(studio.plan).toEqual({ outline: [voter('outline', opus.model), voter('outline_peer', glm.model)] }))
})

it('cuts off nothing that a plugin was asked when it is closed', async () => {
  mount(team())
  await waitFor(() => expect(vi.mocked(fetch).mock.calls.some(([url]) => String(url).includes('/operator'))).toBe(true))
  fold()
  const signals = vi.mocked(fetch).mock.calls.filter(([url]) => String(url).includes('/operator')).map(([, init]) => init?.signal?.aborted ?? false)
  expect(signals).not.toContain(true)
  fold()
  await says(TWO)
})

it('tells the plugin nothing when the line about a save is closed', async () => {
  const { studio, calls } = mount(team())
  await press('설계 검수', /claude-sonnet-5-6/)
  await choose(/^gemini-4-carbon-high/)
  await says(TWO)
  const line = within(await screen.findByTestId('models-undo'))
  studio.give('outline_peer', [glm])
  const before = calls.length
  fireEvent.click(line.getByRole('button', { name: '닫기' }))
  await waitFor(() => expect(screen.queryByTestId('models-undo')).toBeNull())
  expect(calls).toHaveLength(before)
  expect(studio.wrote).toEqual(['models', 'panel'])
})

it('finishes the save and the list when it is closed meanwhile', async () => {
  const { studio } = mount(team())
  await press('설계 검수', /claude-sonnet-5-6/)
  const open = hold(studio)
  await choose(/^gemini-4-carbon-high/)
  fold()
  open()
  await waitFor(() => expect(studio.wrote).toEqual(['models', 'panel']))
  fold()
  await says(TWO)
  expect(studio.plan).toEqual({ outline: [voter('outline', opus.model), voter('outline_peer', 'gemini-4-carbon-high')] })
})

it('says why the plugin did not take a list that followed a save, also when it is opened later, and assigns it when asked to', async () => {
  const { studio } = mount(team())
  await press('설계 검수', /claude-sonnet-5-6/)
  studio.refuses = '지금은 명단을 바꿀 수 없습니다.'
  await choose(/^gemini-4-carbon-high/)
  await says(HELD)
  await says('Add-on이 명단을 받지 않았습니다. 지금은 명단을 바꿀 수 없습니다.')
  fold()
  fold()
  await says('Add-on이 명단을 받지 않았습니다. 지금은 명단을 바꿀 수 없습니다.')
  studio.refuses = undefined
  await waitFor(async () => expect(await canAssign()).toBe(true))
  await assign()
  await says(TWO)
  expect(studio.wrote).toEqual(['models', 'panel', 'panel'])
})

it('keeps saying why the list of one role was not taken after another role was saved', async () => {
  const { studio, calls } = mount(team())
  const why = 'Add-on이 명단을 받지 않았습니다. 지금은 명단을 바꿀 수 없습니다.'
  await press('설계 검수', /claude-sonnet-5-6/)
  studio.refuses = '지금은 명단을 바꿀 수 없습니다.'
  await choose(/^gemini-4-carbon-high/)
  await says(why)
  await press('사실 대조', /glm-6/)
  calls.length = 0
  await choose(/^kimi-4/)
  await (await role('사실 대조')).findByRole('button', { name: /kimi-4/ })
  // The plugin is asked for what it has when the save is followed, and once more after that.
  await waitFor(() => expect(calls.filter((call) => call === '/api/v1/lane-addons/operator').length).toBeGreaterThanOrEqual(4))
  await waitFor(async () => expect(await canAssign()).toBe(true))
  await says(why)
})

it('tells the plugin nothing it could not hold a team to, and says why', async () => {
  const { studio } = mount(team())
  await press('설계 검수', /claude-sonnet-5-6/)
  fireEvent.click((await editor()).getByRole('option', { name: /^claude-opus-5-6/ }))
  expect((await editor()).getByText(/이대로 저장하면 이 역할의 검수가 멈춥니다\. 검수자마다 다른 모델을 고르세요/)).toBeTruthy()
  await choose(/^claude-opus-5-6/)
  await says(HELD)
  await says(/계정이나 추론 강도만 다르면 같은 모델입니다/)
  expect(studio.wrote).toEqual(['models'])
})

it('gives no old reason for a list that was written down though its answer was lost', async () => {
  const { studio } = mount(team())
  await press('설계 검수', /claude-sonnet-5-6/)
  studio.isUnheard = true
  await choose(/^gemini-4-carbon-high/)
  await waitFor(() => expect(studio.wrote).toEqual(['models', 'panel']))
  await says(TWO)
  studio.give('outline_peer', [glm])
  studio.settings = { ...studio.settings, revision: 'elsewhere' }
  await act(() => modelsRead.refresh('manual'))
  await says(HELD)
  expect((await role('설계 검수')).queryByRole('alert')).toBeNull()
})

it('says that a review waits where nobody is left to call for a reviewer', async () => {
  const studio = team()
  studio.settings = { ...studio.settings, services: studio.settings.services.map((service) => ({
    ...service, accounts: service.accounts.map((account) => (account.name === 'a' ? { ...account, enabled: false } : account)),
  })) }
  mount(studio)
  await says(HELD)
  await says('2번 검수자가 지금 부를 모델이 없습니다.')
  expect(await canAssign()).toBe(false)
})

it('leaves a model that was changed elsewhere for a person to assign, or to take back without stopping a review', async () => {
  const { studio } = mount(team().give('outline_peer', [glm]))
  await says(HELD)
  await press('설계 검수', /glm-6/)
  fireEvent.click((await editor()).getByRole('option', { name: /^claude-sonnet-5-6/ }))
  expect((await editor()).getByText('다음 검수부터 이 모델을 부릅니다.')).toBeTruthy()
  fireEvent.click((await editor()).getByRole('button', { name: '취소' }))
  expect((await role('사실 대조')).queryByText(HELD)).toBeNull()
  expect(studio.wrote).toEqual([])
  await assign()
  await says(TWO)
  expect(studio.wrote).toEqual(['panel'])
})

const every = async () => fireEvent.click(await screen.findByRole('button', { name: '모든 역할의 첫 모델을 한 번에 고르기' }))

it('gives every role its first model in one save, also a role that had none', async () => {
  const studio = new Studio()
  studio.settings = { ...studio.settings, jobs: [] }
  mount(studio)
  await every()
  fireEvent.click((await editor()).getByRole('option', { name: /^kimi-4/ }))
  expect((await editor()).getByText('역할 3개의 첫 검수자가 됩니다: 설계 검수, 그림 판독, 사실 대조.')).toBeTruthy()
  await choose(/^kimi-4/)
  await waitFor(() => expect(studio.sent).toEqual([['outline', 'image', 'check'].map((seat) => (
    { change: 'set_job', job: `atlas/${seat}`, steps: [{ service: 'zai', model: 'kimi-4' }] }
  ))]))
  expect(studio.wrote).toEqual(['models'])
})

it('names the roles whose reviews it stops, has their lists follow in one go, and is taken back the same way', async () => {
  const studio = team().give('check_peer', [sonnet])
  studio.plan = { ...studio.plan, check: [voter('check', glm.model), voter('check_peer', sonnet.model)] }
  const before = studio.settings.jobs.map(({ name, steps }) => [name, steps.map(({ model }) => model)])
  mount(studio)
  await says(TWO)
  await every()
  // What reviews in “사실 대조” already.
  fireEvent.click((await editor()).getByRole('option', { name: /^glm-6/ }))
  expect((await editor()).getByText(/\. 설계 검수: 답을 기다리던 검수는 멈춥니다/)).toBeTruthy()
  fireEvent.click((await editor()).getByRole('option', { name: /^kimi-4/ }))
  expect((await editor()).getByText(/\. 설계 검수, 사실 대조: 답을 기다리던 검수는 멈춥니다/)).toBeTruthy()
  await choose(/^kimi-4/)
  await waitFor(() => expect(studio.wrote).toEqual(['models', 'panel']))
  expect(studio.plan).toEqual({
    outline: [voter('outline', 'kimi-4'), voter('outline_peer', sonnet.model)],
    check: [voter('check', 'kimi-4'), voter('check_peer', sonnet.model)],
  })
  expect(studio.sent[0]?.map((change) => 'job' in change && change.job)).toEqual(['atlas/outline', 'atlas/image', 'atlas/check'])
  expect(studio.settings.jobs.find(({ name }) => name === 'atlas/outline_peer')?.steps[0]?.model).toBe(sonnet.model)
  fireEvent.click(await screen.findByRole('button', { name: /^되돌리기/ }))
  await waitFor(() => expect(studio.wrote).toEqual(['models', 'panel', 'models', 'panel']))
  await says(TWO)
  expect(studio.settings.jobs.map(({ name, steps }) => [name, steps.map(({ model }) => model)])).toEqual(expect.arrayContaining(before))
})

it('neither stops the reviews of a team nor writes its list again when only the account, the effort or a request value changes', async () => {
  const { studio } = mount(team())
  await says(TWO)
  await press('설계 검수', /claude-sonnet-5-6/)
  fireEvent.click((await editor()).getByRole('option', { name: /^claude-sonnet-5-6/ }))
  expect((await editor()).getByText('다음 검수부터 이 모델을 부릅니다.')).toBeTruthy()
  studio.give('outline_peer', [{ ...sonnet, ownAccounts: ['b'], effort: 'low', thinking: false, request: [{ key: 'top-k', valueJson: '40' }] }])
  studio.settings = { ...studio.settings, revision: 'elsewhere' }
  await act(() => modelsRead.refresh('manual'))
  await says(/low/)
  await says(TWO)
  expect(studio.wrote).toEqual([])
})

it('says before one model is saved for every role which team could not go on with it', async () => {
  const studio = new Studio().give('outline_peer', [glm])
  studio.plan = { outline: [voter('outline', opus.model), voter('outline_peer', glm.model)] }
  mount(studio)
  await says(TWO)
  await every()
  fireEvent.click((await editor()).getByRole('option', { name: /^glm-6/ }))
  expect((await editor()).getByText(/이대로 저장하면 「설계 검수」 역할의 검수가 멈춥니다\. 검수자마다 다른 모델을 고르세요/)).toBeTruthy()
})

it('gives no role a model that one of them cannot use, and says which', async () => {
  const { studio } = mount()
  await every()
  await choose(/^claude-opus-5-6/)
  expect((await editor()).getByText(/^「그림 판독」 역할은 이미지를 여러 메시지로 나눠 보냅니다/)).toBeTruthy()
  expect(studio.wrote).toEqual([])
})

it.each([
  ['another effort of the same model', { ...opus, service: 'antigravity', model: 'gemini-4-neon-high', effort: null, ownAccounts: ['g'] }, { ...opus, service: 'antigravity', model: 'gemini-4-neon-medium', effort: null, ownAccounts: ['g'] }, /계정이나 추론 강도만 다르면 같은 모델입니다/],
  ['a name that leaves the model open', opus, { ...glm, model: 'auto' }, /어느 모델이 답할지 정하지 않는 이름입니다/],
])('makes no team with %s', async (_, first, second, why) => {
  const { studio } = mount(new Studio().give('outline', [first]).give('outline_peer', [second]))
  await pick('설계 검수', '2명 모두 통과')
  await says(why)
  await assign()
  expect(studio.wrote).toEqual([])
})

it.each([
  ['a model that cannot review', 'model_unsupported', '이 모델은 이 일을 할 수 없습니다.'],
  ['an effort the model does not take', 'effort_invalid', '이 모델이 지원하지 않는 추론 강도입니다. 다른 값을 고르세요.'],
] as const)('says on the step that the server refuses %s, and saves it neither in the list nor for another reviewer', async (_, status, why) => {
  const studio = team().give('outline_peer', [makeStep('antigravity', 'gemini-4-carbon-high', { ownAccounts: ['g'] })])
  studio.judged = { 'gemini-4-carbon-high': status }
  mount(studio)
  await says(why)
  await says(`2번 검수자: ${why}`)
  await assign()
  await press('설계 검수', /claude-opus-5-6/)
  fireEvent.click((await editor()).getByRole('option', { name: /^gemini-4-carbon-high/ }))
  expect((await editor()).getByText(why)).toBeTruthy()
  expect((await editor()).queryByText(/새 의뢰/)).toBeNull()
  await choose(/^gemini-4-carbon-high/)
  expect((await editor()).getByText(why)).toBeTruthy()
  expect(studio.wrote).toEqual([])
})

it('names the model that cannot review while another step of the same reviewer is open', async () => {
  const studio = new Studio().give('outline', [makeStep('antigravity', 'gemini-4-carbon-high', { ownAccounts: ['g'] }), glm])
  studio.judged = { 'gemini-4-carbon-high': 'model_unsupported' }
  mount(studio)
  await press('설계 검수', /gemini-4-carbon-high/)
  fireEvent.click((await editor()).getByRole('button', { name: /^2\s*glm-6/ }))
  expect((await editor()).getByText('gemini-4-carbon-high: 이 모델은 이 일을 할 수 없습니다.')).toBeTruthy()
})

it('makes no team out of a reviewer that falls back on another model', async () => {
  const { studio } = mount(new Studio().give('outline', [opus, glm]).give('outline_peer', [sonnet]))
  await pick('설계 검수', '2명 모두 통과')
  await says(/1번에서 예비로 둔 다른 모델을 빼세요/)
  await assign()
  expect(studio.wrote).toEqual([])
})

it('makes a team smaller with the plugin alone, and leaves the model of the one that goes', async () => {
  const { studio } = mount(team())
  await pick('설계 검수', '1명')
  await assign()
  await says('검수할 때마다 1번 검수자의 지금 모델을 부릅니다.')
  await says('명단에는 없습니다.')
  expect(studio.wrote).toEqual(['panel'])
  expect(studio.plan).toEqual({})
})

it('pins one model and lets go of it', async () => {
  const studio = new Studio()
  studio.supportsPin = true
  mount(studio)
  await pick('설계 검수', '1명, 모델 고정')
  await waitFor(async () => expect(await canAssign()).toBe(true))
  await assign()
  await says(/^이 모델로 고정했습니다/)
  expect(studio.plan).toEqual({ outline: [{ ...voter('outline', opus.model), pinned: true }] })
  await pick('설계 검수', '1명')
  await assign()
  await waitFor(() => expect(studio.plan).toEqual({}))
  expect(studio.wrote).toEqual(['panel', 'panel'])
})

const ANEW = '모든 역할을 이 인원으로 배정'

it('writes every list anew in one press where the plugin cannot read them, with as many as have a model', async () => {
  const studio = team().give('check_peer', [sonnet])
  studio.isUnreadable = true
  mount(studio)
  expect((await screen.findByRole('alert')).textContent).toContain('검수를 시작하지 않습니다.')
  expect((await role('설계 검수')).queryByRole('button', { name: /지금 모델로 배정/ })).toBeNull()
  await pick('사실 대조', '1명')
  studio.refuses = '지금은 명단을 바꿀 수 없습니다.'
  fireEvent.click(screen.getByRole('button', { name: ANEW }))
  expect(await screen.findByText('Add-on이 명단을 받지 않았습니다. 지금은 명단을 바꿀 수 없습니다.')).toBeTruthy()
  studio.refuses = undefined
  await waitFor(() => expect(screen.getByRole('button', { name: ANEW }).getAttribute('aria-disabled')).toBe('false'))
  fireEvent.click(screen.getByRole('button', { name: ANEW }))
  await says(TWO)
  expect(studio.plan).toEqual({ outline: [voter('outline', opus.model), voter('outline_peer', sonnet.model)] })
  expect(screen.queryByRole('button', { name: ANEW })).toBeNull()
  await says('검수할 때마다 1번 검수자의 지금 모델을 부릅니다.', '사실 대조')
})

it('writes no list anew while a reviewer has nobody to call, and lets nobody go without being told', async () => {
  const studio = team().give('outline_peer', [{ ...sonnet, ownAccounts: ['off'] }])
  studio.isUnreadable = true
  mount(studio)
  await says('2번 검수자가 지금 부를 모델이 없습니다.')
  fireEvent.click(screen.getByRole('button', { name: ANEW }))
  expect(studio.wrote).toEqual([])
  await pick('설계 검수', '1명')
  await says('명단에는 없습니다.')
  studio.refuses = '지금은 명단을 바꿀 수 없습니다.'
  fireEvent.click(screen.getByRole('button', { name: ANEW }))
  expect(await screen.findByText('Add-on이 명단을 받지 않았습니다. 지금은 명단을 바꿀 수 없습니다.')).toBeTruthy()
})

it('offers no pin to a plugin that does not know it', async () => {
  mount()
  expect((await role('설계 검수')).queryByRole('radio', { name: '1명, 모델 고정' })).toBeNull()
})

it('says that the plugin did not take the list, and reads what it has', async () => {
  const { studio } = mount(new Studio().give('outline_peer', [sonnet]))
  await pick('설계 검수', '2명 모두 통과')
  studio.approval = 'other'
  await assign()
  await says(/^Add-on이 명단을 받지 않았습니다/)
  expect(studio.plan).toEqual({})
  await waitFor(async () => expect(await canAssign()).toBe(true))
  await assign()
  await says(TWO)
})

it('keeps a client out of a role that sends its pictures over several messages, and a model nobody says takes them', async () => {
  const { studio } = mount()
  await press('그림 판독', /glm-6/)
  await choose(/^claude-opus-5-6/)
  expect((await editor()).getByText(/API 제공자의 모델을 고르세요/)).toBeTruthy()
  await choose(/^unsaid/)
  expect((await editor()).getByText(/unsaid 모델이 이미지를 받는다고 알려져 있지 않습니다/)).toBeTruthy()
  expect(studio.wrote).toEqual([])
})

it('takes a client for pictures that come in one message, and lists no model without pictures', async () => {
  const studio = new Studio()
  studio.singleMessageImages = true
  mount(studio)
  await press('그림 판독', /glm-6/)
  expect((await editor()).queryByRole('option', { name: /^text-judge/ })).toBeNull()
  await choose(/^claude-opus-5-6/)
  await waitFor(() => expect(studio.wrote).toEqual(['models']))
  await press('설계 검수', /claude-opus-5-6/)
  expect((await editor()).getByRole('option', { name: /^text-judge/ })).toBeTruthy()
})

it.each([
  ['fewer seats', ['outline', 'image', 'check']],
  ['a seat missing in between', ['outline', 'outline_third', 'image', 'check']],
])('offers no team with %s allowed, and says where to allow them', async (_, granted) => {
  mount(new Studio(), { granted })
  await says(/Add-on 설치 설정에서 출력을 더 허용하세요/)
  expect((await role('설계 검수')).queryByRole('radio')).toBeNull()
})

it('keeps a team that is larger than allowed until a person makes it smaller', async () => {
  const studio = team()
  mount(studio, { granted: ['outline', 'image', 'check'] })
  await says('검수자 2명 가운데 1명만 이 설치에서 허용됩니다.')
  expect(await canAssign()).toBe(false)
  await pick('설계 검수', '1명')
  await assign()
  await waitFor(() => expect(studio.plan).toEqual({}))
})

it('makes no team with a reviewer that is off, and says where to turn it on', async () => {
  const { studio } = mount(new Studio().give('outline_peer', [sonnet], { enabled: false }))
  await pick('설계 검수', '2명 모두 통과')
  await says(/^2번 검수자는 꺼 두었습니다/)
  expect(screen.getByRole('link', { name: /켜세요/ }).getAttribute('href')).toBe(`#/models?job=${encodeURIComponent('atlas/outline_peer')}`)
  await says('2번 검수자가 지금 부를 모델이 없습니다.')
  await assign()
  expect(studio.wrote).toEqual([])
})

it('offers a model where a role has none, and says when one follows the default order', async () => {
  const studio = new Studio().give('image', [glm], { followsDefault: true })
  studio.settings = { ...studio.settings, jobs: studio.settings.jobs.filter(({ name }) => name !== 'atlas/outline') }
  mount(studio)
  await says('기본 순서를 따릅니다.', '그림 판독')
  await says('아직 모델이 없습니다.')
  await press('설계 검수', '「설계 검수」 1번 검수자 모델 고르기')
  await choose(/^glm-6/)
  await waitFor(() => expect(studio.sent).toEqual([[{ change: 'set_job', job: 'atlas/outline', steps: [{ service: 'zai', model: 'glm-6' }] }]]))
})

it('asks an older plugin for no team', async () => {
  const studio = new Studio()
  studio.legacy = true
  mount(studio)
  const outline = await role('outline')
  expect(outline.queryByRole('radio')).toBeNull()
  expect(outline.queryByRole('status')).toBeNull()
  fireEvent.click(outline.getByRole('button', { name: /claude-opus-5-6/ }))
  await choose(/^claude-sonnet-5-6/)
  expect((await editor()).getByText(/^Add-on이 「outline」에 이미지를 어떻게 보내는지 알려 주지 않습니다/)).toBeTruthy()
  await choose(/^unsaid/)
  expect((await editor()).getByText(/^Add-on이 「outline」에 이미지를 보내는지 알려 주지 않습니다/)).toBeTruthy()
  await choose(/^glm-6/)
  await waitFor(() => expect(studio.wrote).toEqual(['models']))
})

it('reads the roles only once they are open', () => {
  const { calls } = mount(new Studio(), { expanded: false })
  expect(calls).toEqual([])
})

it('reads signal names when only connections are expanded, without reading the model settings', async () => {
  vi.spyOn(defaultPatchbayTransport, 'loadSnapshot').mockResolvedValue(ok({
    groups: [], patches: [], configuredKeeperNames: ['one'], walkVocabulary: { tools: [], memories: [], hostKeepers: ['one'] },
    availableAddons: [{
      installationId: 'atlas', runId: 'desk', enabled: true, outputs: ['draft'], actions: [], outPorts: [], inPorts: [],
      outJacks: [{ jack: 'addon:desk/atlas.out.draft', produced: true }],
    }],
    refusedGroups: [], unresolvedKeepers: [], refusedPatches: [], shutGuestPaths: [], templates: [], refusedTemplates: [], availableTools: [],
    outJacks: [], goalThroughput: { linkedGoalIds: [] }, passageReadError: null, passageUnreadQueues: [],
    passageOldestAt: null, passageUnreadableLines: null,
  }))
  const { calls } = mount(new Studio(), { expanded: false })
  fireEvent.click(screen.getByRole('button', { name: /담당자 연결/ }))
  await screen.findByRole('option', { name: /제작 시작/ })
  expect(calls.filter((call) => call === '/api/v1/lane-addons/operator')).toHaveLength(2)
  expect(calls).not.toContain('modelsScreenQuery')
})

it('checks the order of seats that are not allowed too, before anything can be changed', async () => {
  const studio = team()
  if (Array.isArray(studio.plan.outline)) studio.plan.outline.reverse()
  mount(studio, { granted: ['image', 'check'] })
  expect((await screen.findByRole('alert')).textContent).toContain('설치한 버전과 역할 목록을 확인하세요.')
  expect(screen.queryByRole('region', { name: '그림 판독' })).toBeNull()
})

it.each([
  ['the server does not say which names are one model', { omitsNames: true }],
  ['one is pinned to a name that leaves the model open', { plan: { outline: [{ output: 'outline', model: 'default', pinned: true }] } }],
  ['two of a team are one model', { plan: { outline: [
    voter('outline', 'gemini-4-neon-high'), voter('outline_peer', 'gemini-4-neon-medium'),
  ] } }],
])('shows no roles when %s', async (_, said) => {
  mount(Object.assign(new Studio(), { supportsPin: true, ...said }))
  await screen.findByRole('alert')
  expect(screen.queryByRole('region', { name: '설계 검수' })).toBeNull()
})

it('fetches nothing for a read-only session', () => {
  authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
  const { calls } = mount()
  expect(screen.queryByRole('region', { name: '역할별 모델' })).toBeNull()
  expect(calls).toEqual([])
})
