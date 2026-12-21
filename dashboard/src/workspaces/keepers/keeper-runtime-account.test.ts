// @vitest-environment jsdom

// #41964: a provider id hashes the connection, not the account, so the Keeper
// runtime row names the account by the email the setup inventory read.

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { observedLoading, observedValue, resourceCache } from '../../core/resource-cache'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { resetObserverStateForTests } from '../../core/observer'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { resetShellStateForTests } from '../../shell/shell-state'
import { loadSetupInventory, runtimeAccountEmail, SETUP_INVENTORY_KEY } from '../runtime/setup-inventory-read'
import type { SetupIntegration, SetupInventoryPayload } from '../runtime/types'
import { KeeperHeader } from './keeper-header'
import { KeeperRoster } from './keeper-roster'
import type { KeeperRosterItem } from './types'

const READ_RUNTIME = 'claude_code_ac22e641.claude-opus'
const UNREAD_RUNTIME = 'claude_code_9d3a2e70.claude-opus'
const NO_ROW_RUNTIME = 'claude_code_5b7f0c19.claude-opus'
const EMAIL = 'alice@example.com'

const integration = (id: string, runtimeIds: readonly string[]): SetupIntegration => ({
  id,
  display_name: 'Claude Code',
  protocol: 'claude-code-cli',
  origin: 'runtime_config',
  setup_support: 'existing_binding',
  host_login: 'UNAVAILABLE',
  configured_runtime_ids: runtimeIds,
  api_key_writable: false,
  http_catalog_models_available: false,
})

// The inventory as `Query.setupInventory` sends it.
const GQL_INTEGRATIONS = [
  {
    integrationId: 'claude_code_ac22e641',
    displayName: 'Claude Code',
    protocol: 'claude-code-cli',
    origin: 'RUNTIME_CONFIG',
    setupSupport: 'EXISTING_BINDING',
    enabled: true,
    credentialKind: 'FILE',
    hostLogin: 'UNAVAILABLE',
    configuredRuntimeIds: [READ_RUNTIME, 'claude_code_ac22e641.claude-sonnet'],
    apiKeyWritable: false,
    httpCatalogModelsAvailable: false,
  },
  {
    integrationId: 'claude_code_5b7f0c19',
    displayName: 'Claude Code',
    protocol: 'claude-code-cli',
    origin: 'RUNTIME_CONFIG',
    setupSupport: 'EXISTING_BINDING',
    enabled: true,
    credentialKind: 'FILE',
    hostLogin: 'UNAVAILABLE',
    configuredRuntimeIds: [NO_ROW_RUNTIME],
    apiKeyWritable: false,
    httpCatalogModelsAvailable: false,
  },
  {
    integrationId: 'claude_code_9d3a2e70',
    displayName: 'Claude Code',
    protocol: 'claude-code-cli',
    origin: 'RUNTIME_CONFIG',
    setupSupport: 'EXISTING_BINDING',
    enabled: true,
    credentialKind: 'FILE',
    hostLogin: 'UNAVAILABLE',
    configuredRuntimeIds: [UNREAD_RUNTIME],
    apiKeyWritable: false,
    httpCatalogModelsAvailable: false,
  },
]

const INVENTORY_GQL = {
  defaultRuntimeId: READ_RUNTIME,
  integrations: GQL_INTEGRATIONS,
  accountEmails: [
    { integrationId: 'claude_code_ac22e641', account: { __typename: 'SetupAccountRead', email: EMAIL, plan: ['max'] } },
    { integrationId: 'claude_code_9d3a2e70', account: { __typename: 'SetupAccountNotRead', cause: 'SOURCE_UNAVAILABLE' } },
  ],
}

const INVENTORY: SetupInventoryPayload = {
  integrations: [
    integration('claude_code_ac22e641', [READ_RUNTIME, 'claude_code_ac22e641.claude-sonnet']),
    integration('claude_code_5b7f0c19', [NO_ROW_RUNTIME]),
    integration('claude_code_9d3a2e70', [UNREAD_RUNTIME]),
  ],
  account_emails: [
    { integration_id: 'claude_code_ac22e641', state: 'read', email: EMAIL, plan: ['max'] },
    { integration_id: 'claude_code_9d3a2e70', state: 'not_read', cause: 'source_unavailable' },
  ],
}

function keeper(name: string, runtimeId: string): KeeperRosterItem {
  return {
    name,
    ownership: { kind: 'operator' },
    status: 'running',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'autonomous',
    runtime_id: runtimeId,
    sandbox_profile: 'microvm',
    group: 'code',
    context_ratio: 0.4,
    context_tokens: 80_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 3,
    candle_balance_milli: null,
    portrait_equipment: null,
    chat_control_token: null,
    active_turn: null,
  }
}

function isSetupInventoryQuery(url: string): boolean {
  return url.includes('/graphql?') && new URL(url, 'http://localhost').searchParams.get('operationName') === 'SetupInventoryReadQuery'
}

function stubInventoryFetch(inventoryGql: unknown = INVENTORY_GQL) {
  const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    if (isSetupInventoryQuery(url)) {
      return new Response(JSON.stringify({ data: { setupInventory: inventoryGql } }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    }
    return new Response(JSON.stringify({ default: 'auto', overrides: [], restore_error: null }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    })
  })
  vi.stubGlobal('fetch', fetchMock)
  return fetchMock
}

function rosterRowText(items: readonly KeeperRosterItem[], name: string): string {
  const view = render(
    html`<${KeeperRoster} roster=${observedValue(items)} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`,
  )
  const text = view.container.querySelector(`[data-keeper="${name}"]`)?.textContent ?? ''
  view.unmount()
  return text
}

function headerRuntimeRow(item: KeeperRosterItem): string {
  const view = render(
    html`<${KeeperHeader} keeper=${item} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
  )
  fireEvent.click(view.getByTestId('keeper-meta-menu'))
  const runtimeRow = view.getByTestId('keeper-runtime-route')
  const text = runtimeRow.querySelector('.kp-meta-val')?.textContent ?? ''
  view.unmount()
  return text
}

describe('Keeper runtime account', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('names only the email the inventory read for the runtime\'s own provider', () => {
    const inventory = observedValue(INVENTORY)
    expect(runtimeAccountEmail(inventory, READ_RUNTIME)).toBe(EMAIL)
    expect(runtimeAccountEmail(inventory, 'claude_code_ac22e641.claude-sonnet')).toBe(EMAIL)
    expect(runtimeAccountEmail(inventory, NO_ROW_RUNTIME)).toBeNull()
    expect(runtimeAccountEmail(inventory, UNREAD_RUNTIME)).toBeNull()
    expect(runtimeAccountEmail(inventory, 'claude_code_ac22e641.unknown-model')).toBeNull()
    expect(runtimeAccountEmail(observedLoading<SetupInventoryPayload>(), READ_RUNTIME)).toBeNull()
  })

  it('shows the email on the roster row and the header Runtime row once the inventory is read', async () => {
    const fetchMock = stubInventoryFetch()
    const alpha = keeper('alpha', READ_RUNTIME)
    const beta = keeper('beta', UNREAD_RUNTIME)
    const items = [alpha, beta, keeper('gamma', NO_ROW_RUNTIME)]

    expect(rosterRowText(items, 'alpha')).not.toContain(EMAIL)
    expect(headerRuntimeRow(alpha)).toBe(READ_RUNTIME)

    const read = await loadSetupInventory('mount')
    expect(read.kind).toBe('value')
    expect(fetchMock.mock.calls.filter(([input]) => isSetupInventoryQuery(String(input)))).toHaveLength(1)

    expect(rosterRowText(items, 'alpha')).toContain(`${READ_RUNTIME} · ${EMAIL}`)
    expect(rosterRowText(items, 'beta')).toContain(UNREAD_RUNTIME)
    expect(rosterRowText(items, 'beta')).not.toContain('@')
    expect(rosterRowText(items, 'gamma')).not.toContain('@')
    expect(headerRuntimeRow(alpha)).toBe(`${READ_RUNTIME} · ${EMAIL}`)
    expect(headerRuntimeRow(beta)).toBe(UNREAD_RUNTIME)
  })

  it('reads each cause the schema names as its own cause', async () => {
    const spelled = {
      SOURCE_UNAVAILABLE: 'source_unavailable',
      SOURCE_UNRECOGNIZED: 'source_unrecognized',
      NOT_REPORTED: 'not_reported',
      INVALID_EMAIL: 'invalid_email',
      ENVIRONMENT_CREDENTIAL: 'environment_credential',
    } as const
    const rows = Object.keys(spelled).map((cause) => ({
      integrationId: `claude_${cause}`,
      account: { __typename: 'SetupAccountNotRead', cause },
    }))
    stubInventoryFetch({ ...INVENTORY_GQL, accountEmails: rows })
    const read = await loadSetupInventory('mount')
    expect(read.kind).toBe('value')
    const causes = read.kind === 'value'
      ? (read.data.account_emails ?? []).map((row) => [row.integration_id, row.state === 'not_read' ? row.cause : null])
      : []
    expect(causes).toEqual(Object.entries(spelled).map(([wire, cause]) => [`claude_${wire}`, cause]))
  })

  it('refuses a read row without an email, a state the server does not send and a cause it does not spell', async () => {
    const withRows = (rows: readonly unknown[]) => ({ ...INVENTORY_GQL, accountEmails: rows })
    for (const row of [
      { integrationId: 'claude_code_ac22e641', account: { __typename: 'SetupAccountRead', plan: [] } },
      { integrationId: 'claude_code_ac22e641', account: { __typename: 'SetupAccountRead', email: ' ', plan: [] } },
      { integrationId: 'claude_code_ac22e641', account: { __typename: 'SetupAccountFuture', email: EMAIL } },
      { integrationId: 'claude_code_ac22e641', account: { __typename: 'SetupAccountNotRead', cause: 'source_unavailable' } },
      { integrationId: 'claude_code_ac22e641', account: { __typename: 'SetupAccountNotRead', cause: 'SOURCE_FUTURE' } },
    ]) {
      resourceCache.clearAll()
      resetRelayEnvironmentForTest()
      stubInventoryFetch(withRows([row]))
      const read = await loadSetupInventory('mount')
      expect(read.kind).toBe('failed')
      const text = rosterRowText([keeper('alpha', READ_RUNTIME)], 'alpha')
      expect(text).toContain(READ_RUNTIME)
      expect(text).not.toContain(EMAIL)
    }
  })

  it('hides a read email from a session that lost Admin after the read', async () => {
    stubInventoryFetch()
    const alpha = keeper('alpha', READ_RUNTIME)
    await loadSetupInventory('mount')
    expect(rosterRowText([alpha], 'alpha')).toContain(EMAIL)
    authSession.value = makeSignedInSession({ role: 'worker' })
    // The cached read is still there; only the session decides it is not shown.
    expect(resourceCache.peek(SETUP_INVENTORY_KEY)?.kind).toBe('value')
    expect(rosterRowText([alpha], 'alpha')).not.toContain(EMAIL)
    expect(headerRuntimeRow(alpha)).toBe(READ_RUNTIME)
  })

  it('does not read the inventory for a Worker or Player session', async () => {
    const fetchMock = stubInventoryFetch()
    authSession.value = makeSignedInSession({ accountId: 'user-1', role: 'worker' })
    expect((await loadSetupInventory('mount')).kind).toBe('absent')
    authSession.value = makePlayerSession()
    expect((await loadSetupInventory('mount')).kind).toBe('absent')
    expect(fetchMock).not.toHaveBeenCalled()
  })
})
