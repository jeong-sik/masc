// @vitest-environment jsdom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { changeBody } from './addon-inputs'
import { rackOf } from './addon-rack'
import { AddonModuleFacts } from './addon-rack-view'
import {
  decodeKeeperWebhooksPayload,
  decodeWebhookInventoryPayload,
  generateWebhookKey,
  validateWebhookDraft,
  validateWebhookKey,
  type WebhookBindingInventory,
  type WebhookDeclarationInventory,
} from './addon-webhooks'
import { AddonWebhooksPanel } from './addon-webhooks-panel'
import { KeeperWebhooksCard } from '../keepers/keeper-webhooks-card'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

const sampleBinding = (overrides: Partial<WebhookBindingInventory> = {}): WebhookBindingInventory => ({
  id: 'incoming',
  identity: { kind: 'installation' },
  direction: 'inbound',
  port: 'received',
  destination: null,
  endpointPath: '/api/v1/lane-webhooks/webhook/incoming',
  patchbayJack: 'addon:default/webhook.out.received',
  protocol: 'standard_v1',
  secretName: 'incoming_key',
  timestampToleranceSeconds: 300,
  credentialStatus: 'missing',
  canProvision: true,
  ...overrides,
})

const sampleInventory = (overrides: Partial<WebhookDeclarationInventory> = {}): WebhookDeclarationInventory => ({
  installationId: 'webhook',
  runId: 'default',
  packageId: 'webhook',
  fileName: 'webhook.toml',
  sourcePath: '/cfg/lane-addons/webhook.toml',
  sourceRevision: 'a'.repeat(64),
  enabled: true,
  operatorAuthority: true,
  forbidsBindingSources: true,
  forbidsBindingRecords: true,
  availableOutputs: ['received'],
  availableActions: ['send'],
  bindings: [sampleBinding()],
  ...overrides,
})

describe('addon-webhooks wire decoding and validation', () => {
  it('decodes strict webhook inventory and rejects unknown credential status', () => {
    const decoded = decodeWebhookInventoryPayload({
      complete: true,
      declarations: [{
        installation_id: 'webhook',
        run_id: 'default',
        package_id: 'webhook',
        file_name: 'webhook.toml',
        source_path: '/cfg/lane-addons/webhook.toml',
        source_revision: 'a'.repeat(64),
        enabled: true,
        operator_authority: true,
        forbids_binding_sources: true,
        forbids_binding_records: true,
        available_outputs: ['received'],
        available_actions: ['send'],
        bindings: [{
          id: 'incoming',
          identity: { kind: 'keeper', keeper: 'maker' },
          direction: 'inbound',
          port: 'received',
          destination: null,
          endpoint_path: '/api/v1/lane-webhooks/webhook/incoming',
          patchbay_jack: 'addon:default/webhook.out.received',
          protocol: 'standard_v1',
          secret_name: 'incoming_key',
          timestamp_tolerance_seconds: 300,
          credential_status: 'needs_reapproval',
          can_provision: true,
        }],
      }],
    })
    expect(decoded.complete).toBe(true)
    expect(decoded.declarations[0]?.bindings[0]?.identity).toEqual({ kind: 'keeper', keeper: 'maker' })
    expect(decoded.declarations[0]?.bindings[0]?.credentialStatus).toBe('needs_reapproval')

    expect(() => decodeKeeperWebhooksPayload({
      keeper: 'maker',
      complete: true,
      connections: [{
        installation_id: 'webhook',
        run_id: 'default',
        file_name: 'webhook.toml',
        source_path: '/cfg/lane-addons/webhook.toml',
        source_revision: 'a'.repeat(64),
        enabled: true,
        operator_authority: true,
        binding_id: 'incoming',
        direction: 'inbound',
        port: 'received',
        destination: null,
        endpoint_path: '/api/v1/lane-webhooks/webhook/incoming',
        patchbay_jack: 'addon:default/webhook.out.received',
        protocol: 'standard_v1',
        secret_name: 'incoming_key',
        timestamp_tolerance_seconds: 300,
        credential_status: 'invented_status',
        can_provision: true,
      }],
    })).toThrow(/알 수 없는 Webhook 키 상태/)
  })

  it('generates and validates masc_v1 and standard_v1 keys', () => {
    const mascKey = generateWebhookKey('masc_v1')
    expect(mascKey).toMatch(/^[0-9a-f]{64}$/)
    expect(validateWebhookKey('masc_v1', mascKey)).toBeNull()
    expect(validateWebhookKey('masc_v1', '')).not.toBeNull()

    const stdKey = generateWebhookKey('standard_v1')
    expect(stdKey.startsWith('whsec_')).toBe(true)
    expect(validateWebhookKey('standard_v1', stdKey)).toBeNull()
    expect(validateWebhookKey('standard_v1', 'not-prefixed')).not.toBeNull()
    expect(validateWebhookKey('standard_v1', 'whsec_c2hvcnQ=')).not.toBeNull()
  })

  it('enforces single identity per installation and strict destination URLs in draft validation', () => {
    const existing = [sampleBinding({ id: 'in1', identity: { kind: 'keeper', keeper: 'maker' } })]
    const mixed = validateWebhookDraft({
      id: 'out1',
      direction: 'outbound',
      port: 'send',
      destination: 'https://example.com/hook',
      identityKind: 'installation',
      keeperName: '',
      protocol: 'standard_v1',
      secretName: 'out1_key',
      timestampToleranceSeconds: '300',
    }, existing, null)
    expect(mixed.ok).toBe(false)

    const httpUrl = validateWebhookDraft({
      id: 'out1',
      direction: 'outbound',
      port: 'send',
      destination: 'http://example.com/hook',
      identityKind: 'keeper',
      keeperName: 'maker',
      protocol: 'standard_v1',
      secretName: 'out1_key',
      timestampToleranceSeconds: '300',
    }, existing, null)
    expect(httpUrl.ok).toBe(false)

    const valid = validateWebhookDraft({
      id: 'out1',
      direction: 'outbound',
      port: 'send',
      destination: 'https://example.com/hook',
      identityKind: 'keeper',
      keeperName: 'maker',
      protocol: 'standard_v1',
      secretName: 'out1_key',
      timestampToleranceSeconds: '300',
    }, existing, null)
    expect(valid.ok).toBe(true)
    if (valid.ok) {
      expect(changeBody({ kind: 'add_webhook', webhookId: valid.value.webhookId, webhook: valid.value.spec })).toEqual({
        kind: 'add_webhook',
        webhook_id: 'out1',
        fields: {
          identity: { kind: 'keeper', keeper: 'maker' },
          direction: 'outbound',
          action_id: 'send',
          destination: 'https://example.com/hook',
          protocol: 'standard_v1',
          secret_name: 'out1_key',
        },
      })
    }
    expect(changeBody({ kind: 'set_operator_authority', operatorAuthority: true })).toEqual({
      kind: 'set_operator_authority',
      operator_authority: true,
    })
  })
})

describe('AddonWebhooksPanel and KeeperWebhooksCard UI flows', () => {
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

  it('shows operator_authority warning and triggers 1-click enable', async () => {
    const onEdit = vi.fn(async () => true)
    const onRefresh = vi.fn()
    const view = render(html`
      <${AddonWebhooksPanel}
        fileName="webhook.toml"
        installationId="webhook"
        runId="default"
        ports=${[{ id: 'incoming', direction: 'inbound', port: 'received' }]}
        inventory=${sampleInventory({ operatorAuthority: false, bindings: [sampleBinding({ credentialStatus: 'operator_authority_required' })] })}
        inventoryState="ready"
        inventoryError=${null}
        lockedReason=${null}
        onEditDeclaration=${onEdit}
        onRefreshInventory=${onRefresh}
        onCredentialProvisioned=${vi.fn()}
      />
    `)

    expect(view.getByTestId('addon-webhook-authority-banner')).not.toBeNull()
    await act(async () => {
      fireEvent.click(view.getByTestId('addon-webhook-enable-authority'))
    })
    expect(onEdit).toHaveBeenCalledWith({ kind: 'set_operator_authority', operatorAuthority: true })
    expect(onRefresh).toHaveBeenCalledTimes(1)
  })

  it('generates and provisions an installation signing key write-only', async () => {
    const posted: { url: string; body: Record<string, unknown> }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        posted.push({ url, body: JSON.parse(String(init.body)) as Record<string, unknown> })
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'incoming' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onRefresh = vi.fn()
    const onProvisioned = vi.fn()
    const view = render(html`
      <${AddonWebhooksPanel}
        fileName="webhook.toml"
        installationId="webhook"
        runId="default"
        ports=${[{ id: 'incoming', direction: 'inbound', port: 'received' }]}
        inventory=${sampleInventory()}
        inventoryState="ready"
        inventoryError=${null}
        lockedReason=${null}
        onEditDeclaration=${vi.fn(async () => true)}
        onRefreshInventory=${onRefresh}
        onCredentialProvisioned=${onProvisioned}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('webhook-key-btn-incoming'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('webhook-key-generate-incoming'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('webhook-key-form-incoming'))
    })

    expect(posted).toHaveLength(1)
    expect(posted[0]?.body.installation_id).toBe('webhook')
    expect(posted[0]?.body.binding_id).toBe('incoming')
    expect(String(posted[0]?.body.key).startsWith('whsec_')).toBe(true)
    expect(onRefresh).toHaveBeenCalledTimes(1)
    expect(onProvisioned).toHaveBeenCalledTimes(1)
  })

  it('KeeperWebhooksCard stays silent when canManage is false and approves keys when true', async () => {
    const calls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push(`${init?.method ?? 'GET'} ${url}`)
      if (url === '/api/v1/keepers/maker/webhooks') {
        return jsonResponse({
          keeper: 'maker',
          complete: true,
          connections: [{
            installation_id: 'webhook-maker',
            run_id: 'default',
            file_name: 'webhook-maker.toml',
            source_path: '/cfg/lane-addons/webhook-maker.toml',
            source_revision: 'b'.repeat(64),
            enabled: true,
            operator_authority: true,
            binding_id: 'inbound',
            direction: 'inbound',
            port: 'received',
            destination: null,
            endpoint_path: '/api/v1/lane-webhooks/webhook-maker/inbound',
            patchbay_jack: 'addon:default/webhook-maker.out.received',
            protocol: 'masc_v1',
            secret_name: 'inbound_key',
            timestamp_tolerance_seconds: null,
            credential_status: 'missing',
            can_provision: true,
          }],
        })
      }
      if (url === '/api/v1/keepers/maker/webhook-credentials' && init?.method === 'POST') {
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook-maker', binding_id: 'inbound' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const hidden = render(html`<${KeeperWebhooksCard} keeperName="maker" canManage=${false} />`)
    expect(hidden.container.textContent).toBe('')
    expect(calls).toHaveLength(0)

    const view = render(html`<${KeeperWebhooksCard} keeperName="maker" canManage=${true} />`)
    await vi.waitFor(() => expect(view.getByTestId('keeper-webhook-approve-inbound')).not.toBeNull())
    await act(async () => {
      fireEvent.click(view.getByTestId('keeper-webhook-approve-inbound'))
    })
    const input = view.getByLabelText('inbound 서명 키') as HTMLInputElement
    await act(async () => {
      fireEvent.input(input, { target: { value: 'synthetic-keeper-secret' } })
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('keeper-webhook-form-inbound'))
    })
    await vi.waitFor(() => expect(calls).toContain('POST /api/v1/keepers/maker/webhook-credentials'))
  })

  it('replaces dead-end Lane SubscribeForm with Patchbay hint on webhook outputs', () => {
    const rack = rackOf({
      configuration: {
        directory: '/cfg/lane-addons',
        complete: true,
        issues: [],
        declarations: [{
          id: 'webhook',
          source_path: '/cfg/lane-addons/webhook.toml',
          enabled: true,
          instance_id: 'inst-1',
          source_revision: 'a'.repeat(64),
          desired_revision: 'rev-1',
          application: { kind: 'applied', instance_id: 'inst-1' },
          title: 'Webhook',
          ui_category: 'external_communications',
          run_id: 'default',
          webhook_outputs: ['received'],
          webhook_actions: ['send'],
          package: {
            id: 'webhook',
            contributions: ['observe', 'act'],
            outputs: { received: { all_lanes: true } },
            exported_tools: [],
            exact_outputs: {},
            refresh_policy: 'source_changes',
            model_access: 'disabled',
            web_search: false,
            action_tool: 'send',
          },
        }],
      },
      instances: [{
        instance_id: 'inst-1',
        addon_id: 'webhook',
        title: 'Webhook',
        run_id: 'default',
        incarnation: 'inc-1',
        runtime_presence: 'live',
        phase: { kind: 'attached' },
        observation_seq: 1,
        rows_count: 0,
        visibility: { kind: 'operator' },
        binding: { sources: [] },
        package: {
          id: 'webhook',
          contributions: ['observe', 'act'],
          outputs: { received: { all_lanes: true } },
          exported_tools: [],
          exact_outputs: {},
          refresh_policy: 'source_changes',
          model_access: 'disabled',
          web_search: false,
          action_tool: 'send',
        },
        configuration: { id: 'webhook', revision: 'rev-1' },
      } as never],
      rows: [],
      coverage: [],
    }, [])

    const mod = rack.solo[0]!
    const view = render(html`
      <${AddonModuleFacts}
        module=${mod}
        rack=${rack}
        subscriptions=${[]}
        subscriptionEditing=${{
          busy: false,
          subscribe: vi.fn(),
          unsubscribe: vi.fn(),
          move: vi.fn(),
          setWake: vi.fn(),
        }}
        pendingRun=${null}
      />
    `)

    expect(view.queryByTestId('addon-webhook-output-hint')).not.toBeNull()
    expect(view.container.querySelector('form[data-subscribe-output="received"]')).toBeNull()
  })
})
