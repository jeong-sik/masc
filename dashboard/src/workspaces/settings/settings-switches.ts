import type { ConfigFieldSpec } from '../../api/config-schema'

/** The setting that turns each table or key on. While it is off, or 0, the server reads none of what it governs. */
const SWITCH_OF: Readonly<Record<string, string>> = {
  'transport.tls_cert_file': 'transport.https_port',
  'transport.tls_key_file': 'transport.https_port',
  'workspace_cleanup.builds_retention_sec': 'workspace_cleanup.builds',
  'workspace_cleanup.remote_retention_sec': 'workspace_cleanup.remote',
  'workspace_cleanup.remote_timeout_sec': 'workspace_cleanup.remote',
  fusion: 'fusion.enabled',
  otel: 'otel.enabled',
  process_memory_log: 'process_memory_log.enabled',
  typesafeai: 'typesafeai.enabled',
  'typesafeai.board_attention_confidence_floor': 'typesafeai.board_attention',
  wire_capture: 'wire_capture.enabled',
}

/** The switch that governs the field: its own, or the one of the nearest table above it. A switch can have one too. */
export function switchOf(field: Pick<ConfigFieldSpec, 'full_key' | 'table'>): string | null {
  let name = field.full_key
  while (name !== '') {
    const found = SWITCH_OF[name]
    if (found !== undefined) return found === field.full_key ? null : found
    name = name === field.full_key ? field.table : name.slice(0, Math.max(0, name.lastIndexOf('.')))
  }
  return null
}

export const isOff = (value: unknown): boolean => value === false || value === 0
