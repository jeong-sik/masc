// @vitest-environment jsdom
import { act, cleanup, createEvent, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import type { ObserverListener } from '../../core/observer'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ok, type Result } from '../../lib/result'
import type { ApiError } from '../../core/transport'
import { patchbayPath, patchbayTriggerSetupPath, patchbayTriggersOf, patchbayTriggersPath } from '../../routes/paths'
import { WEBHOOK_PROTOCOLS, WEBHOOK_PROTOCOL_INFO, WEBHOOK_QUICK_PRESETS, type WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import { PatchbayRack } from './patchbay-rack'
import { PULSE_HOP_DURATION_MS } from './patchbay-signal-flow'
import { PatchbayWebhooksDrawer } from './patchbay-webhooks-drawer'
import { filterWizardTriggers, WIZARD_TRIGGER_CHOICES } from '../runtime/addon-trigger-choices'
import { PatchbayTriggerWizard } from './patchbay-trigger-wizard'
import type { WizardWireOutcome } from './patchbay-wizard-wire'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

const multiPortWebhookDecl: WebhookDeclarationInventory = {
  installationId: 'webhook',
  runId: 'ops',
  packageId: 'webhook',
  manifestPath: '/packages/webhook-0.1.0/lane.toml',
  fileName: 'webhook.toml',
  sourcePath: '/cfg/lane-addons/webhook.toml',
  sourceRevision: 'a'.repeat(64),
  enabled: true,
  operatorAuthority: true,
  forbidsBindingSources: true,
  forbidsBindingRecords: true,
  allowDynamicPorts: true,
  availableOutputs: ['received'],
  availableActions: ['send'],
  bindings: [
    {
      id: 'gh-pr',
      identity: { kind: 'installation' },
      direction: 'inbound',
      port: 'github_event',
      destination: null,
      endpointPath: '/api/v1/lane-webhooks/webhook/gh-pr',
      patchbayJack: 'addon:ops/webhook.out.github_event',
      protocol: 'github_v1',
      secretName: 'gh_key',
      timestampToleranceSeconds: null,
      deliverWhen: {},
      eventKey: [],
      credentialStatus: 'ready',
      canProvision: true,
    },
    {
      id: 'slack-out',
      identity: { kind: 'installation' },
      direction: 'outbound',
      port: 'notify_slack',
      destination: 'https://hooks.slack.com/services/T/B/X',
      endpointPath: null,
      patchbayJack: 'addon:ops/webhook.in.act:notify_slack',
      protocol: 'slack_v1',
      secretName: 'slack_key',
      timestampToleranceSeconds: null,
      deliverWhen: {},
      eventKey: [],
      credentialStatus: 'missing',
      canProvision: true,
    },
  ],
}

const snapshotWithWebhook: PatchbaySnapshot = {
  patches: [{
    id: 'wh-flow',
    revision: 'webhook-base',
    name: 'Webhook Flow',
    description: '',
    enabled: true,
    operatorAuthority: true,
    toml: '[patch]\nname = "Webhook Flow"\nenabled = true\noperator_authority = true\n',
    cables: [],
    walks: [],
    utilities: [],
  }],
  groups: [],
  refusedGroups: [],
  refusedPatches: [],
  shutGuestPaths: [],
  templates: [],
  refusedTemplates: [],
  availableTools: [],
  availableAddons: [{
    runId: 'ops',
    installationId: 'webhook',
    outputs: ['github_event'],
    actions: ['notify_slack'],
    inPorts: ['act:notify_slack'],
    outPorts: ['github_event', 'action_completed:notify_slack', 'all'],
    outJacks: [
      { jack: 'addon:ops/webhook.out.github_event', produced: true },
      { jack: 'addon:ops/webhook.out.all', produced: true },
    ],
  }],
  outJacks: [
    { jack: 'addon:ops/webhook.out.github_event', produced: true },
    { jack: 'addon:ops/webhook.out.all', produced: true },
  ],
  goalThroughput: { linkedGoalIds: [] },
  passageReadError: null,
  passageUnreadQueues: [],
  passageOldestAt: null,
  passageUnreadableLines: null,
  configuredKeeperNames: ['maker'],
  unresolvedKeepers: [],
}

// A successful declaration save is followed by a real inventory refresh.
// Returning the default 404 here tells the rack the installation is gone.
function savedUdpInventory(revision: string, port = 'udp') {
  return jsonResponse({ complete: true, declarations: [{
    installation_id: 'webhook', run_id: 'ops', package_id: 'webhook', file_name: 'webhook.toml',
    source_path: multiPortWebhookDecl.sourcePath, source_revision: revision, enabled: true,
    operator_authority: true, forbids_binding_sources: true, forbids_binding_records: true,
    available_outputs: [port], available_actions: [], bindings: [{
      id: 'udp-in', direction: 'inbound', port, identity: { kind: 'installation' },
      protocol: 'masc_v1', destination: null, endpoint_path: '/api/v1/lane-webhooks/webhook/udp-in',
      patchbay_jack: 'addon:ops/webhook.out.' + port, secret_name: 'udp-in_key',
      timestamp_tolerance_seconds: null, deliver_when: {}, event_key: [], credential_status: 'ready', can_provision: true,
    }],
  }] })
}

function makeStubTransport(): PatchbayTransport {
  return {
    loadSnapshot: vi.fn(async () => ok(snapshotWithWebhook)),
    savePatch: vi.fn(async () => ok({ kind: 'saved' as const, patch: snapshotWithWebhook.patches[0]! })),
    deletePatch: vi.fn(async () => ok({ kind: 'deleted' as const, id: 'wh-flow' })),
    saveGroup: vi.fn(async () => ok({
      kind: 'saved' as const,
      group: {
        id: 'g',
        name: 'g',
        description: '',
        instructions: '',
        goals: [],
        members: [],
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
      },
    })),
    deleteGroup: vi.fn(async () => ok({ kind: 'deleted' as const, id: 'g' })),
  }
}

describe('Patchbay first-class Webhook cards and inline drawer', () => {
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-test' })
  })

  afterEach(() => {
    cleanup()
    vi.useRealTimers()
    vi.restoreAllMocks()
    globalThis.fetch = originalFetch
    resetAuthStateForTests()
  })

  it('renders first-class Webhook card with protocol labels, hides in.refresh, and opens inline drawer', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return jsonResponse({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nrun_id = "ops"\noperator_authority = true\n[binding]\nsources = []\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [
            { id: 'gh-pr', direction: 'inbound', port: 'github_event' },
            { id: 'slack-out', direction: 'outbound', port: 'notify_slack' },
          ],
          validation: { valid: true, messages: [] },
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    const card = view.getByTestId('pb-mod-addon-ops-webhook')
    expect(card.className).toContain('pb-strip-card--webhook')
    expect(card.textContent).toContain('Webhook')
    expect(card.textContent).toContain('키 점검 1')
    expect(card.textContent).toContain('GitHub')
    expect(card.textContent).toContain('Slack')
    // Pure webhook card hides useless in.refresh when unwired.
    expect(card.textContent).not.toContain('새로고침')
    expect(card.textContent).toContain('수신: github_event · GitHub')
    expect(card.textContent).toContain('발신: notify_slack · Slack')

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhook-manage-webhook'))
    })

    const drawer = view.getByTestId('patchbay-webhooks-drawer')
    expect(drawer.textContent).toContain('Vercel')
    expect(drawer.textContent).toContain('gh-pr')
    expect(drawer.textContent).toContain('slack-out')
  })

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
          write: { state: 'created', durability: 'durable', detail: null },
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
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return jsonResponse({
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
        })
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
          write: { state: 'saved', durability: 'durable', detail: null },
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
          write: { state: 'created', durability: 'durable', detail: null },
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
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        posted.push(String((JSON.parse(String(init.body)) as Record<string, unknown>).source_text))
        return jsonResponse({ error: refusal, code: 'invalid_declaration', current: null }, 400)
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
    const form = view.getByTestId('pb-wh-create-form')
    expect(form.querySelector('[role="alert"]')?.textContent).toBe(refusal)
    expect(onSelect).not.toHaveBeenCalled()
    expect(onRefresh).not.toHaveBeenCalled()
  })

  it.each(['replace', 'remove', 'unchanged'])('confirms only the binding still shown after an inventory refresh (%s)', async mode => {
    const calls: Record<string, unknown>[] = []
    let revision = 'a'.repeat(64)
    let port = 'udp'
    let present = true
    let reads = 0
    vi.spyOn(defaultPatchbayTransport, 'loadSnapshot').mockResolvedValue(ok(snapshotWithWebhook))
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/webhooks')) {
        reads++
        return present ? savedUdpInventory(revision, port) : jsonResponse({ complete: true, declarations: [] })
      }
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        calls.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ event_id: 'example', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
    const rack = (token: number) => html`<${PatchbayRack} isAdmin=${true} canWrite=${true}
      initialSnapshot=${snapshotWithWebhook} refreshToken=${token} />`
    const view = render(rack(1))
    const id = 'pb-canvas-poke-webhook-udp-in'
    const initial = await view.findByTestId(id)
    const press = async (button: HTMLElement) => act(async () => { fireEvent.click(button, { detail: 1 }) })
    await press(initial)
    expect(calls).toHaveLength(0)
    expect(document.activeElement).toBe(initial)
    if (mode === 'remove') {
      present = false
      await act(async () => view.rerender(rack(2)))
      await vi.waitFor(() => expect(view.queryByTestId(id)).toBeNull())
      present = true
    }
    if (mode === 'replace') {
      revision = 'b'.repeat(64)
      port = 'midi'
    }
    await act(async () => view.rerender(rack(3)))
    await vi.waitFor(() => expect(reads).toBe(mode === 'remove' ? 3 : 2))
    const current = await view.findByTestId(id)
    expect(current.title).toContain('out.' + port)
    await press(current)
    if (mode !== 'unchanged') {
      expect(calls).toHaveLength(0)
      await press(current)
    }
    expect(calls).toHaveLength(1)
    expect(calls[0]).toMatchObject({ expected_source_revision: revision })
  })

  it('pokes a ready inbound webhook from the Patchbay canvas strip card on the second press', async () => {
    const pokeCalls: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ event_id: 'evt-canvas-1', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    const pokeBtn = view.getByTestId('pb-canvas-poke-webhook-gh-pr')
    expect(pokeBtn.textContent).toContain('테스트 신호 보내기')
    await act(async () => {
      fireEvent.click(pokeBtn)
    })
    // The first press only arms the signal, and holds focus so leaving the button can disarm it.
    expect(pokeCalls).toHaveLength(0)
    expect(document.activeElement).toBe(pokeBtn)
    await act(async () => {
      fireEvent.click(pokeBtn)
    })

    expect(pokeCalls).toHaveLength(1)
    expect(pokeCalls[0]?.installation_id).toBe('webhook')
    expect(pokeCalls[0]?.binding_id).toBe('gh-pr')
    expect((pokeCalls[0]?.payload as Record<string, unknown>)?.source).toBe('patchbay_canvas')
  })

  it('sends no test signal on a double click or after focus leaves the armed button', async () => {
    const pokeCalls: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ event_id: 'evt-canvas-2', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)
    const pokeBtn = view.getByTestId('pb-canvas-poke-webhook-gh-pr')

    // A double click is one press: its second click neither arms nor sends.
    await act(async () => { fireEvent.click(pokeBtn, { detail: 1 }) })
    await act(async () => { fireEvent.click(pokeBtn, { detail: 2 }) })
    expect(pokeCalls).toHaveLength(0)

    // Focus leaving the armed button disarms it, so the next press arms again.
    await act(async () => { fireEvent.blur(pokeBtn) })
    await act(async () => { fireEvent.click(pokeBtn, { detail: 1 }) })
    expect(pokeCalls).toHaveLength(0)

    await act(async () => { fireEvent.click(pokeBtn, { detail: 1 }) })
    expect(pokeCalls).toHaveLength(1)

    // A held Enter repeats its keydown; a repeat does not press the button again.
    const heldEnter = createEvent.keyDown(pokeBtn, { key: 'Enter', repeat: true })
    fireEvent(pokeBtn, heldEnter)
    expect(heldEnter.defaultPrevented).toBe(true)

    // Safari clears focus on mousedown, which would disarm the button between
    // its two presses. The press leaves focus where it is.
    const press = createEvent.mouseDown(pokeBtn)
    fireEvent(pokeBtn, press)
    expect(press.defaultPrevented).toBe(true)
  })

  it('keeps wizard choices and presets aligned with each registered protocol and its directions', () => {
    const choices = filterWizardTriggers('', 'http_webhook')
    expect(choices.filter(choice => !choice.example).map(choice => choice.defaultProtocol).sort()).toEqual([...WEBHOOK_PROTOCOLS].sort())
    for (const preset of WEBHOOK_QUICK_PRESETS) {
      const info = WEBHOOK_PROTOCOL_INFO[preset.protocol]
      expect(preset.direction === 'inbound' ? info.inboundSupported : info.outboundSupported).toBe(true)
      expect(preset.defaultPort).toBe(preset.direction === 'inbound' ? info.suggestedInboundPort : info.suggestedOutboundPort)
    }
    for (const [name, protocol] of [['Resend', 'standard_v1'], ['Svix', 'standard_v1'], ['Sentry', 'hmac_sha256_v1'],
      ['Vercel', 'vercel_v1'], ['X-Vercel-Signature', 'vercel_v1'], ['Sentry-Hook-Signature', 'hmac_sha256_v1']] as const) {
      expect(filterWizardTriggers(name, 'http_webhook').map(item => item.defaultProtocol)).toEqual([protocol])
    }
    expect(filterWizardTriggers('Vercel', 'popular')[0]).toMatchObject({
      defaultDirection: 'inbound', bidirectional: false, defaultPort: 'vercel_event',
    })
    expect(filterWizardTriggers('discord', 'http_webhook')[0]).toMatchObject({
      defaultDirection: 'outbound', bidirectional: false,
    })
    // Search from the default tab also finds less common non-HTTP sources.
    const mqttHits = filterWizardTriggers('mqtt', 'popular')
    expect(mqttHits.map((c) => c.id)).toContain('sig-mqtt')
    const midiHits = filterWizardTriggers('건반 midi', 'popular')
    expect(midiHits.map((c) => c.id)).toContain('sig-midi')
    const procHits = filterWizardTriggers('dune 프로세스', 'popular')
    expect(procHits.map((c) => c.id)).toContain('sig-process_watch')
    expect(filterWizardTriggers('깃헙', 'http_webhook').map((c) => c.id)).toEqual(['wh-github'])
  })

  it('finds the Apps Script sender by what a person wants to send', () => {
    for (const query of ['캘린더', '메일', '단축어']) {
      expect(filterWizardTriggers(query, 'popular').map((c) => c.id)).toContain('wh-apps-script')
    }
    const choice = WIZARD_TRIGGER_CHOICES.find((c) => c.id === 'wh-apps-script')!
    expect(choice.defaultProtocol).toBe('bearer_v1')
    expect(choice.example).toBe('apps_script')
    const calendar = filterWizardTriggers('캘린더', 'popular').find(c => c.id === 'wh-google-calendar')
    expect(calendar).toMatchObject({ defaultProtocol: 'bearer_v1', defaultDirection: 'inbound',
      defaultPort: 'calendar_event', example: 'google_calendar' })
    expect(filterWizardTriggers('메일', 'popular').map(c => c.id)).not.toContain('wh-google-calendar')
  })

  it('finds the Google Forms sender by what a person wants to receive', () => {
    for (const query of ['신청서', '구글 폼', '설문', '접수']) {
      expect(filterWizardTriggers(query, 'popular').map((c) => c.id)).toContain('wh-google-forms')
    }
  })

  it.each(['saved', 'rollback', 'deleted', 'draft'])('checks the first inventory after PatchbayRack saves and wires a trigger (%s)', async savedState => {
    const savedRevisions: string[] = []
    const provisionedBodies: Record<string, unknown>[] = []
    const pokeBodies: Record<string, unknown>[] = []
    const freshRevision = 'c'.repeat(64)

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhooks') {
        if (savedState === 'deleted') return jsonResponse({ complete: true, declarations: [] })
        return savedUdpInventory(savedState === 'rollback' ? multiPortWebhookDecl.sourceRevision : freshRevision)
      }
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return jsonResponse({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nrun_id = "ops"\noperator_authority = true\n[binding]\nsources = []\n',
          source_revision: savedRevisions.length ? freshRevision : 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        })
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        savedRevisions.push(String(body.expected_source_revision))
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: freshRevision,
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          write: { state: 'saved', durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        provisionedBodies.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' })
      }
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeBodies.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        if (pokeBodies.length > 1) return jsonResponse({ error: 'offline' }, 503)
        return jsonResponse({ event_id: 'webhook:' + 'd'.repeat(64), state: 'retained', offered: true }, 202)
      }
      if (url === `/api/v1/lane-webhook-receipts/${encodeURIComponent('webhook:' + 'd'.repeat(64))}`) {
        return jsonResponse({
          event_id: 'webhook:' + 'd'.repeat(64),
          delivery_id: null,
          test_signal: true,
          protocol: 'masc_v1',
          run_id: 'ops',
          installation_id: 'webhook',
          binding_id: 'udp-in',
          output_id: 'udp',
          body_sha256: 'e'.repeat(64),
          payload: { source: 'patchbay_trigger_wizard', trigger: 'sig-udp' },
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const savedTomls: string[] = []
    const transport: PatchbayTransport = {
      ...makeStubTransport(),
      savePatch: vi.fn(async (id: string, toml: string) => {
        savedTomls.push(toml)
        return ok({
          kind: 'saved' as const,
          patch: {
            ...snapshotWithWebhook.patches[0]!,
            id,
            toml,
            revision: 'connected',
            enabled: savedState !== 'draft' || savedTomls.length > 1,
            cables: [{
              id: 'cable',
              fromJack: 'addon:ops/webhook.out.udp',
              toJack: 'keeper:maker.in.inbox',
              wake: 'NOW' as const,
              whenFilter: 'any',
              excludeActor: false,
              gate: null,
              lastSubjectKey: null,
              lastFiredAt: null,
            }],
          },
        })
      }),
    }

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${transport}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    if (savedState === 'draft') {
      await act(async () => { fireEvent.click(view.getByTestId('patchbay-toggle-enabled')) })
    }
    // Toolbar button opens directly into the 3-step Wizard.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    expect(view.getByTestId('pb-trigger-wizard')).not.toBeNull()

    // Step 1: Search & choose UDP trigger.
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-search'), { target: { value: 'udp' } })
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })

    // Step 2: Keeper @maker is pre-selected and route preview is shown.
    expect(view.getByTestId('pb-trigger-wizard-step2')).not.toBeNull()
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/webhook.out.udp')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('keeper:maker.in.inbox')
    const generatedKey = (view.getByTestId('pb-wiz-secret') as HTMLInputElement).value
    expect(generatedKey.length).toBeGreaterThanOrEqual(32)

    // Submit 1-click orchestrator.
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })

    // Verify all 4 real backend steps executed with fresh sourceRevision and real Patchbay TOML cable.
    expect(savedRevisions).toEqual(['a'.repeat(64)])
    expect(provisionedBodies).toHaveLength(1)
    expect(provisionedBodies[0]?.expected_source_revision).toBe(freshRevision)
    expect(provisionedBodies[0]?.key).toBe(generatedKey)
    const versions = () => vi.mocked(transport.savePatch).mock.calls.map(call => call[3])
    if (savedState === 'draft') {
      expect(versions()).toEqual([])
      await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-save-draft-patch')) })
      expect(view.queryByTestId('pb-wiz-patch-action-error')?.textContent).toBeUndefined()
      expect(versions()).toEqual(['webhook-base'])
      await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-activate-patch')) })
      expect(versions()).toEqual(['webhook-base', 'connected'])
      return
    }
    expect(versions()).toEqual(['webhook-base'])
    expect(savedTomls).toHaveLength(1)
    expect(savedTomls[0]).toContain('from = "addon:ops/webhook.out.udp"')
    expect(savedTomls[0]).toContain('to = "keeper:maker.in.inbox"')

    if (savedState !== 'saved') {
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      expect(view.queryByTestId('pb-wiz-fill-secret')).toBeNull()
      expect(view.container.textContent).toContain('연결 설정이나 권한이 바뀌었습니다')
      expect(pokeBodies).toHaveLength(0)
      return
    }

    // Step 3: Completion banner, safe placeholder default, opt-in secret fill, instant poke, and wipe.
    expect(view.getByTestId('pb-trigger-wizard-done')).not.toBeNull()
    expect(view.getByTestId('pb-wiz-wire-status').textContent).toContain('자동 연결 및 저장 완료')
    expect(view.getByTestId('pb-wiz-command').textContent).toContain("'<저장한-키>'")
    expect(view.getByTestId('pb-wiz-command').textContent).not.toContain(generatedKey)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-fill-secret'))
    })
    expect(view.getByTestId('pb-wiz-command').textContent).toContain(generatedKey)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-test-poke'))
    })
    expect(pokeBodies).toHaveLength(1)
    expect(pokeBodies[0]?.installation_id).toBe('webhook')
    expect(pokeBodies[0]?.binding_id).toBe('udp-in')
    expect(pokeBodies[0]?.expected_source_revision).toBe(freshRevision)
    expect(view.getByTestId('pb-wiz-poke-receipt').textContent).toContain('webhook:' + 'd'.repeat(64))

    // Inline receipt payload inspection right inside Wizard Step 3.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-inspect-poke-receipt'))
    })
    expect(view.getByTestId('pb-wiz-poke-evidence').textContent).toContain('"trigger": "sig-udp"')
    expect(view.getByTestId('pb-wiz-poke-evidence').textContent).toContain('out.udp')
    expect(view.container.querySelector('.pb-wiz-wire-svg [data-activity]')).toBeNull()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-test-poke')) })
    expect(pokeBodies).toHaveLength(2)
    expect(view.queryByTestId('pb-wiz-poke-receipt')).toBeNull()
    expect(view.queryByTestId('pb-wiz-poke-evidence')).toBeNull()

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-clear-secret'))
    })
    expect(view.getByTestId('pb-wiz-command').textContent).toContain("'<저장한-키>'")
    expect(view.getByTestId('pb-wiz-command').textContent).not.toContain(generatedKey)
  })

  it.each([200, 409, 413, 'removed'])('auto-creates an outbound Discord connection and checks the revision on key retry (%s)', async retryStatus => {
    const calls: string[] = []
    const editedBaseTexts: string[] = []
    const createdTexts: string[] = []
    let keyAttempts = 0

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push(`${init?.method ?? 'GET'} ${url}`)
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        if (body.mode === 'create') createdTexts.push(String(body.source_text))
        const rev = body.mode === 'create' ? '1'.repeat(64) : '2'.repeat(64)
        return jsonResponse({
          document: {
            file_name: String(body.file_name),
            source_path: `/cfg/lane-addons/${String(body.file_name)}`,
            source_text: String(body.source_text),
            source_revision: rev,
            installation_id: String(body.file_name).replace(/\.toml$/, ''),
            enabled: true,
            run_id: 'default',
            binding: { sources: [] },
            webhook_ports: [],
            validation: { valid: true, messages: [] },
          },
          write: { state: body.mode === 'create' ? 'created' : 'saved', durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        editedBaseTexts.push(String(body.source_text))
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\n` })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        keyAttempts += 1
        if (keyAttempts === 1) {
          return jsonResponse({ error: 'temporary keystore lock' }, 503)
        }
        if (retryStatus === 409 || retryStatus === 413) return jsonResponse({ error: 'refused' }, retryStatus)
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook-hub', binding_id: 'alert-discord' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const wiredCalls: Array<{ fromJack: string; toJack: string }> = []
    const onWireCable = vi.fn(async (fromJack: string, toJack: string): Promise<WizardWireOutcome> => {
      wiredCalls.push({ fromJack, toJack })
      return { state: 'saved', patchName: 'trigger-flow', patchEnabled: false, fromJack, toJack }
    })

    const wizard = (id: number, complete: boolean) => html`
      <${PatchbayTriggerWizard}
        declarations=${[]}
        keepers=${['maker']}
        groups=${[{ id: 'ops', name: 'Ops Team' }]}
        onSelectInstallation=${vi.fn()}
        inventoryRead=${{ id, complete }}
        onRefreshAll=${() => 2}
        onWireCable=${onWireCable}
      />
    `
    const view = render(wizard(0, true))

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-discord'))
    })
    expect(view.queryByTestId('pb-wiz-route-preview')).toBeNull()
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-target-keeper-maker'))
      fireEvent.input(view.getByTestId('pb-wiz-destination'), {
        target: { value: 'https://discord.com/api/webhooks/123/secret-token' },
      })
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })

    // Atomic single-write creation: declaration/edit precedes a single POST /declaration (mode: 'create').
    // The new module names the carried webhook package, so the catalog is not read.
    expect(editedBaseTexts).toHaveLength(1)
    expect(editedBaseTexts[0]).toContain('package = "webhook"\n')
    expect(editedBaseTexts[0]).not.toContain('signal-triggers')
    expect(createdTexts).toHaveLength(1)
    expect(createdTexts[0]).toContain('package = "webhook"\n')
    expect(calls).not.toContain('GET /api/v1/lane-addons/package-catalog')
    expect(calls.filter((c) => c === 'POST /api/v1/lane-addons/declaration')).toHaveLength(1)
    expect(calls.indexOf('POST /api/v1/lane-addons/declaration/edit')).toBeLessThan(
      calls.indexOf('POST /api/v1/lane-addons/declaration'),
    )
    expect(wiredCalls).toEqual([{
      fromJack: 'keeper:maker.out.turn_closed',
      toJack: 'addon:default/webhook-hub.in.act:alert_discord',
    }])
    // Disabled patch surfaces honest warn guidance instead of claiming live delivery.
    expect(view.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('warn')
    expect(view.getByTestId('pb-wiz-wire-status').textContent).toContain('현재 패치가 꺼져')
    expect(view.getByRole('link', { name: /이 연결의 타임라인/ }).getAttribute('href'))
      .toBe('#/keepers?view=connectors&installation=webhook-hub&binding=alert-discord')
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('서명 키 등록이 필요합니다')
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('temporary keystore lock')

    if (retryStatus === 'removed') {
      // Neither an older list nor an incomplete response rules out our new binding.
      view.rerender(wizard(1, true))
      expect(view.queryByTestId('pb-trigger-wizard-done')).not.toBeNull()
      view.rerender(wizard(2, false))
      expect(view.queryByTestId('pb-trigger-wizard-done')).not.toBeNull()
      view.rerender(wizard(3, true))
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      expect(view.container.textContent).not.toContain('secret-token')
      expect(keyAttempts).toBe(1)
      return
    }

    // Retry the key once without creating a second cable.
    const retryBtn = Array.from(view.container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('서명 키 다시 저장'),
    )
    expect(retryBtn).toBeDefined()
    await act(async () => {
      fireEvent.click(retryBtn!)
    })
    expect(keyAttempts).toBe(2)
    if (retryStatus === 409 || retryStatus === 413) {
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      expect(view.container.textContent).toContain(retryStatus === 413 ? '키 길이' : '연결 설정이나 권한이 바뀌었습니다')
      expect(wiredCalls).toHaveLength(1)
      return
    }
    expect(view.queryByText('서명 키 다시 저장')).toBeNull()
    expect(view.queryByTestId('pb-wiz-test-poke')).toBeNull()
    expect(view.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('warn')
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).not.toContain('temporary keystore lock')
  })

  it('does not auto-hijack a private keeper-owned declaration when selecting a trigger in the wizard', async () => {
    const privateKeeperDecl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'alice-private',
      bindings: [{
        ...multiPortWebhookDecl.bindings[0]!,
        id: 'alice-gh',
        identity: { kind: 'keeper', keeper: 'alice' },
        canProvision: false,
      }],
    }
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[privateKeeperDecl]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    })
    // Planned route should use a fresh webhook-hub installation rather than alice-private.
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).not.toContain('alice-private')
  })

  it('names the carried signal-triggers package for a new signal module, whatever another declaration names', async () => {
    const privateWebhookOnly: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'alice-private',
      packageId: 'webhook',
      manifestPath: '/pkg/webhook/lane.toml',
      bindings: [{
        ...multiPortWebhookDecl.bindings[0]!,
        id: 'alice-gh',
        identity: { kind: 'keeper', keeper: 'alice' },
        canProvision: false,
      }],
    }
    const editedBaseTexts: string[] = []
    const createdTexts: string[] = []
    const requestedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        editedBaseTexts.push(String(body.source_text))
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        if (body.mode === 'create') createdTexts.push(String(body.source_text))
        return jsonResponse({
          document: {
            file_name: 'signal-hub.toml',
            source_path: '/cfg/lane-addons/signal-hub.toml',
            source_text: String(body.source_text),
            source_revision: 'e'.repeat(64),
            installation_id: 'signal-hub',
            enabled: true,
            run_id: 'default',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          write: { state: 'saved', durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        return jsonResponse({ state: 'provisioned', installation_id: 'signal-hub', binding_id: 'udp-in' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[privateWebhookOnly]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })
    expect(editedBaseTexts).toHaveLength(1)
    expect(editedBaseTexts[0]).toContain('package = "signal-triggers"\n')
    expect(editedBaseTexts[0]).not.toContain('manifest_path')
    expect(createdTexts).toHaveLength(1)
    expect(createdTexts[0]).toContain('package = "signal-triggers"\n')
    expect(requestedUrls).not.toContain('/api/v1/lane-addons/package-catalog')
  })

  it('shows the server refusing a new module whose package is not installed', async () => {
    const refusal = 'lane addon declaration package signal-triggers is not installed; masc carried-addon-setup writes it'
    const requestedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        return jsonResponse({ error: refusal, code: 'invalid_declaration', current: null }, 400)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
    const onSelectInstallation = vi.fn()

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${onSelectInstallation}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })
    expect(view.getByTestId('pb-wiz-error').textContent).toContain(refusal)
    expect(requestedUrls).not.toContain('/api/v1/lane-addons/webhook-credentials')
    expect(onSelectInstallation).not.toHaveBeenCalled()
  })

  it('aborts with CAS conflict when declaration sourceRevision changed since Step 2 opened', async () => {
    const mutatedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return jsonResponse({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nenabled = false\noperator_authority = false\n',
          source_revision: 'f'.repeat(64),
          installation_id: 'webhook',
          enabled: false,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        })
      }
      if (init?.method === 'POST') mutatedUrls.push(url)
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onRefreshAll = vi.fn()
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${onRefreshAll}
      />
    `)
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })
    expect(mutatedUrls).toEqual([])
    expect(onRefreshAll).toHaveBeenCalledTimes(1)
    expect(view.getByTestId('pb-wiz-error').textContent).toContain('그사이 바뀌었습니다')
  })

  it('refreshes parent state if wizard unmounts after declaration save, warns on unsaved already_wired drafts, and respects IME Escape', async () => {
    let resolveKeyProvision: ((res: Response) => void) | null = null
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return Promise.resolve(jsonResponse({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nenabled = true\noperator_authority = true\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        }))
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return Promise.resolve(jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` }))
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return Promise.resolve(jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: 'd'.repeat(64),
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          write: { state: 'saved', durability: 'durable', detail: null },
        }))
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        return new Promise<Response>((resolve) => {
          resolveKeyProvision = resolve
        })
      }
      return Promise.resolve(jsonResponse({}, 404))
    }) as typeof fetch

    const onRefreshAll = vi.fn()
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${onRefreshAll}
      />
    `)

    // IME Escape must not clear the search input while composing (keyCode 229).
    const searchInput = view.getByTestId('pb-wiz-search') as HTMLInputElement
    await act(async () => {
      fireEvent.input(searchInput, { target: { value: 'udp' } })
    })
    await act(async () => {
      fireEvent.keyDown(searchInput, { key: 'Escape', keyCode: 229 })
    })
    expect(searchInput.value).toBe('udp')

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
      await Promise.resolve()
      await Promise.resolve()
    })

    // Unmount wizard while Step 3 (provision) is still pending after POST /declaration saved.
    view.unmount()
    await act(async () => {
      resolveKeyProvision?.(jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' }))
      await Promise.resolve()
    })
    expect(onRefreshAll).toHaveBeenCalledTimes(1)

    // Changing patches between the declaration and wiring must not redirect a cable.
    const wire = vi.fn()
    const open = (id: string) => html`
      <${PatchbayTriggerWizard} declarations=${[multiPortWebhookDecl]} keepers=${['maker']} groups=${[]}
        initialChoiceId="sig-udp" wirePatch=${{ kind: 'saved', id, name: '방송', enabled: true }}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} onWireCable=${wire} />
    `
    resolveKeyProvision = null
    const moved = render(open('north'))
    expect(moved.getByTestId('pb-wiz-route-preview').textContent).toContain('방송 (north)')
    fireEvent.submit(moved.getByTestId('pb-trigger-wizard-step2'))
    await vi.waitFor(() => expect(resolveKeyProvision).not.toBeNull())
    moved.rerender(open('south'))
    await act(async () => {
      resolveKeyProvision?.(jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' }))
    })
    expect(wire).not.toHaveBeenCalled()
    expect(moved.getByTestId('pb-wiz-wire-status').textContent).toContain('자동 연결을 건너뛰었습니다')
    moved.unmount()

    // Unsaved already_wired draft renders honest warn banner instead of ok.
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return jsonResponse({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nenabled = true\noperator_authority = true\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        })
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: 'd'.repeat(64),
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          write: { state: 'saved', durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const draftView = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        wirePatch=${{ kind: 'draft', id: 'unsaved-flow', name: '', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
        onWireCable=${async (fromJack: string, toJack: string): Promise<WizardWireOutcome> => ({
          state: 'already_wired',
          patchName: 'unsaved-flow',
          patchEnabled: true,
          unsavedDraft: true,
          fromJack,
          toJack,
        })}
      />
    `)
    await act(async () => {
      fireEvent.click(draftView.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(draftView.getByTestId('pb-trigger-wizard-step2'))
    })
    expect(draftView.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('warn')
    expect(draftView.getByTestId('pb-wiz-wire-status').textContent).toContain('아직 저장되지 않았습니다')
  })

  it('blocks webhook drawer, manage buttons, and 1-click Poke for shared_read_only Admin (isAdmin=true, canWrite=false) across shelf and stage views, and forces drawer closed when canWrite flips false', async () => {
    const fetchSpy = vi.fn(async () => jsonResponse({}, 404))
    globalThis.fetch = fetchSpy as typeof fetch

    const snapshotWithStageLayout: PatchbaySnapshot = {
      ...snapshotWithWebhook,
      patches: [{
        ...snapshotWithWebhook.patches[0]!,
        layout: {
          bays: [{
            index: 0,
            bayId: 'bay-0',
            title: '1단',
            pinned: false,
            modules: [{ address: 'addon:ops/webhook', kind: 'ADDON', slotIndex: 0 }],
          }],
          cables: [],
        },
      }],
    }

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${false}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithStageLayout}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    // Shelf view hides all webhook mutation and 1-click poke controls for shared_read_only admin.
    expect(view.queryByTestId('pb-webhooks-btn')).toBeNull()
    expect(view.queryByTestId('pb-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-canvas-poke-webhook-gh-pr')).toBeNull()
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()

    // Stage view also hides stage webhook manage and 1-click poke buttons.
    const stageBtn = Array.from(view.container.querySelectorAll('button')).find(
      (btn) => btn.textContent?.trim() === '신호 단',
    )
    expect(stageBtn).toBeDefined()
    await act(async () => {
      fireEvent.click(stageBtn!)
    })
    expect(view.queryByTestId('pb-stage-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-stage-poke-webhook-gh-pr')).toBeNull()
    expect(view.queryByTestId('pb-stage-trigger-wizard')).toBeNull()

    // Now render writable admin, open the drawer, then flip canWrite -> false and confirm forced close.
    view.rerender(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithStageLayout}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).not.toBeNull()

    view.rerender(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${false}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithStageLayout}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(view.queryByTestId('pb-webhooks-btn')).toBeNull()
    expect(view.queryByTestId('pb-stage-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-stage-poke-webhook-gh-pr')).toBeNull()
    expect(view.queryByTestId('pb-stage-trigger-wizard')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('closes webhook drawer and hides webhook mutations & 1-click Poke during Preset Preview and Walkthrough sandboxes', async () => {
    const fetchSpy = vi.fn(async () => jsonResponse({}, 404))
    globalThis.fetch = fetchSpy as typeof fetch

    const snapshotWithPresets: PatchbaySnapshot = {
      ...snapshotWithWebhook,
      templates: shippedPresetTemplates,
    }

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithPresets}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    // Writable live rack shows webhook controls and opens drawer.
    expect(view.queryByTestId('pb-webhooks-btn')).not.toBeNull()
    expect(view.queryByTestId('pb-webhook-manage-webhook')).not.toBeNull()
    expect(view.queryByTestId('pb-canvas-poke-webhook-gh-pr')).not.toBeNull()
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).not.toBeNull()

    // Entering Preset Preview immediately closes the drawer and hides all webhook mutation/poke controls.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-preset-menu-btn'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-preset-preset-it-studio'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(view.queryByTestId('pb-webhooks-btn')).toBeNull()
    expect(view.queryByTestId('pb-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-canvas-poke-webhook-gh-pr')).toBeNull()

    // Exiting Preset Preview restores toolbar button without auto-reopening the closed drawer.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-preset-exit'))
    })
    expect(view.queryByTestId('pb-webhooks-btn')).not.toBeNull()
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()

    // Open drawer again, then enter Walkthrough sandbox: drawer closes and mutation/poke controls hide.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).not.toBeNull()
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-walkthrough-menu-btn'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-walkthrough-track-basic-handoff'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(view.queryByTestId('pb-webhooks-btn')).toBeNull()
    expect(view.queryByTestId('pb-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-canvas-poke-webhook-gh-pr')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('wipes ephemeralSecret and ephemeralBridgeToken on pagehide across Step 2 and Step 3 and disables retry with wiped secret', async () => {
    let keyAttempts = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return jsonResponse({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nrun_id = "ops"\noperator_authority = true\n[binding]\nsources = []\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        })
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "ws-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: 'd'.repeat(64),
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'ws-in', direction: 'inbound', port: 'websocket' }],
            validation: { valid: true, messages: [] },
          },
          write: { state: 'saved', durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        keyAttempts += 1
        return jsonResponse({ error: 'temporary keystore lock' }, 503)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    // Pick WebSocket signal trigger (generates BOTH ephemeralSecret and ephemeralBridgeToken).
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-search'), { target: { value: 'websocket' } })
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-websocket'))
    })

    const secretInput = view.getByTestId('pb-wiz-secret') as HTMLInputElement
    const originalSecret = secretInput.value
    expect(originalSecret.length).toBeGreaterThanOrEqual(32)

    // Dispatch pagehide on Step 2 -> secret cleared immediately.
    await act(async () => {
      window.dispatchEvent(new Event('pagehide'))
    })
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).toBe('')

    // Re-pick WebSocket trigger so both fresh secret and fresh bridge token are populated, then finish to Step 3.
    await act(async () => {
      fireEvent.click(Array.from(view.container.querySelectorAll('button')).find((b) =>
        b.textContent?.includes('다른 트리거 고르기'),
      )!)
    })
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-search'), { target: { value: 'websocket' } })
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-websocket'))
    })
    const step3Secret = (view.getByTestId('pb-wiz-secret') as HTMLInputElement).value
    expect(step3Secret.length).toBeGreaterThanOrEqual(32)
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })

    // Reveal both secret and bridge token in the displayed command.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-fill-secret'))
    })
    const filledCmd = view.getByTestId('pb-wiz-command').textContent ?? ''
    expect(filledCmd).toContain(step3Secret)
    const tokenMatch = filledCmd.match(/MASC_SIGNAL_HTTP_TOKEN='([^']+)'/)
    expect(tokenMatch).not.toBeNull()
    const bridgeToken = tokenMatch![1]!
    expect(bridgeToken).not.toBe('<로컬-토큰>')
    expect(Array.from(view.container.querySelectorAll('button')).some((b) =>
      b.textContent?.includes('서명 키 다시 저장'),
    )).toBe(true)

    // Dispatch pagehide on Step 3 -> wipes secret + bridge token, restores placeholders, removes retry button.
    await act(async () => {
      window.dispatchEvent(new Event('pagehide'))
    })
    const wipedCmd = view.getByTestId('pb-wiz-command').textContent ?? ''
    expect(wipedCmd).not.toContain(step3Secret)
    expect(wipedCmd).not.toContain(bridgeToken)
    expect(wipedCmd).toContain("'<저장한-키>'")
    expect(wipedCmd).toContain("'<로컬-토큰>'")
    expect(view.queryByTestId('pb-wiz-clear-secret')).toBeNull()
    expect(view.queryByTestId('pb-wiz-fill-secret')).toBeNull()
    expect(Array.from(view.container.querySelectorAll('button')).some((b) =>
      b.textContent?.includes('서명 키 다시 저장'),
    )).toBe(false)
    expect(keyAttempts).toBe(1)
  })

  it('resets PatchbayTriggerWizard to Step 1, rejects Step 3 retry/poke synchronously, and closes PatchbayRack drawer on sessionEpoch bump', async () => {
    const pokeCalls: unknown[] = []
    const retryKeyCalls: unknown[] = []
    let keyAttempt = 0
    let failKeyOnce = false

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return jsonResponse({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nrun_id = "ops"\noperator_authority = true\n[binding]\nsources = []\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        })
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: 'e'.repeat(64),
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          write: { state: 'saved', durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        keyAttempt += 1
        if (failKeyOnce && keyAttempt === 1) {
          return jsonResponse({ error: 'temporary lock' }, 503)
        }
        retryKeyCalls.push(JSON.parse(String(init.body)))
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' })
      }
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)))
        return jsonResponse({ event_id: 'evt-1', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    // 1) Step 3 with provisioned key: sessionEpoch bump rejects synchronous poke click and resets to Step 1.
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })
    const pokeBtn = view.getByTestId('pb-wiz-test-poke')

    await act(async () => {
      bumpSessionEpoch()
      // Even if a click races synchronously before React unmounts Step 3, createdEpoch guard rejects it.
      fireEvent.click(pokeBtn)
    })
    expect(pokeCalls).toHaveLength(0)
    expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
    expect(view.queryByTestId('pb-trigger-wizard')).not.toBeNull()
    view.unmount()

    // 2) Step 3 with failed key provision: sessionEpoch bump rejects synchronous retry click and resets to Step 1.
    failKeyOnce = true
    keyAttempt = 0
    retryKeyCalls.length = 0
    const retryView = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await act(async () => {
      fireEvent.click(retryView.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(retryView.getByTestId('pb-trigger-wizard-step2'))
    })
    const retryBtn = Array.from(retryView.container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('서명 키 다시 저장'),
    )
    expect(retryBtn).toBeDefined()

    await act(async () => {
      bumpSessionEpoch()
      fireEvent.click(retryBtn!)
    })
    expect(retryKeyCalls).toHaveLength(0)
    expect(retryView.queryByTestId('pb-trigger-wizard-done')).toBeNull()
    expect(retryView.queryByTestId('pb-trigger-wizard')).not.toBeNull()
    retryView.unmount()

    // 3) PatchbayRack closes webhookDrawerOpen when sessionEpoch advances.
    const rackView = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)
    await act(async () => {
      fireEvent.click(rackView.getByTestId('pb-webhooks-btn'))
    })
    expect(rackView.queryByTestId('patchbay-webhooks-drawer')).not.toBeNull()

    await act(async () => {
      bumpSessionEpoch()
    })
    expect(rackView.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
  })

  it('prevents Enter in pb-wiz-target-search from submitting the wizard form', async () => {
    const fetchSpy = vi.fn(async () => jsonResponse({}, 404))
    globalThis.fetch = fetchSpy as typeof fetch

    const nineKeepers = ['k1', 'k2', 'k3', 'k4', 'k5', 'k6', 'k7', 'k8', 'k9']
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${nineKeepers}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    })
    const targetSearch = view.getByTestId('pb-wiz-target-search') as HTMLInputElement
    await act(async () => {
      fireEvent.input(targetSearch, { target: { value: 'k7' } })
    })

    const enterEvent = createEvent.keyDown(targetSearch, { key: 'Enter' })
    await act(async () => {
      fireEvent(targetSearch, enterEvent)
    })

    expect(enterEvent.defaultPrevented).toBe(true)
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(view.queryByTestId('pb-trigger-wizard-step2')).not.toBeNull()
    expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
  })

  it('ignores Escape during IME composition (nativeEvent.isComposing or keyCode 229) in both pb-wiz-search and pb-wiz-target-search', async () => {
    const nineKeepers = ['k1', 'k2', 'k3', 'k4', 'k5', 'k6', 'k7', 'k8', 'k9']
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${nineKeepers}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    // Step 1: pb-wiz-search
    const searchInput = view.getByTestId('pb-wiz-search') as HTMLInputElement
    await act(async () => {
      fireEvent.input(searchInput, { target: { value: '깃헙' } })
    })
    await act(async () => {
      fireEvent.keyDown(searchInput, { key: 'Escape', isComposing: true })
    })
    expect(searchInput.value).toBe('깃헙')

    await act(async () => {
      fireEvent.keyDown(searchInput, { key: 'Escape', keyCode: 229 })
    })
    expect(searchInput.value).toBe('깃헙')

    // Non-composing Escape still clears the search query.
    await act(async () => {
      fireEvent.keyDown(searchInput, { key: 'Escape', isComposing: false })
    })
    expect(searchInput.value).toBe('')

    // Step 2: pb-wiz-target-search
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    })
    const targetSearch = view.getByTestId('pb-wiz-target-search') as HTMLInputElement
    await act(async () => {
      fireEvent.input(targetSearch, { target: { value: 'k7' } })
    })
    await act(async () => {
      fireEvent.keyDown(targetSearch, { key: 'Escape', isComposing: true })
    })
    expect(targetSearch.value).toBe('k7')

    await act(async () => {
      fireEvent.keyDown(targetSearch, { key: 'Escape', keyCode: 229 })
    })
    expect(targetSearch.value).toBe('k7')

    await act(async () => {
      fireEvent.keyDown(targetSearch, { key: 'Escape', isComposing: false })
    })
    expect(targetSearch.value).toBe('')
  })

  it('cancels stale live rereads and holds draft sync during handleWizardWireCable so draft sync and cable selection never drop', async () => {
    const frameListeners = new Set<ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frameListeners.add(listener)
      return () => { frameListeners.delete(listener) }
    })
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation(() => () => {})
    vi.spyOn(observer, 'subscribeObserverResync').mockImplementation(() => () => {})
    vi.spyOn(observer, 'markViewSynced').mockImplementation(() => {})

    const emitPatchbayChange = () => {
      for (const listener of frameListeners) {
        listener({
          id: 'obs-1',
          event: 'message',
          raw: '{}',
          data: { type: 'workspace_dataset_changed', dataset: 'patchbay' },
        })
      }
    }

    const freshRevision = 'f'.repeat(64)
    let savedPatchOnServer = snapshotWithWebhook.patches[0]!
    const loadSignals: AbortSignal[] = []
    const pendingLoads: Array<(snap: PatchbaySnapshot) => void> = []
    let resolveSavePatch: (() => void) | null = null
    let savePatchStartedResolve: (() => void) | null = null
    const savePatchStarted = new Promise<void>((resolve) => {
      savePatchStartedResolve = resolve
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhooks') return savedUdpInventory(freshRevision)
      if (url.startsWith('/api/v1/lane-addons/declaration?source_path=')) {
        return jsonResponse({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nrun_id = "ops"\noperator_authority = true\n[binding]\nsources = []\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        })
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        // Simulate server emitting workspace_dataset_changed after declaration save, before savePatch begins.
        emitPatchbayChange()
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: freshRevision,
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          write: { state: 'saved', durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const transport: PatchbayTransport = {
      ...makeStubTransport(),
      loadSnapshot: vi.fn((signal: AbortSignal) => {
        loadSignals.push(signal)
        return new Promise<Result<PatchbaySnapshot, ApiError>>((resolve) => {
          pendingLoads.push((snap) => resolve(ok(snap)))
        })
      }),
      savePatch: vi.fn(async (id: string, toml: string) => {
        savePatchStartedResolve?.()
        await new Promise<void>((resolve) => {
          resolveSavePatch = resolve
        })
        savedPatchOnServer = {
          ...snapshotWithWebhook.patches[0]!,
          id,
          toml,
          cables: [{
            id: 'cable-1',
            fromJack: 'addon:ops/webhook.out.udp',
            toJack: 'keeper:maker.in.inbox',
            wake: 'NOW' as const,
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
            lastSubjectKey: null,
            lastFiredAt: null,
          }],
        }
        return ok({ kind: 'saved' as const, patch: savedPatchOnServer })
      }),
    }

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${transport}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })

    // Start wizard submit; wait until handleWizardWireCable enters savePatch.
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
      await savePatchStarted
    })

    // 1) The pre-save reread triggered by declaration save was aborted by rereads.cancelPending().
    expect(loadSignals.length).toBeGreaterThanOrEqual(1)
    expect(loadSignals[0]!.aborted).toBe(true)

    // 2) While savePatch is in flight, another observer reread arrives and resolves with the stale pre-save snapshot.
    await act(async () => {
      emitPatchbayChange()
    })
    const midSaveLoadIdx = pendingLoads.length - 1
    expect(midSaveLoadIdx).toBeGreaterThanOrEqual(1)
    await act(async () => {
      pendingLoads[midSaveLoadIdx]!(snapshotWithWebhook)
    })

    // 3) Finish savePatch; resolve the post-save onRefreshAll reread with the updated server snapshot.
    await act(async () => {
      resolveSavePatch?.()
    })
    await vi.waitFor(() => {
      expect(view.queryByTestId('pb-trigger-wizard-done')).not.toBeNull()
    })
    // Resolve any trailing post-save reread with the saved server patch.
    await act(async () => {
      const last = pendingLoads[pendingLoads.length - 1]
      last?.({ ...snapshotWithWebhook, patches: [savedPatchOnServer] })
    })

    expect(view.getByTestId('pb-wiz-wire-status').textContent).toContain('자동 연결 및 저장 완료')
    // Draft sync and cable selection succeeded (Bar2 cable strip is active for the newly wired cable).
    expect(view.queryByTestId('patchbay-cable-strip')).not.toBeNull()
    expect(view.getByTestId('patchbay-cable-strip').textContent).toContain('maker')
  })

  it('opens a catalog choice on the target form once, without writing or choosing between two installations', async () => {
    const path = patchbayTriggerSetupPath('wh-github')
    const query = Object.fromEntries(new URL(path, 'https://example.test').searchParams)
    const requestedTriggers = patchbayTriggersOf(query)
    expect(patchbayPath('studio', requestedTriggers)).toContain('choice=wh-github')
    expect(patchbayTriggersOf({ ...query, triggers: 'logs' })).not.toHaveProperty('choiceId')
    const onConsume = vi.fn()
    const mutations: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method && init.method !== 'GET') mutations.push(String(input))
      return jsonResponse({}, 404)
    }) as typeof fetch
    const view = render(html`
      <${PatchbayRack} isAdmin=${true} canWrite=${true}
        transport=${makeStubTransport()} initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl, { ...multiPortWebhookDecl, installationId: 'other' }]}
        requestedTriggers=${requestedTriggers} onConsumeRequestedTriggers=${onConsume} />
    `)
    await view.findByTestId('pb-trigger-wizard-step2')
    expect(onConsume).toHaveBeenCalledTimes(1)
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: 'other' } })
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/other.out.github_event_2')
    fireEvent.click(view.getByRole('button', { name: '다른 트리거 고르기' }))
    expect(view.getByTestId('pb-wiz-search')).toBeTruthy()
    fireEvent.click(view.getByTestId('pb-wh-mode-logs'))
    fireEvent.click(view.getByTestId('pb-wh-mode-wizard'))
    expect(view.getByTestId('pb-wiz-search')).toBeTruthy()
    expect(mutations).toEqual([])
  })

  it('ignores an unknown catalog ID and preserves an explicit installation as the inventory arrives', async () => {
    const renderPicker = (id: string, declarations: WebhookDeclarationInventory[]) => html`
      <${PatchbayTriggerWizard} declarations=${declarations} loading=${!declarations.length}
        initialChoiceId=${id} preferredInstallationId="second" keepers=${['maker']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(renderPicker('unknown', []))
    expect(view.getByTestId('pb-wiz-search')).toBeTruthy()
    view.rerender(renderPicker('wh-github', []))
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(renderPicker('wh-github', [multiPortWebhookDecl, { ...multiPortWebhookDecl, installationId: 'second' }]))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/second.out.github_event_2')
  })

  it('starts a fresh wizard for a new navigation, even when only the installation changes', () => {
    const declarations = [multiPortWebhookDecl, { ...multiPortWebhookDecl, installationId: 'second' }]
    const drawer = (seq: number, choice: string, install: string) => html`
      <${PatchbayWebhooksDrawer} open=${true} initialTab="wizard" tabRequestSeq=${seq} initialChoiceId=${choice}
        selectedInstallationId=${install} declarations=${declarations} error=${null} loading=${false}
        keepers=${['maker']} onSelectInstallation=${vi.fn()} onClose=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(drawer(1, 'wh-github', 'webhook'))
    const route = () => view.getByTestId('pb-wiz-route-preview').textContent
    expect(route()).toContain('addon:ops/webhook.out.github_event_2')
    view.rerender(drawer(2, 'wh-github', 'second'))
    expect(route()).toContain('addon:ops/second.out.github_event_2')
    view.rerender(drawer(3, 'wh-slack', 'webhook'))
    expect(route()).toContain('addon:ops/webhook.in.act:')
    expect(view.getByTestId('pb-wiz-destination')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '다른 트리거 고르기' }))
    view.rerender(drawer(3, 'wh-slack', 'webhook'))
    expect(view.getByTestId('pb-wiz-search')).toBeTruthy()
  })

  it('keeps group identity across duplicate names, renames and removal before submission', () => {
    const wizard = (name: string | null) => html`
      <${PatchbayTriggerWizard} declarations=${[]} initialChoiceId="wh-github" keepers=${[]}
        groups=${[{ id: 'south', name: '운영' }, ...(name ? [{ id: 'north', name }] : [])]}
        wirePatch=${{ kind: 'saved', id: 'news', name: '새 소식', enabled: true }} onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(wizard('운영'))
    fireEvent.click(view.getByRole('radio', { name: '그룹 · 운영 (north)' }))
    view.rerender(wizard('긴급 운영'))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('긴급 운영 (north)')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('group:north.in.')
    view.rerender(wizard(null))
    expect(view.queryByTestId('pb-wiz-route-preview')).toBeNull()
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
  })

  it('does not carry the delivery of one trigger over to the next', () => {
    const view = render(html`
      <${PatchbayTriggerWizard} declarations=${[multiPortWebhookDecl]} keepers=${[]} groups=${[{ id: 'ops', name: 'ops' }]}
        initialChoiceId="wh-github" onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `)
    fireEvent.click(view.getByRole('button', { name: /broadcast/ }))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('group:ops.in.broadcast')
    fireEvent.click(view.getByRole('button', { name: /다른 트리거 고르기/ }))
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('group:ops.in.dispatch_one')
  })

  function coldGithubWizard(loading: boolean) {
    const declarations = loading ? [] : [{ ...multiPortWebhookDecl, installationId: 'tenant-a' }]
    return html`
      <${PatchbayTriggerWizard} declarations=${declarations} loading=${loading}
        initialChoiceId="wh-github" keepers=${['reviewer']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
  }

  it('빠른 연결에서 전송 전에 잘못된 조건을 고치고 정수 조건을 저장 요청에 넣는다', async () => {
    const writes: unknown[] = []
    globalThis.fetch = vi.fn<typeof fetch>(async (input, init) => {
      if (String(input) === '/api/v1/lane-addons/declaration/edit') {
        const request: unknown = JSON.parse(String(init?.body))
        writes.push(request)
      }
      return jsonResponse({ error: 'stop after the draft' }, 400)
    })
    const view = render(coldGithubWizard(false))
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: '__create_new__' } })
    const toggle = view.getByTestId('pb-wiz-advanced-toggle')
    fireEvent.click(toggle)
    fireEvent.click(view.getByRole('button', { name: '조건 추가' }))
    fireEvent.input(view.getByLabelText('본문 경로'), { target: { value: '/issue/number' } })
    fireEvent.change(view.getByLabelText('비교 방법'), { target: { value: 'gte' } })
    fireEvent.input(view.getByLabelText('기준 정수'), { target: { value: '100.5' } })
    fireEvent.click(toggle)
    const submit = () => act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    await submit()
    expect(writes).toEqual([])
    expect(view.getByLabelText('기준 정수')).toHaveProperty('value', '100.5')
    fireEvent.input(view.getByLabelText('기준 정수'), { target: { value: '101' } })
    fireEvent.input(view.getByLabelText('본문 경로'), { target: { value: '/issue/number\n' } })
    await submit()
    expect(writes).toEqual([])
    fireEvent.input(view.getByLabelText('본문 경로'), { target: { value: '/issue/number' } })
    await submit()
    expect(writes).toMatchObject([{ change: { kind: 'add_webhook', fields: {
      direction: 'inbound', deliver_when: { '/issue/number': { gte: 101 } },
    } } }])
  })

  it('keeps an explicitly chosen Keeper when a shared installation arrives during setup', async () => {
    const requests: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({ url: String(input), body: init?.body ? JSON.parse(String(init.body)) : null })
      return jsonResponse({ error: 'stop after the draft' }, 400)
    }) as typeof fetch
    const view = render(coldGithubWizard(true))
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    const owner = view.getByRole('combobox', { name: '키 소유 주체' }) as HTMLSelectElement
    fireEvent.change(owner, { target: { value: 'keeper' } })

    view.rerender(coldGithubWizard(false))
    expect(owner.value).toBe('keeper')
    expect(owner.disabled).toBe(false)
    expect((view.getByLabelText('소유 Keeper') as HTMLInputElement).value).toBe('reviewer')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(requests).toEqual([{
      url: '/api/v1/lane-addons/declaration/edit',
      body: {
        source_text: expect.stringContaining('id = "webhook-hub"'),
        change: expect.objectContaining({
          kind: 'add_webhook',
          fields: expect.objectContaining({ identity: { kind: 'keeper', keeper: 'reviewer' } }),
        }),
      },
    }])
  })

  it.each([
    ['연결 ID (binding id)', 'gh-pr', 'github_event'],
    ['Patchbay 포트 이름', 'alerts', 'alerts'],
  ])('keeps the new module after editing %s before inventory arrives', (label, value, port) => {
    const view = render(coldGithubWizard(true))
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    const field = view.getByLabelText(label) as HTMLInputElement
    fireEvent.input(field, { target: { value } })

    view.rerender(coldGithubWizard(false))
    expect(field.value).toBe(value)
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain(`addon:default/webhook-hub.out.${port}`)
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: 'tenant-a' } })
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/tenant-a.out.github_event_2')
  })

  it('still suggests the only shared module when the operator only inspected the advanced settings', () => {
    const view = render(coldGithubWizard(true))
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    view.rerender(coldGithubWizard(false))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/tenant-a.out.github_event_2')
  })

  it('distinguishes an unresolved patch from a proposed new enabled patch before saving', () => {
    const wizard = (kind: 'loading' | 'create') => html`
      <${PatchbayTriggerWizard} declarations=${[]} initialChoiceId="wh-github" keepers=${['maker']} groups=${[]}
        wirePatch=${kind === 'create' ? { kind, id: 'trigger-flow-2' } : { kind }}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(wizard('loading'))
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(wizard('create'))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('trigger-flow-2 생성 및 활성화')
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(false)
  })

  const tenantA = { ...multiPortWebhookDecl, installationId: 'tenant-a' }
  const tenantB = { ...multiPortWebhookDecl, installationId: 'tenant-b' }
  function namedGithubWizard(declarations?: WebhookDeclarationInventory[]) {
    return html`
      <${PatchbayTriggerWizard} declarations=${declarations ?? []} loading=${declarations === undefined}
        initialChoiceId="wh-github" preferredInstallationId="tenant-b" keepers=${['maker', 'reviewer']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
  }

  it('keeps a hidden Keeper key owner when changing direction on the same module', async () => {
    const changes: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons/declaration/edit') {
        changes.push(JSON.parse(String(init?.body)).change)
      }
      return jsonResponse({ error: 'stop after the draft' }, 400)
    }) as typeof fetch
    const view = render(coldGithubWizard(false))
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: '__create_new__' } })
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    fireEvent.change(view.getByRole('combobox', { name: '키 소유 주체' }), { target: { value: 'keeper' } })
    fireEvent.input(view.getByLabelText('소유 Keeper'), { target: { value: 'maker' } })
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    fireEvent.click(view.getByTestId('pb-wiz-dir-outbound'))
    fireEvent.input(view.getByTestId('pb-wiz-destination'), { target: { value: 'https://example.test/events' } })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(changes).toMatchObject([{
      kind: 'add_webhook',
      fields: { direction: 'outbound', identity: { kind: 'keeper', keeper: 'maker' } },
    }])
  })

  it.each(['wh-github', 'sig-git_watch'])('waits for a named module missing from a cached inventory (%s)', choice => {
    const wizard = (loading: boolean) => html`
      <${PatchbayTriggerWizard} declarations=${loading ? [tenantA] : [tenantA, tenantB]} loading=${loading}
        initialChoiceId=${choice} preferredInstallationId="tenant-b" keepers=${['maker']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(wizard(true))
    const module = () => (view.getByRole('combobox', { name: '저장할 모듈' }) as HTMLSelectElement).value
    expect(module()).toBe('tenant-b')
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(wizard(false))
    expect(module()).toBe('tenant-b')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/tenant-b.out.')
  })

  it('resolves the named installation after picking a Keeper target while the inventory loads', () => {
    const view = render(namedGithubWizard())
    fireEvent.click(view.getByTestId('pb-wiz-target-keeper-reviewer'))
    const installation = view.getByRole('combobox', { name: '저장할 모듈' }) as HTMLSelectElement
    expect(installation.value).toBe('tenant-b')
    expect(installation.selectedOptions[0]?.textContent).toContain('확인 중')
    expect(view.queryByTestId('pb-wiz-route-preview')).toBeNull()
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(namedGithubWizard([tenantA, tenantB]))
    expect(installation.value).toBe('tenant-b')
    const route = view.getByTestId('pb-wiz-route-preview').textContent
    expect(route).toContain('addon:ops/tenant-b.out.github_event_2')
    expect(route).toContain('@reviewer')
  })

  it('keeps an unnamed draft separate after a Keeper target was explicitly chosen', () => {
    const view = render(coldGithubWizard(true))
    fireEvent.click(view.getByTestId('pb-wiz-target-keeper-reviewer'))
    view.rerender(coldGithubWizard(false))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
  })

  it('keeps explicit ownership in a new module even when a shared installation was named', () => {
    const view = render(namedGithubWizard())
    fireEvent.click(view.getByTestId('pb-wiz-target-keeper-reviewer'))
    fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle'))
    const owner = view.getByRole('combobox', { name: '키 소유 주체' }) as HTMLSelectElement
    fireEvent.change(owner, { target: { value: 'keeper' } })
    view.rerender(namedGithubWizard([tenantA, tenantB]))
    expect(owner.value).toBe('keeper')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    expect(view.getByRole('status').textContent).toMatch(/tenant-b.*새 모듈/)
  })

  it.each(['missing', 'private'])('explains the new module fallback when the requested installation is %s', (reason) => {
    const view = render(namedGithubWizard())
    fireEvent.click(view.getByTestId('pb-wiz-target-keeper-reviewer'))
    const privateB: WebhookDeclarationInventory = {
      ...tenantB,
      bindings: tenantB.bindings.map(b => ({ ...b, identity: { kind: 'keeper', keeper: 'maker' } })),
    }
    view.rerender(namedGithubWizard(reason === 'missing' ? [tenantA] : [tenantA, privateB]))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    const notice = view.getByRole('status').textContent
    expect(notice).toMatch(/tenant-b.*새 모듈/)
    expect(notice).toContain(reason === 'missing' ? '찾을 수 없' : 'Keeper 전용')
  })

  it('builds and strictly parses Patchbay trigger deep-link paths', () => {
    expect(patchbayTriggersPath('wizard', 'webhook')).toBe('/lanes?view=patchbay&triggers=wizard&install=webhook')
    expect(patchbayTriggersPath('logs')).toBe('/lanes?view=patchbay&triggers=logs')
    expect(patchbayTriggersOf({ view: 'patchbay', triggers: 'wizard', install: 'signal-hub' })).toEqual({
      tab: 'wizard',
      installationId: 'signal-hub',
    })
    expect(patchbayTriggersPath('wizard', null, 'builder')).toBe('/lanes?view=patchbay&triggers=wizard&keeper=builder')
    expect(patchbayTriggersOf({ view: 'patchbay', triggers: 'wizard', keeper: 'builder' })).toEqual({
      tab: 'wizard',
      installationId: null,
      keeper: 'builder',
    })
    expect(patchbayTriggersOf({ view: 'patchbay', triggers: 'logs', install: '  ' })).toEqual({
      tab: 'logs',
      installationId: null,
    })
    expect(patchbayTriggersOf({ view: 'patchbay', triggers: 'unknown' })).toBeNull()
    expect(patchbayTriggersOf({ view: 'patchbay' })).toBeNull()
  })

  it('opens Patchbay drawer directly via requestedTriggers deep-link, displays live webhook logs, filters errors, and inspects receipt JSON inline', async () => {
    const idIn = '1'.repeat(64)
    const idRej = '2'.repeat(64)
    const idSlack = '3'.repeat(64)
    const idOlder = '4'.repeat(64)
    const receiptId = `webhook:${'f'.repeat(64)}`
    const requestedUrls: string[] = []

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url === '/api/v1/external-activity') {
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [
            {
              id: idIn,
              ts: 1_760_000_300,
              service: 'webhook',
              kind: 'webhook_in',
              state: 'received',
              installation: 'webhook',
              label: 'udp-in',
              keeper: null,
              http_status: null,
              receipt_id: receiptId,
              detail: null,
            },
            {
              id: idRej,
              ts: 1_760_000_200,
              service: 'webhook',
              kind: 'webhook_rejected',
              state: 'rejected',
              installation: 'webhook',
              label: 'gh-pr',
              keeper: null,
              http_status: 401,
              receipt_id: null,
              detail: 'signature_invalid',
            },
            {
              id: idSlack,
              ts: 1_760_000_150,
              service: 'slack',
              kind: 'message',
              state: 'received',
              installation: null,
              label: '#general',
              keeper: 'maker',
              http_status: null,
            },
          ],
          next: idSlack,
        })
      }
      if (url === `/api/v1/external-activity?before=${idSlack}`) {
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [
            {
              id: idOlder,
              ts: 1_760_000_100,
              service: 'webhook',
              kind: 'webhook_out',
              state: 'confirmed',
              installation: 'webhook',
              label: 'slack-out',
              keeper: 'maker',
              http_status: 200,
              receipt_id: null,
              detail: null,
            },
          ],
          next: null,
        })
      }
      if (url === `/api/v1/lane-webhook-receipts/${encodeURIComponent(receiptId)}`) {
        return jsonResponse({
          event_id: receiptId,
          delivery_id: 'udp-deliv-42',
          test_signal: false,
          protocol: 'masc_v1',
          run_id: 'ops',
          installation_id: 'webhook',
          binding_id: 'udp-in',
          output_id: 'udp',
          body_sha256: '9'.repeat(64),
          payload: { hello: 'udp', freq: 1000 },
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onConsume = vi.fn()
    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
        requestedTriggers=${{ tab: 'logs', installationId: 'webhook' }}
        onConsumeRequestedTriggers=${onConsume}
      />
    `)

    expect(onConsume).toHaveBeenCalledTimes(1)
    await vi.waitFor(() => {
      expect(view.getByTestId(`pb-log-row-${idIn}`)).not.toBeNull()
    })
    // Non-webhook Slack channel activity is excluded; rejected webhook shows HTTP 401 + Korean detail label.
    expect(view.queryByTestId(`pb-log-row-${idSlack}`)).toBeNull()
    expect(view.getByTestId(`pb-log-row-${idRej}`).textContent).toContain('HTTP 401')
    expect(view.getByTestId(`pb-log-row-${idRej}`).textContent).toContain('서명 불일치')

    // Inspect inline receipt payload JSON.
    await act(async () => {
      fireEvent.click(view.getByTestId(`pb-log-receipt-btn-${idIn}`))
    })
    await vi.waitFor(() => {
      expect(view.getByTestId(`pb-log-receipt-body-${idIn}`).textContent).toContain('"hello": "udp"')
    })
    expect(view.getByTestId(`pb-log-receipt-body-${idIn}`).textContent).toContain('udp-deliv-42')

    // Filter to errors hides inbound row and keeps rejected row.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-log-filter-errors'))
    })
    expect(view.queryByTestId(`pb-log-row-${idIn}`)).toBeNull()
    expect(view.queryByTestId(`pb-log-row-${idRej}`)).not.toBeNull()

    // Restore all and paginate to load older outbound row.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-log-filter-all'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-log-load-more'))
    })
    await vi.waitFor(() => {
      expect(view.getByTestId(`pb-log-row-${idOlder}`).textContent).toContain('발신 완료 (HTTP 200)')
    })
    expect(requestedUrls).toContain(`/api/v1/external-activity?before=${idSlack}`)
  })

  it('reconciles preferredInstallationId on cold deep-link once declarations finish loading, and reports scanned count honestly when chat activity fills early pages', async () => {
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[]}
        loading=${true}
        preferredInstallationId="webhook"
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)

    // Declarations resolve asynchronously -> Step 2 reconciles onto preferredInstallationId "webhook".
    view.rerender(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await vi.waitFor(() => {
      expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/webhook.out.udp')
    })
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(false)
    view.unmount()

    // Activity feed with non-webhook chat rows and a remaining nextCursor shows honest scanned count instead of claiming empty ledger.
    let pageCalls = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/external-activity')) {
        pageCalls += 1
        const cursor = String(pageCalls).repeat(64)
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [{
            id: cursor,
            ts: 1_760_000_500 - pageCalls * 10,
            service: 'slack',
            kind: 'message',
            state: 'received',
            installation: null,
            label: '#chat',
            keeper: 'maker',
            http_status: null,
          }],
          next: cursor,
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const drawerView = render(html`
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
      expect(drawerView.getByTestId('pb-log-empty').textContent).toContain('최근 외부 활동 3건 중 Webhook')
    })
    expect(pageCalls).toBe(3)
    expect(drawerView.getByTestId('pb-log-load-more')).not.toBeNull()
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

  it.each(['sourcePath', 'sourceRevision'])('resets transient wizard input after the selected %s changes under the same installation', async field => {
    const wizard = (decl: WebhookDeclarationInventory) => html`
      <${PatchbayTriggerWizard} declarations=${[decl]} preferredInstallationId="webhook" initialChoiceId="wh-github"
        keepers=${[]} groups=${[]} loading=${false} onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />`
    const view = render(wizard(multiPortWebhookDecl))
    const secret = () => view.getByTestId('pb-wiz-secret') as HTMLInputElement
    fireEvent.input(secret(), { target: { value: 'private-wizard-key' } })
    view.rerender(wizard({ ...multiPortWebhookDecl }))
    expect(secret().value).toBe('private-wizard-key')
    view.rerender(wizard({ ...multiPortWebhookDecl, [field]: 'changed' }))
    await vi.waitFor(() => expect(view.getByTestId('pb-wiz-search')).toBeTruthy())
    expect(view.container.textContent).toContain('선택한 모듈이 바뀌어')
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    expect(secret().value).not.toBe('private-wizard-key')
  })

  it.each([true, false])('reconciles a missing selected installation only after an authoritative list (complete=%s)', async complete => {
    const secondDecl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'webhook-secondary',
      runId: 'alt',
      enabled: false,
      operatorAuthority: false,
      bindings: [],
    }
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl, secondDecl]}
        loading=${false}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    })
    // Initially picked multiPortWebhookDecl ("webhook").
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/webhook.out.github_event')

    fireEvent.input(view.getByTestId('pb-wiz-secret'), { target: { value: 'private-removed-secret' } })
    // Remove "webhook" while "webhook-secondary" remains -> must stay on fresh module creation with notice, never silently jump to webhook-secondary.
    const refreshed = (loading: boolean) => html`
      <${PatchbayTriggerWizard}
        declarations=${[secondDecl]}
        loading=${loading}
        inventoryRead=${{ id: 2, complete }}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `
    view.rerender(refreshed(true))
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).toBe('private-removed-secret')
    view.rerender(refreshed(false))
    if (!complete) {
      expect(view.queryByTestId('pb-trigger-wizard-step2')).toBeNull()
      expect(view.container.textContent).toContain('목록을 일부만')
      return
    }
    await vi.waitFor(() => {
      expect(view.container.textContent).toContain('선택했던 설치 모듈이 목록에서 사라져 새 모듈 자동 생성으로 전환했습니다.')
    })
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).not.toContain('webhook-secondary')
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).not.toBe('private-removed-secret')
  })

  it.each([
    ['git-watch-2', 'studio_updates'],
    ['git-watch', 'fs_watch'],
    ['git-watch', 'stdin_pipe'],
  ])('stops an unrecoverable Git signal before any declaration write (%s, %s)', async (id, port) => {
    const requests: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push((init?.method ?? 'GET') + ' ' + String(input))
      return jsonResponse({}, 404)
    }) as typeof fetch
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]} keepers=${[]} groups=${[]} activePatchName=${null}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()}
      />
    `)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-sig-git_watch')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-advanced-toggle')) })
    await act(async () => {
      fireEvent.input(view.getByLabelText(/binding id/), { target: { value: id } })
      fireEvent.input(view.getByLabelText(/Patchbay 포트 이름/), { target: { value: port } })
    })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(requests).toEqual([])
    expect(view.getByTestId('pb-wiz-error').textContent).toContain('git_watch')
  })

  it.each(['empty', 'stale'])('offers a separate module for a second device after inventory refresh (%s) and keeps explicit reuse', state => {
    const previous = state === 'empty' ? [] : [{ ...multiPortWebhookDecl, bindings: [] }]
    const occupied = { ...multiPortWebhookDecl, bindings: [
      { ...multiPortWebhookDecl.bindings[0]!, id: 'git-watch', port: 'git_watch', protocol: 'masc_v1' },
    ] }
    const wizard = (loading: boolean) => html`
      <${PatchbayTriggerWizard} initialChoiceId="sig-git_watch" loading=${loading}
        declarations=${loading ? previous : [occupied]} keepers=${['maker']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(wizard(true))
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(wizard(false))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/signal-hub.out.git_watch')
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: 'webhook' } })
    const route = view.getByTestId('pb-wiz-route-preview')
    expect(route.textContent).toContain('addon:ops/webhook.out.git_watch')
    expect(route.textContent).not.toContain('git_watch_2')
    expect(view.getByRole('status').textContent).toContain('배선을 공유합니다')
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
      if (path.startsWith('/api/v1/lane-addons/declaration?')) return jsonResponse(document)
      if (path.endsWith('/declaration/edit')) return jsonResponse({ source_text: document.source_text + '\n[webhooks.git-watch]' })
      if (path.endsWith('/declaration') && init?.method === 'POST') return jsonResponse({
        document: { ...document, source_revision: 'b'.repeat(64),
          webhook_ports: [{ id: git.id, direction: 'inbound', port: git.port }] },
        write: { state: 'saved', durability: 'durable', detail: null },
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
      if (path.startsWith('/api/v1/lane-addons/declaration?')) return jsonResponse(document)
      if (path.endsWith('/declaration/edit')) return jsonResponse({ source_text: document.source_text + '\n[webhooks.git-watch-2]' })
      if (path.endsWith('/declaration') && init?.method === 'POST') {
        return jsonResponse({
          document: { ...document, source_revision: 'b'.repeat(64),
            webhook_ports: [...document.webhook_ports, { id: 'git-watch-2', direction: 'inbound', port: 'git_watch' }] },
          write: { state: 'saved', durability: 'durable', detail: null },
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
    expect(view.getByTestId('pb-wiz-command').textContent).toContain('"arg":"/project/b"')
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

  it('sends the declared signal type when a canvas binding uses a custom port', async () => {
    const pokeCalls: { payload: { trigger_kind: string } }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)))
        return jsonResponse({ event_id: 'evt-custom', state: 'already_retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
    const decl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl, packageId: 'signal-triggers',
      bindings: [{
        ...multiPortWebhookDecl.bindings[0]!, id: 'git-watch', port: 'studio_updates',
        patchbayJack: 'addon:ops/webhook.out.studio_updates',
      }],
    }
    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[decl]}
      />
    `)
    await act(async () => { fireEvent.click(view.getByTestId('pb-canvas-poke-webhook-git-watch')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-canvas-poke-webhook-git-watch')) })
    expect(pokeCalls.map((request) => request.payload.trigger_kind)).toEqual(['git_watch'])
    expect(view.container.querySelector('.pb-pulse-packet')).toBeNull()
  })

  it('separates a Stage Poke receipt from successive server dispatches and opens the wizard', async () => {
    let passageRead = true
    let lastFiredAt: number | null = 1_760_000_100
    const makeLiveSnapshot = (): PatchbaySnapshot => ({
      ...snapshotWithWebhook,
      passageReadError: passageRead ? null : 'passages: not a directory',
      patches: [{
        ...snapshotWithWebhook.patches[0]!,
        cables: [{
          id: 'c-wh-1',
          fromJack: 'addon:ops/webhook.out.github_event',
          toJack: 'keeper:maker.in.inbox',
          wake: 'NOW',
          whenFilter: '',
          excludeActor: false,
          gate: null,
          lastFiredAt,
          undelivered: passageRead ? [] : null,
          waiting: null,
        }],
        layout: {
          bays: [
            {
              index: 0,
              bayId: 'bay-0',
              title: '1단',
              pinned: false,
              modules: [{ address: 'addon:ops/webhook', kind: 'ADDON', slotIndex: 0 }],
            },
            {
              index: 1,
              bayId: 'bay-1',
              title: '2단',
              pinned: false,
              modules: [{ address: 'keeper:maker', kind: 'KEEPER', slotIndex: 0 }],
            },
          ],
          cables: [{ cableId: 'c-wh-1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      }],
    })

    const transport: PatchbayTransport = {
      ...makeStubTransport(),
      loadSnapshot: vi.fn(async () => ok(makeLiveSnapshot())),
    }

    let stagePokes = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        stagePokes += 1
        return jsonResponse({ event_id: 'evt-stage-poke', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const rectSpy = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      const jack = this.dataset.pbStageJack ?? this.dataset.pbJack
      if (jack === 'addon:ops/webhook.out.github_event') return new DOMRect(120, 80, 10, 10)
      if (jack === 'keeper:maker.in.inbox') return new DOMRect(360, 80, 10, 10)
      if (this.dataset.pbStageCard === 'addon:ops/webhook') return new DOMRect(20, 40, 110, 80)
      if (this.dataset.pbStageCard === 'keeper:maker') return new DOMRect(350, 40, 110, 80)
      return new DOMRect(0, 0, 800, 400)
    })

    try {
      const view = render(html`
        <${PatchbayRack}
          isAdmin=${true}
          canWrite=${true}
          transport=${transport}
          initialSnapshot=${makeLiveSnapshot()}
          initialWebhookDeclarations=${[multiPortWebhookDecl]}
          refreshToken=${1}
        />
      `)

      // Removing the shelf need not dispatch blur. Its first press cannot
      // confirm a new button for the same binding in the stage view.
      await act(async () => { fireEvent.click(view.getByTestId('pb-canvas-poke-webhook-gh-pr')) })
      // Switch to Stage view (`신호 단`). Initial load must NOT invent a false pulse.
      const stageBtn = Array.from(view.container.querySelectorAll('button')).find(
        (btn) => btn.textContent?.trim() === '신호 단',
      )
      expect(stageBtn).toBeDefined()
      await act(async () => {
        fireEvent.click(stageBtn!)
      })
      await vi.waitFor(() => expect(view.getByTestId('pb-stage-wire-c-wh-1')).not.toBeNull())
      expect(view.getByTestId('pb-stage-wire-c-wh-1').getAttribute('data-pulsing')).toBe('false')
      expect(view.getByTestId('pb-stage-trigger-wizard')).not.toBeNull()

      const wire = () => view.getByTestId('pb-stage-wire-c-wh-1')
      const card = () => view.getByTestId('pb-stage-card-keeper:maker')
      const refresh = async (token: number) => {
        await act(async () => {
          view.rerender(html`
            <${PatchbayRack}
              isAdmin=${true}
              canWrite=${true}
              transport=${transport}
              initialSnapshot=${makeLiveSnapshot()}
              initialWebhookDeclarations=${[multiPortWebhookDecl]}
              refreshToken=${token}
            />
          `)
        })
      }
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      try {
        const stagePoke = () => view.getByTestId('pb-stage-poke-webhook-gh-pr')
        await act(async () => { fireEvent.click(stagePoke()) })
        expect(stagePokes).toBe(0)
        await act(async () => { fireEvent.blur(stagePoke()) })
        await act(async () => { fireEvent.click(stagePoke()) })
        expect(stagePokes).toBe(0)
        expect(document.activeElement).toBe(stagePoke())
        const heldEnter = createEvent.keyDown(stagePoke(), { key: 'Enter', repeat: true })
        fireEvent(stagePoke(), heldEnter)
        expect(heldEnter.defaultPrevented).toBe(true)
        const press = createEvent.mouseDown(stagePoke())
        fireEvent(stagePoke(), press)
        expect(press.defaultPrevented).toBe(true)
        await act(async () => { fireEvent.click(stagePoke()) })
        expect(stagePokes).toBe(1)
        expect(transport.loadSnapshot).toHaveBeenCalled()
        expect(wire().dataset.pulsing).toBe('false')
        expect(card().dataset.pulsed).toBe('false')

        lastFiredAt = 1_760_000_250
        await refresh(2)
        const first = view.getByTestId('pb-stage-observed-c-wh-1')
        expect(wire().dataset.activity).toBe('observed')
        expect(card().dataset.pulsed).toBe('true')
        await refresh(3)
        expect(view.getByTestId('pb-stage-observed-c-wh-1')).toBe(first)
        lastFiredAt = 1_760_000_251
        await refresh(4)
        expect(view.getByTestId('pb-stage-observed-c-wh-1')).not.toBe(first)
        await act(async () => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS) })
        expect(wire().dataset.pulsing).toBe('false')
        expect(card().dataset.pulsed).toBe('false')

        passageRead = false
        lastFiredAt = null
        await refresh(5)
        passageRead = true
        lastFiredAt = 1_760_000_251
        await refresh(6)
        expect(wire().dataset.pulsing).toBe('false')
        lastFiredAt = 1_760_000_252
        await refresh(7)
        expect(wire().dataset.pulsing).toBe('true')
        await act(async () => { bumpSessionEpoch() })
        expect(wire().dataset.pulsing).toBe('false')
        lastFiredAt = 1_760_000_300
        await refresh(8)
        expect(wire().dataset.pulsing).toBe('false')
      } finally {
        vi.useRealTimers()
      }

      // Clicking Stage toolbar "+ 트리거 마법사" opens the Wizard drawer directly.
      await act(async () => {
        fireEvent.click(view.getByTestId('pb-stage-trigger-wizard'))
      })
      expect(view.getByTestId('patchbay-webhooks-drawer')).not.toBeNull()
    } finally {
      rectSpy.mockRestore()
    }
  })

  function targetWizard(keepers: readonly string[], preferredKeeper?: string) {
    return html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredKeeper=${preferredKeeper}
        keepers=${keepers}
        groups=${[]}
        activePatchName=${null}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `
  }

  it('preserves the explicit later choice when opening the configuration step', async () => {
    const view = render(targetWizard(['alice', 'bob'], 'bob'))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-none')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github')) })
    expect(view.getByTestId('pb-wiz-target-none').getAttribute('aria-checked')).toBe('true')
    expect(view.getByTestId('pb-wiz-target-keeper-bob').getAttribute('aria-checked')).toBe('false')
  })

  it('does not reroute an unavailable selection to the first remaining Keeper', async () => {
    const fetchSpy = vi.fn(async () => jsonResponse({}, 404))
    globalThis.fetch = fetchSpy as typeof fetch
    const view = render(targetWizard(['alice', 'bob']))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-keeper-bob')) })
    view.rerender(targetWizard(['alice']))
    const quick = view.getByTestId('pb-wiz-quick-wh-github') as HTMLButtonElement
    await act(async () => { fireEvent.click(quick) })
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(quick.disabled).toBe(true)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github')) })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(fetchSpy).not.toHaveBeenCalled()
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-target-keeper-alice')) })
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(false)
  })

  it('keeps a manual override when the deep-linked Keeper arrives late', async () => {
    const view = render(targetWizard(['alice', 'eve'], 'bob'))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-keeper-eve')) })
    view.rerender(targetWizard(['alice', 'eve', 'bob'], 'bob'))
    expect(view.getByTestId('pb-wiz-quick-target-keeper-eve').getAttribute('aria-checked')).toBe('true')
    expect(view.getByTestId('pb-wiz-quick-wh-github').textContent).toContain('@eve')
  })

  it('waits for a deep-linked target before offering quick connect', async () => {
    const view = render(targetWizard(['alice'], 'bob'))
    expect((view.getByTestId('pb-wiz-quick-wh-github') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(targetWizard(['alice', 'bob'], 'bob'))
    expect((view.getByTestId('pb-wiz-quick-wh-github') as HTMLButtonElement).disabled).toBe(false)
    expect(view.getByTestId('pb-wiz-quick-wh-github').textContent).toContain('@bob')
  })

  it.each(['success', 'first', 'activate', 'replace', 'signal', 'too-large', 'correct-key'])('checks the selected declaration through the wizard (%s)', async conflict => {
    const provisionedKeys: string[] = []
    const submittedPorts: string[] = []
    const baseDoc = {
      file_name: 'webhook.toml',
      source_path: multiPortWebhookDecl.sourcePath,
      source_revision: multiPortWebhookDecl.sourceRevision,
      source_text: 'id = "webhook"\nrun_id = "ops"\nmanifest_path = "packages/webhook-0.1.0/lane.toml"\nenabled = true\noperator_authority = true\n',
      installation_id: 'webhook',
      enabled: true,
      run_id: 'ops',
      binding: { sources: [] },
      validation: { valid: true, messages: [] },
      webhook_ports: [],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.includes('/api/v1/lane-addons/declaration?')) {
        return jsonResponse(submittedPorts.length
          ? { ...baseDoc, source_revision: conflict === 'activate' ? 'rev-3' : 'rev-2' } : baseDoc)
      }
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        const { change } = JSON.parse(String(init?.body))
        if (change.kind === 'add_webhook') submittedPorts.push(change.fields.output_id)
        return jsonResponse({ source_text: baseDoc.source_text + '\n[[webhooks]]\n' })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_revision: 'rev-2' },
          write: { state: 'saved', durability: 'durable', detail: null },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-credentials')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as {
          key: string
          expected_source_revision: string
          installation_id: string
          binding_id: string
        }
        provisionedKeys.push(`${body.expected_source_revision}:${body.key}`)
        if (conflict === 'too-large' || (conflict === 'correct-key' && provisionedKeys.length === 2)) {
          return jsonResponse({ error: 'too large' }, 413)
        }
        if (conflict === 'first' || conflict === 'signal' || (conflict === 'replace' && provisionedKeys.length > 1)) {
          return jsonResponse({ error: 'webhook declaration changed' }, 409)
        }
        return jsonResponse({
          state: 'provisioned',
          installation_id: body.installation_id,
          binding_id: body.binding_id,
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const wired: Array<{ fromJack: string; toJack: string }> = []
    const onRefresh = vi.fn()
    const onSignalConfigured = vi.fn()
    const onActivatePatch = vi.fn(async () => ({ ok: true as const, patchName: 'ops-flow', patchEnabled: true }))
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        preferredKeeper="bob"
        keepers=${['alice', 'bob']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${onRefresh} onSignalConfigured=${onSignalConfigured}
        onWireCable=${async (fromJack: string, toJack: string) => {
          wired.push({ fromJack, toJack })
          return { state: 'saved', patchName: 'ops-flow', patchEnabled: false, fromJack, toJack }
        }}
        onActivatePatch=${onActivatePatch}
      />
    `)

    // Step 1 pre-selects preferredKeeper ("bob") and keeps a manual override when user switches target.
    expect(view.getByTestId('pb-wiz-quick-target-keeper-bob').getAttribute('aria-checked')).toBe('true')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-keeper-alice')) })
    expect(view.getByTestId('pb-wiz-quick-target-keeper-alice').getAttribute('aria-checked')).toBe('true')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-keeper-bob')) })
    expect(view.getByTestId('pb-wiz-quick-target-keeper-bob').getAttribute('aria-checked')).toBe('true')
    const quickBtn = view.getByTestId('pb-wiz-quick-wh-github')
    expect(quickBtn.textContent).toContain('@bob')

    // Click 1 inside wizard -> skips Step 2 and finishes in Step 3 wired directly to @bob.
    if (conflict === 'signal') {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
      await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    } else await act(async () => { fireEvent.click(quickBtn) })
    if (conflict === 'first' || conflict === 'signal' || conflict === 'too-large') {
      expect(provisionedKeys).toHaveLength(1)
      expect(onRefresh).toHaveBeenCalledTimes(1)
      expect(wired).toHaveLength(0)
      expect(onSignalConfigured).not.toHaveBeenCalled()
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      expect(view.container.textContent).toContain(conflict === 'too-large' ? '키 길이' : '연결 설정이나 권한이 바뀌었습니다')
      return
    }
    expect(view.getByTestId('pb-trigger-wizard-done')).not.toBeNull()
    // The existing GitHub output belongs to another binding. Both the
    // edited declaration and the new cable must use the same free port.
    expect(submittedPorts).toEqual(['github_event_2'])
    expect(wired).toEqual([
      { fromJack: 'addon:ops/webhook.out.github_event_2', toJack: 'keeper:bob.in.inbox' },
    ])
    expect(provisionedKeys).toHaveLength(1)

    // Wire banner offers 1-click patch activation because patchEnabled was false.
    expect(view.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('warn')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-activate-patch')) })
    if (conflict === 'activate') {
      expect(onActivatePatch).not.toHaveBeenCalled()
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      return
    }
    expect(onActivatePatch).toHaveBeenCalledTimes(1)
    expect(view.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('ok')

    // Inline external secret replace updates key against the same sourceRevision.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-replace-secret-toggle')) })
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-replace-secret-input'), { target: { value: 'gh_vendor_secret_123456' } })
    })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-wiz-replace-secret-form')) })
    expect(provisionedKeys).toHaveLength(2)
    expect(provisionedKeys[1]).toBe('rev-2:gh_vendor_secret_123456')
    if (conflict === 'replace') {
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      expect(view.container.textContent).not.toContain('gh_vendor_secret_123456')
    } else if (conflict === 'correct-key') {
      expect(view.container.textContent).toContain('키 길이')
      fireEvent.input(view.getByTestId('pb-wiz-replace-secret-input'), { target: { value: 'new-corrected-key' } })
      await act(async () => { fireEvent.submit(view.getByTestId('pb-wiz-replace-secret-form')) })
      expect(provisionedKeys[2]).toBe('rev-2:new-corrected-key')
      expect(view.container.textContent).not.toContain('키 길이')
      expect(wired).toHaveLength(1)
    }
  })

  it.each([
    { choice: 'wh-apps-script', bindingId: 'google-apps-script', handler: 'function checkNewMail()' },
    { choice: 'wh-google-forms', bindingId: 'google-forms', handler: 'function onFormAnswered(e)' },
    { choice: 'wh-google-calendar', bindingId: 'google-calendar', handler: 'installCalendarEvents' },
  ])('ends a quick $choice connection with its own code to paste, holding the new token only when asked', async ({ choice, bindingId, handler }) => {
    const provisionedKeys: string[] = []
    const baseDoc = {
      file_name: 'webhook.toml',
      source_path: multiPortWebhookDecl.sourcePath,
      source_revision: multiPortWebhookDecl.sourceRevision,
      source_text: 'id = "webhook"\nrun_id = "ops"\nmanifest_path = "packages/webhook-0.1.0/lane.toml"\nenabled = true\noperator_authority = true\n',
      installation_id: 'webhook',
      enabled: true,
      run_id: 'ops',
      binding: { sources: [] },
      validation: { valid: true, messages: [] },
      webhook_ports: [],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.includes('/api/v1/lane-addons/declaration?')) return jsonResponse(baseDoc)
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        return jsonResponse({ source_text: baseDoc.source_text + '\n[[webhooks]]\n' })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_revision: 'rev-2' },
          write: { state: 'saved', durability: 'durable', detail: null },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-credentials')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as { key: string; installation_id: string; binding_id: string }
        provisionedKeys.push(body.key)
        return jsonResponse({ state: 'provisioned', installation_id: body.installation_id, binding_id: body.binding_id })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        preferredKeeper="bob"
        keepers=${['bob']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
        onWireCable=${async (fromJack: string, toJack: string) =>
          ({ state: 'saved', patchName: 'ops-flow', patchEnabled: true, fromJack, toJack })}
        onActivatePatch=${vi.fn()}
      />
    `)
    await act(async () => { fireEvent.click(view.getByTestId(`pb-wiz-quick-${choice}`)) })
    expect(view.getByTestId('pb-trigger-wizard-done')).not.toBeNull()
    expect(provisionedKeys).toHaveLength(1)
    const code = () => view.getByTestId('pb-wiz-command').textContent ?? ''
    if (choice === 'wh-google-calendar') {
      expect(view.queryByTestId('pb-wiz-fill-secret')).toBeNull()
      const manifest = view.getByTestId('pb-wiz-calendar-manifest').textContent ?? ''
      expect(JSON.parse(manifest)).toMatchObject({
        runtimeVersion: 'V8', dependencies: { enabledAdvancedServices: [{ serviceId: 'calendar', version: 'v3' }] },
      })
      const copied: string[] = []
      const original = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
      Object.defineProperty(navigator, 'clipboard', { configurable: true, value: {
        writeText: async (text: string) => { copied.push(text) },
      } })
      try {
        await act(async () => { fireEvent.click(view.getByRole('button', { name: '설정 복사' })) })
        await act(async () => { fireEvent.click(view.getByRole('button', { name: '코드 복사' })) })
      } finally {
        if (original) Object.defineProperty(navigator, 'clipboard', original)
        else Reflect.deleteProperty(navigator, 'clipboard')
      }
      expect(copied).toEqual([manifest, code()])
      for (const file of copied) expect(file).not.toContain(provisionedKeys[0])
      const exported = new Function(`${copied[1]}\nreturn { endpoint: MASC_URL, install: installCalendarEvents }`)() as {
        endpoint: string; install: () => void
      }
      expect(new URL(exported.endpoint).pathname).toBe(`/api/v1/lane-webhooks/webhook/${bindingId}`)
      expect(typeof exported.install).toBe('function')
      return
    }
    expect(view.getByText('Apps Script에 붙여 넣을 코드')).not.toBeNull()
    expect(code()).toContain(handler)
    expect(code()).toContain(`/api/v1/lane-webhooks/webhook/${bindingId}`)
    expect(code()).toContain('<저장한-토큰>')
    expect(code()).not.toContain(provisionedKeys[0])
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-fill-secret')) })
    expect(code()).toContain(JSON.stringify(provisionedKeys[0]))
  })

  it('hides redundant signing-key input for URL-token outbound webhooks (Discord) and auto-opens secret replace for Stripe inbound', async () => {
    const baseDoc = {
      file_name: 'webhook.toml',
      source_path: multiPortWebhookDecl.sourcePath,
      source_revision: multiPortWebhookDecl.sourceRevision,
      source_text: 'id = "webhook"\nrun_id = "ops"\nmanifest_path = "packages/webhook-0.1.0/lane.toml"\nenabled = true\noperator_authority = true\n',
      installation_id: 'webhook',
      enabled: true,
      run_id: 'ops',
      binding: { sources: [] },
      validation: { valid: true, messages: [] },
      webhook_ports: [],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.includes('/api/v1/lane-addons/declaration?')) {
        return jsonResponse(baseDoc)
      }
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        return jsonResponse({ source_text: baseDoc.source_text + '\n[[webhooks]]\n' })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_revision: 'rev-2' },
          write: { state: 'saved', durability: 'durable', detail: null },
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

    // Discord outbound hides pb-wiz-secret from Step 2 main body and connects with only the URL.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-wh-discord')) })
    expect(view.queryByTestId('pb-wiz-secret')).toBeNull()
    expect(view.getByTestId('pb-wiz-url-token-note')).not.toBeNull()
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-destination'), { target: { value: 'https://discord.com/api/webhooks/123456/tok' } })
    })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(view.getByTestId('pb-trigger-wizard-done')).not.toBeNull()
    expect(view.queryByTestId('pb-wiz-clear-secret')).toBeNull()

    // Reset and quick-connect Stripe inbound -> Step 3 auto-opens external Signing Secret replace form.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-stripe')) })
    expect(view.getByTestId('pb-wiz-replace-secret-form')).not.toBeNull()
    expect(view.queryByText('키 복사')).toBeNull()
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('발급된 키 등록 필요')
    await act(async () => { fireEvent.input(view.getByTestId('pb-wiz-replace-secret-input'), { target: { value: 'whsec_fixture' } }) })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-wiz-replace-secret-form')) })
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).not.toContain('발급된 키 등록 필요')

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-vercel'))
    const setup = view.getByTestId('pb-trigger-wizard-step2')
    expect(setup.textContent).toContain('X-Vercel-Signature')
    fireEvent.input(view.getByLabelText('서명 키'), { target: { value: 'vendor-fixture-only' } })
    await act(async () => { fireEvent.submit(setup) })
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).not.toContain('발급된 키 등록 필요')
    expect(view.queryByTestId('pb-wiz-replace-secret-form')).toBeNull()

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook'))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-hmac')) })
    expect(view.getByTestId('pb-wiz-replace-secret-form')).not.toBeNull()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook'))
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-hmac'))
    const key = view.getByTestId('pb-wiz-secret') as HTMLInputElement
    fireEvent.input(key, { target: { value: 'sender-secret-fixture' } })
    fireEvent.click(view.getByTestId('pb-wiz-custom-sender'))
    expect(key.value).not.toBe('sender-secret-fixture')
    expect(key.type).toBe('password')
    fireEvent.input(key, { target: { value: 'custom-secret-fixture' } })
    fireEvent.click(view.getByTestId('pb-wiz-custom-sender'))
    expect(key.value).not.toBe('custom-secret-fixture')
    fireEvent.click(view.getByTestId('pb-wiz-custom-sender'))
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).not.toContain('발급된 키 등록 필요')
    expect(view.queryByTestId('pb-wiz-replace-secret-form')).toBeNull()

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook'))
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-hmac'))
    fireEvent.input(view.getByTestId('pb-wiz-secret'), { target: { value: 'provider-key-inbound' } })
    fireEvent.click(view.getByTestId('pb-wiz-dir-outbound'))
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).not.toBe('provider-key-inbound')
    fireEvent.input(view.getByTestId('pb-wiz-destination'), { target: { value: 'https://example.test/events' } })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    const sent = view.getByTestId('pb-trigger-wizard-done').textContent
    expect(sent).toContain('X-Delivery-Id')
    expect(sent).not.toContain('Shopify')
  })

  it('routes 1-click quick connect to Step 2 instead of silently escalating a disabled declaration', async () => {
    const mutated: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if ((init?.method ?? 'GET').toUpperCase() === 'POST') mutated.push(String(input))
      return jsonResponse({}, 404)
    }) as typeof fetch

    const disabledDecl = { ...multiPortWebhookDecl, enabled: false, operatorAuthority: false }
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[disabledDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        keepers=${['alice']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
    expect(view.getByTestId('pb-trigger-wizard-step2')).not.toBeNull()
    expect(mutated).toEqual([])
  })

  it('starts and stops the scoped HTTPS tunnel in Step 3 and upgrades the displayed endpoint URL and curl snippet', async () => {
    const installationId = 'kitchen:radio'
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
      if (method === 'GET' && url.includes('/api/v1/lane-addons/declaration?')) return jsonResponse(baseDoc)
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        return jsonResponse({ source_text: baseDoc.source_text + '\n[[webhooks]]\n' })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_revision: 'rev-2' },
          write: { state: 'saved', durability: 'durable', detail: null },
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
    expect(view.getByTestId('pb-trigger-wizard-done')).not.toBeNull()
    expect(view.getByTestId('pb-wiz-tunnel-start')).not.toBeNull()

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
    expect(view.getByTestId('pb-wiz-tunnel-error')).not.toBeNull()
    expect(view.getByTestId('pb-wiz-endpoint-url').textContent).not.toContain('trycloudflare.com')
    expect(view.getByTestId('pb-wiz-command').textContent).not.toContain('trycloudflare.com')
  })

  function renderRemoteWizard(active = true, unconfirmedOn?: number) {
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
      if (method === 'GET' && url.includes('/api/v1/lane-addons/declaration?')) return jsonResponse(baseDoc)
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        return jsonResponse({ source_text: baseDoc.source_text + '\n[[webhooks]]\n' })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_revision: 'rev-remote-1' },
          write: { state: 'saved', durability: 'durable', detail: null },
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

    return { view, registerPayloads }
  }

  it.each(['register', 'replace'] as const)('serializes Step 3 mutations when %s starts first', async first => {
    const { view } = renderRemoteWizard()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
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
    expect(keys[0]).toBeTruthy()
    expect(view.queryByText('키 복사')).toBeNull()
    expect(view.container.textContent).not.toContain(keys[0])
    await act(async () => { fireEvent.click(view.getByText('서명 키 다시 저장')) })
    expect(keys).toEqual([keys[0], keys[0]])
    expect(view.queryByText('서명 키 다시 저장')).toBeNull()
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('발급된 키 등록 필요')
    expect(view.queryByText('키 복사')).toBeNull()
  })

  it('keeps the existing key pending when Linear creation cannot be confirmed', async () => {
    const { view, registerPayloads } = renderRemoteWizard(true, 1)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-linear')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-remote-submit')) })
    expect(registerPayloads).toHaveLength(1)
    expect(view.queryByTestId('pb-wiz-replace-secret-form')).not.toBeNull()
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('발급된 키 등록 필요')
  })

  it('does not reuse a previous Linear team list after a failed change of Keeper', async () => {
    const { view, registerPayloads } = renderRemoteWizard()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-linear')) })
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
