/** Where a chat message came from, and the label that says so. */

import type { ChatSurface, ConnectorLocation } from './types'
import { isRecord } from '../../lib/type-guards'
import { sanitizeConnectorLabel } from './connector-safe-text'

type OptionalLocationField =
  | { readonly ok: true; readonly value: string | null }
  | { readonly ok: false }

export function decodeOptionalLocationName(raw: unknown): OptionalLocationField {
  if (raw === undefined || raw === null) return { ok: true, value: null }
  if (typeof raw !== 'string') return { ok: false }
  return { ok: true, value: sanitizeConnectorLabel(raw) }
}

function decodeConnectorLocationFields(raw: Record<string, unknown>): ConnectorLocation | null {
  const server = decodeOptionalLocationName(raw.server_name)
  if (!server.ok) return null
  const channel = decodeOptionalLocationName(raw.channel_name)
  if (!channel.ok) return null
  return { serverName: server.value, channelName: channel.value }
}

export function decodeChatSurface(raw: unknown): ChatSurface | null {
  if (raw === undefined || raw === null) return null
  if (typeof raw === 'string') {
    const label = sanitizeConnectorLabel(raw)
    switch (label) {
      case 'dashboard': return { kind: 'dashboard' }
      case 'agent': return { kind: 'agent' }
      case 'broadcast': return { kind: 'broadcast' }
      case 'discord': return { kind: 'discord', location: { serverName: null, channelName: null } }
      case 'slack': return { kind: 'slack', location: { serverName: null, channelName: null } }
      case 'telegram': return { kind: 'telegram', location: { serverName: null, channelName: null } }
      case 'webhook': return { kind: 'webhook', source: null }
      default: return null
    }
  }
  if (!isRecord(raw) || typeof raw.kind !== 'string') return null
  switch (raw.kind) {
    case 'dashboard': return { kind: 'dashboard' }
    case 'agent': return { kind: 'agent' }
    case 'broadcast': return { kind: 'broadcast' }
    case 'discord': {
      const location = decodeConnectorLocationFields(raw)
      return location ? { kind: 'discord', location } : null
    }
    case 'slack': {
      const location = decodeConnectorLocationFields(raw)
      return location ? { kind: 'slack', location } : null
    }
    case 'webhook': {
      const source = decodeOptionalLocationName(raw.source)
      return source.ok ? { kind: 'webhook', source: source.value } : null
    }
    case 'gate': {
      if (typeof raw.label !== 'string') return null
      const label = sanitizeConnectorLabel(raw.label)
      if (!label) return null
      const location = decodeConnectorLocationFields(raw)
      if (!location) return null
      if (label === 'telegram') return { kind: 'telegram', location }
      return { kind: 'gate', label, location }
    }
    default:
      return null
  }
}

function formatConnectorParts(
  name: string,
  location: ConnectorLocation,
  hashChannel: boolean,
): string {
  const parts: string[] = [name]
  const server = location.serverName ? sanitizeConnectorLabel(location.serverName) : null
  const channel = location.channelName ? sanitizeConnectorLabel(location.channelName) : null
  if (server) parts.push(server)
  if (channel) parts.push(hashChannel ? `#${channel}` : channel)
  return parts.join(' · ')
}

export function formatChatSurfaceLabel(surface: ChatSurface): string | null {
  switch (surface.kind) {
    case 'dashboard':
      return null
    case 'agent':
      return 'agent'
    case 'broadcast':
      return 'broadcast'
    case 'discord':
      return formatConnectorParts('Discord', surface.location, true)
    case 'slack':
      return formatConnectorParts('Slack', surface.location, true)
    case 'telegram':
      return formatConnectorParts('Telegram', surface.location, false)
    case 'webhook': {
      const source = surface.source ? sanitizeConnectorLabel(surface.source) : null
      return source ? `webhook:${source}` : 'webhook'
    }
    case 'gate': {
      const label = sanitizeConnectorLabel(surface.label)
      if (!label) return null
      return formatConnectorParts(label, surface.location, true)
    }
  }
}
