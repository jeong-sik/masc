// @vitest-environment jsdom
import { useState } from 'react'
import { act, createEvent, fireEvent, render } from '@testing-library/react'
import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import {
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
} from '../../test-support/lane-addons-graphql'
import { DeleteButtons } from './patchbay-header-buttons'
import { PatchbayWebhooksDrawer } from './patchbay-webhooks-drawer'
import { jsonResponse, multiPortWebhookDecl, setUpWebhooks } from './patchbay-webhooks.test-fixture'

describe('the webhook drawer', () => {
  setUpWebhooks()

  it('creates a new Webhook installation directly inside PatchbayWebhooksDrawer', async () => {
    const posted: Record<string, unknown>[] = []
    const id = '회의봇'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        posted.push(body)
        return jsonResponse({
          document: {
            file_name: `${id}.toml`,
            source_path: `/cfg/lane-addons/${id}.toml`,
            source_text: String(body.source_text),
            source_revision: 'b'.repeat(64),
            installation_id: id,
            enabled: true,
            run_id: 'prod',
            binding: { sources: [] },
            webhook_ports: [],
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: 'created', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onSelect = vi.fn()
    const onRefresh = vi.fn()
    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId="webhook"
        onSelectInstallation=${onSelect}
        onClose=${vi.fn()}
        onRefreshAll=${onRefresh}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-create-open'))
    })
    const form = view.getByTestId('pb-wh-create-form')
    const inputs = form.querySelectorAll('input')
    await act(async () => {
      fireEvent.input(inputs[0]!, { target: { value: id } })
      fireEvent.input(inputs[1]!, { target: { value: 'prod' } })
    })
    await act(async () => {
      fireEvent.submit(form)
    })

    expect(posted).toHaveLength(1)
    expect(posted[0]?.mode).toBe('create')
    expect(posted[0]?.file_name).toBe(`${id}.toml`)
    expect(String(posted[0]?.source_text)).toContain(`id = "${id}"`)
    expect(String(posted[0]?.source_text)).toContain('operator_authority = true')
    expect(String(posted[0]?.source_text)).toContain('package = "webhook"')
    expect(String(posted[0]?.source_text)).not.toContain('manifest_path')
    expect(onSelect).toHaveBeenCalledWith(id)
    expect(onRefresh).toHaveBeenCalledTimes(1)
  })

  it('escapes quotes, backslashes, DEL (U+007F), and lone surrogates into valid TOML 1.0 on creation', async () => {
    const posted: Record<string, unknown>[] = []
    const id = 'escaped-bot'
    const runId = 'a"b\\c\u007f\uD800😀'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        posted.push(body)
        return jsonResponse({
          document: {
            file_name: `${id}.toml`,
            source_path: `/cfg/lane-addons/${id}.toml`,
            source_text: String(body.source_text),
            source_revision: 'c'.repeat(64),
            installation_id: id,
            enabled: true,
            run_id: 'a"b\\c\u007f\uFFFD😀',
            binding: { sources: [] },
            webhook_ports: [],
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: 'created', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId="webhook"
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-create-open'))
    })
    const form = view.getByTestId('pb-wh-create-form')
    const inputs = form.querySelectorAll('input')
    await act(async () => {
      fireEvent.input(inputs[0]!, { target: { value: id } })
      fireEvent.input(inputs[1]!, { target: { value: runId } })
    })
    await act(async () => {
      fireEvent.submit(form)
    })

    expect(posted).toHaveLength(1)
    const sourceText = String(posted[0]?.source_text)
    expect(sourceText).toContain('run_id = "a\\"b\\\\c\\u007f\uFFFD😀"')
    const parsed = parseToml(sourceText) as Record<string, unknown>
    expect(parsed.id).toBe(id)
    expect(parsed.run_id).toBe('a"b\\c\u007f\uFFFD😀')
    expect(parsed.package).toBe('webhook')
  })

  it('names the carried webhook package without asking for a path or reading the catalog', async () => {
    const requestedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      requestedUrls.push(String(input))
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        declarations=${[]}
        loading=${false}
        error=${null}
        selectedInstallationId=${null}
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-create-open'))
    })
    const form = view.getByTestId('pb-wh-create-form')
    expect(form.querySelectorAll('input')).toHaveLength(2)
    expect(view.getByTestId('pb-wh-create-package').textContent).toContain('webhook')
    expect(requestedUrls).not.toContain('/api/v1/lane-addons/package-catalog')
  })

  it('renders the signal catalog in the Patchbay drawer, adds a UDP jack, and pokes a ready binding', async () => {
    const signalDecl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'signal-hub',
      packageId: 'signal-triggers',
      fileName: 'signal-hub.toml',
      sourcePath: '/cfg/lane-addons/signal-hub.toml',
      bindings: [
        {
          id: 'audio-freq',
          identity: { kind: 'installation' },
          direction: 'inbound',
          port: 'audio_freq',
          destination: null,
          endpointPath: '/api/v1/lane-webhooks/signal-hub/audio-freq',
          patchbayJack: 'addon:ops/signal-hub.out.audio_freq',
          protocol: 'masc_v1',
          secretName: 'audio_freq_key',
          timestampToleranceSeconds: null,
          deliverWhen: {},
          eventKey: [],
          credentialStatus: 'ready',
          canProvision: true,
        },
      ],
    }

    let revision = signalDecl.sourceRevision
    const editCalls: Record<string, unknown>[] = []
    const pokeCalls: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonResponse(laneAddonDeclarationRelayData({
          file_name: 'signal-hub.toml',
          source_path: '/cfg/lane-addons/signal-hub.toml',
          source_text: 'id = "signal-hub"\nrun_id = "ops"\noperator_authority = true\n',
          source_revision: revision,
          installation_id: 'signal-hub',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [{ id: 'audio-freq', direction: 'inbound', port: 'audio_freq' }],
          validation: { valid: true, messages: [] },
        }))
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        editCalls.push(body)
        return jsonResponse({ source_text: `${String(body.source_text)}\n[webhooks.udp-in]\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({
          document: {
            file_name: 'signal-hub.toml',
            source_path: '/cfg/lane-addons/signal-hub.toml',
            source_text: String(body.source_text),
            source_revision: 'b'.repeat(64),
            installation_id: 'signal-hub',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [
              { id: 'audio-freq', direction: 'inbound', port: 'audio_freq' },
              { id: 'udp-in', direction: 'inbound', port: 'udp' },
            ],
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ event_id: 'evt-sig-1', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onRefresh = vi.fn()
    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        declarations=${[signalDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId="signal-hub"
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${onRefresh}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-mode-signals'))
    })

    expect(view.getByTestId('pb-signal-triggers-hub')).not.toBeNull()
    for (const kind of [
      'udp', 'port_knock', 'tcp', 'unix', 'net_presence',
      'websocket', 'mqtt', 'sse',
      'audio_freq', 'osc', 'midi',
      'bluetooth', 'thunderbolt_usb', 'serial_uart', 'fs_watch',
      'git_watch', 'stdin_pipe', 'http_poll', 'process_watch', 'power_battery',
      'call_poke', 'cron_pulse',
    ]) {
      expect(view.getByTestId(`pb-sig-card-${kind}`)).not.toBeNull()
    }

    // Category filter narrows to the 3 streaming/IoT transports and restores cleanly on 'all'.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-sig-filter-실시간 스트림/IoT'))
    })
    expect(view.queryByTestId('pb-sig-card-mqtt')).not.toBeNull()
    expect(view.queryByTestId('pb-sig-card-websocket')).not.toBeNull()
    expect(view.queryByTestId('pb-sig-card-sse')).not.toBeNull()
    expect(view.queryByTestId('pb-sig-card-udp')).toBeNull()
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-sig-filter-all'))
    })
    expect(view.queryByTestId('pb-sig-card-udp')).not.toBeNull()

    // Wait for initial declaration load to clear lockedReason.
    await vi.waitFor(() => {
      expect((view.getByTestId('pb-sig-add-udp') as HTMLButtonElement).disabled).toBe(false)
    })

    // The signal shortcut must also compare the inventory revision, even
    // if a background read already found a newer document at the same path.
    revision = 'c'.repeat(64)
    await act(async () => { fireEvent.click(view.getByTestId('pb-sig-add-udp')) })
    expect(editCalls).toHaveLength(0)
    expect(view.container.textContent).toContain('파일이 그사이 바뀌어서 Webhook udp-in')
    revision = signalDecl.sourceRevision
    // Add UDP Patchbay jack in 1 click.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-sig-add-udp'))
    })
    expect(editCalls).toHaveLength(1)
    expect((editCalls[0]?.change as Record<string, unknown>)?.webhook_id).toBe('udp-in')

    // Poke the already-ready audio_freq binding directly from its signal card.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-sig-poke-audio_freq'))
    })
    expect(pokeCalls).toHaveLength(1)
    expect(pokeCalls[0]?.installation_id).toBe('signal-hub')
    expect(pokeCalls[0]?.binding_id).toBe('audio-freq')
    expect((pokeCalls[0]?.payload as Record<string, unknown>)?.trigger_kind).toBe('audio_freq')
    expect(onRefresh.mock.calls.length).toBeGreaterThanOrEqual(2)
  })

  it('names the carried signal-triggers package on the signals tab without reading the catalog', async () => {
    const requestedUrls: string[] = []
    const posted: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        posted.push(body)
        return jsonResponse({
          document: {
            file_name: 'signal-hub.toml',
            source_path: '/cfg/lane-addons/signal-hub.toml',
            source_text: String(body.source_text),
            source_revision: 'b'.repeat(64),
            installation_id: 'signal-hub',
            enabled: true,
            run_id: 'default',
            binding: { sources: [] },
            webhook_ports: [],
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: 'created', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        declarations=${[]}
        loading=${false}
        error=${null}
        selectedInstallationId=${null}
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-mode-signals'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-create-open'))
    })
    const form = view.getByTestId('pb-wh-create-form')
    expect(form.querySelectorAll('input')).toHaveLength(2)
    expect(view.getByTestId('pb-wh-create-package').textContent).toContain('signal-triggers')

    // The form stays open across the two tabs and names each tab's package.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-mode-webhooks'))
    })
    expect(view.getByTestId('pb-wh-create-package').textContent).toContain('webhook')
    expect(view.getByTestId('pb-wh-create-package').textContent).not.toContain('signal-triggers')
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-mode-signals'))
    })

    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wh-create-form').querySelectorAll('input')[0]!, { target: { value: 'signal-hub' } })
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-wh-create-form'))
    })
    expect(posted).toHaveLength(1)
    expect(String(posted[0]?.source_text)).toContain('package = "signal-triggers"')
    expect(String(posted[0]?.source_text)).not.toContain('manifest_path')
    expect(requestedUrls).not.toContain('/api/v1/lane-addons/package-catalog')
  })

  it.each([
    ['webhooks', 'webhook'],
    ['signals', 'signal-triggers'],
  ])('shows the server refusing a new %s module whose package is not installed', async (tab, packageName) => {
    const refusal = `lane addon declaration package ${packageName} is not installed; masc carried-addon-setup writes it`
    const posted: string[] = []
    let finishCreate!: (response: Response) => void
    const creating = new Promise<Response>((resolve) => { finishCreate = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        posted.push(String((JSON.parse(String(init.body)) as Record<string, unknown>).source_text))
        return creating
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
    const onSelect = vi.fn()
    const onRefresh = vi.fn()

    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        declarations=${[]}
        loading=${false}
        error=${null}
        selectedInstallationId=${null}
        onSelectInstallation=${onSelect}
        onClose=${vi.fn()}
        onRefreshAll=${onRefresh}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId(`pb-wh-mode-${tab}`))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-create-open'))
    })
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wh-create-form').querySelectorAll('input')[0]!, { target: { value: 'new-module' } })
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-wh-create-form'))
    })
    expect(posted).toHaveLength(1)
    expect(posted[0]).toContain(`package = "${packageName}"\n`)
    await act(async () => { fireEvent.keyDown(document, { key: 'Escape' }) })
    expect(view.getByTestId('pb-wh-create-form')).not.toBeNull()
    await act(async () => { finishCreate(jsonResponse({ error: refusal, code: 'invalid_declaration', current: null }, 400)) })
    const form = view.getByTestId('pb-wh-create-form')
    expect(form.querySelector('[role="alert"]')?.textContent).toBe(refusal)
    expect(onSelect).not.toHaveBeenCalled()
    expect(onRefresh).not.toHaveBeenCalled()
  })

  it('surfaces follow-up page HTTP errors and order drift during initial log scan instead of showing an empty state', async () => {
    const cursor1 = 'a'.repeat(64)
    let pageCalls = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/external-activity') {
        pageCalls += 1
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [{
            id: cursor1,
            ts: 1_760_000_500,
            service: 'slack',
            kind: 'message',
            state: 'received',
            installation: null,
            label: '#chat',
            keeper: 'maker',
            http_status: null,
          }],
          next: cursor1,
        })
      }
      if (url === `/api/v1/external-activity?before=${cursor1}`) {
        pageCalls += 1
        return jsonResponse({ error: 'external activity unavailable' }, 503)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const errDrawer = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        initialTab="logs"
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId=${null}
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await vi.waitFor(() => {
      expect(errDrawer.getByTestId('pb-log-error').textContent).toContain('external activity unavailable')
    })
    expect(pageCalls).toBe(2)
    expect(errDrawer.queryByTestId('pb-log-empty')).toBeNull()
    expect(errDrawer.getByTestId('pb-log-load-more')).not.toBeNull()
    errDrawer.unmount()

    // Order drift on page 2 surfaces explicit order-drift error and clears broken cursor.
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/external-activity') {
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [{
            id: cursor1,
            ts: 1_760_000_500,
            service: 'slack',
            kind: 'message',
            state: 'received',
            installation: null,
            label: '#chat',
            keeper: 'maker',
            http_status: null,
          }],
          next: cursor1,
        })
      }
      if (url === `/api/v1/external-activity?before=${cursor1}`) {
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [{
            id: 'b'.repeat(64),
            ts: 1_760_000_999,
            service: 'slack',
            kind: 'message',
            state: 'received',
            installation: null,
            label: '#chat',
            keeper: 'maker',
            http_status: null,
          }],
          next: 'b'.repeat(64),
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const driftDrawer = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        initialTab="logs"
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId=${null}
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await vi.waitFor(() => {
      expect(driftDrawer.getByTestId('pb-log-error').textContent).toContain('기록 페이지 순서가 어긋났습니다')
    })
    expect(driftDrawer.queryByTestId('pb-log-empty')).toBeNull()
    expect(driftDrawer.queryByTestId('pb-log-load-more')).toBeNull()
  })

  it('keeps the saved module for management without reusing its device cable on Add another', async () => {
    const git = {
      ...multiPortWebhookDecl.bindings[0]!, id: 'git-watch', port: 'git_watch', protocol: 'masc_v1' as const,
      endpointPath: '/api/v1/lane-webhooks/webhook/git-watch', patchbayJack: 'addon:ops/webhook.out.git_watch',
    }
    const document = {
      file_name: 'webhook.toml', source_path: multiPortWebhookDecl.sourcePath, source_text: 'id = "webhook"',
      source_revision: multiPortWebhookDecl.sourceRevision, installation_id: 'webhook', enabled: true,
      run_id: 'ops', binding: { sources: [] }, validation: { valid: true, messages: [] }, webhook_ports: [],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input)
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonResponse(laneAddonDeclarationRelayData(document))
      if (path.endsWith('/declaration/edit')) return jsonResponse({ source_text: document.source_text + '\n[webhooks.git-watch]' })
      if (path.endsWith('/declaration') && init?.method === 'POST') return jsonResponse({
        document: { ...document, source_text: JSON.parse(String(init.body)).source_text, source_revision: 'b'.repeat(64),
          webhook_ports: [{ id: git.id, direction: 'inbound', port: git.port }] },
        application: 'pending_reconciliation',
        write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
      })
      if (path.endsWith('/webhook-credentials')) return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: git.id })
      return jsonResponse({}, 404)
    }) as typeof fetch

    const select = vi.fn<(id: string) => void>()
    const drawer = (seq: number, inventory: WebhookDeclarationInventory) => html`
      <${PatchbayWebhooksDrawer} open=${true} initialTab="wizard" tabRequestSeq=${seq} initialChoiceId="sig-git_watch"
        selectedInstallationId=${select.mock.lastCall?.[0] ?? null} declarations=${[inventory]} error=${null} loading=${false}
        keepers=${['maker']} onSelectInstallation=${select} onClose=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(drawer(1, { ...multiPortWebhookDecl, bindings: [] }))
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    await view.findByTestId('pb-trigger-wizard-done')
    expect(select).toHaveBeenCalledWith('webhook')
    const refreshed = { ...multiPortWebhookDecl, sourceRevision: 'b'.repeat(64), bindings: [git] }
    view.rerender(drawer(1, refreshed))
    fireEvent.click(view.getByTestId('pb-wiz-add-another'))
    fireEvent.click(view.getByTestId('pb-wiz-choice-sig-git_watch'))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/signal-hub.out.git_watch')

    // A new navigation explicitly requesting the same module may share the port.
    view.rerender(drawer(2, refreshed))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain(git.patchbayJack)
    expect(view.getByRole('status').textContent).toContain('배선을 공유합니다')
  })

  it('keeps the wizard argument on the new binding when switching tabs and does not confuse a dotted keeper name', async () => {
    const git = (id: string) => ({
      ...multiPortWebhookDecl.bindings[0]!, id, port: 'git_watch', protocol: 'masc_v1' as const,
      endpointPath: '/api/v1/lane-webhooks/webhook/' + id, patchbayJack: 'addon:ops/webhook.out.git_watch',
    })
    const document = {
      file_name: 'webhook.toml', source_path: multiPortWebhookDecl.sourcePath, source_text: 'id = "webhook"',
      source_revision: multiPortWebhookDecl.sourceRevision, installation_id: 'webhook', enabled: true,
      run_id: 'ops', binding: { sources: [] }, validation: { valid: true, messages: [] },
      webhook_ports: [{ id: 'git-watch', direction: 'inbound', port: 'git_watch' }],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input)
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonResponse(laneAddonDeclarationRelayData(document))
      if (path.endsWith('/declaration/edit')) return jsonResponse({ source_text: document.source_text + '\n[webhooks.git-watch-2]' })
      if (path.endsWith('/declaration') && init?.method === 'POST') {
        return jsonResponse({
          document: { ...document, source_text: JSON.parse(String(init.body)).source_text, source_revision: 'b'.repeat(64),
            webhook_ports: [...document.webhook_ports, { id: 'git-watch-2', direction: 'inbound', port: 'git_watch' }] },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (path.endsWith('/webhook-credentials')) return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'git-watch-2' })
      return jsonResponse({}, 404)
    }) as typeof fetch
    const drawer = (ids: string[]) => html`
      <${PatchbayWebhooksDrawer}
        open=${true} initialTab="wizard" keepers=${['review.in.ops']} loading=${false} error=${null}
        declarations=${[{ ...multiPortWebhookDecl, sourceRevision: (ids.length > 1 ? 'b' : 'a').repeat(64), bindings: ids.map(git) }]}
        selectedInstallationId="webhook" onSelectInstallation=${vi.fn()} onClose=${vi.fn()} onRefreshAll=${vi.fn()}
        onWireCable=${async (fromJack: string, toJack: string) => ({ state: 'draft_added', patchName: 'demo', fromJack, toJack })}
      />
    `
    const view = render(drawer(['git-watch']))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-sig-git_watch')) })
    await act(async () => { fireEvent.input(view.getByTestId('pb-wiz-signal-arg'), { target: { value: '/project/b' } }) })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect((await view.findByTestId('pb-wiz-command')).textContent).toContain('"arg":"/project/b"')
    expect(view.container.querySelector('.pb-wiz-wire-node:last-child strong')?.textContent).toBe('keeper:review.in.ops')
    view.rerender(drawer(['git-watch', 'git-watch-2']))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wh-mode-signals')) })
    const value = (id: string) => view.container.querySelector<HTMLInputElement>('[data-binding-id="' + id + '"] input')?.value
    expect(value('git-watch')).toBe('.')
    expect(value('git-watch-2')).toBe('/project/b')
    await act(async () => { window.dispatchEvent(new Event('pagehide')) })
    expect(value('git-watch-2')).toBe('.')
    expect(view.getByTestId('pb-sig-copy-bundle')).not.toBeNull()
  })

  it('uses each inbound port once, keeps duplicate kinds distinct, and omits stdin from the copied JSON', async () => {
    const binding = (id: string, port: string) => ({
      ...multiPortWebhookDecl.bindings[0]!,
      id, port, endpointPath: '/api/v1/lane-webhooks/webhook/' + id,
      patchbayJack: 'addon:ops/webhook.out.' + port, protocol: 'masc_v1' as const,
    })
    const signals = {
      ...multiPortWebhookDecl,
      bindings: [binding('git-watch', 'stdin_pipe'), binding('a', 'git_watch'), binding('b', 'git_watch'),
        binding('udp-in', 'http_poll'), binding('power', 'power_battery')],
    }
    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true} initialTab="signals"
        declarations=${[signals]} loading=${false} error=${null}
        selectedInstallationId="webhook" onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()} onRefreshAll=${vi.fn()}
      />
    `)
    expect(view.queryByTestId('pb-sig-poke-udp')).toBeNull()
    const input = (id: string) => view.container.querySelector<HTMLInputElement>('[data-binding-id="' + id + '"] input')!
    const copy = vi.fn(async (_value: string) => {})
    const original = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
    Object.defineProperty(navigator, 'clipboard', { configurable: true, value: { writeText: copy } })
    try {
      await act(async () => {
        fireEvent.input(input('a'), { target: { value: '/project/a' } })
        fireEvent.input(input('b'), { target: { value: '/project/b' } })
        fireEvent.input(input('power'), { target: { value: '100' } })
      })
      const button = view.getByTestId('pb-sig-copy-bundle') as HTMLButtonElement
      expect(button.disabled).toBe(true)
      await act(async () => { fireEvent.input(input('power'), { target: { value: '15' } }) })
      await act(async () => { fireEvent.click(button) })
      const command = copy.mock.calls[0]![0]
      const { routes } = JSON.parse(command.slice(command.indexOf('{'), command.lastIndexOf('}') + 1))
      expect(routes).toHaveLength(4)
      expect(routes).toEqual(expect.arrayContaining([
        expect.objectContaining({ id: 'a', kind: 'git_watch', arg: '/project/a' }),
        expect.objectContaining({ id: 'b', kind: 'git_watch', arg: '/project/b' }),
        expect.objectContaining({ id: 'power', kind: 'power_battery', arg: '15' }),
        expect.objectContaining({ id: 'udp-in', kind: 'http_poll' }),
      ]))
    } finally {
      if (original) Object.defineProperty(navigator, 'clipboard', original)
      else Reflect.deleteProperty(navigator, 'clipboard')
    }
  })

  it('restores opener focus on close, isolates Escape for the nested create form, and yields to a foreground modal', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({}, 404)) as typeof fetch

    function Harness() {
      const [open, setOpen] = useState(false)
      const [modalOpen, setModalOpen] = useState(false)
      return html`
        <div>
          <button type="button" data-testid="drawer-opener" onClick=${() => setOpen(true)}>신호 연결</button>
          <button type="button" data-testid="toggle-fg-modal" onClick=${() => setModalOpen((v) => !v)}>모달 전환</button>
          <button type="button" data-testid="drawer-outside-close" onClick=${() => setOpen(false)}>바깥에서 닫기</button>
          ${modalOpen && html`<div role="dialog" aria-modal="true" data-testid="fg-modal">전경 모달</div>`}
          <${PatchbayWebhooksDrawer}
            open=${open}
            initialTab="webhooks"
            declarations=${[multiPortWebhookDecl]}
            loading=${false}
            error=${null}
            selectedInstallationId="webhook"
            onSelectInstallation=${vi.fn()}
            onClose=${() => setOpen(false)}
            onRefreshAll=${vi.fn()}
          />
        </div>
      `
    }

    const view = render(html`<${Harness} />`)
    const opener = view.getByTestId('drawer-opener') as HTMLButtonElement
    opener.focus()
    await act(async () => { fireEvent.click(opener) })
    expect(view.getByTestId('patchbay-webhooks-drawer')).not.toBeNull()

    // Open nested create form inside the drawer.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wh-create-open')) })
    expect(view.getByTestId('pb-wh-create-form')).not.toBeNull()

    // While a foreground aria-modal dialog is present, Escape yields and leaves both form and drawer open.
    await act(async () => { fireEvent.click(view.getByTestId('toggle-fg-modal')) })
    expect(view.getByTestId('fg-modal')).not.toBeNull()
    await act(async () => { fireEvent.keyDown(document, { key: 'Escape' }) })
    expect(view.getByTestId('pb-wh-create-form')).not.toBeNull()
    expect(view.getByTestId('patchbay-webhooks-drawer')).not.toBeNull()

    // Remove foreground modal: first Escape closes only the create form and restores focus to pb-wh-create-open.
    await act(async () => { fireEvent.click(view.getByTestId('toggle-fg-modal')) })
    await act(async () => { fireEvent.keyDown(document, { key: 'Escape' }) })
    expect(view.queryByTestId('pb-wh-create-form')).toBeNull()
    expect(view.getByTestId('patchbay-webhooks-drawer')).not.toBeNull()
    expect(document.activeElement).toBe(view.getByTestId('pb-wh-create-open'))

    // Second Escape closes the drawer and restores focus to the original opener button.
    await act(async () => { fireEvent.keyDown(document, { key: 'Escape' }) })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(document.activeElement).toBe(opener)

    // Re-open and close via the close button: opener focus still restores cleanly.
    await act(async () => { fireEvent.click(opener) })
    expect(view.getByTestId('patchbay-webhooks-drawer')).not.toBeNull()
    await act(async () => { fireEvent.click(view.getByTestId('pb-webhooks-drawer-close')) })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(document.activeElement).toBe(opener)

    await act(async () => { fireEvent.click(opener) })
    const outside = view.getByTestId('drawer-outside-close')
    outside.focus()
    await act(async () => { fireEvent.click(outside) })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(document.activeElement).toBe(outside)
  })

  it('guards DeleteButtons against repeated Enter and Escape while saving without stealing external focus', () => {
    const onPress = vi.fn()
    const onCancel = vi.fn()
    const renderButtons = (confirming: boolean, saving: boolean) => html`
      <div>
        <button type="button" data-testid="other-control">다른 버튼</button>
        <${DeleteButtons}
          confirming=${confirming}
          warning=${null}
          saving=${saving}
          onPress=${onPress}
          onCancel=${onCancel}
        />
      </div>
    `

    const view = render(renderButtons(false, false))
    const deleteBtn = view.getByTestId('patchbay-delete-btn') as HTMLButtonElement
    const repeatedEnter = createEvent.keyDown(deleteBtn, { key: 'Enter', repeat: true })
    fireEvent(deleteBtn, repeatedEnter)
    expect(repeatedEnter.defaultPrevented).toBe(true)
    const freshEnter = createEvent.keyDown(deleteBtn, { key: 'Enter', repeat: false })
    fireEvent(deleteBtn, freshEnter)
    expect(freshEnter.defaultPrevented).toBe(false)

    // While saving is in flight, cancel is disabled and Escape does not dismiss confirmation.
    view.rerender(renderButtons(true, true))
    const cancelBtn = view.getByTestId('patchbay-delete-cancel') as HTMLButtonElement
    expect(cancelBtn.disabled).toBe(true)
    fireEvent.keyDown(deleteBtn, { key: 'Escape' })
    fireEvent.keyDown(cancelBtn, { key: 'Escape' })
    expect(onCancel).not.toHaveBeenCalled()

    // Once idle, Escape from cancel dismisses confirmation and restores focus to deleteBtn.
    view.rerender(renderButtons(true, false))
    cancelBtn.focus()
    fireEvent.keyDown(cancelBtn, { key: 'Escape' })
    expect(onCancel).toHaveBeenCalledTimes(1)
    expect(document.activeElement).toBe(deleteBtn)

    // If focus is already on an unrelated connected control, canceling does not steal it.
    const otherControl = view.getByTestId('other-control') as HTMLButtonElement
    otherControl.focus()
    fireEvent.click(cancelBtn)
    expect(onCancel).toHaveBeenCalledTimes(2)
    expect(document.activeElement).toBe(otherControl)
  })

  it('keeps wizard search IME Enter intact, isolates Escape from closing the drawer, and resets zero-match searches', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({}, 404)) as typeof fetch
    const onClose = vi.fn()
    const nineKeepers = ['k1', 'k2', 'k3', 'k4', 'k5', 'k6', 'k7', 'k8', 'k9']
    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        initialTab="wizard"
        keepers=${nineKeepers}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId="webhook"
        onSelectInstallation=${vi.fn()}
        onClose=${onClose}
        onRefreshAll=${vi.fn()}
      />
    `)

    // Step 1 trigger search: Escape clears query without closing drawer; 1-click reset clears and refocuses.
    const searchInput = view.getByTestId('pb-wiz-search') as HTMLInputElement
    searchInput.focus()
    await act(async () => { fireEvent.input(searchInput, { target: { value: 'zzz-no-trigger-match' } }) })
    expect(view.getByTestId('pb-wiz-reset-search')).not.toBeNull()
    await act(async () => { fireEvent.keyDown(searchInput, { key: 'Escape' }) })
    expect(searchInput.value).toBe('')
    expect(onClose).not.toHaveBeenCalled()
    expect(view.getByTestId('pb-wiz-choice-wh-github')).not.toBeNull()

    await act(async () => { fireEvent.input(searchInput, { target: { value: 'zzz-no-trigger-match' } }) })
    expect(view.getByTestId('pb-wiz-reset-search').textContent?.trim()).toBe('검색어 지우기')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-reset-search')) })
    expect(searchInput.value).toBe('')
    expect(view.getByTestId('pb-wiz-cat-popular').getAttribute('aria-selected')).toBe('true')
    expect(document.activeElement).toBe(searchInput)
    expect(view.getByTestId('pb-wiz-choice-wh-github')).not.toBeNull()

    // From a specific category tab (http_webhook), 1-click reset clears search AND switches back to 'all'.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    expect(view.getByTestId('pb-wiz-cat-http_webhook').getAttribute('aria-selected')).toBe('true')
    await act(async () => { fireEvent.input(searchInput, { target: { value: 'zzz-no-trigger-match' } }) })
    expect(view.getByTestId('pb-wiz-reset-search').textContent?.trim()).toBe('필터 초기화')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-reset-search')) })
    expect(searchInput.value).toBe('')
    expect(view.getByTestId('pb-wiz-cat-all').getAttribute('aria-selected')).toBe('true')
    expect(document.activeElement).toBe(searchInput)
    expect(view.getByTestId('pb-wiz-choice-wh-github')).not.toBeNull()

    // Step 2 target search: IME Enter is not swallowed, plain Enter is prevented, Escape stays isolated, 1-click reset restores targets.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github')) })
    const targetSearch = view.getByTestId('pb-wiz-target-search') as HTMLInputElement
    targetSearch.focus()
    const imeEnter = createEvent.keyDown(targetSearch, { key: 'Enter', isComposing: true })
    fireEvent(targetSearch, imeEnter)
    expect(imeEnter.defaultPrevented).toBe(false)
    const legacyImeEnter = createEvent.keyDown(targetSearch, { key: 'Enter', keyCode: 229 })
    fireEvent(targetSearch, legacyImeEnter)
    expect(legacyImeEnter.defaultPrevented).toBe(false)
    const plainEnter = createEvent.keyDown(targetSearch, { key: 'Enter', isComposing: false })
    fireEvent(targetSearch, plainEnter)
    expect(plainEnter.defaultPrevented).toBe(true)

    await act(async () => { fireEvent.input(targetSearch, { target: { value: 'zzz-no-keeper' } }) })
    expect(view.queryByTestId('pb-wiz-target-keeper-k1')).toBeNull()
    expect(view.getByTestId('pb-wiz-target-reset-search')).not.toBeNull()
    await act(async () => { fireEvent.keyDown(targetSearch, { key: 'Escape' }) })
    expect(targetSearch.value).toBe('')
    expect(onClose).not.toHaveBeenCalled()
    expect(view.getByTestId('pb-wiz-target-keeper-k1')).not.toBeNull()

    await act(async () => { fireEvent.input(targetSearch, { target: { value: 'zzz-no-keeper' } }) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-target-reset-search')) })
    expect(targetSearch.value).toBe('')
    expect(document.activeElement).toBe(targetSearch)
    expect(view.getByTestId('pb-wiz-target-keeper-k1')).not.toBeNull()
  })

  it('restores focus to the filter tab or installation select when pb-log-reset-filter clears an empty log view', async () => {
    const idIn = '1'.repeat(64)
    const otherDecl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'other-hook',
      fileName: 'other-hook.toml',
      sourcePath: '/cfg/lane-addons/other-hook.toml',
      bindings: [],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/external-activity') {
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [{
            id: idIn,
            ts: 1_760_000_300,
            service: 'webhook',
            kind: 'webhook_in',
            state: 'received',
            installation: 'webhook',
            label: 'gh-pr',
            keeper: null,
            http_status: null,
            receipt_id: null,
            detail: null,
          }],
          next: null,
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        initialTab="logs"
        declarations=${[multiPortWebhookDecl, otherDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId=${null}
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await vi.waitFor(() => expect(view.getByTestId(`pb-log-row-${idIn}`)).not.toBeNull())

    // Filtering by category (errors -> 0 rows) restores focus to pb-log-filter-all on reset.
    await act(async () => { fireEvent.click(view.getByTestId('pb-log-filter-errors')) })
    const resetByTab = view.getByTestId('pb-log-reset-filter') as HTMLButtonElement
    resetByTab.focus()
    await act(async () => { fireEvent.click(resetByTab) })
    expect(view.getByTestId(`pb-log-row-${idIn}`)).not.toBeNull()
    expect(document.activeElement).toBe(view.getByTestId('pb-log-filter-all'))

    // Filtering solely by installation select restores focus to pb-log-install-select on reset.
    const installSelect = view.getByTestId('pb-log-install-select') as HTMLSelectElement
    await act(async () => { fireEvent.change(installSelect, { target: { value: 'other-hook' } }) })
    const resetBySelect = view.getByTestId('pb-log-reset-filter') as HTMLButtonElement
    resetBySelect.focus()
    await act(async () => { fireEvent.click(resetBySelect) })
    expect(view.getByTestId(`pb-log-row-${idIn}`)).not.toBeNull()
    expect(document.activeElement).toBe(installSelect)
  })

  it('exposes bound signal bridge command pre as keyboard-scrollable with an accessible name', async () => {
    const signalDecl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'signal-hub',
      packageId: 'signal-triggers',
      fileName: 'signal-hub.toml',
      sourcePath: '/cfg/lane-addons/signal-hub.toml',
      bindings: [
        {
          id: 'audio-freq',
          identity: { kind: 'installation' },
          direction: 'inbound',
          port: 'audio_freq',
          destination: null,
          endpointPath: '/api/v1/lane-webhooks/signal-hub/audio-freq',
          patchbayJack: 'addon:ops/signal-hub.out.audio_freq',
          protocol: 'masc_v1',
          secretName: 'audio_freq_key',
          timestampToleranceSeconds: null,
          deliverWhen: {},
          eventKey: [],
          credentialStatus: 'ready',
          canProvision: true,
        },
      ],
    }

    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        declarations=${[signalDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId="signal-hub"
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wh-mode-signals'))
    })

    const audioCard = view.getByTestId('pb-sig-card-audio_freq')
    const cmdPre = audioCard.querySelector<HTMLPreElement>('pre.pb-sig-cmd')
    expect(cmdPre).not.toBeNull()
    expect(cmdPre?.tabIndex).toBe(0)
    expect(cmdPre?.getAttribute('role')).toBe('group')
    expect(cmdPre?.getAttribute('aria-label')).toContain('브리지 실행 명령')
  })

  it('yields Escape to a foreground native <dialog open> and self-dismisses once it closes', async () => {
    const onDrawerClose = vi.fn()
    const view = render(html`
      <div>
        <${PatchbayWebhooksDrawer}
          open=${true}
          declarations=${[]}
          loading=${false}
          error=${null}
          selectedInstallationId=${null}
          onSelectInstallation=${vi.fn()}
          onClose=${onDrawerClose}
          onRefreshAll=${vi.fn()}
        />
        <dialog open=${true} data-testid="fg-native-dialog">
          <button type="button">확인</button>
        </dialog>
      </div>
    `)

    await act(async () => { fireEvent.keyDown(document.body, { key: 'Escape' }) })
    expect(onDrawerClose).not.toHaveBeenCalled()

    view.getByTestId('fg-native-dialog').removeAttribute('open')
    await act(async () => { fireEvent.keyDown(document.body, { key: 'Escape', repeat: true }) })
    expect(onDrawerClose).not.toHaveBeenCalled()
    await act(async () => { fireEvent.keyDown(document.body, { key: 'Escape' }) })
    expect(onDrawerClose).toHaveBeenCalledTimes(1)
  })
})
