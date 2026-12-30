// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import {
  isKeeperMemoryInternalsGqlUrl,
  keeperMemoryInternalsFromLegacy,
  keeperMemoryKeeper,
} from '../../test-support/keeper-memory-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor, within } from '@testing-library/react'
import { gqlScheduledAutomationPageData, isScheduledAutomationPageRead } from '../../test-support/gate-graphql'
import { openService } from '../../test-support/keeper-services'
import { openKeeperSettings, RoutedScreen } from '../../test-support/routed-screen'
import { navigate, resetRouterForTests } from '../../routes/router'
import { shellToasts } from '../../shell/shell-state'
import { KeeperConfigTab } from './keeper-config-tab'
import { setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the settings that a link opens', () => {
  setUpKeeperScreens()

  it('keeps an unsaved setting while a service is turned off and another one signs in', async () => {
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/api/v1/config/schema')) {
        return json({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: {
            target: 'keeper:code-reviewer-sister',
            keeper: 'code-reviewer-sister',
            file_exists: true,
            file_sha256: 'deadbeef1234',
            categories: [{ id: 'autonomy', title: 'Autonomy', field_count: 1, fields: [{ table: 'keeper', key: 'activation_mode', full_key: 'keeper.activation_mode', type: 'enum', current_value: 'manual', default_value: 'manual', provenance: 'keeper', value_state: 'written_unshipped', reload_scope: 'next_turn', secret: false, writable: true, description: 'mode', enum_values: ['manual', 'autonomous'] }] }],
          },
        })
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return json({
          keeper: new URL(url, 'http://localhost').searchParams.get('keeper'),
          providers: [
            { provider: 'github', provider_label: 'GitHub', attached: true, enabled: true, tools: ['gh_pr'] },
            { provider: 'slack', provider_label: 'Slack', attached: false, login_kept_here: true },
          ],
        })
      }
      if (url.includes('/identity-switch')) return json({
        ok: true, keeper: 'code-reviewer-sister', provider: 'github', enabled: false,
      })
      if (url.includes('/oauth-login')) return json({ authorize_url: 'https://slack.com/oauth/v2/authorize?client_id=123' })
      // The Config tab's schedules, webhooks, and messenger cards: this Keeper has none.
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      if (url.endsWith('/composite')) return json({ secret_projection: { error: null, saved_env: [] } })
      if (url.endsWith('/webhooks')) return json({ keeper: 'code-reviewer-sister', complete: true, connections: [] })
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({}, keeperMemoryKeeper(url)))
      }
      if (url.includes('/graphql')) return json({ data: { gateConnectors: [] } })
      if (url.includes('/auth/keepers/slack-guests')) return json({ grants: [], invitations: [], owner: { state: 'unregistered' } })
      return json({ entries: [], turns: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const cfg = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(cfg.getByLabelText('언제 일하나')).toBeTruthy())
    const select = cfg.getByLabelText('언제 일하나') as HTMLSelectElement
    select.value = 'autonomous'
    fireEvent(select, new Event('change', { bubbles: true }))
    expect(cfg.container.textContent).toContain('저장하지 않은 변경 1개')

    openKeeperSettings('code-reviewer-sister', 'services')
    fireEvent.click(await cfg.findByRole('switch', { name: 'GitHub 사용' }))
    await waitFor(() =>
      expect(shellToasts.value.some((t) => t.tone === 'success' && t.message.includes('GitHub 비활성화'))).toBe(true),
    )
    expect(cfg.container.querySelector('[role="alert"]')).toBeNull()

    expect(cfg.queryByRole('button', { name: 'Slack 연결' })).toBeNull()
    fireEvent.click(cfg.getByRole('button', { name: /서비스 추가/ }))
    const search = cfg.getByRole('searchbox', { name: '추가할 서비스 검색' })
    fireEvent.input(search, { target: { value: 'missing' } })
    expect(cfg.queryByRole('button', { name: 'Slack 연결' })).toBeNull()
    expect(within(cfg.getByRole('list', { name: '추가할 서비스' })).queryAllByRole('button')).toHaveLength(0)
    fireEvent.input(search, { target: { value: 'slAcK' } })
    await openService(cfg.container, 'Slack')
    const settings = cfg.getByRole('button', { name: 'Slack 앱 설정' })
    fireEvent.click(settings)
    const client = cfg.getByLabelText('OAuth Client ID')
    expect(document.activeElement).toBe(client)
    fireEvent.keyDown(client, { key: 'Escape', isComposing: true })
    expect(document.activeElement).toBe(client)
    fireEvent.keyDown(client, { key: 'Escape' })
    expect(document.activeElement).toBe(settings)
    fireEvent.click(cfg.getByRole('button', { name: 'Slack 연결' }))
    await waitFor(() => {
      const link = cfg.getByRole('link', { name: 'OAuth 인증 페이지 열기 ↗' }) as HTMLAnchorElement
      expect(link.href).toBe('https://slack.com/oauth/v2/authorize?client_id=123')
      expect(link.rel).toBe('noopener noreferrer')
    })
    // Draft change must still be preserved when switching back to runtime config!
    openKeeperSettings('code-reviewer-sister')
    expect(cfg.container.textContent).toContain('저장하지 않은 변경 1개')
    expect((cfg.getByLabelText('언제 일하나') as HTMLSelectElement).value).toBe('autonomous')
  })

  it('honors ?section=sandbox on KeeperConfigTab initial load without snapping back after reload or CAS save', async () => {
    navigate('/keepers/code-reviewer-sister/config?section=sandbox')
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let schemaCalls = 0
    let readable = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/config/schema')) {
        if (!readable) return new Response('{}', { status: 503 })
        schemaCalls += 1
        return json({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: {
            target: 'keeper:code-reviewer-sister',
            keeper: 'code-reviewer-sister',
            file_exists: true,
            file_sha256: `sha-${schemaCalls}`,
            categories: [
              {
                id: 'autonomy',
                title: 'Autonomy',
                field_count: 1,
                fields: [{
                  table: 'keeper',
                  key: 'activation_mode',
                  full_key: 'keeper.activation_mode',
                  type: 'enum',
                  current_value: schemaCalls >= 3 ? 'autonomous' : 'manual',
                  default_value: 'manual',
                  provenance: 'keeper',
                  value_state: 'written_unshipped',
                  reload_scope: 'next_turn',
                  secret: false,
                  writable: true,
                  description: 'Activation mode',
                  enum_values: ['manual', 'autonomous'],
                }],
              },
              {
                id: 'sandbox_infra',
                title: 'Sandbox, microVM & SSH',
                field_count: 1,
                fields: [{
                  table: 'keeper',
                  key: 'sandbox_backend',
                  full_key: 'keeper.sandbox_backend',
                  type: 'enum',
                  current_value: 'remote_ssh',
                  default_value: 'apple_container',
                  provenance: 'keeper',
                  value_state: 'written_unshipped',
                  reload_scope: 'restart_required',
                  secret: false,
                  writable: true,
                  description: 'Sandbox backend',
                  enum_values: ['apple_container', 'remote_ssh'],
                }],
              },
            ],
          },
        })
      }
      if (url.includes('/api/v1/config/patch') && init?.method === 'POST') {
        return json({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 2,
          data: {
            applied: true,
            dry_run: false,
            target: 'keeper:code-reviewer-sister',
            changed: true,
            before_sha256: 'sha-2',
            new_sha256: 'sha-3',
            snapshot_id: 'snap-1',
            reload_scope: 'next_turn',
            unified_diff: '-activation_mode = "manual"\n+activation_mode = "autonomous"',
            validation_warnings: [],
          },
        })
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return json({ keeper: new URL(url, 'http://localhost').searchParams.get('keeper'), providers: [] })
      }
      return json({})
    }))

    try {
      const cfg = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
      // The address asks for the sandbox, so that group takes the focus.
      const sandboxGroup = () => cfg.getByLabelText('keeper.sandbox_backend').closest('[data-group]')
      await waitFor(() => expect(document.activeElement).toBe(sandboxGroup()))

      // A reload or a save must not pull the person back to it.
      const refresh = cfg.getByRole('button', { name: '설정 새로고침' })
      refresh.focus()
      fireEvent.click(refresh)
      await waitFor(() => expect(cfg.container.querySelector('[data-revision]')?.getAttribute('data-revision')).toBe('sha-2'))
      expect(schemaCalls).toBe(2)
      expect(document.activeElement).not.toBe(sandboxGroup())

      const select = cfg.getByLabelText('언제 일하나') as HTMLSelectElement
      select.value = 'autonomous'
      fireEvent(select, new Event('change', { bubbles: true }))
      await waitFor(() => {
        expect((cfg.getByRole('button', { name: '저장' }) as HTMLButtonElement).disabled).toBe(false)
      })
      fireEvent.click(cfg.getByRole('button', { name: '저장' }))
      await waitFor(() => expect(cfg.container.querySelector('[data-revision]')?.getAttribute('data-revision')).toBe('sha-3'))
      expect(schemaCalls).toBe(3)
      expect(document.activeElement).not.toBe(sandboxGroup())

      // The settings leave the page when they cannot be read after a save. Read again, they still do not pull.
      readable = false
      fireEvent.change(cfg.getByLabelText('언제 일하나'), { target: { value: 'manual' } })
      await waitFor(() => expect((cfg.getByRole('button', { name: '저장' }) as HTMLButtonElement).disabled).toBe(false))
      fireEvent.click(cfg.getByRole('button', { name: '저장' }))
      await waitFor(() => expect(cfg.container.querySelector('[data-group]')).toBeNull())
      readable = true
      // It has this name again once the failed read is over.
      fireEvent.click(await cfg.findByRole('button', { name: '설정 새로고침' }))
      await waitFor(() => expect(cfg.container.querySelector('[data-group]')).not.toBeNull())
      expect(document.activeElement).not.toBe(sandboxGroup())

      act(() => { navigate('/keepers/code-reviewer-sister/config') })
      act(() => { navigate('/keepers/code-reviewer-sister/config?section=sandbox') })
      await waitFor(() => expect(document.activeElement).toBe(sandboxGroup()))
    } finally {
      act(() => { resetRouterForTests() })
    }
  })
})
