import type { ConfigFieldSpec } from '../../api/config-schema'

/** The value the server uses differs from what this build ships. An environment value replaces whatever the
 *  file holds, so its field counts even when the file does not write it. */
export function isChanged(field: ConfigFieldSpec): boolean {
  return field.provenance === 'env_override' || field.value_state === 'written_unlike_shipped'
}

/** The file writes a value of this workspace's own, which a reset would take out. */
export function isOwnValue(field: ConfigFieldSpec): boolean {
  switch (field.value_state) {
    case 'written_unlike_shipped':
    case 'written_unshipped':
      return true
    case 'written_as_shipped':
    case 'inherited':
    case 'optional_unset':
      return false
  }
}

/** True when a search query names a dotted TOML key (`server.port`). */
export function isDotKeyQuery(raw: string): boolean {
  return raw.trim().includes('.')
}
