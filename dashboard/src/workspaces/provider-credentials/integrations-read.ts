/**
 * What each provider takes (`Query.personIntegrations`): how a person
 * connects it and which models they may check an account against. Quotas
 * names providers by it; Account → 모델 계정 offers connections from it.
 * Both read the same cache entry.
 */

import { graphql } from 'relay-runtime'
import type {
  IntegrationsReadQuery,
  IntegrationsReadQuery$data,
} from '../../__generated__/IntegrationsReadQuery.graphql'
import { resourceCache, type ApiError, type Observed } from '../../core'
import { fetchRelayQuery } from '../../core/relay-environment'
import { err, ok, type Result } from '../../lib/result'
import type { MultiAccountIntegration, MultiAccountIntegrationsResponse, PersonIntegrationCalls, PersonIntegrationRefusal, PersonModel } from '../runtime/types'

export const INTEGRATIONS_KEY = 'runtime:auth-integrations'

const integrationsReadQuery = graphql`
  query IntegrationsReadQuery {
    personIntegrations {
      integrationId
      displayName
      connect
      models {
        model
        efforts
        thinkingSwitch
      }
      calls {
        __typename
        ... on PersonIntegrationCallsAllowed {
          allowed
        }
        ... on PersonIntegrationCallsRefused {
          refusal
        }
      }
    }
  }
`

type RelayIntegrationRow = IntegrationsReadQuery$data['personIntegrations'][number]
type RelayConnectMethod = RelayIntegrationRow['connect'][number]
type RelayCalls = RelayIntegrationRow['calls']
type RelayRefusal = Extract<RelayCalls, { readonly __typename: 'PersonIntegrationCallsRefused' }>['refusal']

function decodeFailed(message: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'decode_failed',
    message,
    retryable: false,
  }
}

function mapConnectMethod(method: RelayConnectMethod): Result<'login' | 'key', string> {
  switch (method) {
    case 'LOGIN':
      return ok('login')
    case 'KEY':
      return ok('key')
    default: {
      const _: '%future added value' = method
      return err(`personIntegrations: 알 수 없는 PersonConnectMethod (${String(_)})`)
    }
  }
}

function mapRefusal(refusal: RelayRefusal): Result<PersonIntegrationRefusal, string> {
  switch (refusal) {
    case 'NATIVE_UNPUBLISHED':
      return ok('native_unpublished')
    case 'NATIVE_TOOLS_REACH_OTHER_HOMES':
      return ok('native_tools_reach_other_homes')
    case 'NATIVE_TOOLS_REACH_PERSON_HOMES':
      return ok('native_tools_reach_person_homes')
    case 'PERSON_HOMES_UNREAD':
      return ok('person_homes_unread')
    default: {
      const _: '%future added value' = refusal
      return err(`personIntegrations: 알 수 없는 PersonIntegrationRefusal (${String(_)})`)
    }
  }
}

function mapCalls(calls: RelayCalls): Result<PersonIntegrationCalls, string> {
  if (typeof calls !== 'object' || calls === null) {
    return err('personIntegrations: calls 필드가 올바르지 않습니다.')
  }
  switch (calls.__typename) {
    case 'PersonIntegrationCallsAllowed':
      return ok({ calls: 'allowed' })
    case 'PersonIntegrationCallsRefused': {
      const refusal = mapRefusal(calls.refusal)
      if (!refusal.ok) return refusal
      return ok({ calls: 'refused', refusal: refusal.value })
    }
    default: {
      const _: '%other' = calls.__typename
      return err(`personIntegrations: 알 수 없는 PersonIntegrationCalls 분기 (${String(_)})`)
    }
  }
}

export function decodeRelayPersonIntegrations(
  raw: IntegrationsReadQuery$data['personIntegrations'],
): Result<MultiAccountIntegrationsResponse, string> {
  if (!Array.isArray(raw)) {
    return err('personIntegrations: integrations 목록이 배열이 아닙니다.')
  }
  const integrations: MultiAccountIntegration[] = []
  for (let i = 0; i < raw.length; i += 1) {
    const item = raw[i]
    if (typeof item !== 'object' || item === null) {
      return err(`personIntegrations[${i}]: integrations 항목이 객체가 아닙니다.`)
    }
    if (typeof item.integrationId !== 'string' || typeof item.displayName !== 'string') {
      return err(`personIntegrations[${i}]: integrationId 또는 displayName이 문자열이 아닙니다.`)
    }
    if (!Array.isArray(item.connect) || !Array.isArray(item.models)) {
      return err(`personIntegrations[${i}]: connect 또는 models 필드가 배열이 아닙니다.`)
    }
    const connect: string[] = []
    for (const method of item.connect) {
      const mapped = mapConnectMethod(method)
      if (!mapped.ok) return mapped
      connect.push(mapped.value)
    }
    const models: PersonModel[] = []
    for (const offered of item.models) {
      if (typeof offered !== 'object' || offered === null || typeof offered.model !== 'string') {
        return err(`personIntegrations[${i}]: models 항목에 모델 이름이 없습니다.`)
      }
      const { model, efforts, thinkingSwitch } = offered
      if ((efforts !== null && !Array.isArray(efforts)) || typeof thinkingSwitch !== 'boolean') {
        return err(`personIntegrations[${i}]: ${model}의 efforts 또는 thinkingSwitch가 올바르지 않습니다.`)
      }
      models.push({ model, efforts, thinkingSwitch })
    }
    const calls = mapCalls(item.calls)
    if (!calls.ok) return calls
    integrations.push({
      integration_id: item.integrationId,
      display_name: item.displayName,
      connect,
      models,
      ...calls.value,
    })
  }
  return ok({ integrations })
}

export function loadIntegrations(reason: 'mount' | 'sse' | 'manual'): Promise<Observed<MultiAccountIntegrationsResponse>> {
  return resourceCache.fetch<MultiAccountIntegrationsResponse>(
    INTEGRATIONS_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<IntegrationsReadQuery>(integrationsReadQuery, {}, { signal })
      if (!res.ok) return res
      const decoded = decodeRelayPersonIntegrations(res.value.personIntegrations)
      return decoded.ok ? decoded : err(decodeFailed(decoded.error))
    },
    { ttlMs: 30_000, topics: ['provider_accounts', 'config'], reason },
  )
}
