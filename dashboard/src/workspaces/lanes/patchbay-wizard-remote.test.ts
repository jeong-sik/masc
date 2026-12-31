// @vitest-environment jsdom
import { act, fireEvent, render } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import {
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
} from '../../test-support/lane-addons-graphql'
import { PatchbayTriggerWizard } from './patchbay-trigger-wizard'
import { jsonResponse, multiPortWebhookDecl, setUpWebhooks, triggerEditor } from './patchbay-webhooks.test-fixture'

describe('the sending service, set up from the wizard', () => {
  setUpWebhooks()

  it('starts and stops the scoped HTTPS tunnel in Step 3 and upgrades the displayed endpoint URL and curl snippet', async () => {
    const installationId = 'kitchen:radio'
    const editor = triggerEditor()
    const baseDoc = {
      file_name: 'webhook.toml',
      source_path: '/cfg/lane-addons/webhook.toml',
      source_text: `id = "${installationId}"\nrun_id = "ops"\noperator_authority = true\n`,
      source_revision: 'a'.repeat(64),
      installation_id: installationId,
      enabled: true,
      run_id: 'ops',
      binding: { sources: [] },
      validation: { valid: true, messages: [] },
      webhook_ports: [],
    }
    const stoppedStatus = {
      state: 'stopped',
      provider: null,
      public_origin: null,
      configured_public_origin: null,
      effective_public_origin: null,
      effective_source: 'none',
      local_target: null,
      started_at: null,
      last_error: null,
      scope: 'POST /api/v1/lane-webhooks/<installation>/<binding>',
      available_providers: [
        { id: 'cloudflared', label: 'Cloudflare Quick Tunnel', installed: true, install_hint: 'brew install cloudflared' },
        { id: 'tailscale_funnel', label: 'Tailscale Funnel', installed: false, install_hint: 'https://tailscale.com/download' },
      ],
    }
    const runningStatus = {
      ...stoppedStatus,
      state: 'running',
      provider: 'cloudflared',
      public_origin: 'https://quick-demo-42.trycloudflare.com',
      effective_public_origin: 'https://quick-demo-42.trycloudflare.com',
      effective_source: 'tunnel',
      local_target: 'http://127.0.0.1:8935',
      started_at: 1734000000,
    }
    let tunnelStarted = false
    let statusUnavailable = false
    vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval'] })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonResponse(laneAddonDeclarationRelayData(baseDoc))
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        return editor.edit(init)
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_text: JSON.parse(String(init?.body)).source_text, webhook_ports: editor.ports, source_revision: 'rev-2' },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-credentials')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as {
          installation_id: string
          binding_id: string
        }
        return jsonResponse({
          state: 'provisioned',
          installation_id: body.installation_id,
          binding_id: body.binding_id,
        })
      }
      if (method === 'GET' && url.endsWith('/api/v1/lane-addons/webhook-tunnel')) {
        if (statusUnavailable) return jsonResponse({ error: "unavailable" }, 503)
        return jsonResponse(tunnelStarted ? runningStatus : stoppedStatus)
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-tunnel/start')) {
        tunnelStarted = true
        return jsonResponse(runningStatus)
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-tunnel/stop')) {
        tunnelStarted = false
        return jsonResponse(stoppedStatus)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[{ ...multiPortWebhookDecl, installationId }]}
        loading=${false}
        preferredInstallationId=${installationId}
        keepers=${['alice']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
        onWireCable=${async (fromJack: string, toJack: string) => ({ state: 'saved', patchName: 'ops-flow', patchEnabled: true, fromJack, toJack })}
      />
    `)

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
    await view.findByTestId('pb-wiz-tunnel-start')
    expect(view.getByTestId('pb-trigger-wizard-done')).not.toBeNull()

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-tunnel-start')) })
    expect(view.getByTestId('pb-wiz-endpoint-url').textContent).toContain('https://quick-demo-42.trycloudflare.com/api/v1/lane-webhooks/kitchen:radio/')
    expect(view.getByTestId('pb-wiz-command').textContent).toContain('https://quick-demo-42.trycloudflare.com/api/v1/lane-webhooks/kitchen:radio/')
    expect(view.getByTestId('pb-wiz-tunnel-panel').textContent).toContain('대시보드·MCP·관리 API는 차단')

    // The tunnel process dies. Nobody presses a button.
    tunnelStarted = false
    await act(async () => { await vi.advanceTimersByTimeAsync(10_000) })
    expect(view.getByTestId('pb-wiz-endpoint-url').textContent).not.toContain('trycloudflare.com')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-tunnel-start')) })
    expect(view.getByTestId('pb-wiz-endpoint-url').textContent).toContain('trycloudflare.com')

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-tunnel-stop')) })
    expect(view.getByTestId('pb-wiz-endpoint-url').textContent).not.toContain('trycloudflare.com')
    expect(view.getByTestId('pb-wiz-tunnel-start')).not.toBeNull()

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-tunnel-start')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    statusUnavailable = true
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
    await view.findByTestId('pb-wiz-tunnel-error')
    expect(view.getByTestId('pb-wiz-endpoint-url').textContent).not.toContain('trycloudflare.com')
    expect(view.getByTestId('pb-wiz-command').textContent).not.toContain('trycloudflare.com')
  })

  function renderRemoteWizard(active = true, unconfirmedOn?: number) {
    const editor = triggerEditor()
    const baseDoc = {
      file_name: 'webhook.toml',
      source_path: '/cfg/lane-addons/webhook.toml',
      source_text: 'id = "webhook"\nrun_id = "ops"\noperator_authority = true\n',
      source_revision: 'a'.repeat(64),
      installation_id: 'webhook',
      enabled: true,
      run_id: 'ops',
      binding: { sources: [] },
      validation: { valid: true, messages: [] },
      webhook_ports: [],
    }
    const registerPayloads: Record<string, unknown>[] = []
    let secondTeamReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.endsWith('/lane-addons/webhooks?installation_id=webhook')) {
        return editor.inventory('webhook', 'ops', 'rev-remote-1')
      }
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonResponse(laneAddonDeclarationRelayData(baseDoc))
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        return editor.edit(init)
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_text: JSON.parse(String(init?.body)).source_text, webhook_ports: editor.ports, source_revision: 'rev-remote-1' },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-credentials')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as {
          installation_id: string
          binding_id: string
        }
        return jsonResponse({
          state: 'provisioned',
          installation_id: body.installation_id,
          binding_id: body.binding_id,
        })
      }
      if (method === 'GET' && url.endsWith('/api/v1/lane-addons/webhook-tunnel')) {
        return jsonResponse({
          state: 'running',
          provider: 'cloudflared',
          public_origin: 'https://auto-gh-42.trycloudflare.com',
          configured_public_origin: null,
          effective_public_origin: 'https://auto-gh-42.trycloudflare.com',
          effective_source: 'tunnel',
          local_target: 'http://127.0.0.1:8935',
          started_at: 1734000000,
          last_error: null,
          scope: 'POST /api/v1/lane-webhooks/<installation>/<binding>',
          available_providers: [
            { id: 'cloudflared', label: 'Cloudflare Quick Tunnel', installed: true, install_hint: 'brew install cloudflared' },
          ],
        })
      }
      if (method === 'GET' && url.includes('webhook-remote/targets?protocol=linear_v1')) {
        const second = url.includes('keeper=bob')
        if (second && ++secondTeamReads === 1) return jsonResponse({ error: 'unavailable' }, 503)
        return jsonResponse({
          supported: true, provider: 'linear', protocol: 'linear_v1',
          public_origin: 'https://webhooks.example.test', repositories: [],
          credentials: ['alice', 'bob'].map((keeper) => ({ kind: 'keeper', keeper, label: keeper })),
          default_events: ['Issue'], available_events: ['Issue', 'Comment'],
          teams: [{ id: second ? 'team-2' : 'team-1', name: 'Demo', key: 'D' }],
          teams_error: null,
        })
      }
      if (method === 'GET' && url.startsWith('/api/v1/lane-addons/webhook-remote/targets?protocol=github_v1')) {
        return jsonResponse({
          supported: true,
          provider: 'github',
          protocol: 'github_v1',
          public_origin: 'https://auto-gh-42.trycloudflare.com',
          repositories: [{ slug: 'jeong-sik/masc', name: 'masc', id: 'repo-1' }],
          credentials: [{ kind: 'repositories_token', keeper: null, label: '서버 Repositories 토큰 (runtime.toml)' }],
          default_events: ['push', 'pull_request', 'issues'],
          available_events: ['push', 'pull_request', 'issues', 'release'],
          teams: [],
          teams_error: null,
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-remote/register')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        registerPayloads.push(body)
        if (registerPayloads.length === unconfirmedOn) {
          return jsonResponse({
            error: 'Check the receiving URL before retrying.',
            code: 'registration_unconfirmed',
            remote_status: 201,
          }, 502)
        }
        if (body.provider === 'linear') return jsonResponse({
          provider: 'linear', remote_id: 'linear-1', target_label: 'Linear',
          endpoint_url: 'https://webhooks.example.test/api/v1/lane-webhooks/webhook/linear',
          events: ['Issue'], active, manage_url: null,
        }, 201)
        return jsonResponse({
          provider: 'github',
          remote_id: '778899',
          target_label: 'jeong-sik/masc',
          endpoint_url: 'https://auto-gh-42.trycloudflare.com/api/v1/lane-webhooks/webhook/github-events',
          events: ['push', 'pull_request', 'issues'],
          active,
          manage_url: 'https://github.com/jeong-sik/masc/settings/hooks/778899',
        }, 201)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        keepers=${['alice']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
        onWireCable=${async (fromJack: string, toJack: string) => ({ state: 'saved', patchName: 'ops-flow', patchEnabled: true, fromJack, toJack })}
      />
    `)

    return { view, registerPayloads, editor }
  }

  it.each(['occupied', 'missing', 'appeared', 'changed', 'leave', 'read denied', 'write denied'] as const)(
    'recovers an uncertain rotation without reusing the old key or replaying delivery (%s)', async scenario => {
      const { view, registerPayloads, editor } = renderRemoteWizard()
      await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
      const remote = await view.findByTestId('pb-wiz-remote-submit')
      await act(async () => { fireEvent.click(remote) })
      expect(view.getByTestId('pb-wiz-remote-receipt').textContent).toContain('#778899')
      const example = () => view.getByTestId('pb-wiz-command').textContent
      const blank = example()
      const instructions = () => view.queryByRole('list', { name: '발신자 설정 순서' })
      expect(instructions()).toBeTruthy()
      fireEvent.click(view.getByTestId('pb-wiz-fill-secret'))
      expect(example()).not.toBe(blank)
      fireEvent.click(view.getByTestId('pb-wiz-replace-secret-toggle'))
      const input = view.getByTestId('pb-wiz-replace-secret-input') as HTMLInputElement
      const draft = 'new-fixture-key'
      fireEvent.input(input, { target: { value: draft } })
      const submit = async () => act(async () => { fireEvent.submit(input.form!) })
      const writes: { key: string; create_only?: boolean; expected_source_revision: string }[] = []
      let reads = 0
      let resume!: () => void
      const waiting = new Promise<void>(resolve => { resume = resolve })
      const respond = globalThis.fetch
      globalThis.fetch = vi.fn<typeof fetch>(async (target, init) => {
        if (String(target).endsWith('/webhooks?installation_id=webhook')) {
          reads++
          if (scenario === 'leave' && reads === 2) await waiting
          if (scenario === 'read denied' && reads === 2) return jsonResponse({ error: 'forbidden' }, 403)
          const revision = scenario === 'changed' && reads === 2 ? 'rev-remote-2' : 'rev-remote-1'
          const missing = scenario === 'missing' || (scenario === 'appeared' && reads === 1)
          return editor.inventory('webhook', 'ops', revision, missing ? 'missing' : 'ready')
        }
        if (String(target).endsWith('/webhook-credentials') && init?.method === 'POST') {
          writes.push(JSON.parse(String(init.body)))
          if (writes.length === 1) {
            if (scenario === 'write denied') return jsonResponse({ code: 'credential_exists', error: 'forbidden' }, 403)
            if (scenario === 'missing') throw new TypeError('response lost')
            return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'another' })
          }
        }
        return respond(target, init)
      })

      await submit()
      if (scenario === 'write denied') {
        expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
        expect(view.queryByTestId('pb-wiz-replace-secret-input')).toBeNull()
        expect(writes).toHaveLength(1)
        expect(registerPayloads).toHaveLength(1)
        return
      }
      expect(view.getByTestId('pb-wiz-replace-secret-input')).toBe(input)
      expect(input.value).toBe(draft)
      expect(input.type).toBe('password')
      expect(view.queryByTestId('pb-wiz-fill-secret')).toBeNull()
      expect(view.queryByTestId('pb-wiz-clear-secret')).toBeNull()
      expect(view.queryByTestId('pb-wiz-remote-register')).toBeNull()
      expect(view.queryByTestId('pb-wiz-test-poke')).toBeNull()
      expect(view.queryByTestId('pb-wiz-command')).toBeNull()
      expect(instructions()).toBeNull()
      await submit()
      expect(reads).toBe(0)
      const inspect = view.getByRole('button', { name: '키 상태만 확인' })
      await act(async () => { fireEvent.click(inspect); fireEvent.click(inspect) })
      expect(reads).toBe(1)
      expect(writes).toHaveLength(1)
      expect(instructions()).toBeNull()
      expect(view.queryByTestId('pb-wiz-command')).toBeNull()
      expect(view.queryByTestId('pb-wiz-test-poke')).toBeNull()
      await submit()
      expect(reads).toBe(2)
      if (scenario === 'leave') {
        await act(async () => { window.dispatchEvent(new Event('pagehide')); resume(); await waiting })
        expect(input.value).toBe('')
      }
      if (scenario === 'occupied' || scenario === 'missing') {
        expect(writes).toHaveLength(2)
        expect(writes[1]).toMatchObject({ key: draft, expected_source_revision: 'rev-remote-1' })
        expect(writes[1]?.create_only).toBe(scenario === 'missing' ? true : undefined)
        expect(view.getByTestId('pb-wiz-test-poke')).toBeTruthy()
        expect(instructions()).toBeTruthy()
        expect(view.queryByTestId('pb-wiz-remote-receipt')).toBeNull()
        fireEvent.click(view.getByTestId('pb-wiz-fill-secret'))
        expect(example()).toContain(draft)
      } else {
        expect(writes).toHaveLength(1)
        expect(view.queryByTestId('pb-wiz-test-poke')).toBeNull()
        if (scenario === 'changed' || scenario === 'read denied') {
          expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
        }
        if (scenario === 'appeared') expect(input.value).toBe(draft)
      }
      expect(registerPayloads).toHaveLength(1)
    },
  )

  it.each(['register', 'replace'] as const)('serializes Step 3 mutations when %s starts first', async first => {
    const { view } = renderRemoteWizard()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
    await view.findByTestId('pb-wiz-remote-submit')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-replace-secret-toggle')) })
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-replace-secret-input'), { target: { value: 'synthetic-fixture-only' } })
    })

    const calls: string[] = []
    const respond = globalThis.fetch
    let finish!: () => void
    const pause = new Promise<void>(resolve => { finish = resolve })
    globalThis.fetch = vi.fn<typeof fetch>(async (input, init) => {
      if (init?.method === 'POST') {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
        calls.push(url.endsWith('/register') ? 'register' : 'replace')
        await pause
      }
      return respond(input, init)
    })
    const register = view.getByTestId('pb-wiz-remote-submit') as HTMLButtonElement
    const replace = view.getByTestId('pb-wiz-replace-secret-form').querySelector<HTMLButtonElement>('button[type="submit"]')!
    const buttons = first === 'register' ? [register, replace] : [replace, register]
    try {
      await act(async () => {
        // Submit twice and try the other action before React re-renders.
        for (const button of [...buttons, buttons[0]!]) fireEvent.submit(button.form!)
      })
      expect(calls).toEqual([first])
      expect(register.disabled).toBe(true)
      expect(replace.disabled).toBe(true)
      expect((view.getByTestId('pb-wiz-add-another') as HTMLButtonElement).disabled).toBe(true)
    } finally {
      await act(async () => { finish(); await pause })
    }
    expect((view.getByTestId('pb-wiz-add-another') as HTMLButtonElement).disabled).toBe(false)
    expect(first === 'register' ? replace.disabled : register.disabled).toBe(false)
  })

  it('auto-registers a GitHub webhook from Step 3 without sending secret or URL from the browser', async () => {
    const { view, registerPayloads } = renderRemoteWizard()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
    await view.findByTestId('pb-wiz-remote-submit')
    expect(view.getByTestId('pb-wiz-remote-register')).not.toBeNull()
    expect((view.getByTestId('pb-wiz-remote-repo') as HTMLInputElement).value).toBe('jeong-sik/masc')

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-remote-submit')) })
    expect(registerPayloads).toHaveLength(1)
    expect(registerPayloads[0]?.provider).toBe('github')
    expect(registerPayloads[0]?.repo_slug).toBe('jeong-sik/masc')
    expect(registerPayloads[0]?.expected_source_revision).toBe('rev-remote-1')
    expect(registerPayloads[0]?.secret).toBeUndefined()
    expect(registerPayloads[0]?.url).toBeUndefined()
    expect(view.getByTestId('pb-wiz-remote-receipt').textContent).toContain('#778899')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-remote-submit')) })
    expect(registerPayloads).toHaveLength(1)
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-remote-repo'), { target: { value: 'other/demo' } })
    })
    expect((view.getByTestId('pb-wiz-remote-submit') as HTMLButtonElement).disabled).toBe(false)
  })

  it('keeps a prior hook distinct after a changed subscription gets no receipt', async () => {
    const { view, registerPayloads } = renderRemoteWizard(true, 2)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
    await view.findByTestId('pb-wiz-remote-submit')
    const submit = view.getByTestId('pb-wiz-remote-submit') as HTMLButtonElement
    await act(async () => { fireEvent.click(submit) })
    const release = view.getByRole('button', { name: 'release' })
    await act(async () => { fireEvent.click(release) })
    await act(async () => {
      fireEvent.click(submit)
      fireEvent.click(submit)
    })
    expect(registerPayloads).toHaveLength(2)
    expect(registerPayloads[1]?.events).toContain('release')
    expect(view.getByTestId('pb-wiz-remote-error')).not.toBeNull()
    expect(view.getByTestId('pb-wiz-remote-receipt').getAttribute('data-tone')).toBe('warn')
    expect(submit.disabled).toBe(false)

    await act(async () => { fireEvent.click(release) })
    expect(view.queryByTestId('pb-wiz-remote-error')).toBeNull()
    expect(view.getByTestId('pb-wiz-remote-receipt').getAttribute('data-tone')).toBe('ok')
    expect(submit.disabled).toBe(true)
    expect(registerPayloads).toHaveLength(2)
  })

  it('distinguishes a created but inactive remote webhook from a working registration', async () => {
    const { view } = renderRemoteWizard(false)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
    await view.findByTestId('pb-wiz-remote-submit')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-remote-submit')) })
    const receipt = view.getByTestId('pb-wiz-remote-receipt')
    expect(receipt.getAttribute('data-tone')).toBe('warn')
    expect(receipt.textContent).toContain('비활성')
    expect(receipt.textContent).toContain('#778899')
  })

  it.each([true, false])('sends only the selected Linear scope after switching teams (public %s)', async all => {
    const { view, registerPayloads } = renderRemoteWizard()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-linear')) })
    await view.findByTestId('pb-wiz-remote-submit')
    fireEvent.click(view.getByText('특정 팀 선택'))
    expect((view.getByTestId('pb-wiz-remote-team-select') as HTMLSelectElement).value).toBe('team-1')
    expect(view.queryByTestId('pb-wiz-replace-secret-form')).not.toBeNull()
    if (all) fireEvent.click(view.getByText('모든 공개 팀'))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-remote-submit')) })
    expect(registerPayloads).toHaveLength(1)
    expect(registerPayloads[0]).toMatchObject({ provider: 'linear', all_public_teams: all })
    expect(view.queryByTestId('pb-wiz-replace-secret-form')).toBeNull()
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).not.toContain('발급된 키 등록 필요')
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).not.toContain('New webhook')
    if (all) expect(registerPayloads[0]).not.toHaveProperty('team_id')
    else expect(registerPayloads[0]?.team_id).toBe('team-1')
  })

  it('allows retrying a transient provisioning failure without displaying a temporary key', async () => {
    const { view } = renderRemoteWizard()
    const respond = globalThis.fetch
    const keys: string[] = []
    globalThis.fetch = vi.fn<typeof fetch>(async (input, init) => {
      if (init?.method === 'POST' && String(input).endsWith('/webhook-credentials')) {
        keys.push(JSON.parse(String(init.body)).key)
        if (keys.length === 1) return jsonResponse({ error: 'temporary lock' }, 503)
      }
      return respond(input, init)
    })
    fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook'))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-linear')) })
    const retry = await view.findByRole('button', { name: '서명 키 다시 저장 후 연결' })
    expect(keys[0]).toBeTruthy()
    expect(view.queryByText('키 복사')).toBeNull()
    expect(view.container.textContent).not.toContain(keys[0])
    await act(async () => { fireEvent.click(retry) })
    expect(keys).toEqual([keys[0], keys[0]])
    expect(view.queryByRole('button', { name: /서명 키 다시 저장/ })).toBeNull()
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('발급된 키 등록 필요')
    expect(view.queryByText('키 복사')).toBeNull()
  })

  it('keeps the existing key pending when Linear creation cannot be confirmed', async () => {
    const { view, registerPayloads } = renderRemoteWizard(true, 1)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-linear')) })
    await view.findByTestId('pb-wiz-remote-submit')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-remote-submit')) })
    expect(registerPayloads).toHaveLength(1)
    expect(view.queryByTestId('pb-wiz-replace-secret-form')).not.toBeNull()
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('발급된 키 등록 필요')
  })

  it('does not reuse a previous Linear team list after a failed change of Keeper', async () => {
    const { view, registerPayloads } = renderRemoteWizard()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-linear')) })
    await view.findByTestId('pb-wiz-remote-submit')
    await act(async () => { fireEvent.click(view.getByText('특정 팀 선택')) })
    expect((view.getByTestId('pb-wiz-remote-team-select') as HTMLSelectElement).value).toBe('team-1')
    await act(async () => {
      fireEvent.change(view.getByTestId('pb-wiz-remote-credential'), { target: { value: 'keeper:bob' } })
    })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-remote-submit')) })
    expect(registerPayloads).toHaveLength(0)
    expect(view.queryByTestId('pb-wiz-remote-team-select')).toBeNull()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-remote-retry')) })
    expect((view.getByTestId('pb-wiz-remote-team-select') as HTMLSelectElement).value).toBe('')
    expect((view.getByTestId('pb-wiz-remote-submit') as HTMLButtonElement).disabled).toBe(true)
    await act(async () => {
      fireEvent.change(view.getByTestId('pb-wiz-remote-team-select'), { target: { value: 'team-2' } })
    })
    expect((view.getByTestId('pb-wiz-remote-submit') as HTMLButtonElement).disabled).toBe(false)
  })
})
