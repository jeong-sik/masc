import type { ConfigFieldSpec as ConfigField } from '../../api/config-schema'

/**
 * Where a field sits on a settings page, from the server's `value_state` and
 * `provenance` alone. The page opens `changed` and folds the rest, so a
 * category shows what this workspace changed before what it left alone.
 */
export type FieldGroupId = 'changed' | 'declared' | 'as_default' | 'optional'

export const FIELD_GROUP_ORDER: readonly FieldGroupId[] = ['changed', 'declared', 'as_default', 'optional']

/** Groups rendered directly on a category page. Empty optional slots stay
 *  behind the quiet "+ 선택 항목 추가" disclosure until requested. */
export const PRIMARY_FIELD_GROUP_ORDER: readonly FieldGroupId[] = ['changed', 'declared', 'as_default']

/** True when a search query targets a dotted TOML key path (e.g. `server.port`). */
export function isDotKeyQuery(raw: string): boolean {
  return raw.trim().includes('.')
}

export function fieldGroupOf(field: ConfigField): FieldGroupId {
  // An environment value replaces whatever the file holds, so the field reads
  // as changed even when the file does not write it.
  if (field.provenance === 'env_override') return 'changed'
  switch (field.value_state) {
    case 'written_unlike_shipped': return 'changed'
    case 'written_unshipped': return 'declared'
    case 'inherited':
    case 'written_as_shipped':
      return 'as_default'
    case 'optional_unset': return 'optional'
  }
}

export function changedFieldCount(fields: readonly ConfigField[]): number {
  return fields.filter((field) => fieldGroupOf(field) === 'changed').length
}

export function groupFields(
  fields: readonly ConfigField[],
): ReadonlyMap<FieldGroupId, readonly ConfigField[]> {
  const groups = new Map<FieldGroupId, ConfigField[]>(FIELD_GROUP_ORDER.map((id) => [id, []]))
  for (const field of fields) groups.get(fieldGroupOf(field))?.push(field)
  return groups
}

/** The runtime file compares with this build's defaults. A Keeper or group
 *  file has none, so what it writes is that file's own setting. */
export function fieldGroupTitle(id: FieldGroupId, target: string): string {
  switch (id) {
    case 'changed': return '기본값과 다름'
    case 'declared': return target === 'runtime' ? '이 워크스페이스가 더한 값' : '이 파일에 쓴 값'
    case 'as_default': return '기본값 그대로'
    case 'optional': return '비어 있는 선택 칸'
  }
}

/** A runtime page opens only what differs from the defaults. A Keeper or
 *  group file has no defaults to differ from, so its written values open. */
export function fieldGroupOpensFirst(id: FieldGroupId, target: string): boolean {
  switch (id) {
    case 'changed': return true
    case 'declared': return target !== 'runtime'
    case 'as_default':
    case 'optional':
      return false
  }
}
