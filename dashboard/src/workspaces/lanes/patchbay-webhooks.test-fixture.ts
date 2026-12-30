// What the webhook tests of the Patchbay share: one module with a cable in and one out, and the rack that shows it.
import { cleanup } from '@testing-library/react'
import { afterEach, beforeEach, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ok } from '../../lib/result'
import { keepTriggerTicket, triggerTicketKey } from './patchbay-wizard-write-ticket'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

/** Each test starts with an admin signed in and leaves the real clock and fetch behind. */
export function setUpWebhooks(): void {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-test' })
  })

  afterEach(() => {
    cleanup()
    keepTriggerTicket(triggerTicketKey(), null)
    vi.useRealTimers()
    vi.restoreAllMocks()
    globalThis.fetch = originalFetch
    resetAuthStateForTests()
  })
}

export function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

/** Echo the text and port actually edited by this wizard, like the declaration service. */
export function triggerEditor() {
  const ports: { id: string; direction: string; port: string }[] = []
  const bindings: Record<string, unknown>[] = []
  return {
    ports,
    inventory(installation: string, run: string, revision: string, status = 'missing', complete = true) {
      return jsonResponse({ complete, declarations: [{
        installation_id: installation, run_id: run, package_id: 'webhook', file_name: installation + '.toml',
        source_path: '/cfg/lane-addons/' + installation + '.toml', source_revision: revision, enabled: true,
        operator_authority: true, forbids_binding_sources: true, forbids_binding_records: true,
        available_outputs: [], available_actions: [],
        bindings: bindings.map(binding => ({ ...binding, credential_status: status, can_provision: true })),
      }] })
    },
    edit(init?: RequestInit) {
      const { source_text, change } = JSON.parse(String(init?.body))
      if (change.kind === 'add_webhook') {
        const { direction, output_id, action_id } = change.fields
        ports.push({ id: change.webhook_id, direction, port: output_id ?? action_id })
        bindings.push({
          destination: null, endpoint_path: null, timestamp_tolerance_seconds: null, event_key: [], deliver_when: {},
          patchbay_jack: 'jack', ...change.fields, id: change.webhook_id, port: output_id ?? action_id,
        })
      }
      return jsonResponse({ source_text: source_text + '\n[[webhooks]]\n' })
    },
  }
}

export const multiPortWebhookDecl: WebhookDeclarationInventory = {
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

export const snapshotWithWebhook: PatchbaySnapshot = {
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
export function savedUdpInventory(revision: string, port = 'udp') {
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

export function makeStubTransport(): PatchbayTransport {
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

const originalFetch = globalThis.fetch
