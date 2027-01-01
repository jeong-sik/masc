// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { findNodeAtLocation, parseTree } from 'jsonc-parser'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
} from '../../test-support/lane-addons-graphql'
import { changeBody, type WebhookProtocol } from './addon-inputs'
import { rackOf } from './addon-rack'
import { AddonModuleFacts } from './addon-rack-view'
import {
  buildSignalBridgeCommand,
  buildSignalHubBundleCommand,
  buildWebhookCurlExample,
  decodeKeeperWebhooksPayload,
  decodePokeReceipt,
  pokeReceiptLabel,
  decodeWebhookInventoryPayload,
  generateBridgeToken,
  generateWebhookKey,
  isDynamicWebhookPackage,
  parseWebhookKey,
  provisionInstallationWebhookKey,
  provisionKeeperWebhookKey,
  SIGNAL_TRIGGER_TRANSPORTS,
  signalTransportForBinding,
  signalTransportLabelForPort,
  validateWebhookDraft,
  webhookConditionLabel,
  webhookEndpointPath,
  WEBHOOK_PROTOCOL_INFO,
  WEBHOOK_PROTOCOLS,
  type WebhookBindingInventory,
  type WebhookDeclarationInventory,
  type WebhookDraft,
  type WebhookEditorChange,
} from './addon-webhooks'
import { AddonDeclarationCard } from './addon-declaration-card'
import { AddonWebhooksPanel } from './addon-webhooks-panel'
import { decodeTurnContext, contextDraft } from './webhook-turn-context'
import { decodeEventKey, eventKeyText } from './webhook-event-key'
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
  deliverWhen: {},
  eventKey: [],
  credentialStatus: 'missing',
  canProvision: true,
  ...overrides,
})

const sampleInventory = (overrides: Partial<WebhookDeclarationInventory> = {}): WebhookDeclarationInventory => ({
  installationId: 'webhook',
  runId: 'default',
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
  bindings: [sampleBinding()],
  ...overrides,
})

const keeperConnection = (keeper: string, bindingId: string, protocol: WebhookProtocol = 'masc_v1') => ({
  installation_id: `webhook-${keeper}`,
  run_id: 'default',
  file_name: `webhook-${keeper}.toml`,
  source_path: `/cfg/lane-addons/webhook-${keeper}.toml`,
  source_revision: (keeper === 'alice' ? 'a' : 'b').repeat(64),
  enabled: true,
  operator_authority: true,
  binding_id: bindingId,
  direction: 'inbound',
  port: 'received',
  destination: null,
  endpoint_path: `/api/v1/lane-webhooks/webhook-${keeper}/${bindingId}`,
  patchbay_jack: `addon:default/webhook-${keeper}.out.received`,
  protocol,
  secret_name: `${bindingId}_key`,
  timestamp_tolerance_seconds: null,
  deliver_when: {},
  credential_status: 'missing',
  can_provision: true,
})

it('writes a webhook address as the server writes it', () => {
  // test_server_webhook_tunnel.ml holds the server to the same three.
  for (const [installationId, segment] of [
    ['kitchen:radio', 'kitchen:radio'],
    ['회의봇', '%ED%9A%8C%EC%9D%98%EB%B4%87'],
    ["R&D's 50%?", "R&D's%2050%25%3F"],
  ] as const) {
    expect(webhookEndpointPath(installationId, 'receive')).toBe(`/api/v1/lane-webhooks/${segment}/receive`)
  }
})

describe('전달 조건', () => {
  const condition = { '/action': 'submitted', '/review/state': 'changes_requested' }
  const held = sampleBinding({ id: 'gh', protocol: 'github_v1', port: 'changes', timestampToleranceSeconds: null, deliverWhen: condition })
  const draft = {
    id: 'gh', direction: 'inbound' as const, port: 'renamed', destination: '', identityKind: 'installation' as const,
    keeperName: '', protocol: 'github_v1' as const, secretName: 'gh_key', timestampToleranceSeconds: '', eventKey: '',
  }

  it('다른 칸을 고쳐 저장해도 파일에 있던 조건을 그대로 보낸다', () => {
    const checked = validateWebhookDraft(draft, [held], 'gh')
    if (!checked.ok) throw new Error(checked.error)
    expect(changeBody({ kind: 'replace_webhook', webhookId: 'gh', webhook: checked.value.spec }))
      .toMatchObject({ fields: { output_id: 'renamed', deliver_when: condition } })
  })

  it('Keeper에 전달하는 경로는 편집 후 유지되고 명시적으로 해제할 수 있다', () => {
    const paths = ['/order/id', '/action', '/items/0/a~1b', '/trailing ', '/line\nbreak']
    const binding = { ...held, turnContext: paths }
    const save = (edit: Partial<WebhookDraft>) => {
      const checked = validateWebhookDraft({ ...draft, ...edit }, [binding], 'gh')
      if (!checked.ok) throw new Error(checked.error)
      return changeBody({ kind: 'replace_webhook', webhookId: 'gh', webhook: checked.value.spec }).fields
    }
    expect(save({})).toMatchObject({ turn_context: paths })
    expect(save({ turnContext: contextDraft(paths) })).toMatchObject({ turn_context: paths })
    expect(save({ turnContext: { kind: 'none' } })).not.toHaveProperty('turn_context')
    for (const values of [[], ['/a', '/a'], ['~'], ['/a~3'], [null], 'unknown']) {
      expect(() => decodeTurnContext(values, 'binding')).toThrow()
    }
    for (const paths of ['', '/a\n/a', 'a', '/bad~']) {
      expect(validateWebhookDraft({ ...draft, turnContext: { kind: 'fields', paths } }, [held], 'gh').ok).toBe(false)
    }
  })

  it.each(['github_public_pull_request_receipt', 'github_public_pull_request'] as const)(
    '공개 PR 전달 방식 %s는 설치 공용 GitHub 연결의 고정 저장소와 동작 목록을 요구한다', (turnContext) => {
      const binding = { ...held, turnContext, deliverWhen: {
        '/repository/full_name': 'team/project', '/action': { oneOf: ['opened', 'synchronize'] },
      } }
      const restored = decodeTurnContext(turnContext, 'binding')
      const checked = validateWebhookDraft(draft, [{ ...binding, turnContext: restored }], 'gh')
      if (!checked.ok) throw new Error(checked.error)
      expect(changeBody({ kind: 'replace_webhook', webhookId: 'gh', webhook: checked.value.spec }))
        .toMatchObject({ fields: { turn_context: turnContext } })
      const remove = validateWebhookDraft({ ...draft, turnContext: { kind: 'none' } }, [binding], 'gh')
      if (!remove.ok) throw new Error(remove.error)
      expect(changeBody({ kind: 'replace_webhook', webhookId: 'gh', webhook: remove.value.spec }).fields)
        .not.toHaveProperty('turn_context')
      expect(validateWebhookDraft({ ...draft, conditions: [] }, [binding], 'gh').ok).toBe(false)
      expect(validateWebhookDraft({ ...draft, protocol: 'masc_v1' }, [binding], 'gh').ok).toBe(false)
      expect(validateWebhookDraft({ ...draft, identityKind: 'keeper', keeperName: 'maker' },
        [{ ...binding, identity: { kind: 'keeper', keeper: 'maker' } }], 'gh').ok).toBe(false)
      expect(validateWebhookDraft(draft, [{ ...binding, deliverWhen: { '/action': 'opened' } }], 'gh').ok).toBe(false)
      expect(validateWebhookDraft(draft,
        [{ ...binding, deliverWhen: { '/repository/full_name': 'team/project' } }], 'gh').ok).toBe(false)
    })

  function readCondition(value: unknown) {
    const data = decodeKeeperWebhooksPayload({
      keeper: 'maker', complete: true,
      connections: [{ ...keeperConnection('maker', 'gh', 'github_v1'), deliver_when: value }],
    })
    const [read] = data.connections
    if (!read) throw new Error('연결이 사라졌습니다.')
    return read.deliverWhen
  }

  it('문자열과 정수 조건을 함께 읽고 다른 칸을 바꿔도 그대로 저장한다', () => {
    const fields = { '/status': 'paid', '/amount': { gte: 50_000 }, '/retry': { lt: 3 } }
    const deliverWhen = readCondition(fields)
    const checked = validateWebhookDraft(draft, [{ ...held, deliverWhen }], 'gh')
    if (!checked.ok) throw new Error(checked.error)
    const body = changeBody({ kind: 'replace_webhook', webhookId: 'gh', webhook: checked.value.spec })
    expect(body.fields).toMatchObject({ output_id: 'renamed', deliver_when: fields })
    expect(webhookConditionLabel(deliverWhen)).toBe('/status = "paid" · /amount ≥ 50000 · /retry < 3')
    expect(readCondition({ '/debit': { gt: -5 }, '/credit': { lte: Number.MAX_SAFE_INTEGER } })).toEqual({
      '/debit': { operator: 'gt', threshold: -5 }, '/credit': { operator: 'lte', threshold: Number.MAX_SAFE_INTEGER },
    })
  })

  it('잘못된 목록, 뜻이 달라지는 숫자와 모르는 비교를 거절한다', () => {
    for (const invalid of [1, {}, { gte: '50000' }, { gt: 1.1 }, { lt: Number.MAX_SAFE_INTEGER + 1 },
      { lt: 1, gte: 0 }, { min: 5 }, { constructor: 1 }, [], ['one', 'one'], ['one', false]]) {
      expect(() => readCondition({ '/amount': invalid })).toThrow()
    }
  })

  it('조건이 없는 연결과 발신으로 바꾼 연결에는 칸을 쓰지 않는다', () => {
    const plain = validateWebhookDraft(draft, [sampleBinding({ id: 'gh' })], 'gh')
    const outbound = validateWebhookDraft({ ...draft, direction: 'outbound', destination: 'https://receiver.example/x' }, [held], 'gh')
    for (const checked of [plain, outbound]) {
      if (!checked.ok) throw new Error(checked.error)
      const body = changeBody({ kind: 'replace_webhook', webhookId: 'gh', webhook: checked.value.spec })
      expect(body.fields).not.toHaveProperty('deliver_when')
    }
  })
})

describe('같은 알림으로 볼 칸', () => {
  const held = sampleBinding({
    id: 'shop', protocol: 'hmac_sha256_v1', port: 'order', timestampToleranceSeconds: null, eventKey: ['/orderId', '/status'],
  })
  const draft: WebhookDraft = {
    id: 'shop', direction: 'inbound', port: 'order', destination: '', identityKind: 'installation', keeperName: '',
    protocol: 'hmac_sha256_v1', secretName: 'shop_key', timestampToleranceSeconds: '', eventKey: eventKeyText(held.eventKey),
  }
  const check = (change: Partial<WebhookDraft>, binding = held) =>
    validateWebhookDraft({ ...draft, ...change }, [binding], binding.id)
  /** The fields a save of the changed draft sends. */
  const sent = (change: Partial<WebhookDraft>, binding = held) => {
    const checked = check(change, binding)
    if (!checked.ok) throw new Error(checked.error)
    return changeBody({ kind: 'replace_webhook', webhookId: binding.id, webhook: checked.value.spec }).fields
  }

  it('서버가 보낸 칸을 읽고, 글자가 아닌 항목은 거절한다', () => {
    expect(decodeEventKey({ event_key: ['/orderId', '/status'] }, 'binding')).toEqual(['/orderId', '/status'])
    expect(() => decodeEventKey({ event_key: ['/orderId', 1] }, 'binding')).toThrow()
    expect(() => decodeEventKey({}, 'binding')).toThrow()
  })

  it('한 줄에 하나씩 적은 칸을 보내고, 빈 줄은 뺀다', () => {
    expect(sent({ eventKey: ' /order/id \n\n/a~1b/0/m~0n\n' })).toMatchObject({ event_key: ['/order/id', '/a~1b/0/m~0n'] })
    expect(sent({ protocol: 'bearer_v1', eventKey: '/orderId' })).toMatchObject({ event_key: ['/orderId'] })
  })

  it('다른 칸을 고쳐 저장하면 파일에 있던 칸을 그대로 보낸다', () => {
    expect(sent({ port: 'renamed' })).toMatchObject({ output_id: 'renamed', event_key: ['/orderId', '/status'] })
    // A field name may end with a blank, which a changed line would lose.
    const blank = { ...held, eventKey: ['/order ', '/status'] }
    expect(sent({ port: 'renamed', eventKey: eventKeyText(blank.eventKey) }, blank)).toMatchObject({ event_key: ['/order ', '/status'] })
  })

  it('비운 칸, 제 id 를 주는 규격, 발신 연결에는 보내지 않는다', () => {
    for (const change of [
      { eventKey: '\n' },
      { protocol: 'github_v1' },
      { direction: 'outbound', destination: 'https://receiver.example/x' },
    ] as const) {
      expect(sent(change)).not.toHaveProperty('event_key')
    }
  })

  it('서버가 거절할 칸은 보내기 전에 막는다', () => {
    for (const eventKey of ['orderId', '/a~2', '/orderId\n/orderId']) {
      expect(check({ eventKey }).ok).toBe(false)
    }
    const conditional = { ...held, deliverWhen: { '/status': 'paid' } }
    expect(check({ eventKey: '/orderId' }, conditional).ok).toBe(false)
    expect(sent({ eventKey: '/status\n/orderId' }, conditional))
      .toMatchObject({ event_key: ['/status', '/orderId'], deliver_when: { '/status': 'paid' } })
  })
})

describe('addon-webhooks wire decoding and validation', () => {
  it('같은 회선의 패널 초대는 저장하고 다른 수신처로 넘기지 않는다', () => {
    const fork = { kind: 'radio_panel', guest: 'Guest.Name' }
    const read = (role: unknown) => decodeWebhookInventoryPayload({
      complete: true,
      declarations: [{
        installation_id: 'station', run_id: 'station', package_id: 'station',
        file_name: 'station.toml', source_path: '/cfg/station.toml', source_revision: 'a'.repeat(64),
        enabled: true, operator_authority: true, forbids_binding_sources: true, forbids_binding_records: true,
        available_outputs: ['line', 'another'], available_actions: [],
        bindings: [{
          id: 'line', identity: { kind: 'installation' }, direction: 'inbound', port: 'line',
          destination: null, endpoint_path: '/api/v1/lane-webhooks/station/line',
          patchbay_jack: 'addon:station/station.out.line', protocol: 'masc_v1', secret_name: 'signing',
          timestamp_tolerance_seconds: null, deliver_when: {}, event_key: [], fork: role,
          credential_status: 'ready', can_provision: true,
        }],
      }],
    }).declarations[0]!.bindings
    const draft = {
      id: 'line', direction: 'inbound' as const, port: 'line', destination: '', identityKind: 'installation' as const,
      keeperName: '', protocol: 'masc_v1' as const, secretName: 'new_key', timestampToleranceSeconds: '', eventKey: '',
    }
    const inventory = read(fork)
    const checked = validateWebhookDraft(draft, inventory, 'line')
    if (!checked.ok) throw new Error(checked.error)
    expect(changeBody({ kind: 'replace_webhook', webhookId: 'line', webhook: checked.value.spec }))
      .toMatchObject({ fields: { fork, secret_name: 'new_key' } })
    expect(validateWebhookDraft({ ...draft, port: 'another' }, inventory, 'line').ok).toBe(false)
    expect(validateWebhookDraft({ ...draft, identityKind: 'keeper', keeperName: 'owner' }, inventory, 'line').ok).toBe(false)
    expect(() => read({ ...fork, kind: 'other' })).toThrow()
    expect(() => read({ ...fork, guest: null })).toThrow()
  })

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
          deliver_when: { '/amount': { gte: 50_000 } },
          turn_context: ['/amount', '/order_id'],
          event_key: [],
          credential_status: 'needs_reapproval',
          can_provision: true,
        }],
      }],
    })
    expect(decoded.complete).toBe(true)
    expect(decoded.declarations[0]?.bindings[0]?.turnContext).toEqual(['/amount', '/order_id'])
    expect(decoded.declarations[0]?.bindings[0]?.deliverWhen).toEqual({ '/amount': { operator: 'gte', threshold: 50_000 } })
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
        deliver_when: {},
        credential_status: 'invented_status',
        can_provision: true,
      }],
    })).toThrow(/알 수 없는 Webhook 키 상태/)
  })

  it('generates and validates masc_v1 and standard_v1 keys', () => {
    const mascKey = generateWebhookKey('masc_v1')
    expect(mascKey).toMatch(/^[0-9a-f]{64}$/)
    expect(parseWebhookKey('masc_v1', mascKey)).toEqual({ ok: true, value: mascKey })
    expect(parseWebhookKey('masc_v1', '').ok).toBe(false)
    // The server would count the blank, and the other server's key may not have it.
    expect(parseWebhookKey('masc_v1', `${mascKey} `).ok).toBe(false)

    const stdKey = generateWebhookKey('standard_v1')
    expect(stdKey.startsWith('whsec_')).toBe(true)
    expect(parseWebhookKey('standard_v1', stdKey)).toEqual({ ok: true, value: stdKey })
    expect(parseWebhookKey('standard_v1', 'not-prefixed').ok).toBe(false)
    expect(parseWebhookKey('standard_v1', 'whsec_c2hvcnQ=').ok).toBe(false)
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
      eventKey: '',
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
      eventKey: '',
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
      eventKey: '',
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

  it('supports declared webhook protocols, dynamic multi-port validation, and curl generation', () => {
    for (const proto of WEBHOOK_PROTOCOLS) {
      const key = generateWebhookKey(proto)
      expect(parseWebhookKey(proto, key)).toEqual({ ok: true, value: key })
      expect(WEBHOOK_PROTOCOL_INFO[proto].providers.length).toBeGreaterThan(0)
      if (WEBHOOK_PROTOCOL_INFO[proto].inboundSupported) {
        const snippet = buildWebhookCurlExample(proto, 'https://example.com/api/v1/lane-webhooks/webhook/in')
        expect(snippet).toContain('curl ')
      }
    }

    const vercel = {
      id: 'deploy-in', direction: 'inbound', port: 'deploy', destination: '',
      identityKind: 'installation', keeperName: '', protocol: 'vercel_v1',
      secretName: 'deploy_key', timestampToleranceSeconds: '', eventKey: '',
    } as const
    const save = validateWebhookDraft(vercel, [], null)
    expect(save.ok && save.value.spec).toMatchObject({ protocol: 'vercel_v1', direction: 'inbound', outputId: 'deploy' })
    expect(validateWebhookDraft({ ...vercel, direction: 'outbound', destination: 'https://example.org/test' }, [], null).ok).toBe(false)
    expect(buildWebhookCurlExample('vercel_v1', 'https://example.org/test')).toContain('X-Vercel-Signature')
    for (const protocol of ['cloudevents_v1', 'cloudevents_hmac_v1'] as const) {
      const event = { ...vercel, protocol }
      expect(validateWebhookDraft(event, [], null).ok).toBe(true)
      expect(validateWebhookDraft({ ...event, direction: 'outbound', destination: 'https://example.org/test' }, [], null).ok).toBe(false)
      const switched = validateWebhookDraft({ ...event, timestampToleranceSeconds: '30' }, [], null)
      expect(switched.ok && !('timestampToleranceSeconds' in switched.value.spec)).toBe(true)
      const send = buildWebhookCurlExample(protocol, 'https://example.org/test')
      expect(send).toContain('application/cloudevents+json')
      expect(send).toContain('"specversion":"1.0"')
      expect(send.includes('X-Signature-256')).toBe(protocol === 'cloudevents_hmac_v1')
      expect(send.includes('Authorization: Bearer')).toBe(protocol === 'cloudevents_v1')
    }
    expect(parseWebhookKey('cloudevents_v1', 'not a token').ok).toBe(false)
    // Discord is outbound-only.
    const discordIn = validateWebhookDraft({
      id: 'dc-in',
      direction: 'inbound',
      port: 'discord_event',
      destination: '',
      identityKind: 'installation',
      keeperName: '',
      protocol: 'discord_v1',
      secretName: 'dc_key',
      timestampToleranceSeconds: '',
      eventKey: '',
    }, [], null)
    expect(discordIn.ok).toBe(false)

    // Stripe requires timestamp tolerance on inbound.
    const stripeMissingTol = validateWebhookDraft({
      id: 'st-in',
      direction: 'inbound',
      port: 'stripe_paid',
      destination: '',
      identityKind: 'installation',
      keeperName: '',
      protocol: 'stripe_v1',
      secretName: 'st_key',
      timestampToleranceSeconds: '',
      eventKey: '',
    }, [], null)
    expect(stripeMissingTol.ok).toBe(false)

    const stripeOk = validateWebhookDraft({
      id: 'st-in',
      direction: 'inbound',
      port: 'stripe_paid',
      destination: '',
      identityKind: 'installation',
      keeperName: '',
      protocol: 'stripe_v1',
      secretName: 'st_key',
      timestampToleranceSeconds: '300',
      eventKey: '',
    }, [], null)
    expect(stripeOk.ok).toBe(true)
    if (stripeOk.ok) {
      expect(changeBody({ kind: 'add_webhook', webhookId: 'st-in', webhook: stripeOk.value.spec })).toEqual({
        kind: 'add_webhook',
        webhook_id: 'st-in',
        fields: {
          identity: { kind: 'installation' },
          direction: 'inbound',
          output_id: 'stripe_paid',
          protocol: 'stripe_v1',
          secret_name: 'st_key',
          timestamp_tolerance_seconds: 300,
        },
      })
    }

    // Rejects reserved inbound port "all" and dotted port names.
    const reservedAll = validateWebhookDraft({
      id: 'gh-in',
      direction: 'inbound',
      port: 'all',
      destination: '',
      identityKind: 'installation',
      keeperName: '',
      protocol: 'github_v1',
      secretName: 'gh_key',
      timestampToleranceSeconds: '',
      eventKey: '',
    }, [], null)
    expect(reservedAll.ok).toBe(false)

    // Linear optional tolerance passes both blank and positive integer.
    const linearBlank = validateWebhookDraft({
      id: 'lin-in',
      direction: 'inbound',
      port: 'linear_issue',
      destination: '',
      identityKind: 'installation',
      keeperName: '',
      protocol: 'linear_v1',
      secretName: 'lin_key',
      timestampToleranceSeconds: '',
      eventKey: '',
    }, [], null)
    expect(linearBlank.ok).toBe(true)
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

  it.each(['installation', 'keeper'])('checks the %s key response against the requested connection', async owner => {
    const key = parseWebhookKey('masc_v1', 'fixture-first-key')
    if (!key.ok) throw new Error(key.error)
    const request = { installationId: 'box', bindingId: 'incoming', expectedSourceRevision: 'a'.repeat(64), key: key.value }
    const provision = (createOnly: boolean) => owner === 'keeper'
      ? provisionKeeperWebhookKey('maker', { ...request, createOnly })
      : provisionInstallationWebhookKey({ ...request, createOnly })
    const sent: Record<string, unknown>[] = []
    const receipt = { state: 'provisioned', installation_id: 'box', binding_id: 'incoming' }
    const replies = [{ ...receipt, installation_id: 'peer' }, { ...receipt, binding_id: 'other' },
      { ...receipt, error: 'uncertain' }, receipt, receipt]
    globalThis.fetch = async (input, init) => {
      expect(String(input)).toBe(owner === 'keeper' ? '/api/v1/keepers/maker/webhook-credentials'
        : '/api/v1/lane-addons/webhook-credentials')
      sent.push(JSON.parse(String(init?.body)))
      return jsonResponse(replies.shift())
    }
    for (let i = 0; i < 3; i++) expect(await provision(true)).toMatchObject({ ok: false, error: { kind: 'decode' } })
    expect((await provision(true)).ok).toBe(true)
    expect((await provision(false)).ok).toBe(true)
    expect(sent.map(body => body.create_only)).toEqual([true, true, true, true, undefined])
    expect(sent[4]).not.toHaveProperty('create_only')
  })

  it('shows operator_authority warning and triggers 1-click enable', async () => {
    const onEdit = vi.fn(async () => true)
    const onRefresh = vi.fn()
    const view = render(html`
      <${AddonWebhooksPanel}
        fileName="webhook.toml"
        installationId="webhook"
        runId="default"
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
    expect(onEdit).toHaveBeenCalledWith({ kind: 'set_operator_authority', operatorAuthority: true }, sampleInventory().sourceRevision)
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
    expect(posted[0]?.body.expected_source_revision).toBe('a'.repeat(64))
    const sentKey = String(posted[0]?.body.key)
    expect(sentKey.startsWith('whsec_')).toBe(true)
    expect(view.queryByTestId('webhook-key-form-incoming')).toBeNull()
    expect(view.container.textContent).not.toContain(sentKey)
    expect(onRefresh).toHaveBeenCalledTimes(1)
    expect(onProvisioned).toHaveBeenCalledTimes(1)
  })

  it('saves a pasted key without the blank at its end in both key forms', async () => {
    const saved = new Map<string, unknown>()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        saved.set(url, body.key)
        return jsonResponse({ state: 'provisioned', installation_id: body.installation_id, binding_id: body.binding_id })
      }
      if (url === '/api/v1/keepers/maker/webhooks') {
        return jsonResponse({ keeper: 'maker', complete: true, connections: [keeperConnection('maker', 'changes', 'github_v1')] })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const panel = render(html`
      <${AddonWebhooksPanel}
        fileName="webhook.toml"
        installationId="webhook"
        runId="default"
        inventory=${sampleInventory({ bindings: [sampleBinding({ protocol: 'github_v1', timestampToleranceSeconds: null })] })}
        inventoryState="ready"
        inventoryError=${null}
        lockedReason=${null}
        onEditDeclaration=${vi.fn(async () => true)}
        onRefreshInventory=${vi.fn()}
        onCredentialProvisioned=${vi.fn()}
      />
    `)
    await act(async () => { fireEvent.click(panel.getByTestId('webhook-key-btn-incoming')) })
    await act(async () => { fireEvent.input(panel.getByLabelText('incoming 서명 키'), { target: { value: 'github-secret ' } }) })
    await act(async () => { fireEvent.submit(panel.getByTestId('webhook-key-form-incoming')) })
    expect(saved.get('/api/v1/lane-addons/webhook-credentials')).toBe('github-secret')
    panel.unmount()

    const card = render(html`<${KeeperWebhooksCard} keeperName="maker" canManage=${true} />`)
    const approve = await vi.waitFor(() => card.getByTestId('keeper-webhook-approve-webhook-maker:changes'))
    await act(async () => { fireEvent.click(approve) })
    await act(async () => { fireEvent.input(card.getByLabelText('changes 서명 키'), { target: { value: 'github-secret ' } }) })
    await act(async () => { fireEvent.submit(card.getByTestId('keeper-webhook-form-webhook-maker:changes')) })
    expect(saved.get('/api/v1/keepers/maker/webhook-credentials')).toBe('github-secret')
  })

  it('KeeperWebhooksCard stays silent when canManage is false, refreshes on click, and approves keys when true', async () => {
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
            deliver_when: {},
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

    const nonAdmin = render(html`<${KeeperWebhooksCard} keeperName="maker" canManage=${true} canOpenWizard=${false} />`)
    await vi.waitFor(() => expect(nonAdmin.getByTestId('keeper-webhook-approve-webhook-maker:inbound')).not.toBeNull())
    expect(nonAdmin.queryByTestId('keeper-webhooks-quick-connect')).toBeNull()
    nonAdmin.unmount()

    const view = render(html`<${KeeperWebhooksCard} keeperName="maker" canManage=${true} canOpenWizard=${true} />`)
    await vi.waitFor(() => expect(view.getByTestId('keeper-webhook-approve-webhook-maker:inbound')).not.toBeNull())
    expect(view.getByTestId('keeper-webhooks-quick-connect').getAttribute('href')).toBe(
      '#/lanes?view=patchbay&triggers=wizard&keeper=maker',
    )
    const getsBeforeRefresh = calls.filter((c) => c === 'GET /api/v1/keepers/maker/webhooks').length
    await act(async () => {
      fireEvent.click(view.getByRole('button', { name: /웹훅 새로고침/ }))
    })
    await vi.waitFor(() =>
      expect(calls.filter((c) => c === 'GET /api/v1/keepers/maker/webhooks').length).toBeGreaterThan(getsBeforeRefresh),
    )

    await act(async () => {
      fireEvent.click(view.getByTestId('keeper-webhook-approve-webhook-maker:inbound'))
    })
    const input = view.getByLabelText('inbound 서명 키') as HTMLInputElement
    await act(async () => {
      fireEvent.input(input, { target: { value: 'synthetic-keeper-secret' } })
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('keeper-webhook-form-webhook-maker:inbound'))
    })
    await vi.waitFor(() => expect(calls).toContain('POST /api/v1/keepers/maker/webhook-credentials'))
  })

  it.each([false, true])('KeeperWebhooksCard binds the key to the approved revision after 409, replacement %s', async replaced => {
    const calls: string[] = []
    let resolveAlicePost!: (response: Response) => void
    let bobPostCount = 0

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = init?.method ?? 'GET'
      calls.push(`${method} ${url}`)
      if (url === '/api/v1/keepers/alice/webhooks') {
        return jsonResponse({ keeper: 'alice', complete: true, connections: [keeperConnection('alice', 'alice-in')] })
      }
      if (url === '/api/v1/keepers/bob/webhooks') {
        const conn = keeperConnection('bob', 'bob-in')
        if (replaced && bobPostCount > 0) conn.source_revision = 'c'.repeat(64)
        return jsonResponse({ keeper: 'bob', complete: true, connections: [conn] })
      }
      if (url === '/api/v1/keepers/alice/webhook-credentials' && method === 'POST') {
        return new Promise<Response>((resolve) => { resolveAlicePost = resolve })
      }
      if (url === '/api/v1/keepers/bob/webhook-credentials' && method === 'POST') {
        bobPostCount += 1
        return jsonResponse({ error: 'webhook declaration changed; read its current source revision' }, 409)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`<${KeeperWebhooksCard} keeperName="alice" canManage=${true} />`)
    await vi.waitFor(() => expect(view.getByTestId('keeper-webhook-approve-webhook-alice:alice-in')).not.toBeNull())
    await act(async () => {
      fireEvent.click(view.getByTestId('keeper-webhook-approve-webhook-alice:alice-in'))
    })
    await act(async () => {
      fireEvent.input(view.getByLabelText('alice-in 서명 키'), { target: { value: 'alice-secret' } })
    })
    fireEvent.submit(view.getByTestId('keeper-webhook-form-webhook-alice:alice-in'))
    await vi.waitFor(() => expect(calls).toContain('POST /api/v1/keepers/alice/webhook-credentials'))
    expect((view.getByTestId('keeper-webhook-approve-webhook-alice:alice-in') as HTMLButtonElement).disabled).toBe(true)

    const aliceGetsBeforeSwitch = calls.filter((c) => c === 'GET /api/v1/keepers/alice/webhooks').length
    view.rerender(html`<${KeeperWebhooksCard} keeperName="bob" canManage=${true} />`)
    expect(view.queryByTestId('keeper-webhook-approve-webhook-alice:alice-in')).toBeNull()
    expect(view.queryByTestId('keeper-webhook-form-webhook-alice:alice-in')).toBeNull()
    await vi.waitFor(() => expect(view.getByTestId('keeper-webhook-approve-webhook-bob:bob-in')).not.toBeNull())

    // Resolving alice's stale POST after switching to bob must not touch bob or reload alice.
    await act(async () => {
      resolveAlicePost(jsonResponse({ state: 'provisioned', installation_id: 'webhook-alice', binding_id: 'alice-in' }))
    })
    expect(calls.filter((c) => c === 'GET /api/v1/keepers/alice/webhooks').length).toBe(aliceGetsBeforeSwitch)
    expect(view.getByTestId('keeper-webhook-approve-webhook-bob:bob-in')).not.toBeNull()

    // On 409 Conflict for bob, show error and refresh GET without auto-resubmitting POST.
    const bobGetsBeforeConflict = calls.filter((c) => c === 'GET /api/v1/keepers/bob/webhooks').length
    await act(async () => {
      fireEvent.click(view.getByTestId('keeper-webhook-approve-webhook-bob:bob-in'))
    })
    await act(async () => {
      fireEvent.input(view.getByLabelText('bob-in 서명 키'), { target: { value: 'bob-secret' } })
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('keeper-webhook-form-webhook-bob:bob-in'))
    })
    await vi.waitFor(() =>
      expect(calls.filter((c) => c === 'GET /api/v1/keepers/bob/webhooks').length).toBeGreaterThan(bobGetsBeforeConflict),
    )
    expect(bobPostCount).toBe(1)
    if (replaced) {
      await vi.waitFor(() => expect(view.queryByTestId('keeper-webhook-form-webhook-bob:bob-in')).toBeNull())
      fireEvent.click(view.getByTestId('keeper-webhook-approve-webhook-bob:bob-in'))
      expect((view.getByLabelText('bob-in 서명 키') as HTMLInputElement).value).toBe('')
    } else expect(view.getByRole('alert').textContent).toContain('webhook declaration changed')
  })

  it('AddonWebhooksPanel locks sibling buttons during keyBusy, refreshes on 409, and clears drawer on authority loss', async () => {
    let resolvePost!: (response: Response) => void
    let postCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        postCount += 1
        return new Promise<Response>((resolve) => { resolvePost = resolve })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const twoBindings = [
      sampleBinding({ id: 'incoming' }),
      sampleBinding({ id: 'outgoing', direction: 'outbound', port: 'send', destination: 'https://example.com/hook', endpointPath: null }),
    ]
    const onRefresh = vi.fn()
    const baseProps = {
      fileName: 'webhook.toml',
      installationId: 'webhook',
      runId: 'default',
      inventoryState: 'ready' as const,
      inventoryComplete: false,
      inventoryError: null,
      lockedReason: null,
      onEditDeclaration: vi.fn(async () => true),
      onRefreshInventory: onRefresh,
      onCredentialProvisioned: vi.fn(),
    }

    const view = render(html`
      <${AddonWebhooksPanel} ...${baseProps} inventory=${sampleInventory({ bindings: twoBindings })} />
    `)

    expect(view.getByTestId('addon-webhook-incomplete-banner')).not.toBeNull()

    await act(async () => {
      fireEvent.click(view.getByTestId('webhook-key-btn-incoming'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('webhook-key-generate-incoming'))
    })
    const generatedKey = (view.getByLabelText('incoming 서명 키') as HTMLInputElement).value
    expect(generatedKey.startsWith('whsec_')).toBe(true)

    fireEvent.submit(view.getByTestId('webhook-key-form-incoming'))
    await vi.waitFor(() => expect(postCount).toBe(1))
    expect((view.getByTestId('webhook-key-btn-outgoing') as HTMLButtonElement).disabled).toBe(true)
    expect((view.getByTestId('webhook-edit-btn-outgoing') as HTMLButtonElement).disabled).toBe(true)
    expect((view.getByTestId('webhook-remove-btn-outgoing') as HTMLButtonElement).disabled).toBe(true)
    expect((view.getByTestId('addon-webhook-add-btn') as HTMLButtonElement).disabled).toBe(true)

    await act(async () => {
      resolvePost(jsonResponse({ error: 'webhook declaration changed' }, 409))
    })
    expect(onRefresh).toHaveBeenCalledTimes(1)
    expect(postCount).toBe(1)
    expect(view.getByRole('alert').textContent).toContain('webhook declaration changed')

    // Disabling operator_authority closes and clears the plaintext drawer.
    view.rerender(html`
      <${AddonWebhooksPanel} ...${baseProps} inventory=${sampleInventory({ operatorAuthority: false, bindings: twoBindings })} />
    `)
    expect(view.queryByTestId('webhook-key-form-incoming')).toBeNull()
    expect(view.container.textContent).not.toContain(generatedKey)

    // Re-enabling operator_authority does not resurrect the old drawer/key.
    view.rerender(html`
      <${AddonWebhooksPanel} ...${baseProps} inventory=${sampleInventory({ operatorAuthority: true, bindings: twoBindings })} />
    `)
    expect(view.queryByTestId('webhook-key-form-incoming')).toBeNull()
  })

  it('preserves a draft for the current revision but never reuses keys or confirmation for a replacement binding', () => {
    const edit = vi.fn()
    const panel = (revision: string) => html`<${AddonWebhooksPanel}
      fileName="webhook.toml" installationId="webhook" runId="default"
      inventory=${sampleInventory({ sourceRevision: revision })} inventoryState="ready"
      inventoryError=${null} lockedReason=${null} onEditDeclaration=${edit}
      onRefreshInventory=${vi.fn()} onCredentialProvisioned=${vi.fn()} />`
    const view = render(panel('revision-a'))
    fireEvent.click(view.getByTestId('webhook-key-btn-incoming'))
    fireEvent.click(view.getByTestId('webhook-key-generate-incoming'))
    const current = () => (view.getByLabelText('incoming 서명 키') as HTMLInputElement).value
    const key = current()
    expect(key).toMatch(/^whsec_/)
    view.rerender(panel('revision-a'))
    expect(current()).toBe(key)
    view.rerender(panel('revision-b'))
    expect(view.queryByTestId('webhook-key-form-incoming')).toBeNull()
    fireEvent.click(view.getByTestId('webhook-remove-btn-incoming'))
    expect(view.getByTestId('webhook-remove-confirm-incoming')).toBeTruthy()
    view.rerender(panel('revision-c'))
    expect(view.queryByTestId('webhook-remove-confirm-incoming')).toBeNull()
    expect(edit).not.toHaveBeenCalled()
  })

  it.each(['remove', 'enable'])('AddonDeclarationCard rejects a stale %s and marks missing inventory as an error', async action => {
    const rev1 = 'a'.repeat(64)
    const rev2 = 'b'.repeat(64)
    let declarationRev = rev1
    let inventoryDeclarations: Record<string, unknown>[] = [{
      installation_id: 'webhook',
      run_id: 'default',
      package_id: 'webhook',
      file_name: 'webhook.toml',
      source_path: '/cfg/lane-addons/webhook.toml',
      source_revision: rev1,
      enabled: true,
      operator_authority: action !== 'enable',
      forbids_binding_sources: true,
      forbids_binding_records: true,
      available_outputs: ['received'],
      available_actions: ['send'],
      bindings: [{
        id: 'incoming',
        identity: { kind: 'installation' },
        direction: 'inbound',
        port: 'received',
        destination: null,
        endpoint_path: '/api/v1/lane-webhooks/webhook/incoming',
        patchbay_jack: 'addon:default/webhook.out.received',
        protocol: 'standard_v1',
        secret_name: 'incoming_key',
        timestamp_tolerance_seconds: 300,
        deliver_when: {},
        event_key: [],
        credential_status: 'missing',
        can_provision: true,
      }],
    }]
    let inventoryComplete = false
    const calls: string[] = []

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = init?.method ?? 'GET'
      calls.push(`${method} ${url}`)
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonResponse(laneAddonDeclarationRelayData({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          installation_id: 'webhook',
          source_text: 'id = "webhook"\n',
          source_revision: declarationRev,
          desired_revision: null,
          validation: { valid: true, messages: [] },
          enabled: true,
          run_id: 'default',
          binding: { sources: [] },
          webhook_ports: [{ id: 'incoming', direction: 'inbound', port: 'received' }],
        }))
      }
      if (url.startsWith('/api/v1/lane-addons/webhooks') && method === 'GET') {
        return jsonResponse({ complete: inventoryComplete, declarations: inventoryDeclarations })
      }
      return jsonResponse({}, 500)
    }) as typeof fetch

    const view = render(html`
      <${AddonDeclarationCard}
        sourcePath="/cfg/lane-addons/webhook.toml"
        installationId="webhook"
        isWebhookPackage=${true}
        enabled=${true}
        listedRevision=${rev1}
        lateSaves=${0}
        run=${{
          applied: 'default',
          known: ['default'],
          moveOf: () => ({ joins: [], restarts: false, inputsLost: [], inputsGained: [], readersLost: [], readersGained: [], unknown: [] }),
          onRead: vi.fn(),
          subscribers: [],
        }}
        inputs=${{ workerBinding: { sources: [] }, candidatesOf: () => [] }}
        onSaved=${vi.fn()}
      />
    `)

    await vi.waitFor(() => expect(view.getByTestId('addon-webhook-incomplete-banner')).not.toBeNull())
    await vi.waitFor(() => expect(view.getByTestId('webhook-remove-btn-incoming')).not.toBeNull())

    expect(calls.filter(url => url.startsWith('GET /api/v1/lane-addons/webhooks'))).toHaveLength(1)
    // Simulate concurrent replacement of the selected file.
    declarationRev = rev2
    inventoryDeclarations = []
    if (action === 'enable') {
      await act(async () => { fireEvent.click(view.getByTestId('addon-webhook-enable-authority')) })
    } else {
      await act(async () => { fireEvent.click(view.getByTestId('webhook-remove-btn-incoming')) })
      await act(async () => { fireEvent.click(view.getByTestId('webhook-remove-confirm-incoming')) })
    }
    const label = action === 'enable' ? '권한' : 'incoming'
    await vi.waitFor(() => expect(view.getAllByRole('alert').some(el =>
      el.textContent?.includes('파일이 그사이 바뀌어서 Webhook ' + label))).toBe(true))
    expect(calls.some((c) => c.startsWith('POST /api/v1/lane-addons/declaration'))).toBe(false)

    // After refresh with empty declarations (matched === null), error alert shows and add button is disabled.
    await vi.waitFor(() =>
      expect(view.getAllByRole('alert').some((el) => el.textContent?.includes('Webhook 상태 조회 실패'))).toBe(true),
    )
    expect((view.getByTestId('addon-webhook-add-btn') as HTMLButtonElement).disabled).toBe(true)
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

  it('keeps issued secrets, fresh ports and the optional Linear default distinct from existing settings', () => {
    const view = render(html`
      <${AddonWebhooksPanel}
        fileName="webhook.toml"
        installationId="webhook"
        runId="default"
        inventory=${sampleInventory({
          bindings: [
            sampleBinding({ id: 'vercel-events', protocol: 'vercel_v1', port: 'vercel_event', timestampToleranceSeconds: null }),
            sampleBinding({ id: 'linear', protocol: 'linear_v1', port: 'linear_event', timestampToleranceSeconds: null }),
          ],
        })}
        inventoryState="ready"
        inventoryError=${null}
        lockedReason=${null}
        onEditDeclaration=${vi.fn(async () => true)}
        onRefreshInventory=${vi.fn()}
        onCredentialProvisioned=${vi.fn()}
      />
    `)

    fireEvent.click(view.getByTestId('webhook-key-btn-vercel-events'))
    expect(view.queryByTestId('webhook-key-generate-vercel-events')).toBeNull()
    fireEvent.click(view.getByTestId('webhook-preset-vercel-in'))
    const form = () => view.getByTestId('addon-webhook-editor-form')
    const port = () => form().querySelector<HTMLInputElement>('input[list]')!
    expect(port().value).toBe('vercel_event_2')
    fireEvent.input(port(), { target: { value: 'vercel_event' } })
    expect(form().querySelector('[role="status"]')).not.toBeNull()
    fireEvent.click(view.getByTestId('webhook-preset-linear-in'))
    const tolerance = () => form().querySelector<HTMLInputElement>('input[type=number]')!
    expect(tolerance().value).toBe('300')
    fireEvent.input(tolerance(), { target: { value: '' } })
    expect(tolerance().value).toBe('')
    fireEvent.click(view.getByTestId('webhook-edit-btn-linear'))
    expect(tolerance().value).toBe('')
  })

  it('같은 알림으로 볼 칸을 카드에 보여 주고 폼에서 고친다', async () => {
    const edit = vi.fn(async () => true)
    const view = render(html`
      <${AddonWebhooksPanel}
        fileName="webhook.toml"
        installationId="webhook"
        runId="default"
        inventory=${sampleInventory({
          bindings: [
            sampleBinding({ id: 'shop', protocol: 'hmac_sha256_v1', port: 'order', timestampToleranceSeconds: null, eventKey: ['/orderId', '/status'] }),
            sampleBinding({ id: 'gh', protocol: 'github_v1', port: 'github_event', timestampToleranceSeconds: null }),
          ],
        })}
        inventoryState="ready"
        inventoryError=${null}
        lockedReason=${null}
        onEditDeclaration=${edit}
        onRefreshInventory=${vi.fn()}
        onCredentialProvisioned=${vi.fn()}
      />
    `)
    const card = (id: string) => view.container.querySelector(`[data-webhook-id="${id}"]`)!
    expect(card('shop').textContent).toContain('/orderId · /status')

    fireEvent.click(view.getByTestId('webhook-edit-btn-gh'))
    const form = () => view.getByTestId('addon-webhook-editor-form')
    expect(form().querySelector('textarea')).toBeNull()

    fireEvent.click(view.getByTestId('webhook-edit-btn-shop'))
    const field = () => form().querySelector('textarea')!
    expect(field().value).toBe('/orderId\n/status')
    fireEvent.input(field(), { target: { value: '/orderId\n/status\n/refundId' } })
    await act(async () => { fireEvent.submit(form()) })
    expect(edit).toHaveBeenCalledWith(
      expect.objectContaining({
        kind: 'replace_webhook',
        webhookId: 'shop',
        webhook: expect.objectContaining({ eventKey: ['/orderId', '/status', '/refundId'] }),
      }),
      'a'.repeat(64),
    )
  })

  function editShop(binding: Partial<WebhookBindingInventory> = {}) {
    const saves: { revision: string; body: Record<string, unknown> }[] = []
    const refresh = vi.fn()
    const edit = async (change: WebhookEditorChange, revision: string) => {
      saves.push({ revision, body: changeBody(change) })
      return true
    }
    const inventory = sampleInventory({ bindings: [
      sampleBinding({ id: 'shop', protocol: 'hmac_sha256_v1', port: 'order', timestampToleranceSeconds: null,
        eventKey: ['/orderId', '/status'], deliverWhen: { '/status': 'paid' }, ...binding }),
      sampleBinding({ id: 'other', protocol: 'github_v1', port: 'review', timestampToleranceSeconds: null,
        deliverWhen: { '/count': { operator: 'lt', threshold: 3 } } }),
    ] })
    const view = render(html`
      <${AddonWebhooksPanel} fileName="webhook.toml" installationId="webhook" runId="default"
        inventory=${inventory} inventoryState="ready" inventoryError=${null} lockedReason=${null}
        onEditDeclaration=${edit} onRefreshInventory=${refresh} onCredentialProvisioned=${vi.fn()} />
    `)
    fireEvent.click(view.getByTestId('webhook-edit-btn-shop'))
    const form = within(view.getByTestId('addon-webhook-editor-form'))
    const submit = async () => act(async () => { fireEvent.click(form.getByTestId('addon-webhook-editor-submit')) })
    return { view, form, saves, refresh, submit }
  }

  it('기존 연결에서 보낼 정보를 바꿨다가 돌아와도 편집한 경로와 공백을 잃지 않는다', async () => {
    const { form, saves, submit } = editShop({ turnContext: ['/orderId'] })
    const mode = form.getByLabelText('Keeper에 전달할 정보')
    const paths = () => form.getByLabelText<HTMLTextAreaElement>('본문 경로 · 한 줄에 하나씩')
    expect(paths().value).toBe('/orderId')
    fireEvent.input(paths(), { target: { value: '/status\n/order ' } })
    await submit()
    expect(saves).toEqual([])
    fireEvent.change(mode, { target: { value: 'none' } })
    fireEvent.change(mode, { target: { value: 'fields' } })
    expect(paths().value).toBe('/status\n/order ')
    fireEvent.input(paths(), { target: { value: '/status\n"/order "' } })
    await submit()
    expect(saves).toMatchObject([{ body: { kind: 'replace_webhook', webhook_id: 'shop',
      fields: { turn_context: ['/status', '/order '], event_key: ['/orderId', '/status'] },
    } }])
  })

  it('수신 조건과 사건 번호를 함께 고치고 실제 저장 요청에 두 자료형을 담는다', async () => {
    const { form, saves, submit, refresh } = editShop()
    expect(form.getByLabelText<HTMLTextAreaElement>('비교할 문자열').value).toBe('paid')
    fireEvent.click(form.getByRole('button', { name: '조건 추가' }))
    const second = within(form.getByRole('group', { name: '전달 조건 2' }))
    const pointer = second.getByLabelText('본문 경로')
    expect(document.activeElement).toBe(pointer)
    fireEvent.input(pointer, { target: { value: '/amount' } })
    fireEvent.change(second.getByLabelText('비교 방법'), { target: { value: 'gte' } })
    const amount = second.getByLabelText<HTMLTextAreaElement>('기준 정수')
    fireEvent.input(amount, { target: { value: '49999.9999999999999' } })
    await submit()
    expect(saves).toEqual([])
    expect(amount.value).toBe('49999.9999999999999')
    fireEvent.input(amount, { target: { value: '50000' } })
    await submit()
    expect(saves).toEqual([])
    expect(form.getByRole('alert').textContent).toContain('/amount')
    expect(amount.value).toBe('50000')
    fireEvent.input(form.getByLabelText(/event_key/), { target: { value: '/orderId\n/status\n/amount' } })
    await submit()
    expect(saves).toMatchObject([{ revision: 'a'.repeat(64), body: {
      kind: 'replace_webhook', webhook_id: 'shop', fields: {
        output_id: 'order', event_key: ['/orderId', '/status', '/amount'],
        deliver_when: { '/status': 'paid', '/amount': { gte: 50000 } },
      },
    } }])
    expect(refresh).toHaveBeenCalledOnce()
  })

  it('칸과 조건을 추가해도 기존 사건 번호와 비교 값의 공백과 줄바꿈을 유지한다', async () => {
    const path = '/status\r\n/label'
    const fields = ['/order ', '/order\n/tenant', path]
    const { form, saves, submit } = editShop({ eventKey: fields, deliverWhen: { [path]: 'paid\r\nold' } })
    const value = form.getByLabelText<HTMLTextAreaElement>('JSON 문자열')
    fireEvent.input(value, { target: { value: value.value.replace('old', 'new') } })
    const key = form.getByLabelText<HTMLTextAreaElement>(/event_key/)
    fireEvent.input(key, { target: { value: key.value + '\n/amount' } })
    fireEvent.click(form.getByRole('button', { name: '조건 추가' }))
    const second = within(form.getByRole('group', { name: '전달 조건 2' }))
    fireEvent.input(second.getByLabelText('본문 경로'), { target: { value: '/amount' } })
    fireEvent.change(second.getByLabelText('비교 방법'), { target: { value: 'gte' } })
    fireEvent.input(second.getByLabelText('기준 정수'), { target: { value: '50000' } })
    await submit()
    expect(saves).toMatchObject([{ body: { fields: {
      event_key: [...fields, '/amount'],
      deliver_when: { [path]: 'paid\r\nnew', '/amount': { gte: 50000 } },
    } } }])
  })

  it('사건 번호가 없어도 붙여 넣은 경로 끝을 확인하고 비교 값의 줄바꿈은 유지한다', async () => {
    const { form, saves, submit } = editShop({ eventKey: [] })
    const path = form.getByLabelText('본문 경로')
    fireEvent.input(form.getByLabelText('비교할 문자열'), { target: { value: 'paid\n' } })
    expect(form.getByText(/문자열 끝의 줄바꿈/)).toBeTruthy()
    for (const value of ['/amount\n', '/amount ']) {
      fireEvent.input(path, { target: { value } })
      await submit()
      expect(saves).toEqual([])
      expect(form.getByRole('alert').textContent).toContain('JSON 문자열')
      expect(path).toHaveProperty('value', value)
    }
    fireEvent.input(path, { target: { value: '"/amount "' } })
    await submit()
    expect(saves).toMatchObject([{ body: { fields: { deliver_when: { '/amount ': 'paid\n' } } } }])
  })

  it('새 수신 연결을 만들 때 숫자 모양의 문자열을 그대로 지정한다', async () => {
    const { view, form, saves, submit } = editShop()
    fireEvent.click(view.getByTestId('webhook-preset-github-in'))
    expect(form.queryByLabelText('본문 경로')).toBeNull()
    fireEvent.click(form.getByRole('button', { name: '조건 추가' }))
    fireEvent.input(form.getByLabelText('본문 경로'), { target: { value: '/issue/code' } })
    fireEvent.input(form.getByLabelText('비교할 문자열'), { target: { value: '0012' } })
    await submit()
    expect(saves).toMatchObject([{ body: { kind: 'add_webhook', fields: {
      protocol: 'github_v1', deliver_when: { '/issue/code': '0012' },
    } } }])
  })

  it('수신 조건의 목록과 불리언이 온전할 때만 저장한다', async () => {
    const { view, form, saves, submit } = editShop()
    fireEvent.click(view.getByTestId('webhook-preset-github-in'))
    function add(index: number, path: string, comparison: string) {
      fireEvent.click(form.getByRole('button', { name: '조건 추가' }))
      const row = within(form.getByRole('group', { name: `전달 조건 ${index}` }))
      fireEvent.input(row.getByLabelText('본문 경로'), { target: { value: path } })
      fireEvent.change(row.getByLabelText('비교 방법'), { target: { value: comparison } })
      return row
    }
    const list = add(1, '/action', 'one-of').getByLabelText('문자열 목록 (JSON 배열)')
    for (const value of ['[]', '["opened",false]', '["opened","opened"]', '"opened"']) {
      fireEvent.input(list, { target: { value } })
      await submit()
      expect(saves).toEqual([])
    }
    const actions = ['opened', 'ready_for_review', 'review_requested']
    fireEvent.input(list, { target: { value: JSON.stringify(actions) } })
    const draft = add(2, '/pull_request/draft', 'boolean').getByLabelText('참 또는 거짓')
    await submit()
    expect(saves).toEqual([])
    fireEvent.change(draft, { target: { value: 'false' } })
    await submit()
    expect(saves).toMatchObject([{ body: { kind: 'add_webhook', fields: {
      protocol: 'github_v1', deliver_when: { '/action': actions, '/pull_request/draft': false },
    } } }])
  })

  it('다른 연결을 열면 기존 조건을 읽고 마지막 조건을 지우면 그 필드를 보내지 않는다', async () => {
    const { view, form, saves, submit } = editShop()
    fireEvent.click(form.getByRole('button', { name: '조건 추가' }))
    fireEvent.click(view.getByTestId('webhook-edit-btn-other'))
    expect(form.getByLabelText<HTMLTextAreaElement>('본문 경로').value).toBe('/count')
    expect(form.getByLabelText<HTMLSelectElement>('비교 방법').value).toBe('lt')
    expect(form.getByLabelText<HTMLTextAreaElement>('기준 정수').value).toBe('3')
    fireEvent.click(form.getByRole('button', { name: '전달 조건 1 삭제' }))
    expect(document.activeElement).toBe(form.getByRole('button', { name: '조건 추가' }))
    await submit()
    expect(saves).toMatchObject([{ body: { webhook_id: 'other', fields: { output_id: 'review' } } }])
    expect(saves[0]?.body.fields).not.toHaveProperty('deliver_when')
  })

  it('opens quick GitHub preset and curl preview in AddonWebhooksPanel', async () => {
    const view = render(html`
      <${AddonWebhooksPanel}
        fileName="webhook.toml"
        installationId="webhook"
        runId="default"
        inventory=${sampleInventory({
          bindings: [sampleBinding({ id: 'gh-in', protocol: 'github_v1', port: 'github_event', timestampToleranceSeconds: null })],
        })}
        inventoryState="ready"
        inventoryError=${null}
        lockedReason=${null}
        onEditDeclaration=${vi.fn(async () => true)}
        onRefreshInventory=${vi.fn()}
        onCredentialProvisioned=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('webhook-curl-btn-gh-in'))
    })
    expect(view.getByTestId('webhook-curl-box-gh-in').textContent).toContain('X-Hub-Signature-256')

    await act(async () => {
      fireEvent.click(view.getByTestId('webhook-preset-discord-out'))
    })
    expect(view.getByTestId('addon-webhook-editor-form').textContent).toContain('Discord')
  })

  it('resolves persisted signals using exact port first and exact binding ID for custom ports', () => {
    const lookup = (id: string, port: string) => signalTransportForBinding({ direction: 'inbound', id, port })?.id
    expect(lookup('git-watch-2', 'git_watch')).toBe('git_watch')
    expect(lookup('git-watch', 'studio_updates')).toBe('git_watch')
    expect(lookup('git-watch', 'fs_watch')).toBe('fs_watch')
    expect(lookup('git-watch-2', 'studio_updates')).toBeUndefined()
    expect(signalTransportForBinding({ direction: 'outbound', id: 'git-watch', port: 'git_watch' })).toBeNull()
  })

  /** The route in a command for one signal, as the shell hands it over. */
  function signalRouteIn(command: string): Record<string, unknown> {
    const quoted = /^ {2}--routes '(.*)'$/m.exec(command)
    if (quoted === null) throw new Error(`no route in ${command}`)
    const routes = JSON.parse(quoted[1]!.replaceAll("'\\''", "'")) as Record<string, unknown>[]
    expect(routes).toHaveLength(1)
    return routes[0]!
  }

  it('rejects invalid launch inputs consistently and preserves significant log filter whitespace', () => {
    const url = 'http://localhost/api/v1/lane-webhooks/signals/demo'
    for (const [kind, arg] of [
      ['power_battery', '100'], ['cron_pulse', '0.5'], ['http_poll', 'not a URL'],
      ['http_poll', 'https:status.example.com/health'], ['http_poll', 'https:///host/path'],
      ['sse', 'http://@host/path'], ['sse', 'http://localhost:0/events'],
      ['serial_uart', '/dev/ttyS0@invalid'], ['audio_freq', 'not a tone'],
      ['net_presence', 'office'], ['net_presence', 'router.local:70000'],
    ] as const) {
      expect(() => buildSignalBridgeCommand(kind, url, 'masc_v1', arg)).toThrow()
      expect(() => buildSignalHubBundleCommand([{ id: 'demo', kind, endpointUrl: url, protocol: 'masc_v1', arg }])).toThrow()
    }
    expect(signalRouteIn(buildSignalBridgeCommand('stdin_pipe', url, 'masc_v1', ' ERROR ')).arg).toBe(' ERROR ')
    const mqtt = buildSignalBridgeCommand('mqtt', url, 'masc_v1', 'localhost:1883 room/a room/b')
    expect(signalRouteIn(mqtt).arg).toBe('localhost:1883 room/a room/b')
    expect(mqtt).toContain("signal-send mqtt 'localhost:1883' 'room/a'")
  })

  it('테스트 신호에서 정수, 소수, 지수 표기를 유지하고 잘못된 입력은 보내지 않는다', async () => {
    const requests: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) !== '/api/v1/lane-addons/webhook-poke' || init?.method !== 'POST') return jsonResponse({}, 404)
      if (typeof init.body !== 'string') throw new Error('Expected a JSON request')
      requests.push(init.body)
      return jsonResponse({ event_id: 'test-order', state: 'retained', offered: false }, 202)
    }) as typeof fetch
    const inventory = sampleInventory({
      bindings: [sampleBinding({ credentialStatus: 'ready', deliverWhen: { '/amount': { operator: 'gte', threshold: 50000 } } })],
    })
    const view = render(html`
      <${AddonWebhooksPanel}
        fileName=${inventory.fileName} installationId=${inventory.installationId} runId=${inventory.runId}
        inventory=${inventory} inventoryState="ready" inventoryError=${null} lockedReason=${null}
        onEditDeclaration=${vi.fn(async () => true)} onRefreshInventory=${vi.fn()} onCredentialProvisioned=${vi.fn()}
      />
    `)
    await act(async () => { fireEvent.click(view.getByTestId('webhook-poke-btn-incoming')) })
    const submit = async (value: string) => {
      await act(async () => { fireEvent.input(view.getByLabelText('incoming 찌르기 JSON 페이로드'), { target: { value } }) })
      await act(async () => { fireEvent.submit(view.getByTestId('webhook-poke-form-incoming')) })
    }
    await submit('{"amount":50000},"binding_id":"other"')
    expect(requests).toHaveLength(0)
    expect(view.getByText('전송할 페이로드가 올바른 JSON 형식이 아닙니다.')).not.toBeNull()

    const payload = '{"amount":50000.0,"samples":[5e4,49999.9999999999999,50000,123456789012345678901]}'
    await submit(payload)
    const target = { installation_id: inventory.installationId, binding_id: 'incoming', expected_source_revision: inventory.sourceRevision }
    const [body] = requests
    if (body === undefined) throw new Error('Expected the submitted order')
    expect(JSON.parse(body)).toEqual({ ...target, payload: JSON.parse(payload) })
    // JSON.parse alone would make 5e4 and 50000 indistinguishable here too.
    const root = parseTree(body)
    const node = root && findNodeAtLocation(root, ['payload'])
    if (!node) throw new Error('Missing payload')
    expect(body.slice(node.offset, node.offset + node.length)).toBe(payload)
    expect(view.getByTestId('webhook-poke-receipt-incoming').textContent).toContain('전달 조건에 안 맞아')

    await submit('   ')
    expect(requests).toHaveLength(2)
    const blank = requests[1]
    if (blank === undefined) throw new Error('Expected the default test signal')
    expect(JSON.parse(blank)).toEqual(target)
  })

  it('decodes poke receipts, builds commands for the signal catalog, and pokes ready inbound bindings', async () => {
    expect(isDynamicWebhookPackage('webhook')).toBe(true)
    expect(isDynamicWebhookPackage('signal-triggers')).toBe(true)
    expect(isDynamicWebhookPackage('radio-dj')).toBe(false)

    expect(signalTransportLabelForPort('port_knock')).toBe('포트노크')
    expect(signalTransportLabelForPort('midi')).toBe('MIDI')
    expect(signalTransportLabelForPort('git_watch')).toBe('Git 감시')
    expect(signalTransportLabelForPort('stdin_pipe')).toBe('로그/파이프')
    expect(signalTransportLabelForPort('unknown_port')).toBeNull()
    for (const tr of SIGNAL_TRIGGER_TRANSPORTS) {
      const url = 'http://127.0.0.1:8935/api/v1/lane-webhooks/s/b'
      const cmd = buildSignalBridgeCommand(tr.id, url, 'github_v1', tr.defaultArgValue)
      expect(cmd).toContain('masc-addon-worker signal-hub')
      expect(signalRouteIn(cmd)).toEqual({
        id: tr.id, kind: tr.id, url, protocol: 'github_v1', secret_env: 'MASC_WEBHOOK_SECRET', arg: tr.defaultArgValue,
        ...(tr.id === 'websocket' || tr.id === 'call_poke' ? { inbound_token_env: 'MASC_SIGNAL_HTTP_TOKEN' } : {}),
      })
    }

    // Multi-route hub bundle excludes stdin_pipe, quotes env values, sanitizes & deduplicates route IDs, and keeps JSON secret-free.
    const bundle = buildSignalHubBundleCommand([
      { id: 'git-watch', kind: 'git_watch', endpointUrl: 'http://127.0.0.1:8935/api/v1/lane-webhooks/s/git-watch', protocol: 'masc_v1', arg: '.' },
      { id: 'git watch!', kind: 'http_poll', endpointUrl: 'http://127.0.0.1:8935/api/v1/lane-webhooks/s/http-poll', protocol: 'masc_v1', arg: 'https://status.example.com/health' },
      { id: 'ws-in', kind: 'websocket', endpointUrl: 'http://127.0.0.1:8935/api/v1/lane-webhooks/s/ws-in', protocol: 'masc_v1', arg: '127.0.0.1:9103' },
      { id: 'stdin-pipe', kind: 'stdin_pipe', endpointUrl: 'http://127.0.0.1:8935/api/v1/lane-webhooks/s/stdin-pipe', protocol: 'masc_v1', arg: 'ERROR' },
    ])
    expect(bundle).toContain("MASC_SECRET_GIT_WATCH='<git-watch-저장한-키>'")
    expect(bundle).toContain("MASC_SECRET_GIT_WATCH_2='<git-watch-2-저장한-키>'")
    expect(bundle).toContain('"id": "git-watch-2"')
    expect(bundle).toContain("MASC_TOKEN_WS_IN='<ws-in-로컬-토큰>'")
    expect(bundle).toContain('masc-addon-worker signal-hub --config -')
    expect(bundle).toContain('"secret_env": "MASC_SECRET_GIT_WATCH"')
    expect(bundle).toContain('"inbound_token_env": "MASC_TOKEN_WS_IN"')
    expect(bundle).toContain('stdin_pipe는 파이프 입력 전용')
    expect(bundle).not.toContain('"kind": "stdin_pipe"')
    expect(buildSignalBridgeCommand('port_knock', 'http://127.0.0.1:8935/api/v1/lane-webhooks/s/b', 'masc_v1', '[::1]:7001,7002')).toContain("nc -z -- '::1' '7001' && nc -z -- '::1' '7002'")
    const quotedCmd = buildSignalBridgeCommand('bluetooth', 'http://127.0.0.1:8935/api/v1/lane-webhooks/s/b', 'masc_v1', "AirPods's $(rm)\nrm -rf /")
    expect(quotedCmd).toContain(`"arg":"AirPods'\\''s $(rm)rm -rf /"}]'`)
    expect(quotedCmd.split('\n').some((line) => line.trim() === 'rm -rf /')).toBe(false)

    const receipt = decodePokeReceipt({ event_id: 'evt-poke-1', state: 'retained', offered: true })
    expect(receipt).toEqual({ eventId: 'evt-poke-1', state: 'retained', offered: true })
    expect(pokeReceiptLabel(receipt)).toBe('신호 접수')
    expect(pokeReceiptLabel({ ...receipt, offered: false })).toContain('전달 조건에 안 맞아')
    expect(pokeReceiptLabel(decodePokeReceipt({ event_id: 'e', state: 'already_retained', offered: true })))
      .toBe('이미 접수된 신호')
    expect(() => decodePokeReceipt({ event_id: ' ', state: 'retained', offered: true })).toThrow()
    expect(() => decodePokeReceipt({ event_id: 'e', state: 'invalid' })).toThrow(/예상치 못한 응답 상태/)

    const posted: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        posted.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        if (posted.length > 1) return jsonResponse({ error: 'rejected' }, 422)
        return jsonResponse({ event_id: 'evt-poke-42', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onProvisioned = vi.fn()
    const view = render(html`
      <${AddonWebhooksPanel}
        fileName="signal-triggers.toml"
        installationId="signal-hub"
        runId="default"
        inventory=${sampleInventory({
          installationId: 'signal-hub',
          packageId: 'signal-triggers',
          bindings: [sampleBinding({ id: 'udp-in', port: 'udp', protocol: 'masc_v1', credentialStatus: 'ready' })],
        })}
        inventoryState="ready"
        inventoryError=${null}
        lockedReason=${null}
        onEditDeclaration=${vi.fn(async () => true)}
        onRefreshInventory=${vi.fn()}
        onCredentialProvisioned=${onProvisioned}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('webhook-poke-btn-udp-in'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('webhook-poke-form-udp-in'))
    })

    expect(posted).toHaveLength(1)
    expect(posted[0]?.installation_id).toBe('signal-hub')
    expect(posted[0]?.binding_id).toBe('udp-in')
    expect(posted[0]?.expected_source_revision).toBe(sampleInventory().sourceRevision)
    const receiptRow = view.getByTestId('webhook-poke-receipt-udp-in')
    expect(receiptRow.textContent).toContain('evt-poke-42')
    expect(receiptRow.textContent).toContain('신호 접수')
    const activityPath = '#/keepers?view=connectors&installation=signal-hub&binding=udp-in'
    expect(receiptRow.querySelector('a')?.getAttribute('href')).toBe(activityPath)
    expect(view.getByRole('link', { name: 'udp-in 활동 보기' }).getAttribute('href')).toBe(activityPath)
    await act(async () => { fireEvent.submit(view.getByTestId('webhook-poke-form-udp-in')) })
    expect(posted).toHaveLength(2)
    expect(view.queryByTestId('webhook-poke-receipt-udp-in')).toBeNull()
    expect(onProvisioned).toHaveBeenCalledTimes(1)
    expect(view.getByTestId('addon-webhook-open-wizard').getAttribute('href')).toBe('#/lanes?view=patchbay&triggers=wizard&install=signal-hub')
    expect(view.getByTestId('addon-webhook-open-logs').getAttribute('href')).toBe('#/lanes?view=patchbay&triggers=logs&install=signal-hub')
  })

  it('safely shell-quotes optional secrets and tokens in bridge and curl builders', () => {
    const token = generateBridgeToken()
    expect(token).toMatch(/^[0-9a-f]{32}$/)

    const trickySecret = "s3cr'et$(id)\nrm -rf /"
    const trickyToken = "tok'en$(whoami)\nid"
    const wsCmd = buildSignalBridgeCommand(
      'websocket',
      'http://127.0.0.1:8935/api/v1/lane-webhooks/s/ws',
      'masc_v1',
      '127.0.0.1:9103',
      { secret: trickySecret, inboundToken: trickyToken },
    )
    expect(wsCmd).toContain(`MASC_WEBHOOK_SECRET='s3cr'\\''et$(id)rm -rf /'`)
    expect(wsCmd).toContain(`MASC_SIGNAL_HTTP_TOKEN='tok'\\''en$(whoami)id'`)
    expect(wsCmd.split('\n').some((line) => line.trim() === 'rm -rf /')).toBe(false)

    const callCmd = buildSignalBridgeCommand(
      'call_poke',
      'http://127.0.0.1:8935/api/v1/lane-webhooks/s/call',
      'masc_v1',
      '127.0.0.1:9102',
      { secret: 'my-secret', inboundToken: 'call-tok-1' },
    )
    expect(callCmd).toContain("MASC_SIGNAL_HTTP_TOKEN='call-tok-1'")
    expect(callCmd).toContain("'Authorization: Bearer call-tok-1'")

    const stdCurl = buildWebhookCurlExample(
      'standard_v1',
      'https://example.com/api/v1/lane-webhooks/w/std',
      300,
      'whsec_QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVoxMjM0NTY=',
    )
    expect(stdCurl).toContain("SECRET_B64='QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVoxMjM0NTY='")
    expect(stdCurl).not.toContain('whsec_QUJD')

    const ghCurl = buildWebhookCurlExample(
      'github_v1',
      "https://example.com/hook?a='$(id)'",
      null,
      "gh'sec",
    )
    expect(ghCurl).toContain("SECRET='gh'\\''sec'")
    expect(ghCurl).toContain("'https://example.com/hook?a='\\''$(id)'\\'''")

    // Whitespace/control-only secrets fall back to placeholders, and padded whsec_ keys trim cleanly.
    const blankBridge = buildSignalBridgeCommand(
      'websocket',
      'http://127.0.0.1:8935/api/v1/lane-webhooks/s/ws',
      'masc_v1',
      '127.0.0.1:9103',
      { secret: '  \n\t ', inboundToken: '\r\n' },
    )
    expect(blankBridge).toContain("MASC_WEBHOOK_SECRET='<저장한-키>'")
    expect(blankBridge).toContain("MASC_SIGNAL_HTTP_TOKEN='<로컬-토큰>'")

    const paddedStdCurl = buildWebhookCurlExample(
      'standard_v1',
      'https://example.com/api/v1/lane-webhooks/w/std',
      300,
      '  whsec_QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVoxMjM0NTY=\n',
    )
    expect(paddedStdCurl).toContain("SECRET_B64='QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVoxMjM0NTY='")
  })

  it('surfaces HTTP 404 from Keeper webhooks endpoint as an error instead of a legacy state', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({ error: 'keeper not found' }, 404)) as typeof fetch
    const view = render(html`<${KeeperWebhooksCard} keeperName="ghost" canManage=${true} />`)
    await vi.waitFor(() => {
      expect(view.getByRole('alert').textContent).toContain('웹훅 연결 조회 실패')
    })
    expect(view.queryByTestId('keeper-webhooks-legacy')).toBeNull()
  })

  it('guards same-tick double submit, wipes plaintext on sessionEpoch & pagehide, exposes key a11y, and blocks key submit during pokeBusy', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-webhook-drawer' })
    let installKeyPosts = 0
    let keeperKeyPosts = 0
    let keeperReads = 0
    let resolveInstallPost!: (response: Response) => void
    let resolveKeeperPost!: (response: Response) => void
    let resolvePoke!: (response: Response) => void

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = init?.method ?? 'GET'
      if (url === '/graphql') {
        return jsonResponse({ data: { laneAddonWebhookReceipts: [] } })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && method === 'POST') {
        installKeyPosts += 1
        return new Promise<Response>((resolve) => { resolveInstallPost = resolve })
      }
      if (url === '/api/v1/lane-addons/webhook-poke' && method === 'POST') {
        return new Promise<Response>((resolve) => { resolvePoke = resolve })
      }
      if (url === '/api/v1/keepers/maker/webhooks') {
        keeperReads += 1
        return jsonResponse({
          keeper: 'maker',
          complete: true,
          connections: [keeperConnection('maker', 'inbound', 'standard_v1')],
        })
      }
      if (url === '/api/v1/keepers/maker/webhook-credentials' && method === 'POST') {
        keeperKeyPosts += 1
        return new Promise<Response>((resolve) => { resolveKeeperPost = resolve })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    // 1. AddonWebhooksPanel: a11y attributes, pagehide wipe, same-tick double submit, pokeBusy lock, and epoch remount
    const readyBinding = sampleBinding({ id: 'incoming', credentialStatus: 'ready' })
    const panel = render(html`
      <${AddonWebhooksPanel}
        fileName="webhook.toml"
        installationId="webhook"
        runId="default"
        inventory=${sampleInventory({ bindings: [readyBinding] })}
        inventoryState="ready"
        inventoryError=${null}
        lockedReason=${null}
        onEditDeclaration=${vi.fn(async () => true)}
        onRefreshInventory=${vi.fn()}
        onCredentialProvisioned=${vi.fn()}
      />
    `)

    // Trigger WebhookReceipts load so we can observe it remount on bumpSessionEpoch()
    await act(async () => {
      fireEvent.click(panel.getByRole('button', { name: '영수증 조회' }))
    })
    await vi.waitFor(() => expect(panel.getByRole('button', { name: '영수증 새로고침' })).toBeTruthy())

    fireEvent.click(panel.getByTestId('webhook-key-btn-incoming'))
    const panelInput = panel.getByLabelText('incoming 서명 키') as HTMLInputElement
    expect(panelInput.getAttribute('autocomplete')).toBe('new-password')
    expect(panelInput.getAttribute('autocapitalize')).toBe('off')

    const panelToggle = panel.getByRole('button', { name: '보기' })
    expect(panelToggle.getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(panelToggle)
    expect(panel.getByRole('button', { name: '숨기기' }).getAttribute('aria-pressed')).toBe('true')
    expect(panelInput.type).toBe('text')

    fireEvent.click(panel.getByTestId('webhook-key-generate-incoming'))
    const panelGenerated = panelInput.value
    expect(panelGenerated.startsWith('whsec_')).toBe(true)

    // pagehide wipes open key input and resets visibility
    act(() => {
      window.dispatchEvent(new Event('pagehide'))
    })
    expect(panelInput.value).toBe('')
    expect(panelInput.type).toBe('password')
    expect(panel.getByRole('button', { name: '보기' }).getAttribute('aria-pressed')).toBe('false')

    // pokeBusy blocks key form submission even if Enter / form submit fires
    fireEvent.click(panel.getByTestId('webhook-key-generate-incoming'))
    fireEvent.click(panel.getByTestId('webhook-poke-btn-incoming'))
    fireEvent.submit(panel.getByTestId('webhook-poke-form-incoming'))
    expect((panel.getByTestId('webhook-key-submit-incoming') as HTMLButtonElement).disabled).toBe(true)
    fireEvent.submit(panel.getByTestId('webhook-key-form-incoming'))
    expect(installKeyPosts).toBe(0)
    await act(async () => {
      resolvePoke(jsonResponse({
        state: 'accepted',
        installation_id: 'webhook',
        binding_id: 'incoming',
        port: 'received',
        event_id: 'evt-1',
        matched_cables: 1,
      }))
    })
    await vi.waitFor(() => expect((panel.getByTestId('webhook-key-submit-incoming') as HTMLButtonElement).disabled).toBe(false))

    // Same-tick double submit sends exactly 1 POST
    const panelForm = panel.getByTestId('webhook-key-form-incoming')
    act(() => {
      panelForm.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
      panelForm.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    })
    expect(installKeyPosts).toBe(1)

    // bumpSessionEpoch() closes open key drawer, wipes plaintext, and remounts WebhookReceipts
    act(() => {
      bumpSessionEpoch()
    })
    await vi.waitFor(() => expect(panel.queryByTestId('webhook-key-form-incoming')).toBeNull())
    expect(panel.container.textContent).not.toContain('whsec_')
    expect(panel.getByRole('button', { name: '영수증 조회' })).toBeTruthy()
    await act(async () => {
      resolveInstallPost(jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'incoming' }))
    })
    panel.unmount()

    // 2. KeeperWebhooksCard: generate button testid parity, a11y, pagehide, same-tick double submit, and epoch reset
    const card = render(html`<${KeeperWebhooksCard} keeperName="maker" canManage=${true} />`)
    const approve = await vi.waitFor(() => card.getByTestId('keeper-webhook-approve-webhook-maker:inbound'))
    fireEvent.click(approve)
    const keeperInput = card.getByLabelText('inbound 서명 키') as HTMLInputElement
    expect(keeperInput.getAttribute('autocomplete')).toBe('new-password')
    expect(keeperInput.getAttribute('autocapitalize')).toBe('off')
    expect(card.getByRole('button', { name: '보기' }).getAttribute('aria-pressed')).toBe('false')

    fireEvent.click(card.getByTestId('keeper-webhook-generate-webhook-maker:inbound'))
    expect(keeperInput.value.startsWith('whsec_')).toBe(true)
    expect(card.getByRole('button', { name: '숨기기' }).getAttribute('aria-pressed')).toBe('true')

    act(() => {
      window.dispatchEvent(new Event('pagehide'))
    })
    expect(keeperInput.value).toBe('')
    expect(keeperInput.type).toBe('password')

    fireEvent.click(card.getByTestId('keeper-webhook-generate-webhook-maker:inbound'))
    const keeperForm = card.getByTestId('keeper-webhook-form-webhook-maker:inbound')
    act(() => {
      keeperForm.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
      keeperForm.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    })
    expect(keeperKeyPosts).toBe(1)

    const readsBeforeBump = keeperReads
    act(() => {
      bumpSessionEpoch()
    })
    await vi.waitFor(() => expect(card.queryByTestId('keeper-webhook-form-webhook-maker:inbound')).toBeNull())
    expect(card.container.textContent).not.toContain('whsec_')
    await vi.waitFor(() => expect(keeperReads).toBeGreaterThan(readsBeforeBump))
    await act(async () => {
      resolveKeeperPost(jsonResponse({ state: 'provisioned', installation_id: 'webhook-maker', binding_id: 'inbound' }))
    })
  })
})
