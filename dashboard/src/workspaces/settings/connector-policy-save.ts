import { fetchConfigSchemaApi, postConfigPatchApi } from '../../api/config-schema'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { announceRuntimeTomlWritten } from '../../lib/runtime-toml-source-generation'

const TARGET = 'runtime'

/** Writes when a messenger answers into runtime.toml. The choice is this one value, so it is written against the
 *  file as it is now, whatever else changed since the screen was read. */
export async function saveTriggerPolicy(connector: 'slack' | 'discord', policy: string): Promise<void> {
  const epoch = currentSessionEpoch()
  const file = await fetchConfigSchemaApi(TARGET)
  if (!file.ok) throw new Error(file.error.message)
  // The write would reach the workspace opened meanwhile.
  if (!isEpochCurrent(epoch)) throw new Error('저장하는 동안 다른 워크스페이스가 열렸습니다.')
  const saved = await postConfigPatchApi({
    target: TARGET,
    expectedSha256: file.value.file_sha256,
    dryRun: false,
    changes: [{ op: 'set_string', table: connector, key: 'trigger_policy', value: policy }],
  })
  if (!saved.ok) throw new Error(saved.error.message)
  if (isEpochCurrent(epoch)) announceRuntimeTomlWritten()
}
