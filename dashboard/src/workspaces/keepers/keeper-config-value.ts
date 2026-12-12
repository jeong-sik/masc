import { serializeConfigValue, type ConfigFieldSpec } from '../../api/config-schema'

// An absent draft means untouched. A null draft removes the declaration.
// An empty string can still be a value, in particular an explicit [].
export type KeeperFieldValue = string | null

export function usesAllowList(field: ConfigFieldSpec): boolean {
  return field.kind.type === 'string_list'
    && (field.full_key === 'keeper.skills.names' || field.full_key === 'keeper.tools.attached_allow')
}

export function storedKeeperValue(field: ConfigFieldSpec): KeeperFieldValue {
  // The schema projects docker, none and [] for omitted keys. Boot requires
  // an explicit profile, network defaults follow that profile and an omitted
  // allow list means the full catalog. Compare drafts against the declaration.
  if (field.provenance === 'default'
    && (field.full_key === 'keeper.sandbox_profile'
      || field.full_key === 'keeper.network_mode'
      || usesAllowList(field))) return null
  return field.current_value === null ? null : serializeConfigValue(field.current_value)
}

export function optionalKeeperScalar(field: ConfigFieldSpec): boolean {
  switch (field.full_key) {
    case 'keeper.group':
    case 'keeper.max_context_override':
    case 'keeper.sandbox_image':
    case 'keeper.microvm_backend':
    case 'keeper.network_mode':
    case 'keeper.remote_endpoint':
    case 'keeper.tools.native':
      return true
    default: return false
  }
}
