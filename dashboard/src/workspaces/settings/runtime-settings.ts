/** The settings of runtime.toml: one read that every screen shares, and the way one value of it is written alone. */

import { fetchConfigSchemaApi, postConfigPatchApi, type ConfigPatchChange, type ConfigSchemaData } from '../../api/config-schema'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { resourceCache } from '../../core/resource-cache'
import { announceRuntimeTomlWritten } from '../../lib/runtime-toml-source-generation'

export const RUNTIME_TARGET = 'runtime'
export const RUNTIME_SETTINGS_KEY = `settings:schema:${RUNTIME_TARGET}`
export const SETTINGS_READS: readonly ServerRead[] = ['settings']

export function loadRuntimeSettings(reason: 'mount' | 'manual' = 'mount') {
  return resourceCache.fetch<ConfigSchemaData>(
    RUNTIME_SETTINGS_KEY,
    (signal) => fetchConfigSchemaApi(RUNTIME_TARGET, signal),
    { ttlMs: 15_000, topics: noticeNamesFor(SETTINGS_READS), reason },
  )
}

/** Writes one value against the file as it is now, whatever else changed since the screen was read. `refuse` says why
 *  that file must not be written over. */
export async function saveRuntimeValue(
  change: ConfigPatchChange,
  refuse: (file: ConfigSchemaData) => string | null = () => null,
): Promise<void> {
  const epoch = currentSessionEpoch()
  const file = await fetchConfigSchemaApi(RUNTIME_TARGET)
  if (!file.ok) throw new Error(file.error.message)
  // The write would reach the workspace opened meanwhile.
  if (!isEpochCurrent(epoch)) throw new Error('저장하는 동안 다른 워크스페이스가 열렸습니다.')
  const refusal = refuse(file.value)
  if (refusal !== null) throw new Error(refusal)
  const saved = await postConfigPatchApi({
    target: RUNTIME_TARGET,
    expectedSha256: file.value.file_sha256,
    dryRun: false,
    changes: [change],
  })
  if (!saved.ok) throw new Error(saved.error.message)
  if (isEpochCurrent(epoch)) announceRuntimeTomlWritten()
}
