import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { defaultPatchbayTransport } from '../lanes/patchbay-relay'
import { makeSignedInSession } from '../../test-support/auth-session'
import { modulesOf, rackOf } from './addon-rack'
import { AddonRolePatch } from './addon-role-panel'
import { installed, roles, Studio } from './addon-role-panel.test-fixture'
import { loadOutputLabels, roleTarget } from './addon-role-store'
import { readRoles } from './addon-role-toml'
import { RUNTIME_RESOLVED_KEY, type RuntimeResolvedPayload } from './types'

beforeEach(() => {
  resourceCache.clearAll()
  authSession.value = makeSignedInSession()
})
afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

function mount(studio = new Studio(), expanded = true, granted?: string[]) {
  const calls: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: string, init?: RequestInit) => {
    const url = new URL(input, location.href)
    const operation = url.searchParams.get('operationName') ?? ''
    calls.push(operation || url.pathname)
    return Response.json(studio.deliver(url.pathname, operation, JSON.parse(String(init?.body ?? '{}'))))
  }))
  if (granted) studio.worker = { ...installed, instances: installed.instances.map(instance => ({
    ...instance, package: { ...instance.package, exact_outputs: Object.fromEntries(granted.map(key => [key, {}])) },
  })) }
  const module = modulesOf(rackOf(studio.worker, []))[0]!
  render(html`<${AddonRolePatch} module=${module} epoch=${sessionEpoch.peek()} expanded=${expanded} />`)
  return { studio, calls }
}

async function select(title: string, pattern: RegExp) {
  const select = await screen.findByRole('combobox', { name: title })
  const option = within(select).getByRole('option', { name: pattern }) as HTMLOptionElement
  expect(option.disabled).toBe(false)
  fireEvent.change(select, { target: { value: option.value } })
}

async function team() {
  const role = await screen.findByRole('group', { name: '설계 검수 판정 방식' })
  fireEvent.click(within(role).getByRole('button', { name: '3개 합의' }))
  await select('설계 검수 2 모델', /gemini-4-neon high/)
  await select('설계 검수 3 모델', /gemini-4-carbon high/)
}
const verify = () => fireEvent.click(screen.getByRole('button', { name: '변경 내용 확인' }))
const save = async () => fireEvent.click(await screen.findByRole('button', { name: '배정 저장' }))

const orderClient = 'licensed.claude-opus-5-6-high'
const steps = 'steps = [{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }]'
function withOrder(limit: number | null = 3) {
  const studio = new Studio()
  studio.source += `[providers.licensed]
protocol = "claude-code"
command = "claude"
${limit === null ? '' : 'max-concurrent = ' + limit}
[runtime.orders.expert]
${steps}
`
  studio.catalog = [...studio.catalog, {
    ...studio.catalog[0]!, id: orderClient, provider_id: 'licensed', provider: 'Licensed',
    declared_reasoning_effort: 'high', exact_slot_kind: 'cli', credential_state: 'client_managed',
  }]
  return studio
}

it('assigns a CLI produced by an order using its provider limit, with no new model table', async () => {
  const studio = withOrder()
  const before = studio.source
  mount(studio)
  await select('설계 검수 모델', /claude-opus-5-6 high · CLI/)
  verify()
  const confirmation = await screen.findByRole('region', { name: '배정 변경 확인' })
  expect(confirmation.textContent).not.toContain('동시 실행 한도')
  expect(studio.wrote).toEqual([])
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.source).toBe(before.replace('["a.opus","b.opus"]', JSON.stringify([orderClient])))
  expect(studio.wrote).toEqual(['runtime'])
})

it('does not insert a conflicting limit into a declared client when the provider already limits it', async () => {
  const studio = new Studio()
  studio.source = studio.source.replace('[agy.configured]\nmax-concurrent = 1\n', '')
    .replace('[providers.agy]', '[providers.agy]\nmax-concurrent = 2')
  const before = studio.source
  mount(studio)
  await select('설계 검수 모델', /gemini-4-neon high/)
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.source).toBe(before.replace('["a.opus","b.opus"]', '["agy.neon"]'))
})

it('shows which account needs a limit before offering a binding with no declared capacity', async () => {
  const studio = new Studio()
  studio.source = studio.source.replace('[agy.configured]\nmax-concurrent = 1\n', '')
  const before = studio.source
  mount(studio)
  const options = await screen.findByRole('combobox', { name: '설계 검수 모델' })
  expect(within(options).queryAllByRole('option', { name: /gemini-4-neon|gemini-4-carbon/ })).toHaveLength(0)
  expect(screen.getByText('연결 AGY')).toBeTruthy()
  expect(studio.source).toBe(before)
  expect(studio.wrote).toEqual([])
})

it('explains why an order-only CLI cannot take a job until its account declares a limit', async () => {
  const { studio } = mount(withOrder(null))
  const select = await screen.findByRole('combobox', { name: '설계 검수 모델' })
  expect(within(select).queryByRole('option', { name: /claude-opus-5-6 high · CLI/ })).toBeNull()
  expect(screen.getByText('Licensed')).toBeTruthy()
  expect(studio.wrote).toEqual([])
})

it.each(['steps', 'default'] as const)('shows the admitted %s route read-only and still edits another role', async source => {
  const studio = withOrder()
  studio.supportsPin = true
  studio.source = studio.source.replace('slots = ["a.opus","b.opus"]', source === 'steps' ? steps : '')
  if (source === 'default') studio.source = studio.source.replace('default = "other"', 'default = "expert"')
  studio.orderRuntimeIds.outline = [orderClient]
  const before = studio.source
  mount(studio)
  const role = await screen.findByRole('region', { name: '설계 검수' })
  expect(within(role).getByText('claude-opus-5-6 high · CLI')).toBeTruthy()
  expect(within(role).getByText(orderClient)).toBeTruthy()
  expect(within(role).queryByRole('combobox')).toBeNull()
  expect(within(role).queryByRole('button')).toBeNull()
  expect(screen.queryByLabelText('모든 역할의 첫 모델')).toBeNull()
  await select('그림 판독 모델', /claude-sonnet-5-6/)
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.source).toBe(before.replace('["c.opus"]', '["d.sonnet"]'))
  expect(studio.wrote).toEqual(['runtime'])
})

it('keeps an order-managed supplemental seat out of team shortcuts and manual changes', async () => {
  const studio = withOrder()
  studio.source += '[runtime.addon_exact_lanes.atlas.outline_peer]\n' + steps + '\n'
  studio.orderRuntimeIds.outline_peer = [orderClient]
  mount(studio)
  const group = within(await screen.findByRole('group', { name: '설계 검수 판정 방식' }))
  expect(group.getByRole('button', { name: '2개 합의' })).toHaveProperty('disabled', true)
  expect(group.getByRole('button', { name: '3개 합의' })).toHaveProperty('disabled', true)
  expect(screen.queryByRole('group', { name: '설계 검수 교차 검수 추가' })).toBeNull()
  expect(screen.getByLabelText('설계 검수 모델')).toHaveProperty('disabled', false)
  expect(studio.wrote).toEqual([])
})

it('can bind and release one explicit model across its fallback slots without creating extra votes', async () => {
  const { studio } = mount(Object.assign(new Studio(), { supportsPin: true }))
  const button = () => screen.findByRole('button', { name: '설계 검수 단독 모델 고정' })
  expect((await button()).getAttribute('aria-pressed')).toBe('false')
  fireEvent.click(await button())
  verify()
  await screen.findByRole('button', { name: '배정 저장' })
  expect(studio.wrote).toEqual([])
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['panel'])
  expect(studio.plan).toEqual({ outline: [
    { output: 'outline', model: 'claude-opus-5-6', slots: ['a.opus', 'b.opus'], pinned: true },
  ] })
  expect((await button()).getAttribute('aria-pressed')).toBe('true')
  fireEvent.click(await button())
  verify()
  const release = await screen.findByRole('region', { name: '배정 변경 확인' })
  expect(release.textContent).toMatch(/새 의뢰부터 단독 모델 고정을 해제/)
  expect(release.textContent).toMatch(/기존 의뢰.*고정.*모델과 연결 순서를 유지/)
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.plan).toEqual({})
  expect(studio.wrote).toEqual(['panel', 'panel'])
})

it.each(['[]', '["missing.primary"]'])('keeps a requested pin visible while replacing an unusable primary %s', async slots => {
  const studio = Object.assign(new Studio(), { supportsPin: true })
  studio.source = studio.source.replace('["a.opus","b.opus"]', slots)
  mount(studio)
  const pin = await screen.findByRole('button', { name: '설계 검수 단독 모델 고정' })
  fireEvent.click(pin)
  expect(pin.getAttribute('aria-pressed')).toBe('true')
  expect(screen.getByRole('button', { name: '변경 내용 확인' })).toHaveProperty('disabled', true)
  await select('설계 검수 모델', /claude-sonnet-5-6/)
  expect(pin.getAttribute('aria-pressed')).toBe('true')
  verify()
  const confirm = await screen.findByRole('region', { name: '배정 변경 확인' })
  expect(confirm.textContent).toMatch(/고정하지 않은 단독 검수.*다음 판정부터/)
  expect(confirm.textContent).toMatch(/기존 의뢰.*고정.*팀.*모델과 연결 순서를 유지.*검수를 보류/)
  expect(studio.wrote).toEqual([])
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.plan.outline).toEqual([{ output: 'outline', model: 'claude-sonnet-5-6', slots: ['d.sonnet'], pinned: true }])
  expect(studio.wrote).toEqual(['runtime', 'panel'])
})

it('withdraws permission to adopt a drifted route when a pin is released and restored', async () => {
  const studio = Object.assign(new Studio(), { supportsPin: true })
  studio.plan = { outline: [{ output: 'outline', model: 'claude-opus-5-6', slots: ['a.opus', 'b.opus'], pinned: true }] }
  studio.source = studio.source.replace('["a.opus","b.opus"]', '["d.sonnet"]')
  mount(studio)
  const pin = await screen.findByRole('button', { name: '설계 검수 단독 모델 고정' })
  const approve = { name: '설계 검수 현재 연결로 다시 고정' }
  fireEvent.click(screen.getByRole('button', approve))
  expect(screen.getByRole('button', approve).getAttribute('aria-pressed')).toBe('true')
  fireEvent.click(pin)
  expect(screen.queryByRole('button', approve)).toBeNull()
  fireEvent.click(pin)
  expect(screen.getByRole('button', approve).getAttribute('aria-pressed')).toBe('false')
  expect(screen.queryByRole('button', { name: '변경 내용 확인' })).toBeNull()
  await select('그림 판독 모델', /claude-sonnet-5-6/)
  verify()
  const confirm = within(await screen.findByRole('region', { name: '배정 변경 확인' }))
  expect(confirm.queryByText(/설계 검수/)).toBeNull()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['runtime'])
  expect(studio.plan.outline).toMatchObject([{ model: 'claude-opus-5-6', pinned: true }])
})

it('does not silently drop a member when a pinned role expands to a team', async () => {
  const studio = Object.assign(new Studio(), { supportsPin: true })
  studio.plan = { outline: [{ output: 'outline', model: 'claude-opus-5-6', slots: ['a.opus', 'b.opus'], pinned: true }] }
  mount(studio)
  await team()
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.plan.outline).toHaveLength(3)
  expect(studio.plan.outline).not.toContainEqual(expect.objectContaining({ pinned: true }))
})

it('saves a real three-model vote only after a preview, routing receipt and matching readbacks', async () => {
  const studio = new Studio()
  studio.source = studio.source.replace('[agy.configured]\nmax-concurrent = 1\n', '')
    .replace('[agy.medium]\n', '[agy.medium]\nmax-concurrent = 2\n')
  mount(studio)
  await team()
  expect(screen.queryByRole('button', { name: /단독 모델 고정/ })).toBeNull()
  expect(studio.wrote).toEqual([])
  verify()
  await screen.findByText(/CLI도 검수 자료/)
  expect(studio.wrote).toEqual([])
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['runtime', 'panel'])
  expect(studio.plan).toEqual({ outline: [
    { output: 'outline', model: 'claude-opus-5-6', slots: ['a.opus', 'b.opus'] },
    { output: 'outline_peer', model: 'gemini-4-neon-high', slots: ['agy.neon'] },
    { output: 'outline_third', model: 'gemini-4-carbon-high', slots: ['agy.carbon'] },
  ] })
  expect(studio.source).toContain('author = "author-lane"')
  expect(studio.source).toContain('[agy.neon]\nmax-concurrent = 2')
  expect(studio.source).toContain('[agy.carbon]\nmax-concurrent = 2')
  expect(studio.source).toContain('[agy.medium]\nmax-concurrent = 2\n[runtime.assignments]')
  expect(readRoles(studio.source, 'atlas', roles[0]!.seats).get('outline_third')?.budget).toBe(32768)
  const role = screen.getByRole('group', { name: '설계 검수 판정 방식' })
  fireEvent.click(within(role).getByRole('button', { name: '한 모델' }))
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['runtime', 'panel', 'panel'])
  expect(studio.plan).toEqual({})
})

it('keeps image roles with unknown message shape on HTTP and counts only one vote per base model', async () => {
  mount()
  await team()
  const text = within(screen.getByLabelText('설계 검수 3 모델'))
  expect(text.getByRole('option', { name: /claude-opus-5-6 high/ })).toHaveProperty('disabled', true)
  expect(text.getByRole('option', { name: /gemini-4-neon medium/ })).toHaveProperty('disabled', true)
  expect(text.queryByRole('option', { name: /gemini-4-other/ })).toBeNull()
  const image = within(screen.getByLabelText('그림 판독 모델'))
  expect(image.queryByRole('option', { name: /AGY|text-judge|no-deadline|no-access|small/ })).toBeNull()
  expect(image.getByRole('option', { name: /claude-sonnet-5-6 high/ })).toBeTruthy()
})

it('saves CLI picture routes only after confirming a single-message team and reading it back', async () => {
  const studio = new Studio()
  studio.singleMessageImages = true
  studio.source += '[client.opus]\nmax-concurrent = 1\n'
  studio.catalog = [...studio.catalog, { ...studio.catalog[0]!, id: 'client.opus', provider_id: 'client',
    binding_table_key: 'opus', exact_slot_kind: 'cli', credential_state: 'client_managed', exact_body_deadline_missing: true }]
  mount(studio)
  await select('모든 역할의 첫 모델', /claude-opus-5-6 max · CLI/)
  const image = within(screen.getByRole('group', { name: '그림 판독 교차 검수 추가' }))
  fireEvent.click(image.getByRole('button', { name: '＋ 둘 다' }))
  const third = within(screen.getByLabelText('그림 판독 3 모델'))
  expect(third.getByRole('option', { name: /gemini-4-neon medium/ })).toHaveProperty('disabled', true)
  expect(third.getByRole('option', { name: /claude-opus-5-6 max · API/ })).toHaveProperty('disabled', true)
  verify()
  await screen.findByRole('region', { name: '배정 변경 확인' })
  expect(studio.wrote).toEqual([])
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['runtime', 'panel'])
  expect(studio.plan).toEqual({ image: [
    { output: 'image', model: 'claude-opus-5-6', slots: ['client.opus'] },
    { output: 'image_peer', model: 'gemini-4-neon-high', slots: ['agy.neon'] },
    { output: 'image_third', model: 'gemini-4-carbon-high', slots: ['agy.carbon'] },
  ] })
  expect(readRoles(studio.source, 'atlas', ['check']).get('check')?.slots).toEqual(['client.opus'])
})

it('filters unsupported CLI seats from the picture picker, shared choice and AGY shortcuts', async () => {
  const studio = new Studio()
  studio.singleMessageImages = true
  studio.catalog = studio.catalog.map(rt => rt.id === 'agy.neon' ? { ...rt, supports_image_input: false }
    : rt.id === 'agy.medium' ? { ...rt, credential_state: 'missing' } : rt)
  mount(studio)
  for (const label of ['그림 판독 모델', '사실 대조 모델', '모든 역할의 첫 모델']) {
    const choices = within(await screen.findByLabelText(label))
    expect(choices.queryByRole('option', { name: /gemini-4-neon|text-judge|no-deadline|no-access|small/ })).toBeNull()
    expect(choices.getByRole('option', { name: /gemini-4-carbon high/ })).toBeTruthy()
  }
  const quick = within(screen.getByRole('group', { name: '그림 판독 교차 검수 추가' }))
  expect(quick.queryByRole('button', { name: /둘 다|gemini-4-neon/ })).toBeNull()
  expect(quick.getByRole('button', { name: /gemini-4-carbon/ })).toBeTruthy()
  expect(within(screen.getByLabelText('설계 검수 모델')).getByRole('option', { name: /gemini-4-neon high/ })).toBeTruthy()
  expect(studio.wrote).toEqual([])
})

it.each(['message shape', 'image support'] as const)('rechecks CLI %s before writing a picture route', async change => {
  const studio = new Studio()
  studio.singleMessageImages = true
  mount(studio)
  await select('사실 대조 모델', /gemini-4-neon high/)
  verify()
  await screen.findByRole('button', { name: '배정 저장' })
  if (change === 'message shape') studio.singleMessageImages = false
  else studio.catalog = studio.catalog.map(rt => rt.id === 'agy.neon' ? { ...rt, supports_image_input: false } : rt)
  await save()
  await screen.findByRole('alert')
  expect(studio.wrote).toEqual([])
})

it('keeps manual outputs with no role information on picture-capable HTTP', async () => {
  mount(Object.assign(new Studio(), { legacy: true }))
  const choices = within(await screen.findByLabelText('image 모델'))
  expect(choices.queryByRole('option', { name: /CLI|text-judge/ })).toBeNull()
  expect(choices.getByRole('option', { name: /claude-sonnet-5-6/ })).toBeTruthy()
})

it('offers only reachable team sizes and counts alternate accounts and strengths once', async () => {
  mount()
  const images = within(await screen.findByRole('group', { name: '그림 판독 판정 방식' }))
  expect(images.getByRole('button', { name: '2개 합의' })).toHaveProperty('disabled', false)
  expect(images.getByRole('button', { name: '3개 합의' })).toHaveProperty('disabled', true)
  const text = within(screen.getByRole('group', { name: '설계 검수 판정 방식' }))
  expect(text.getByRole('button', { name: '3개 합의' })).toHaveProperty('disabled', false)
  await select('설계 검수 모델', /gemini-4-neon high/)
  expect(screen.queryByRole('button', { name: '＋ gemini-4-neon high' })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: '＋ gemini-4-carbon high' }))
  verify()
  const review = within(await screen.findByRole('region', { name: '배정 변경 확인' }))
  expect(review.getByText(/기존 · claude-opus-5-6 max · API/)).toBeTruthy()
  expect(review.getByText('AGY · gemini-4-neon high · CLI')).toBeTruthy()
  expect(review.getByText('AGY · gemini-4-carbon high · CLI')).toBeTruthy()
})

it('can change one visual role alone, preserving all other voters and the ordered reserve list', async () => {
  const { studio } = mount()
  await select('사실 대조 모델', /claude-sonnet-5-6/)
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['runtime'])
  expect(studio.source).toContain('slots = ["a.opus","b.opus"]')
  expect(studio.source).toContain('slots = ["d.sonnet"]')
})

it.each([
  ['gemini-4-neon', ['low', 'medium', 'high', 'xhigh']],
  ['gemini-4-carbon', ['low', 'medium', 'high']],
  ['gemini-4-hydrogen', ['low', 'medium', 'high', 'xhigh']],
  ['gemini-4-argon', ['low', 'medium', 'high']],
] as const)('offers only configured levels of %s from server catalog SSOT and keeps the exact model on save', async (family, levels) => {
  const studio = new Studio()
  const source = studio.catalog.find(rt => rt.id === 'agy.neon')!
  const variants = ['', '-low', '-medium', '-high', '-xhigh', '-turbo', '-high-alt']
  studio.catalog = [...studio.catalog.filter(rt => rt.provider_id !== 'agy' || rt.id === 'agy.configured'),
    ...variants.map((suffix, i) => ({ ...source, id: 'agy.member' + i, model: family + suffix })),
    { ...source, id: 'agy.conflict', model: family + '-medium', declared_reasoning_effort: 'high' },
  ]
  mount(studio)
  const pick = await screen.findByRole('combobox', { name: '설계 검수 모델' })
  const options = within(pick).getAllByRole('option', { name: /AGY/ }) as HTMLOptionElement[]
  expect(options.map(o => JSON.parse(o.value)[0]).sort()).toEqual([family, ...levels.map(l => family + '-' + l)].sort())
  fireEvent.click(screen.getByRole('button', { name: new RegExp(`＋ ${family} high`) }))
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.plan.outline).toContainEqual({ output: 'outline_peer', model: family + '-high', slots: ['agy.member3'] })
})

it.each(['low', 'high'])('applies AGY provider effort %s only for a client with no effort setting', async effort => {
  const studio = new Studio()
  studio.source = studio.source.replace('[providers.agy]', '[providers.agy]\neffort = "' + effort + '"')
  studio.catalog = studio.catalog.map(rt => rt.id === 'agy.neon' ? { ...rt, model: 'gemini-4-neon' }
    : rt.id === 'agy.medium' ? { ...rt, declared_reasoning_effort: 'medium' } : rt)
  mount(studio)
  const options = within(await screen.findByRole('combobox', { name: '설계 검수 모델' }))
  expect(options.getByRole('option', { name: /gemini-4-neon medium/ })).toBeTruthy()
  expect(options.getByRole('option', { name: effort === 'low' ? /gemini-4-neon low/ : /gemini-4-neon high/ })).toBeTruthy()
  expect(!!options.queryByRole('option', { name: /gemini-4-carbon high/ })).toBe(effort === 'high')
  expect(!!screen.queryByRole('button', { name: '＋ 둘 다' })).toBe(effort === 'high')
  expect(studio.wrote).toEqual([])
})

it('filters available models without losing a selection and stages both AGY votes in one click', async () => {
  const { studio } = mount()
  const input = await screen.findByLabelText('모델 검색')
  fireEvent.change(input, { target: { value: 'neon high' } })
  const options = within(screen.getByLabelText('설계 검수 모델'))
  expect(options.getByRole('option', { name: /claude-opus-5-6 max/ })).toHaveProperty('selected', true)
  expect(options.queryByRole('option', { name: /gemini-4-carbon/ })).toBeNull()
  expect(options.getByRole('option', { name: /gemini-4-neon high/ })).toBeTruthy()
  fireEvent.change(input, { target: { value: '' } })
  fireEvent.click(screen.getByRole('button', { name: '＋ 둘 다' }))
  expect(within(screen.getByLabelText('설계 검수 2 모델')).getByRole('option', { name: /gemini-4-neon high/ })).toHaveProperty('selected', true)
  expect(within(screen.getByLabelText('설계 검수 3 모델')).getByRole('option', { name: /gemini-4-carbon high/ })).toHaveProperty('selected', true)
  verify()
  await screen.findByText(/동시 실행 한도 1건/)
  expect(studio.wrote).toEqual([])
})

it('rejects a preview with an unusable exact route', async () => {
  const { studio } = mount()
  studio.warning = true
  await team()
  verify()
  await screen.findByRole('alert')
  expect(studio.wrote).toEqual([])
  expect(screen.queryByRole('button', { name: '배정 저장' })).toBeNull()
})

it.each(['source', 'operator', 'instance', 'grants'] as const)('rechecks the %s before changing any routes', async which => {
  const { studio } = mount()
  await team()
  verify()
  await screen.findByRole('button', { name: '배정 저장' })
  if (which === 'source') studio.revision = 'c'.repeat(64)
  if (which === 'operator') studio.approval = 'changed'
  if (which === 'instance') studio.worker = { ...installed, instances: [] }
  if (which === 'grants') studio.worker = { ...installed, instances: installed.instances.map(instance => ({
    ...instance, package: { ...instance.package, exact_outputs: { outline: {}, image: {}, check: {} } },
  })) }
  await save()
  await screen.findByRole('alert')
  expect(studio.wrote).toEqual([])
})

it.each(['registry', 'operator'] as const)('does not claim activation with incomplete %s readback', async which => {
  const { studio } = mount()
  await team()
  verify()
  if (which === 'registry') studio.unavailable = true
  else studio.rejectTeam = true
  await save()
  const warning = await screen.findByRole('alert')
  expect(warning.textContent).toContain('모델 경로는 저장됐지만')
  expect(studio.wrote).toEqual(which === 'registry' ? ['runtime'] : ['runtime', 'panel'])
  expect(studio.plan).toEqual({})
})

it.each(['disk', 'binding', 'standing'] as const)('revalidates a change to %s before writing even one owner', async change => {
  const { studio } = mount()
  await team()
  verify()
  await screen.findByRole('button', { name: '배정 저장' })
  if (change === 'disk') studio.loaded = false
  else studio.catalog = studio.catalog.map(rt => rt.id !== 'agy.neon' ? rt
    : change === 'binding' ? { ...rt, model: 'gemini-4-neon-medium' }
      : { ...rt, standing: { state: 'blocked', cause: 'provider' } })
  await save()
  await screen.findByRole('alert')
  expect(studio.wrote).toEqual([])
})

function teamDrift() {
  const studio = new Studio()
  studio.source += '[runtime.addon_exact_lanes.atlas.outline_peer]\nslots = ["d.sonnet"]\n'
  studio.plan = { outline: [
    { output: 'outline', model: 'claude-opus-5-6', slots: ['a.opus', 'b.opus'] },
    { output: 'outline_peer', model: 'gemini-4-neon-high', slots: ['agy.neon'] },
  ] }
  return studio
}
const recover = '설계 검수 현재 경로로 팀 다시 배정'

it('recovers a same-size panel after a partial write without publishing the runtime twice', async () => {
  const { studio } = mount()
  await team()
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  await select('설계 검수 2 모델', /gemini-4-neon medium/)
  studio.rejectTeam = true
  verify()
  await save()
  await screen.findByRole('alert')
  expect(studio.wrote).toEqual(['runtime', 'panel', 'runtime', 'panel'])
  fireEvent.click(screen.getByRole('button', { name: '다시 읽기' }))
  const fix = await screen.findByRole('button', { name: recover })
  expect(screen.queryByRole('button', { name: '변경 내용 확인' })).toBeNull()
  fireEvent.click(fix)
  verify()
  const review = within(await screen.findByRole('region', { name: '배정 변경 확인' }))
  expect(review.getByText(/기존 팀.*gemini-4-neon high · CLI/)).toBeTruthy()
  expect(review.getByText(/gemini-4-neon medium/)).toBeTruthy()
  expect(review.getByText(/gemini-4-neon-high · agy.neon/)).toBeTruthy()
  studio.rejectTeam = false
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote.slice(4)).toEqual(['panel'])
  expect(studio.plan.outline).toMatchObject([{}, { model: 'gemini-4-neon-medium' }, {}])
  expect(screen.queryByRole('button', { name: recover })).toBeNull()
})

it('leaves another role out of a repair and clears the opt-in after editing its members', async () => {
  const { studio } = mount(teamDrift())
  const previous = structuredClone(studio.plan)
  const fix = await screen.findByRole('button', { name: recover })
  fireEvent.click(fix)
  await select('설계 검수 2 모델', /gemini-4-carbon high/)
  await select('설계 검수 2 모델', /claude-sonnet-5-6/)
  expect(screen.queryByRole('button', { name: '변경 내용 확인' })).toBeNull()
  await select('사실 대조 모델', /claude-sonnet-5-6/)
  verify()
  const review = within(await screen.findByRole('region', { name: '배정 변경 확인' }))
  expect(review.queryByText(/설계 검수/)).toBeNull()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['runtime'])
  expect(studio.plan).toEqual(previous)
  expect(screen.getByRole('button', { name: recover })).toBeTruthy()
})

it('will not adopt a team whose new paths have not reached the registry', async () => {
  const studio = teamDrift()
  studio.unavailable = true
  mount(studio)
  await screen.findByText(/저장된 연결과 지금 부르는 연결이/)
  expect(screen.queryByRole('button', { name: recover })).toBeNull()
  expect(studio.wrote).toEqual([])
})

it.each(['team', 'pin'] as const)('lets a %s written as steps adopt the connections in use, and writes the team only', async kind => {
  const studio = withOrder()
  studio.supportsPin = true
  studio.source = studio.source.replace('slots = ["a.opus","b.opus"]', steps)
    + '[runtime.addon_exact_lanes.atlas.outline_peer]\nsteps = [{ service = "claude-code", model = "claude-sonnet-5" }]\n'
  studio.orderRuntimeIds = { outline: [orderClient], outline_peer: ['d.sonnet'] }
  const first = { output: 'outline', model: 'claude-opus-5-6', slots: ['a.opus', 'b.opus'] }
  const peer = { output: 'outline_peer', model: studio.catalog.find(rt => rt.id === 'd.sonnet')!.model, slots: ['d.sonnet'] }
  studio.plan = { outline: kind === 'team' ? [first, peer] : [{ ...first, pinned: true }] }
  const before = studio.source
  mount(studio)
  const name = kind === 'team' ? recover : '설계 검수 현재 연결로 다시 고정'
  fireEvent.click(await screen.findByRole('button', { name }))
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.source).toBe(before)
  expect(studio.wrote).toEqual(['panel'])
  const now = { ...first, slots: [orderClient] }
  expect(studio.plan).toEqual({ outline: kind === 'team' ? [now, peer] : [{ ...now, pinned: true }] })
  expect(screen.queryByRole('button', { name })).toBeNull()
})

it('lets a team written as steps adopt the connections in use while an account of them is blocked', async () => {
  const studio = withOrder()
  studio.source = studio.source.replace('slots = ["a.opus","b.opus"]', steps)
    + '[runtime.addon_exact_lanes.atlas.outline_peer]\nsteps = [{ service = "claude-code", model = "claude-sonnet-5" }]\n'
  const calls = [orderClient, 'a.opus', 'b.opus']
  studio.catalog = studio.catalog.map(rt => rt.id === 'a.opus' ? { ...rt, standing: { state: 'blocked', cause: 'provider' } }
    : rt.id === 'b.opus' ? { ...rt, credential_state: 'missing' } : rt)
  studio.orderRuntimeIds = { outline: calls, outline_peer: ['d.sonnet'] }
  const peer = { output: 'outline_peer', model: studio.catalog.find(rt => rt.id === 'd.sonnet')!.model, slots: ['d.sonnet'] }
  studio.plan = { outline: [{ output: 'outline', model: 'claude-opus-5-6', slots: ['a.opus', 'b.opus'] }, peer] }
  mount(studio)
  fireEvent.click(await screen.findByRole('button', { name: recover }))
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['panel'])
  expect(studio.plan).toEqual({ outline: [{ output: 'outline', model: 'claude-opus-5-6', slots: calls }, peer] })
})

it('keeps operator reads behind an explicit disclosure', () => {
  const { calls } = mount(new Studio(), false)
  expect(calls).toEqual([])
  expect(screen.getByRole('button', { name: /모델 배정/ })).toBeTruthy()
})
it('reads signal names when only connections are expanded, without reading raw runtime settings', async () => {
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
  const { calls } = mount(new Studio(), false)
  fireEvent.click(screen.getByRole('button', { name: /담당자 연결/ }))
  await screen.findByRole('option', { name: /제작 시작/ })
  expect(calls).not.toContain('dashboardRuntimeConfigRawQuery')
  expect(calls.filter(c => c === '/api/v1/lane-addons/operator')).toHaveLength(2)
  expect(calls).toContain('RuntimeResolvedQuery')
})

it('explains a primary-only installation and never creates unapproved peer seats', async () => {
  const { studio } = mount(new Studio(), true, roles.map(r => r.id))
  await screen.findByLabelText('설계 검수 모델')
  expect(screen.getByText(/추가 검수자의 출력을 허용/)).toBeTruthy()
  expect(screen.queryByRole('button', { name: '2개 합의' })).toBeNull()
  expect(screen.queryByRole('button', { name: '＋ 둘 다' })).toBeNull()
  expect(studio.wrote).toEqual([])
})

function withSavedTeam() {
  const studio = teamDrift()
  studio.source += '[runtime.addon_exact_lanes.atlas.outline_third]\nslots = ["agy.carbon"]\n'
  studio.plan = { outline: [
    { output: 'outline', model: 'claude-opus-5-6', slots: ['a.opus', 'b.opus'] },
    { output: 'outline_peer', model: 'claude-sonnet-5-6', slots: ['d.sonnet'] },
    { output: 'outline_third', model: 'gemini-4-carbon-high', slots: ['agy.carbon'] },
  ] }
  return studio
}

it('does not advertise a disabled peer or skip it to add a third reviewer', async () => {
  const studio = new Studio()
  studio.source += '[runtime.addon_exact_lanes.atlas.outline_peer]\nenabled = false\n'
  mount(studio)
  const modes = within(await screen.findByRole('group', { name: '설계 검수 판정 방식' }))
  for (const name of ['2개 합의', '3개 합의']) {
    expect(modes.getByRole('button', { name })).toHaveProperty('disabled', true)
  }
  expect(screen.queryByRole('group', { name: '설계 검수 교차 검수 추가' })).toBeNull()
  expect(screen.getByLabelText('모든 역할의 첫 모델')).toBeTruthy()
  expect(studio.wrote).toEqual([])
})

it('keeps the second reviewer available when just the third route is disabled', async () => {
  const studio = new Studio()
  studio.source += '[runtime.addon_exact_lanes.atlas.outline_third]\nenabled = false\n'
  mount(studio)
  const modes = within(await screen.findByRole('group', { name: '설계 검수 판정 방식' }))
  expect(modes.getByRole('button', { name: '2개 합의' })).toHaveProperty('disabled', false)
  expect(modes.getByRole('button', { name: '3개 합의' })).toHaveProperty('disabled', true)
  expect(screen.queryByRole('button', { name: '＋ 둘 다' })).toBeNull()
  expect(screen.getByRole('button', { name: '＋ gemini-4-neon high' })).toBeTruthy()
})

it('allows a reduction past a disabled seat without reactivating, replacing or reapproving it', async () => {
  const studio = withSavedTeam()
  studio.source = studio.source.replace('slots = ["d.sonnet"]', 'enabled = false')
  const initial = studio.source
  mount(studio)
  const modes = within(await screen.findByRole('group', { name: '설계 검수 판정 방식' }))
  expect(screen.queryByLabelText('모든 역할의 첫 모델')).toBeNull()
  expect(screen.queryByRole('button', { name: recover })).toBeNull()
  expect(modes.getByRole('button', { name: '2개 합의' })).toHaveProperty('disabled', true)
  expect(screen.getByLabelText('설계 검수 2 모델').matches(':disabled')).toBe(true)
  fireEvent.click(modes.getByRole('button', { name: '한 모델' }))
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['panel'])
  expect(studio.plan).toEqual({})
  expect(studio.source).toBe(initial)
})

it('keeps the original route for manual editing if its fallbacks cannot be one vote', async () => {
  const studio = new Studio()
  studio.source = studio.source.replace('["a.opus","b.opus"]', '["a.opus","d.sonnet"]')
  mount(studio)
  await screen.findByLabelText('설계 검수 모델')
  expect(screen.queryByRole('button', { name: '＋ 둘 다' })).toBeNull()
  await select('설계 검수 모델', /^claude-opus-5-6 max · API$/)
  expect(screen.getByRole('button', { name: '＋ 둘 다' })).toBeTruthy()
})

it('retains an over-grant team when editing another team and requires an explicit size reduction', async () => {
  const studio = withSavedTeam()
  const previous = structuredClone(studio.plan.outline)
  mount(studio, true, ['outline', 'outline_peer', 'image', 'image_peer', 'check'])
  await screen.findByText(/기존 3개 모델 중 2개만/)
  expect(screen.queryByLabelText('모든 역할의 첫 모델')).toBeNull()
  expect(screen.queryByRole('button', { name: '변경 내용 확인' })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: '2개 합의' }))
  await select('그림 판독 2 모델', /claude-sonnet-5-6/)
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.plan.outline).toEqual(previous)
  expect(studio.plan.image).toHaveLength(2)
  const afterOtherTeam = studio.source
  fireEvent.click(screen.getByRole('button', { name: '2개 합의로 변경' }))
  verify()
  const review = within(await screen.findByRole('region', { name: '배정 변경 확인' }))
  expect(review.getByText(/설계 검수 · 2개 전원 합의/)).toBeTruthy()
  expect(review.getByText(/기존 팀.*gemini-4-carbon high/)).toBeTruthy()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['runtime', 'panel', 'panel'])
  expect(studio.plan.outline).toHaveLength(2)
  expect(studio.plan.image).toHaveLength(2)
  expect(studio.source).toBe(afterOtherTeam)
})

it('never jumps over a missing peer and can explicitly return to solo', async () => {
  const studio = withSavedTeam()
  mount(studio, true, ['outline', 'outline_third', 'image', 'check'])
  await screen.findByText(/기존 3개 모델 중 1개만/)
  expect(screen.queryByRole('button', { name: '2개 합의로 변경' })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: '한 모델로 변경' }))
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['panel'])
  expect(studio.plan).toEqual({})
})

it('keeps a team with no primary port locked while allowing unrelated roles to be edited', async () => {
  const studio = withSavedTeam()
  const before = structuredClone(studio.plan)
  mount(studio, true, ['outline_peer', 'outline_third', 'image', 'check'])
  await screen.findByText(/기존 3개 모델 중 0개만/)
  expect(screen.queryByRole('group', { name: '설계 검수 인원 조정' })).toBeNull()
  expect(screen.queryByRole('button', { name: recover })).toBeNull()
  await select('그림 판독 모델', /claude-sonnet-5-6/)
  verify()
  await save()
  await screen.findByText(/배정을 저장하고/)
  expect(studio.wrote).toEqual(['runtime'])
  expect(studio.plan).toEqual(before)
})

it('still validates the order of seats outside the grant before changing any roles', async () => {
  const studio = withSavedTeam()
  if (Array.isArray(studio.plan.outline)) studio.plan.outline.reverse()
  mount(studio, true, ['image', 'check'])
  await screen.findByRole('alert')
  expect(screen.queryByLabelText('그림 판독 모델')).toBeNull()
  expect(studio.wrote).toEqual([])
})

it('does not fetch configuration for a read-only session', () => {
  authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
  const { calls } = mount()
  expect(calls).toEqual([])
  expect(screen.queryByRole('button', { name: /모델 배정/ })).toBeNull()
})

it('fails closed in loadRoles when review_model_catalog is absent instead of accepting pinned default or duplicate effort variants', async () => {
  for (const plan of [
    { outline: [{ output: 'outline', model: 'default', slots: ['agy.neon'], pinned: true }] },
    {
      outline: [
        { output: 'outline', model: 'gemini-4-neon-high', slots: ['agy.neon'] },
        { output: 'outline_peer', model: 'gemini-4-neon-medium', slots: ['agy.medium'] },
      ],
    },
  ]) {
    cleanup()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    const studio = Object.assign(new Studio(), { supportsPin: true, omitReviewCatalog: true, plan })
    mount(studio)
    await screen.findByRole('alert')
    expect(screen.queryByLabelText('설계 검수 모델')).toBeNull()
  }
})

it('fails closed in loadOutputLabels when review_model_catalog is missing or when panel violates catalog rules', async () => {
  const module = modulesOf(rackOf(installed, []))[0]!
  const target = roleTarget(module)!
  const session = { target, epoch: sessionEpoch.peek(), signal: new AbortController().signal }

  // 1. Cached RuntimeResolvedPayload lacking review_model_catalog fails closed.
  const withoutCatalog: RuntimeResolvedPayload = {
    generated_at_iso: '2026-12-24T00:00:00Z',
    config_path: 'config/runtime.toml',
    default_route: null,
    spare_lane: null,
    default_runtime: null,
    runtimes: [],
    lanes: [],
    exact_lanes: { state: 'read', lanes: [] },
    assignments: [],
  }
  await resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, async () => ok(withoutCatalog))
  const missingCatStudio = Object.assign(new Studio(), {
    supportsPin: true,
    plan: { outline: [{ output: 'outline', model: 'default', slots: ['agy.neon'], pinned: true }] },
  })
  vi.stubGlobal('fetch', vi.fn(async (input: string, init?: RequestInit) => {
    const url = new URL(input, location.href)
    const operation = url.searchParams.get('operationName') ?? ''
    return Response.json(missingCatStudio.deliver(url.pathname, operation, JSON.parse(String(init?.body ?? '{}'))))
  }))
  await expect(loadOutputLabels(session)).rejects.toThrow()

  // 2. With valid server catalog via RuntimeResolvedQuery, pinned default and duplicate effort variants are rejected.
  for (const plan of [
    { outline: [{ output: 'outline', model: 'default', slots: ['agy.neon'], pinned: true }] },
    {
      outline: [
        { output: 'outline', model: 'gemini-4-neon-high', slots: ['agy.neon'] },
        { output: 'outline_peer', model: 'gemini-4-neon-medium', slots: ['agy.medium'] },
      ],
    },
  ]) {
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    const badStudio = Object.assign(new Studio(), { supportsPin: true, plan })
    vi.stubGlobal('fetch', vi.fn(async (input: string, init?: RequestInit) => {
      const url = new URL(input, location.href)
      const operation = url.searchParams.get('operationName') ?? ''
      return Response.json(badStudio.deliver(url.pathname, operation, JSON.parse(String(init?.body ?? '{}'))))
    }))
    await expect(loadOutputLabels(session)).rejects.toThrow()
  }
})
