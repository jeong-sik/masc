// @vitest-environment jsdom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ok } from '../../lib/result'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import type { PatchbaySnapshot } from './patchbay-model'
import type { PatchbayTransport } from './patchbay-relay'
import { PatchbayRack } from './patchbay-rack'
import { PatchbayWebhooksDrawer } from './patchbay-webhooks-drawer'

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
      credentialStatus: 'missing',
      canProvision: true,
    },
  ],
}

const snapshotWithWebhook: PatchbaySnapshot = {
  patches: [{
    id: 'wh-flow',
    name: 'Webhook Flow',
    description: '',
    enabled: true,
    operatorAuthority: true,
    toml: '[patch]\nname = "Webhook Flow"\nenabled = true\noperator_authority = true\n',
    cables: [],
    utilities: [],
    inserts: [],
  }],
  groups: [],
  refusedGroups: [],
  refusedPatches: [],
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
  stateError: null,
  pendingDeliveries: [],
  configuredKeeperNames: ['maker'],
  unresolvedKeepers: [],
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
        inboxDepth: 0,
        inboxItems: [],
        outJacks: [],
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
    expect(drawer.textContent).toContain('지원 프로토콜 9종')
    expect(drawer.textContent).toContain('gh-pr')
    expect(drawer.textContent).toContain('slack-out')
  })

  it('creates a new Webhook installation directly inside PatchbayWebhooksDrawer', async () => {
    const posted: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        posted.push(body)
        return jsonResponse({
          document: {
            file_name: 'webhook-ops.toml',
            source_path: '/cfg/lane-addons/webhook-ops.toml',
            source_text: String(body.source_text),
            source_revision: 'b'.repeat(64),
            installation_id: 'webhook-ops',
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
      fireEvent.input(inputs[0]!, { target: { value: 'webhook-ops' } })
      fireEvent.input(inputs[1]!, { target: { value: 'prod' } })
    })
    await act(async () => {
      fireEvent.submit(form)
    })

    expect(posted).toHaveLength(1)
    expect(posted[0]?.mode).toBe('create')
    expect(posted[0]?.file_name).toBe('webhook-ops.toml')
    expect(String(posted[0]?.source_text)).toContain('operator_authority = true')
    expect(String(posted[0]?.source_text)).toContain('manifest_path = "/packages/webhook-0.1.0/lane.toml"')
    expect(onSelect).toHaveBeenCalledWith('webhook-ops')
    expect(onRefresh).toHaveBeenCalledTimes(1)
  })

  it('auto-discovers webhook manifest_path from /api/v1/lane-addons/package-catalog when no declarations exist', async () => {
    const requestedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url === '/api/v1/lane-addons/package-catalog') {
        return jsonResponse({
          entries: [{
            kind: 'package',
            id: 'webhook',
            manifest_path: '/auto/packages/webhook-0.1.0/lane.toml',
          }],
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
      fireEvent.click(view.getByTestId('pb-wh-create-open'))
    })
    await vi.waitFor(() => {
      const form = view.getByTestId('pb-wh-create-form')
      const manifestInput = form.querySelectorAll('input')[2] as HTMLInputElement
      expect(manifestInput.value).toBe('/auto/packages/webhook-0.1.0/lane.toml')
    })
    expect(requestedUrls).toContain('/api/v1/lane-addons/package-catalog')
  })
})
