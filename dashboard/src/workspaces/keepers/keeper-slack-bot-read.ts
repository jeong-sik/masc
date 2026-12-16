/**
 * The Slack connector as a Keeper's own-bot section reads it: the connector
 * switch, every Keeper's own app, and the shared channel and DM rows that can
 * still name a Keeper after it gets its own app.
 *
 * The full connector read is Admin data; the section that draws it is shown to
 * an Admin only. A connector change marks the read stale through
 * `CONNECTOR_TOPICS`, the topics the messenger card's bindings read follows.
 */

import { useEffect } from 'react'
import type { GateConnectorRow, SlackAppRow } from '../../api/schemas/gate-connectors'
import { authSession, canAccessAdmin, sessionEpoch } from '../../core/auth'
import { observedAbsent, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { ok } from '../../lib/result'
import { fetchGateConnectorsApi } from '../settings/connectors-shared'
import { CONNECTOR_TOPICS } from './keeper-channel-bindings'

const KEEPER_SLACK_CONNECTOR_KEY = 'keepers:slack-connector'
const SLACK_CONNECTOR_ID = 'slack'
const SLACK_CONNECTOR_TTL_MS = 60_000
const NOT_ADMIN = 'Slack 전용 봇은 관리자만 볼 수 있습니다.'

export function loadKeeperSlackConnector(reason: FetchReason): Promise<Observed<GateConnectorRow>> {
  if (!canAccessAdmin(authSession.peek())) return Promise.resolve(observedAbsent(NOT_ADMIN))
  return resourceCache.fetch<GateConnectorRow>(
    KEEPER_SLACK_CONNECTOR_KEY,
    async (signal) => {
      const res = await fetchGateConnectorsApi(signal)
      if (!res.ok) return res
      return ok(res.value.find((row) => row.connector_id === SLACK_CONNECTOR_ID) ?? null)
    },
    { ttlMs: SLACK_CONNECTOR_TTL_MS, topics: CONNECTOR_TOPICS, reason },
  )
}

/**
 * The Slack row of the last read, read again when the section opens, when the
 * session changes, and when a connector change marks it stale. A refresh that
 * failed keeps the last value; it is not read again by itself.
 */
export function useKeeperSlackConnector(): Observed<GateConnectorRow> {
  const epoch = sessionEpoch.value
  const read = resourceCache.observeKeepingLastValue<GateConnectorRow>(KEEPER_SLACK_CONNECTOR_KEY).value
  const staleRead = read.kind === 'value' && read.stale && read.refreshError === undefined ? read : null
  useEffect(() => {
    void loadKeeperSlackConnector('mount')
  }, [epoch])
  useEffect(() => {
    if (staleRead === null) return
    void loadKeeperSlackConnector('mount')
  }, [staleRead])
  return read
}

/**
 * A write changed the Slack connector. Every read that follows the connector
 * topics goes stale, and this one is read again now: a read whose last
 * refresh failed is not read again by staleness alone.
 */
export function slackConnectorChanged(): void {
  resourceCache.invalidateTopics(CONNECTOR_TOPICS)
  void loadKeeperSlackConnector('manual')
}

/** This Keeper's own app in the read, or `null` when the connector lists none for it. */
export function keeperSlackApp(row: GateConnectorRow, keeperName: string): SlackAppRow | null {
  return row.gateway?.slackApps?.apps.find(
    (app) => app.kind === 'keeper' && app.keeper_name === keeperName,
  ) ?? null
}
