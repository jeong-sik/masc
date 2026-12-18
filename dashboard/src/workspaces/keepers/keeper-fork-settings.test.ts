import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperForkSettings } from './keeper-fork-settings'
import type { ForkSettingsView } from './keeper-fork-settings-api'

const operator = { kind: 'operator' } as const
const first = 'a'.repeat(64)
const second = 'b'.repeat(64)
const workspace = { base_path: '/work', masc_root: '/work/.masc' }

function view(overrides: Partial<ForkSettingsView> = {}): ForkSettingsView {
  return {
    schema: 'masc.keeper-fork-settings.v1', keeper: 'vesper', sha256: first, identity: 'bound', workspace,
    settings: { slots: 1, slack: { T1: ['C2'] }, discord: {}, panels: {} },
    rooms: {
      state: 'read', unreadable: 0, discord: [],
      slack: [
        { workspace: 'T1', workspace_name: 'Studio', channel: 'C1', channel_name: 'general' },
        { workspace: 'T1', workspace_name: 'Studio', channel: 'C2', channel_name: null },
      ],
    },
    ...overrides,
  }
}

function response(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
}

const checked = (el: HTMLElement) => (el as HTMLInputElement).checked
const disabled = (el: HTMLElement) => (el as HTMLButtonElement).disabled

function show() {
  return html`<${KeeperForkSettings} keeper="vesper" ownership=${operator} />`
}

beforeEach(() => {
  resetAuthStateForTests()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('Keeper fork settings', () => {
  it('saves a room the Keeper was spoken in against the version it read', async () => {
    const { rooms: _, ...entry } = view()
    const fetcher = vi.fn()
      .mockResolvedValueOnce(response(view()))
      .mockResolvedValueOnce(response({
        ...entry, sha256: second, changed: true, snapshot: 'keeper-forks-1-aaaaaaaaaaaa',
        settings: { slots: 1, slack: { T1: ['C2', 'C1'] }, discord: {}, panels: {} },
      }))
    vi.stubGlobal('fetch', fetcher)
    const card = render(show())
    const general = await card.findByRole('checkbox', { name: /#general/ })
    expect(checked(general)).toBe(false)
    expect(checked(card.getByRole('checkbox', { name: /C2/ }))).toBe(true)
    expect(disabled(card.getByRole('button', { name: '저장' }))).toBe(true)
    fireEvent.click(general)
    fireEvent.click(card.getByRole('button', { name: '저장' }))
    expect((await card.findByText(/저장했습니다/)).textContent).toContain('config/snapshots/keeper-forks-1-aaaaaaaaaaaa.toml')
    const [url, init] = fetcher.mock.calls[1] as [string, RequestInit]
    expect(url).toContain('/api/v1/keepers/vesper/forks/settings')
    expect(JSON.parse(String(init.body))).toEqual({
      expected_workspace: workspace, expected_sha256: first,
      settings: { slots: 1, slack: { T1: ['C2', 'C1'] }, discord: {}, panels: {} },
    })
    expect(checked(card.getByRole('checkbox', { name: /#general/ }))).toBe(true)
    expect(disabled(card.getByRole('button', { name: '저장' }))).toBe(true)
  })

  it('keeps the slots when the field is emptied', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(response(view())))
    const card = render(show())
    const slots = await card.findByRole('spinbutton')
    fireEvent.input(slots, { target: { value: '' } })
    expect(disabled(card.getByRole('button', { name: '저장' }))).toBe(true)
    fireEvent.input(slots, { target: { value: '0' } })
    expect(disabled(card.getByRole('button', { name: '저장' }))).toBe(false)
  })

  it('adds an id by hand and turns forks off by removing the entry', async () => {
    const fetcher = vi.fn().mockResolvedValueOnce(response(view({ rooms: { state: 'unavailable', detail: 'store busy' } })))
      .mockResolvedValueOnce(response({ error: 'fork_settings_stale', sha256: second }, 409))
    vi.stubGlobal('fetch', fetcher)
    const card = render(show())
    await card.findByText(/대화 기록을 읽지 못해/)
    fireEvent.input(card.getByLabelText('서버 ID'), { target: { value: ' G1 ' } })
    fireEvent.input(card.getByLabelText('채널 또는 스레드 ID'), { target: { value: 'TH1' } })
    fireEvent.click(card.getAllByRole('button', { name: '추가' })[1]!)
    expect(checked(card.getByRole('checkbox', { name: /TH1/ }))).toBe(true)
    fireEvent.click(card.getByRole('checkbox', { name: /Fork를 씁니다/ }))
    expect(card.getByText(/항목을 지웁니다/)).toBeTruthy()
    fireEvent.click(card.getByRole('button', { name: '저장' }))
    await card.findByText(/다른 곳에서 설정이 바뀌었습니다/)
    const [, init] = fetcher.mock.calls[1] as [string, RequestInit]
    expect(JSON.parse(String(init.body))).toEqual({ expected_workspace: workspace, expected_sha256: first, settings: null })
    expect(card.getByRole('button', { name: '다시 읽기' })).toBeTruthy()
  })

  it('shows a file the engine cannot read instead of a form', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(
      response({ error: 'fork_settings_unreadable', sha256: first, detail: 'keepers: slots must be nonnegative' }, 409)))
    const card = render(show())
    await waitFor(() => expect(card.getByRole('alert').textContent).toContain('slots must be nonnegative'))
    expect(card.queryByRole('button', { name: '저장' })).toBeNull()
  })

  it('requests nothing for a personal Keeper', () => {
    const fetcher = vi.fn()
    vi.stubGlobal('fetch', fetcher)
    const card = render(html`<${KeeperForkSettings} keeper="vesper" ownership=${{ kind: 'person' }} />`)
    expect(fetcher).not.toHaveBeenCalled()
    expect(card.container.querySelector('section')).toBeNull()
  })
})
