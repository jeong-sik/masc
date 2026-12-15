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

export function botTokenPresent(row: GateConnectorRow): boolean {
  if (row.credential_source !== undefined) return row.credential_source !== 'none'
  return Boolean(row.gateway?.bot_token_present ?? row.bot_token_present)
}

interface Status {
  readonly label: string
  readonly tone: 'ok' | 'warn' | null
}

export function slackConnectionSummary(row: GateConnectorRow, keeperApps: readonly SlackAppRow[]): Status {
  if (isConnectorDisabled(row)) return { label: '꺼짐 (설정에서 비활성화됨)', tone: 'warn' }
  if (configInvalidReason(row) !== null) return { label: '설정 오류', tone: 'warn' }
  const connectedDedicated = keeperApps.some(app => app.phase === 'open' && app.connected)
  const bindingsUnreadable = row.bindings.kind === 'unreadable' || row.directMessages?.rows.kind === 'unreadable'
  // The aggregate status includes dedicated connections. It cannot tell us
  // whether the shared app has a running socket.
  if (connectedDedicated || (row.status === 'connected' && !bindingsUnreadable)) {
    return { label: '연결됨', tone: 'ok' }
  }
  if (row.status === 'stale') return { label: '응답 지연', tone: 'warn' }
  if (bindingsUnreadable) return { label: '확인 필요', tone: 'warn' }
  if (row.connected || row.gateway?.gateway_state === 'connected') return { label: '연결 확인 필요', tone: 'warn' }
  if (!row.gateway?.bot_token_present && !row.gateway?.app_token_present && keeperApps.length === 0) {
    return { label: '미설정', tone: null }
  }
  return { label: '끊김', tone: 'warn' }
}

export function simpleConnectionSummary(row: GateConnectorRow): Status {
  if (configInvalidReason(row) !== null) return { label: '설정 오류', tone: 'warn' }
  if (isConnectorDisabled(row)) return { label: '꺼짐 (설정에서 비활성화됨)', tone: 'warn' }
  switch (row.status) {
    case 'connected': return { label: '연결됨', tone: 'ok' }
    case 'stale': return { label: '응답 지연', tone: 'warn' }
    case 'disconnected': return { label: '끊김', tone: 'warn' }
    case 'offline': {
      if (row.connected) return { label: '응답 불가 · 확인 필요', tone: 'warn' }
      const hasError = !row.binding_store_read_ok || Boolean(row.error.trim())
      if (row.connector_id === 'telegram') {
        if (row.binding_store_read_ok && !botTokenPresent(row)) return { label: '봇 토큰 미설정', tone: 'warn' }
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
  if (row.bindings.kind === 'unreadable') return { label: '연결 목록 확인 필요', tone: 'warn' }
  if (row.status === 'stale') return { label: '응답 지연', tone: 'warn' }
  if (row.status === 'connected') return { label: '연결됨', tone: 'ok' }
  if (row.connected) return { label: '연결 확인 필요', tone: 'warn' }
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
  if (isConnectorDisabled(row)) return tile({ label: '설정에서 꺼짐', tone: 'warn' })

  const count = row.bindings.kind === 'read' ? row.bindings.rows.length : null
  if (id === 'slack') {
    const apps = row.gateway?.slackApps?.apps.filter(app => app.kind === 'keeper') ?? []
    const connection = slackConnectionSummary(row, apps)
    if (count === null || row.directMessages?.rows.kind === 'unreadable') {
      return tile(connection, connection.tone === 'ok' ? '공용 연결 목록 확인 필요' : '연결 목록 확인 필요')
    }
    const shared = count + (row.directMessages?.rows.rows.length ?? 0)
    const routes = [apps.length ? `전용 봇 ${apps.length}` : '', shared ? `공용 연결 ${shared}` : ''].filter(Boolean)
    return tile(connection, routes.length ? routes.join(' · ') + '개' : connection.tone === 'ok' ? '지정한 대화방 없음' : '')
  }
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
