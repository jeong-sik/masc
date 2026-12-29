import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { html } from '../../lib/html'
import { resourceCache } from '../../core'
import { navigate, resetRouterForTests } from '../../routes/router'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { AddonsTab } from './addons-tab'
import { AddonRadioVoices } from './addon-radio-voices'
import type { RadioVoices } from './radio-voices'
import type { LaneAddonInstanceRow } from './types'

const instance: LaneAddonInstanceRow = {
  instance_id: 'radio-lab', incarnation: 'radio-lab', addon_id: 'studio-fm', title: 'Radio',
  revision: 'installed', run_id: 'station', phase: { kind: 'attached' }, runtime_presence: 'live', stopping: false,
  action_schema: null, observation_seq: 1, rows_count: 0,
  package: { id: 'studio-fm', ui_category: 'voice_media', exported_tools: ['radio_speak', 'radio_status'] },
}
const revision = 'a'.repeat(64)
const previewId = 'b'.repeat(64)
const ready = { state: 'ready', audio_base64: btoa('private-mp3') }
const model = { available: true, voice_required: true, may_charge: false, speaker_mapping: false }
const catalog: RadioVoices = {
  revision, language: 'ko', default_model: null,
  speakers: [
    { speaker: 'radio.dj', label: '진행자', roles: ['host'], profile: {
      models: [{ model: 'custom', voice: 'sun' }, { model: 'fast', voice: 'f' }], dialect: '표준어',
    } },
    { speaker: 'collector', label: '음반 수집가', roles: ['panel'], profile: {} },
  ],
  models: [
    { ...model, model: 'custom', label: '로컬', voices: [{ id: 'sun', label: '아침' }, { id: 'moon', label: '밤' }] },
    { ...model, model: 'fast', label: '빠른 모델', voices: [{ id: 'f', label: '한별' }] },
    { ...model, model: 'cloud', label: '클라우드', voice_required: false, may_charge: true,
      speaker_mapping: true, voices: [{ id: 'radio.dj', label: 'DJ' }] },
    { ...model, model: 'off', label: '미연결', available: false, voices: [{ id: 'me', label: '나' }] },
  ],
}

type Call = { action: string; [key: string]: unknown }
function stub(handle: (args: Call) => unknown = () => catalog) {
  const calls: Call[] = []
  const fetch = vi.fn(async (url: string, init: RequestInit) => {
    expect(url).toBe('/api/v1/lane-addons/operator')
    expect(init.credentials).toBe('same-origin')
    expect(new Headers(init.headers).get('x-masc-csrf-token')).toBe('csrf-test-token')
    const request = JSON.parse(String(init.body))
    expect(request).toMatchObject({
      instance_id: instance.instance_id, expected_incarnation: instance.incarnation,
      mode: 'invoke', arguments: { tool: 'radio_voices' },
    })
    const args = request.arguments.arguments
    calls.push(args)
    const reply = await handle(args)
    if (reply instanceof Response) return reply
    return Response.json({ status: 'confirmed', result: reply })
  })
  vi.stubGlobal('fetch', fetch)
  return calls
}

function mount(row = instance) {
  return render(html`<${AddonRadioVoices} instance=${row} epoch=${currentSessionEpoch()} />`)
}

async function open() {
  const screen = mount()
  fireEvent.click(screen.getByRole('button', { name: /목소리 설정/ }))
  await screen.findByLabelText('방송 화자')
  const line = screen.getByLabelText('미리듣기 대사') as HTMLInputElement
  expect(line.value).toBe('')
  fireEvent.change(line, { target: { value: '첫 대사' } })
  return screen
}

beforeEach(() => { authSession.value = makeSignedInSession() })
afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

it('keeps the operator private and never reads a retained worker or unrelated add-on', () => {
  const calls = stub()
  for (const row of [{ ...instance, runtime_presence: 'retained' as const },
    { ...instance, phase: {kind: 'failed'} }, { ...instance, addon_id: 'other' },
    { ...instance, package: { ui_category: 'voice_media', exported_tools: ['radio_status'] } }]) {
    expect(mount(row).container.childElementCount).toBe(0)
  }
  authSession.value = makeSignedInSession({ role: 'worker' })
  expect(mount().container.childElementCount).toBe(0)
  authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
  expect(mount().container.childElementCount).toBe(0)
  authSession.value = makeSignedInSession()
  mount()
  expect(calls).toHaveLength(0)
})

it('saves one speaker with the exact revision, reordered fallback and a separate backchannel voice', async () => {
  const calls = stub(args => args.action === 'status' ? catalog : {
    ...catalog, revision: 'c'.repeat(64),
    speakers: catalog.speakers.map(p => p.speaker === args.speaker ? { ...p, profile: args.profile } : p),
  })
  const screen = await open()
  fireEvent.change(screen.getByLabelText('우선 목소리'), { target: { value: 'moon' } })
  fireEvent.click(screen.getByRole('button', { name: '우선 아래로' }))
  fireEvent.change(screen.getByLabelText('말투 · 사투리'), { target: { value: '부산' } })
  fireEvent.change(screen.getByLabelText('Keeper에게 줄 진행 지시'), { target: { value: '짧고 밝게' } })
  fireEvent.click(screen.getByRole('button', { name: /^맞장구/ }))
  fireEvent.change(screen.getByLabelText('모델 추가'), { target: { value: 'fast' } })
  fireEvent.click(screen.getByRole('button', { name: '화자 설정 저장' }))
  await screen.findByText(/저장했습니다/)
  expect(calls).toEqual([{ action: 'status' }, { action: 'save', revision, speaker: 'radio.dj',
    profile: { dialect: '부산', direction: '짧고 밝게',
      models: [{ model: 'fast', voice: 'f' }, { model: 'custom', voice: 'moon' }],
      backchannel_models: [{ model: 'fast', voice: 'f' }] },
  }])
  fireEvent.change(screen.getByLabelText('방송 화자'), { target: { value: 'collector' } })
  expect(screen.queryByLabelText('우선 목소리')).toBeNull()
  fireEvent.change(screen.getByLabelText('방송 화자'), { target: { value: 'radio.dj' } })
  expect((screen.getByLabelText('대체 1 목소리') as HTMLSelectElement).value).toBe('moon')
})

it('renders a selected preset in private, polls without resubmitting, and releases audio on session change', async () => {
  const create = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:private')
  const revoke = vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => undefined)
  vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => undefined)
  let count = 0
  const calls = stub(args => {
    if (args.action === 'status') return catalog
    if (args.action === 'preview') return { state: 'pending', preview_id: previewId }
    return count++ ? ready : { state: 'pending' }
  })
  const screen = await open()
  fireEvent.change(screen.getByLabelText('우선 목소리'), { target: { value: 'moon' } })
  fireEvent.change(screen.getByLabelText('미리듣기 대사'), { target: { value: '안녕?' } })
  fireEvent.click(screen.getByRole('button', { name: '우선 미리 듣기' }))
  await screen.findByLabelText('미리듣기 재생', {}, { timeout: 4000 })
  expect(create).toHaveBeenCalledOnce()
  expect(calls.slice(1)).toEqual([
    { action: 'preview', speaker: 'radio.dj', revision, route: { model: 'custom', voice: 'moon' },
      text: '안녕?', backchannel: false, allow_paid: false },
    { action: 'preview_result', preview_id: previewId }, { action: 'preview_result', preview_id: previewId },
  ])
  await act(async () => { bumpSessionEpoch() })
  await waitFor(() => expect(screen.queryByLabelText('미리듣기 재생')).toBeNull())
  expect(revoke).toHaveBeenCalledWith('blob:private')
})

it('requires a real mapping and distinct confirmations for a paid preview and a saved plan', async () => {
  const calls = stub(args => args.action === 'status' ? catalog : args.action === 'preview'
    ? { state: 'pending', preview_id: previewId } : { state: 'failed' })
  const screen = await open()
  fireEvent.change(screen.getByLabelText('방송 화자'), { target: { value: 'collector' } })
  fireEvent.change(screen.getByLabelText('모델 추가'), { target: { value: 'cloud' } })
  const preview = screen.getByRole('button', { name: '우선 미리 듣기' }) as HTMLButtonElement
  const save = screen.getByRole('button', { name: '화자 설정 저장' }) as HTMLButtonElement
  expect(preview.disabled).toBe(true)
  fireEvent.change(screen.getByLabelText('우선 목소리'), { target: { value: 'radio.dj' } })
  fireEvent.click(preview)
  expect(calls).toHaveLength(1)
  fireEvent.click(screen.getByRole('button', { name: '확인하고 미리 듣기' }))
  await screen.findByRole('alert')
  expect(screen.queryByRole('button', { name: '결과만 다시 받기' })).toBeNull()
  expect(calls[1]).toMatchObject({ action: 'preview', allow_paid: true, route: { model: 'cloud', voice: 'radio.dj' } })
  expect(save.disabled).toBe(true)
  fireEvent.click(screen.getByRole('checkbox'))
  expect(save.disabled).toBe(false)
  fireEvent.change(screen.getByLabelText('말투 · 사투리'), { target: {value: '표준어'} })
  expect(save.disabled).toBe(true)
})

it('keeps the edit on refusal and never retries a save or falls back to another model', async () => {
  const calls = stub(args => args.action === 'status' ? catalog :
    Response.json({ status: 'failed_before_effect', result: { message: '설정이 바뀌었습니다.' } }))
  const screen = await open()
  fireEvent.change(screen.getByLabelText('우선 모델 선택'), { target: { value: 'off' } })
  expect((screen.getByRole('button', { name: '우선 미리 듣기' }) as HTMLButtonElement).disabled).toBe(true)
  fireEvent.click(screen.getByRole('button', { name: '화자 설정 저장' }))
  await screen.findByText('설정이 바뀌었습니다.')
  expect((screen.getByLabelText('우선 목소리') as HTMLSelectElement).value).toBe('me')
  expect(calls.map(c => c.action)).toEqual(['status', 'save'])
})

it('blocks unknown future settings instead of silently dropping them on save', async () => {
  stub(() => ({ ...catalog, speakers: [{ ...catalog.speakers[0], profile: { nextVoice: true } }] }))
  const screen = mount()
  fireEvent.click(screen.getByRole('button', { name: /목소리 설정/ }))
  await screen.findByRole('alert')
  expect(screen.queryByLabelText('방송 화자')).toBeNull()
})

it('opens only the addressed Radio in the actual Add-ons detail and uses its current incarnation', async () => {
  const first = { ...instance, instance_id: 'other-radio', incarnation: 'other-radio', title: 'First radio' }
  const rack = {
    instances: [first, instance], rows: [], coverage: [],
    configuration: {
      directory: '/config', complete: true, issues: [],
      declarations: [first, instance].map((item, i) => ({
        id: i === 0 ? 'radio-main' : 'radio-lab', source_path: '/config/' + i + '.toml',
        enabled: true, instance_id: item.instance_id, title: item.title, ui_category: 'voice_media',
        source_revision: 'source', desired_revision: 'rev',
        application: { kind: 'applied', instance_id: item.instance_id },
      })),
    },
  }
  const seen: Record<string, unknown>[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input)
    if (isLaneAddonsRelayUrl(path)) return Response.json(laneAddonsRelayData(rack))
    if (path === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (path === '/api/v1/lane-addons/subscriptions') return Response.json({ source_revision: null, reader_states: [], subscriptions: [] })
    if (path === '/api/v1/lane-addons/operator') {
      seen.push(JSON.parse(String(init?.body)))
      return Response.json({ status: 'confirmed', result: catalog })
    }
    return Response.json({})
  }))
  const screen = render(html`<${RoutedScreen} screen=${AddonsTab} subroute="addons" entityId="radio-lab" onInspect=${vi.fn()} onNavigate=${navigate} />`)
  fireEvent.click(await screen.findByRole('button', { name: /목소리 설정/ }, { timeout: 4500 }))
  await screen.findByLabelText('방송 화자')
  expect(seen).toEqual([{
    instance_id: instance.instance_id, expected_incarnation: instance.incarnation, mode: 'invoke',
    arguments: { tool: 'radio_voices', arguments: { action: 'status' } },
  }])
})

it('keeps a paid preview through same-speaker edits and save, retrying the original result after a transport error', async () => {
  vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:private')
  vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => undefined)
  vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => undefined)
  let release!: (value: Response) => void
  const first = new Promise<Response>(resolve => { release = resolve })
  let count = 0
  const calls = stub(args => {
    if (args.action === 'preview') return { state: 'pending', preview_id: previewId }
    if (args.action === 'preview_result') return count++ ? ready : first
    if (args.action === 'save') return { ...catalog, revision: 'd'.repeat(64),
      speakers: catalog.speakers.map(p => p.speaker === args.speaker ? { ...p, profile: args.profile } : p) }
    return catalog
  })
  const screen = await open()
  fireEvent.change(screen.getByLabelText('우선 모델 선택'), { target: { value: 'cloud' } })
  fireEvent.change(screen.getByLabelText('미리듣기 대사'), { target: { value: '원래 대사' } })
  fireEvent.click(screen.getByRole('button', { name: '우선 미리 듣기' }))
  fireEvent.click(screen.getByRole('button', { name: '확인하고 미리 듣기' }))
  await waitFor(() => expect(count).toBe(1))
  fireEvent.click(screen.getByRole('checkbox'))
  fireEvent.click(screen.getByRole('button', { name: '화자 설정 저장' }))
  await screen.findByText(/저장했습니다/)
  await act(async () => release(Response.json({}, { status: 503 })))
  const retry = await screen.findByRole('button', { name: '결과만 다시 받기' })
  fireEvent.change(screen.getByLabelText('미리듣기 대사'), { target: { value: '새 대사' } })
  fireEvent.change(screen.getByLabelText('말투 · 사투리'), { target: { value: '충청' } })
  fireEvent.click(retry)
  await screen.findByLabelText('미리듣기 재생')
  expect(screen.getByText('원래 대사')).toBeTruthy()
  expect(calls.filter(c => c.action === 'preview')).toHaveLength(1)
  expect(calls.filter(c => c.action === 'preview_result').map(c => c.preview_id)).toEqual([previewId, previewId])
})

it('preserves a dirty draft through collapse and transient rack failure without accepting writes while suspended', async () => {
  const calls = stub()
  const screen = await open()
  fireEvent.change(screen.getByLabelText('말투 · 사투리'), { target: { value: '경상' } })
  const toggle = screen.getByRole('button', { name: /목소리 설정/ })
  fireEvent.click(toggle)
  fireEvent.click(toggle)
  expect((screen.getByLabelText('말투 · 사투리') as HTMLInputElement).value).toBe('경상')
  const save = screen.getByRole('button', { name: '화자 설정 저장' })
  const renderAgain = (unavailable: boolean) => screen.rerender(html`
    <${AddonRadioVoices} instance=${instance} epoch=${currentSessionEpoch()} unavailable=${unavailable} />
  `)
  renderAgain(true)
  expect(screen.queryByRole('button', { name: '화자 설정 저장' })).toBeNull()
  await act(async () => { fireEvent.click(save) })
  renderAgain(false)
  expect((screen.getByLabelText('말투 · 사투리') as HTMLInputElement).value).toBe('경상')
  expect(calls).toEqual([{ action: 'status' }])
})

it('lets an operator edit the wording of a profile whose existing optional backchannel voice is offline', async () => {
  const data = { ...catalog, speakers: [{ ...catalog.speakers[0], profile: { ...catalog.speakers[0]?.profile,
    backchannel_models: [{ model: 'preset', voice: 'M2' }] } }],
    models: [...catalog.models, { ...model, model: 'preset', label: '오프라인', available: false, voice_required: false, voices: [] }] }
  const calls = stub(() => data)
  const screen = await open()
  fireEvent.change(screen.getByLabelText('말투 · 사투리'), { target: { value: '전라' } })
  fireEvent.click(screen.getByRole('button', { name: '화자 설정 저장' }))
  await waitFor(() => expect(calls[1]).toMatchObject({ revision, action: 'save', profile: {
    dialect: '전라', backchannel_models: [{model: 'preset', voice: 'M2'}],
  }}))
})

it.each(['다시 불러오기', '화자 설정 저장'])('keeps the same speaker’s selected backchannel after %s', async action => {
  const profile = {
    models: [{ model: 'custom', voice: 'sun' }],
    backchannel_models: [{ model: 'custom', voice: 'moon' }],
  }
  const calls = stub(args => {
    if (args.action === 'preview') return { state: 'pending', preview_id: previewId }
    if (args.action === 'preview_result') return { state: 'failed' }
    return { ...catalog, revision: args.action === 'save' ? 'c'.repeat(64) : revision,
      speakers: catalog.speakers.map(p => p.speaker === 'collector'
        ? { ...p, profile: args.action === 'save' ? args.profile : profile } : p) }
  })
  const screen = await open()
  fireEvent.change(screen.getByLabelText('방송 화자'), { target: { value: 'collector' } })
  fireEvent.click(screen.getByRole('button', { name: /^맞장구/ }))
  if (action === '화자 설정 저장') {
    fireEvent.change(screen.getByLabelText('말투 · 사투리'), { target: { value: '부산' } })
  }
  fireEvent.click(screen.getByRole('button', { name: action }))
  await waitFor(() => expect((screen.getByLabelText('방송 화자') as HTMLSelectElement).disabled).toBe(false))
  fireEvent.click(screen.getByRole('button', { name: '우선 미리 듣기' }))
  await screen.findByRole('alert')
  expect(calls.find(c => c.action === 'preview')).toMatchObject({
    speaker: 'collector', route: { model: 'custom', voice: 'moon' }, backchannel: true,
  })
})

const voiceHealth = {
  elevenlabs_key: 'rejected',
  latest_render: { at: 1_800_000_000, requested: 'flash', used: 'runtime', fallback: true },
  engines: [
    { engine: 'flash', last_success_at: null,
      failure: { at: 1_799_999_992, reason: 'invalid_api_key', http_status: 401, ws_close_code: null } },
    { engine: 'runtime', last_success_at: 1_800_000_000, failure: null },
    { engine: 'turbo', last_success_at: null,
      failure: { at: 1_799_999_950, reason: 'websocket', http_status: null, ws_close_code: 1008 } },
  ],
}

it('reads actual synthesis results without auditioning or resetting the edited speaker', async () => {
  let answer = voiceHealth
  const calls = stub(args => args.action === 'health' ? answer : catalog)
  const screen = await open()
  fireEvent.change(screen.getByLabelText('말투 · 사투리'), { target: { value: '부산' } })
  const health = screen.getByRole('button', { name: /음성 합성 상태/ })
  fireEvent.click(health)
  await screen.findByText(/키가 거부됐습니다/)
  expect(screen.getByText(/HTTP 401/)).toBeTruthy()
  expect(screen.getByText(/WS 1008/)).toBeTruthy()
  expect(screen.getByText(/ElevenLabs Flash → MASC Runtime/)).toBeTruthy()
  expect(screen.queryByRole('button', { name: '화자 설정 저장' })).toBeNull()
  answer = { ...voiceHealth, elevenlabs_key: 'accepted',
    latest_render: { ...voiceHealth.latest_render, requested: 'runtime', fallback: false } }
  fireEvent.click(screen.getByRole('button', { name: '상태 새로고침' }))
  await screen.findByText(/현재 키로 음성을 받았습니다/)
  expect(screen.queryByText(/최근 대체 합성/)).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: /목소리 설정/ }))
  expect((screen.getByLabelText('말투 · 사투리') as HTMLInputElement).value).toBe('부산')
  expect(calls).toEqual([{ action: 'status' }, { action: 'health' }, { action: 'health' }])
})

it('keeps focus and the prior observation during one refresh, then clears a failed read', async () => {
  let answer!: (data: unknown) => void
  let held = false
  const calls = stub(() => held ? new Promise(resolve => { answer = resolve }) : voiceHealth)
  const screen = mount()
  fireEvent.click(screen.getByRole('button', { name: /음성 합성 상태/ }))
  await screen.findByText(/키가 거부됐습니다/)
  held = true
  const refresh = screen.getByRole('button', { name: '상태 새로고침' })
  refresh.focus()
  fireEvent.click(refresh)
  fireEvent.click(refresh)
  await screen.findByText(/이전 기록을 표시/)
  expect(document.activeElement).toBe(refresh)
  expect(refresh.getAttribute('aria-disabled')).toBe('true')
  expect(screen.getByText(/HTTP 401/)).toBeTruthy()
  expect(calls).toEqual([{ action: 'health' }, { action: 'health' }])
  await act(async () => answer({ ...voiceHealth, unexpected: 'provider-data' }))
  await screen.findByRole('alert')
  expect(screen.queryByText(/HTTP 401/)).toBeNull()
  expect(document.activeElement).toBe(refresh)
  held = false
  fireEvent.click(refresh)
  await screen.findByText(/키가 거부됐습니다/)
  expect(calls).toHaveLength(3)
})

it('refuses unverified or excessive health data without presenting a provider response', async () => {
  const unexpected = [
    { ...voiceHealth, private_note: 'private-provider-data' },
    { ...voiceHealth, engines: [...voiceHealth.engines, voiceHealth.engines[0]] },
    { ...voiceHealth, latest_render: { ...voiceHealth.latest_render, used: 'system' } },
    { ...voiceHealth, engines: [{ engine: 'flash', last_success_at: null,
      failure: { at: 1, reason: 'private-provider-data', http_status: 401, ws_close_code: null } }] },
  ]
  const calls = stub(() => unexpected.shift())
  const screen = mount()
  fireEvent.click(screen.getByRole('button', { name: /음성 합성 상태/ }))
  for (let i = 0; i < 4; ++i) {
    if (i) fireEvent.click(screen.getByRole('button', { name: '상태 새로고침' }))
    await screen.findByRole('alert')
    expect(screen.container.textContent).not.toContain('private-provider-data')
    expect(screen.queryByText(/키가 거부됐습니다/)).toBeNull()
  }
  expect(calls.map(call => call.action)).toEqual(['health', 'health', 'health', 'health'])
})

it.each([401, 403, 'demoted'] as const)('removes an existing observation when access is lost (%s)', async denial => {
  let allowed = true
  const calls = stub(() => {
    if (allowed || denial === 'demoted') return voiceHealth
    return Response.json({ error: 'fixture access refused' }, { status: denial })
  })
  const screen = mount()
  fireEvent.click(screen.getByRole('button', { name: /음성 합성 상태/ }))
  await screen.findByText(/HTTP 401/)
  allowed = false
  if (denial === 'demoted') {
    act(() => { authSession.value = makeSignedInSession({ role: 'worker' }) })
  } else {
    fireEvent.click(screen.getByRole('button', { name: '상태 새로고침' }))
  }
  await waitFor(() => expect(screen.queryByRole('region', { name: '방송 음성 합성 기록' })).toBeNull())
  expect(screen.queryByText(/키가 거부됐습니다/)).toBeNull()
  expect(calls).toHaveLength(denial === 'demoted' ? 1 : 2)
})

it('drops a late health result after an account switch', async () => {
  let answer!: (data: unknown) => void
  const calls = stub(() => new Promise(resolve => { answer = resolve }))
  const screen = mount()
  fireEvent.click(screen.getByRole('button', { name: /음성 합성 상태/ }))
  await waitFor(() => expect(calls).toEqual([{ action: 'health' }]))
  await act(async () => { bumpSessionEpoch(); answer(voiceHealth) })
  expect(screen.queryByRole('region', { name: '방송 음성 합성 기록' })).toBeNull()
  expect(screen.queryByText(/키가 거부됐습니다/)).toBeNull()
})
