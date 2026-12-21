/**
 * The setup inventory read (`Query.setupInventory` via Relay GraphQL) that the Quotas tab
 * and the Keepers workspace share through one cache key: whichever surface
 * opens second reuses the first one's read.
 *
 * A provider id hashes the connection, not the account, so a runtime id does
 * not say which login it runs on. The inventory lists each provider's runtime
 * ids (`integrations[].configured_runtime_ids`) and the email its login file
 * reports (`account_emails`), so one read names the account of a runtime.
 */

import { graphql } from 'relay-runtime'
import type {
  SetupInventoryReadQuery,
  SetupInventoryReadQuery$data,
} from '../../__generated__/SetupInventoryReadQuery.graphql'
import { authSession, canAccessAdmin, type AuthSession } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import {
  observedAbsent,
  resourceCache,
  type FetchReason,
  type Observed,
} from '../../core/resource-cache'
import { err, ok, type Result } from '../../lib/result'
import type {
  AccountUnreadCause,
  SetupAccountEmail,
  SetupIntegration,
  SetupIntegrationOrigin,
  SetupInventoryPayload,
} from './types'

export const SETUP_INVENTORY_KEY = 'runtime:setup-inventory'

const NEEDS_ADMIN = 'setup_inventory_needs_admin'

const setupInventoryReadQuery = graphql`
  query SetupInventoryReadQuery {
    setupInventory {
      defaultRuntimeId
      integrations {
        integrationId: id
        displayName
        protocol
        origin
        setupSupport
        enabled
        credentialKind
        hostLogin
        configuredRuntimeIds
        apiKeyWritable
        httpCatalogModelsAvailable
      }
      accountEmails {
        integrationId
        account {
          __typename
          ... on SetupAccountRead {
            email
            plan
          }
          ... on SetupAccountNotRead {
            cause
          }
        }
      }
    }
  }
`

function setupInventoryDecodeError(detail: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'invalid_setup_inventory',
    message: `Query.setupInventory: ${detail}`,
    retryable: false,
  }
}

function mapSetupOrigin(
  raw: SetupInventoryReadQuery$data['setupInventory']['integrations'][number]['origin'],
): SetupIntegrationOrigin | null {
  switch (raw) {
    case 'RUNTIME_CONFIG':
      return 'runtime_config'
    case 'AGENT_CORE_CATALOG':
      return 'agent_core_catalog'
    case 'MASC_INTEGRATION':
      return 'masc_integration'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapSetupSupport(
  raw: SetupInventoryReadQuery$data['setupInventory']['integrations'][number]['setupSupport'],
): string | null {
  switch (raw) {
    case 'EXISTING_BINDING':
      return 'existing_binding'
    case 'NEW_CONNECTION':
      return 'new_connection'
    case 'UNSUPPORTED':
      return 'unsupported'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapSetupCredentialKind(
  raw: SetupInventoryReadQuery$data['setupInventory']['integrations'][number]['credentialKind'],
): string | null | undefined {
  if (raw === null || raw === undefined) return null
  switch (raw) {
    case 'ENV':
      return 'env'
    case 'FILE':
      return 'file'
    case 'INLINE':
      return 'inline'
    case 'NONE':
      return 'none'
    default: {
      const _: '%future added value' = raw
      void _
      return undefined
    }
  }
}

function mapAccountUnreadCause(
  raw: Extract<
    SetupInventoryReadQuery$data['setupInventory']['accountEmails'][number]['account'],
    { readonly __typename: 'SetupAccountNotRead' }
  >['cause'],
): AccountUnreadCause | null {
  switch (raw) {
    case 'SOURCE_UNAVAILABLE':
      return 'source_unavailable'
    case 'SOURCE_UNRECOGNIZED':
      return 'source_unrecognized'
    case 'NOT_REPORTED':
      return 'not_reported'
    case 'INVALID_EMAIL':
      return 'invalid_email'
    case 'ENVIRONMENT_CREDENTIAL':
      return 'environment_credential'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapSetupInventoryData(
  data: SetupInventoryReadQuery$data['setupInventory'] | null | undefined,
): Result<SetupInventoryPayload, ApiError> {
  if (!data || !Array.isArray(data.integrations) || !Array.isArray(data.accountEmails)) {
    return err(setupInventoryDecodeError('integrations 또는 accountEmails 배열이 누락되었습니다.'))
  }
  const integrations: SetupIntegration[] = []
  for (let idx = 0; idx < data.integrations.length; idx += 1) {
    const row = data.integrations[idx]
    if (!row || typeof row.integrationId !== 'string' || row.integrationId.trim() === '' || typeof row.displayName !== 'string') {
      return err(setupInventoryDecodeError(`integrations[${idx}] 항목에 id 또는 displayName 이 없습니다.`))
    }
    const origin = mapSetupOrigin(row.origin)
    if (origin === null) {
      return err(setupInventoryDecodeError(`알 수 없는 origin: ${String(row.origin)}`))
    }
    const setup_support = mapSetupSupport(row.setupSupport)
    if (setup_support === null) {
      return err(setupInventoryDecodeError(`알 수 없는 setupSupport: ${String(row.setupSupport)}`))
    }
    const credential_kind = mapSetupCredentialKind(row.credentialKind)
    if (credential_kind === undefined) {
      return err(setupInventoryDecodeError(`알 수 없는 credentialKind: ${String(row.credentialKind)}`))
    }
    if (!Array.isArray(row.configuredRuntimeIds)) {
      return err(setupInventoryDecodeError(`configuredRuntimeIds 가 배열이 아닙니다 (${row.integrationId}).`))
    }
    if (typeof row.hostLogin !== 'string') {
      return err(setupInventoryDecodeError(`hostLogin 이 누락되었습니다 (${row.integrationId}).`))
    }
    if (typeof row.apiKeyWritable !== 'boolean') {
      return err(setupInventoryDecodeError(`apiKeyWritable 이 참·거짓이 아닙니다 (${row.integrationId}).`))
    }
    if (typeof row.httpCatalogModelsAvailable !== 'boolean') {
      return err(setupInventoryDecodeError(`httpCatalogModelsAvailable 이 참·거짓이 아닙니다 (${row.integrationId}).`))
    }
    integrations.push({
      id: row.integrationId,
      display_name: row.displayName,
      protocol: row.protocol ?? null,
      origin,
      setup_support,
      ...(row.enabled !== null && row.enabled !== undefined ? { enabled: row.enabled } : {}),
      credential_kind,
      host_login: row.hostLogin,
      configured_runtime_ids: [...row.configuredRuntimeIds],
      api_key_writable: row.apiKeyWritable,
      http_catalog_models_available: row.httpCatalogModelsAvailable,
    })
  }

  const account_emails: SetupAccountEmail[] = []
  for (const row of data.accountEmails) {
    if (!row || typeof row.integrationId !== 'string' || row.integrationId === '' || !row.account) {
      return err(setupInventoryDecodeError('accountEmails 항목이 올바르지 않습니다.'))
    }
    const account = row.account
    switch (account.__typename) {
      case 'SetupAccountRead': {
        if (typeof account.email !== 'string' || account.email.trim() === '') {
          return err(setupInventoryDecodeError(`account_emails "email" 이 비었습니다 (${row.integrationId}).`))
        }
        if (!Array.isArray(account.plan)) {
          return err(setupInventoryDecodeError(`account_emails "plan" 이 배열이 아닙니다 (${row.integrationId}).`))
        }
        account_emails.push({
          integration_id: row.integrationId,
          state: 'read',
          email: account.email,
          plan: [...account.plan],
        })
        break
      }
      case 'SetupAccountNotRead': {
        const cause = mapAccountUnreadCause(account.cause)
        if (cause === null) {
          return err(setupInventoryDecodeError(`account_emails "cause" 를 모릅니다 (${row.integrationId}: ${String(account.cause)}).`))
        }
        account_emails.push({
          integration_id: row.integrationId,
          state: 'not_read',
          cause,
        })
        break
      }
      default: {
        const _: '%other' = account.__typename
        return err(setupInventoryDecodeError(`알 수 없는 SetupAccountState 분기: ${String(_)}`))
      }
    }
  }

  return ok({
    default_runtime_id: data.defaultRuntimeId ?? null,
    integrations,
    account_emails,
  })
}

// The host setup inventory route requires Admin.
function canReadSetupInventory(session: AuthSession): boolean {
  return canAccessAdmin(session)
}

export function loadSetupInventory(reason: FetchReason): Promise<Observed<SetupInventoryPayload>> {
  if (!canReadSetupInventory(authSession.peek())) {
    return Promise.resolve(observedAbsent(NEEDS_ADMIN))
  }
  return resourceCache.fetch<SetupInventoryPayload>(
    SETUP_INVENTORY_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<SetupInventoryReadQuery>(setupInventoryReadQuery, {}, { signal })
      if (!res.ok) return res
      return mapSetupInventoryData(res.value.setupInventory)
    },
    { ttlMs: 20_000, topics: ['setup_inventory', 'config'], reason },
  )
}

/** An email is personal data: a session that lost Admin after the read sees none. */
export function readSetupInventory(): Observed<SetupInventoryPayload> {
  if (!canReadSetupInventory(authSession.value)) return observedAbsent(NEEDS_ADMIN)
  return resourceCache.observe<SetupInventoryPayload>(SETUP_INVENTORY_KEY).value
}

/**
 * The email of the login a runtime's provider runs on. `null` while the
 * inventory is not read, for a runtime no provider lists, and for a login the
 * server could not read: never another provider's email.
 */
export function runtimeAccountEmail(
  inventory: Observed<SetupInventoryPayload>,
  runtimeId: string,
): string | null {
  if (inventory.kind !== 'value') return null
  const provider = inventory.data.integrations.find((integration) =>
    (integration.configured_runtime_ids ?? []).includes(runtimeId))
  if (provider === undefined) return null
  const account = (inventory.data.account_emails ?? []).find((row) => row.integration_id === provider.id)
  if (account === undefined) return null
  switch (account.state) {
    case 'read':
      return account.email
    case 'not_read':
      return null
  }
}

/** `runtimeId · email` when the email is known, the runtime id alone otherwise. */
export function runtimeWithAccount(inventory: Observed<SetupInventoryPayload>, runtimeId: string): string {
  const email = runtimeAccountEmail(inventory, runtimeId)
  return email === null ? runtimeId : `${runtimeId} · ${email}`
}
