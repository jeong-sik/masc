import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { AddonRadioVoices } from './addon-radio-voices'
import type { StationSettings } from './radio-station-settings'
import type { LaneAddonInstanceRow } from './types'

const instance: LaneAddonInstanceRow = {
  instance_id: 'radio-lab', incarnation: 'radio-lab', addon_id: 'studio-fm', title: 'Radio',
  revision: 'installed', run_id: 'station', phase: { kind: 'attached' }, runtime_presence: 'live', stopping: false,
  action_schema: null, observation_seq: 1, rows_count: 0,
  package: { id: 'studio-fm', ui_category: 'voice_media', exported_tools: ['radio_speak', 'radio_status'] },
}
const revision = 'a'.repeat(64)
const station: StationSettings = {
  revision,
  settings: [
    { key: 'name', kind: 'text', value: '연습실' },
    { key: 'prefer_auto_sources', kind: 'boolean', value: true },
    { key: 'song_cooldown_hours', kind: 'integer', value: 30 },
  ],
}

type Call = { action: string; [key: string]: unknown }
const noVoices = { status: 'failed_before_effect', result: { code: 'unknown_tool', message: 'Unknown radio tool' } }
function stub(handle: (args: Call) => unknown) {
  const calls: Call[] = []
  vi.stubGlobal('fetch', vi.fn(async (url: string, init: RequestInit) => {
    expect(url).toBe('/api/v1/lane-addons/operator')
    const request = JSON.parse(String(init.body))
    expect(request).toMatchObject({ mode: 'invoke' })
    if (request.arguments.tool !== 'radio_settings') return Response.json(noVoices)
    calls.push(request.arguments.arguments)
    return Response.json(handle(request.arguments.arguments))
  }))
  return calls
}

async function open() {
  const screen = render(html`<${AddonRadioVoices} instance=${instance} epoch=${currentSessionEpoch()} />`)
  fireEvent.click(screen.getByRole('button', { name: /방송국 설정/ }))
  return screen
}

beforeEach(() => { authSession.value = makeSignedInSession() })
afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

it('sends only the changed values with the revision it read', async () => {
  const calls = stub(args => ({ status: 'confirmed', result: args.action === 'status' ? station : {
    revision: 'c'.repeat(64),
    settings: station.settings.map(item => {
      const change = (args.values as Record<string, unknown>[]).find(value => value.key === item.key)
      return change ? { ...item, value: change[item.kind] } : item
    }),
  } }))
  const screen = await open()
  const save = await screen.findByRole('button', { name: '설정 저장' })
  expect(save).toHaveProperty('disabled', true)
  fireEvent.click(screen.getByLabelText('prefer_auto_sources'))
  fireEvent.change(screen.getByLabelText('song_cooldown_hours'), { target: { value: '12' } })
  fireEvent.click(screen.getByRole('button', { name: '설정 2개 저장' }))
  await screen.findByText(/저장했습니다/)
  expect(calls).toEqual([{ action: 'status' },
    { action: 'save', revision, values: [{ key: 'prefer_auto_sources', boolean: false },
      { key: 'song_cooldown_hours', integer: 12 }] }])
  expect(screen.getByLabelText('prefer_auto_sources')).toHaveProperty('checked', false)
  expect(screen.getByRole('button', { name: '설정 저장' })).toHaveProperty('disabled', true)
})

it('keeps an unsaved value while the voice settings are open', async () => {
  const calls = stub(() => ({ status: 'confirmed', result: station }))
  const screen = await open()
  fireEvent.change(await screen.findByLabelText('name'), { target: { value: '새 이름' } })
  fireEvent.click(screen.getByRole('button', { name: /목소리 설정/ }))
  fireEvent.click(screen.getByRole('button', { name: /방송국 설정/ }))
  expect(screen.getByLabelText('name')).toHaveProperty('value', '새 이름')
  expect(calls).toEqual([{ action: 'status' }])
})

it('holds a number it cannot read and names the key', async () => {
  const calls = stub(() => ({ status: 'confirmed', result: station }))
  const screen = await open()
  fireEvent.change(await screen.findByLabelText('song_cooldown_hours'), { target: { value: '1.5' } })
  expect(screen.getByRole('alert').textContent).toContain('song_cooldown_hours')
  expect(screen.getByRole('button', { name: '설정 저장' })).toHaveProperty('disabled', true)
  expect(calls).toEqual([{ action: 'status' }])
})

it('distinguishes an oversized integer and clears the error at the safe limit', async () => {
  const calls = stub(() => ({ status: 'confirmed', result: station }))
  const screen = await open()
  const field = await screen.findByLabelText('song_cooldown_hours')
  fireEvent.change(field, { target: { value: '9007199254740992' } })
  expect(field.getAttribute('aria-invalid')).toBe('true')
  expect(screen.getByRole('alert').textContent).toContain(String(Number.MAX_SAFE_INTEGER))
  expect(screen.getByRole('button', { name: '설정 저장' })).toHaveProperty('disabled', true)
  fireEvent.change(field, { target: { value: String(Number.MAX_SAFE_INTEGER) } })
  expect(screen.queryByRole('alert')).toBeNull()
  expect(screen.getByRole('button', { name: '설정 1개 저장' })).toHaveProperty('disabled', false)
  expect(calls).toEqual([{ action: 'status' }])
})

it('says which add-on to install when the worker has no settings tool', async () => {
  stub(() => ({ status: 'failed_before_effect', result: { code: 'unknown_tool', message: 'Unknown radio tool' } }))
  const screen = await open()
  expect((await screen.findByRole('alert')).textContent).toBe('방송국 설정을 지원하는 Radio Add-on을 설치해 주세요.')
})
