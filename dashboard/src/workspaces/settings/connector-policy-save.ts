import { saveRuntimeValue } from './runtime-settings'

/** Writes when a messenger answers into runtime.toml. */
export function saveTriggerPolicy(connector: 'slack' | 'discord', policy: string): Promise<void> {
  return saveRuntimeValue({ op: 'set_string', table: connector, key: 'trigger_policy', value: policy })
}
