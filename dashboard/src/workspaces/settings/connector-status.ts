import type { GateConnectorRow, SlackAppRow } from '../../api/schemas/gate-connectors'
import { isChannel, providers } from '../keepers/external-activity'

export function isConnectorDisabled(row: GateConnectorRow): boolean {
  const config = row.gateway?.config_state ?? row.config_state
  return config ? config.state === 'disabled' : !row.enabled
}

export function configInvalidReason(row: GateConnectorRow): string | null {
  const config = row.gateway?.config_state ?? row.config_state
  return config?.state === 'invalid' ? config.reason : null
}

/** The server lists no Slack app while Slack is off or its folder cannot be read. Only a full list says that a
 *  Keeper missing from it has no bot. */
export function everySlackAppListed(row: GateConnectorRow): boolean {
  const apps = row.gateway?.slackApps ?? null
  return apps !== null && apps.folder_error === null && !isConnectorDisabled(row) && configInvalidReason(row) === null
}

export function botTokenPresent(row: GateConnectorRow): boolean {
  if (row.credential_source !== undefined) return row.credential_source !== 'none'
  return Boolean(row.gateway?.bot_token_present ?? row.bot_token_present)
}

interface Status {
  readonly label: string
  readonly tone: 'ok' | 'warn' | null
}

// Slack reaches each Keeper through that Keeper's own app, so its state is
// the apps' state.
export function slackConnectionSummary(row: GateConnectorRow, keeperApps: readonly SlackAppRow[]): Status {
  if (isConnectorDisabled(row)) return { label: '꺼짐', tone: 'warn' }
  if (configInvalidReason(row) !== null) return { label: '설정 오류', tone: 'warn' }
  if (keeperApps.length === 0) return { label: '미설정', tone: null }
  if (keeperApps.some(app => app.phase === 'open' && app.connected)) return { label: '연결됨', tone: 'ok' }
  if (row.status === 'stale') return { label: '응답 지연', tone: 'warn' }
  if (keeperApps.some(app => app.phase === 'open')) return { label: '재연결 중', tone: 'warn' }
  if (keeperApps.some(app => app.phase === 'verifying')) return { label: '확인 중', tone: 'warn' }
  return { label: '끊김', tone: 'warn' }
}

export function simpleConnectionSummary(row: GateConnectorRow): Status {
  if (configInvalidReason(row) !== null) return { label: '설정 오류', tone: 'warn' }
  if (isConnectorDisabled(row)) return { label: '꺼짐', tone: 'warn' }
  switch (row.status) {
    case 'connected': return { label: '연결됨', tone: 'ok' }
    case 'stale': return { label: '응답 지연', tone: 'warn' }
    case 'disconnected': return { label: '끊김', tone: 'warn' }
    case 'unavailable': return { label: '응답 불가 · 확인 필요', tone: 'warn' }
    case 'offline': {
      const bindingsUnreadable = row.bindings?.kind === 'unreadable'
      const hasError = bindingsUnreadable || Boolean(row.error.trim())
      if (row.connector_id === 'telegram') {
        if (!bindingsUnreadable && !botTokenPresent(row)) return { label: '봇 토큰 미설정', tone: 'warn' }
        return { label: hasError ? '설정·저장소 확인 필요' : '오프라인', tone: 'warn' }
      }
      if (row.connector_id === 'imessage') {
        if (row.imessage?.chat_db_readable === false) return { label: '메시지 DB 접근 확인 필요', tone: 'warn' }
        return hasError ? { label: '권한·설정 확인 필요', tone: 'warn' } : { label: 'macOS 전용 · 오프라인', tone: null }
      }
      return hasError ? { label: '확인 필요', tone: 'warn' } : { label: '꺼짐', tone: null }
    }
  }
}

function discordConnection(row: GateConnectorRow): Status {
  if (row.bindings?.kind === 'unreadable') return { label: '연결 목록 확인 필요', tone: 'warn' }
  if (row.status === 'stale') return { label: '응답 지연', tone: 'warn' }
  if (row.status === 'connected') return { label: '연결됨', tone: 'ok' }
  if (row.status === 'unavailable') return { label: '연결 확인 필요', tone: 'warn' }
  if (!botTokenPresent(row)) return { label: '봇 토큰 미설정', tone: null }
  return { label: '끊김', tone: 'warn' }
}

export interface ConnectorTileMeta {
  readonly id: string
  readonly displayName: string
  readonly tone: 'ok' | 'warn' | 'idle'
  readonly label: string
  readonly meta: string
  readonly row: GateConnectorRow | null
}

export function summarizeConnectorTile(
  id: string, row: GateConnectorRow | null, loading: boolean, failed: boolean,
): ConnectorTileMeta {
  const displayName = row?.display_name ?? (isChannel(id) ? providers[id] : id)
  const tile = (status: Status, meta = ''): ConnectorTileMeta =>
    ({ id, displayName, row, tone: status.tone ?? 'idle', label: status.label, meta })
  if (!row) {
    if (loading) return tile({ label: '불러오는 중', tone: null })
    if (failed) return tile({ label: '상태 확인 불가', tone: 'warn' })
    return tile({ label: id === 'imessage' ? 'macOS 전용 · 미등록' : '미등록', tone: null })
  }
  if (configInvalidReason(row) !== null) return tile({ label: '설정 오류', tone: 'warn' })
  if (isConnectorDisabled(row)) return tile({ label: '꺼짐', tone: 'warn' })

  if (id === 'slack') {
    const apps = row.gateway?.slackApps?.apps ?? []
    return tile(slackConnectionSummary(row, apps), apps.length > 0 ? `전용 봇 ${apps.length}개` : '')
  }
  const count = row.bindings?.kind === 'read' ? row.bindings.rows.length : null
  if (id === 'discord') {
    const connection = discordConnection(row)
    const guilds = row.gateway?.directory?.guild_count
    // Whole-server subscriptions do not appear in the channel binding list.
    const targets = row.targets?.length ?? count
    return tile(connection, targets === null || (!targets && connection.tone !== 'ok') ? ''
      : (guilds ? `서버 ${guilds}곳 · ` : '') + `연결 ${targets}개`)
  }
  const connection = simpleConnectionSummary(row)
  return tile(connection, count ? `대화방 ${count}개` : connection.tone === 'ok' ? '지정한 대화방 없음' : '')
}
