/** One-line [station] values the Radio operator reads and saves. The kind comes from the value in station.toml. */
import { Schema } from '../../lib/wire-schema'

const key = Schema.NonEmptyString
const revision = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const setting = Schema.Union(
  Schema.Struct({ key, kind: Schema.Literal('boolean'), value: Schema.Boolean }),
  Schema.Struct({ key, kind: Schema.Literal('integer'), value: Schema.Int }),
  Schema.Struct({ key, kind: Schema.Literal('text'), value: Schema.String }),
)
const status = Schema.Struct({ revision, settings: Schema.Array(setting) })

export type StationSetting = Schema.Schema.Type<typeof setting>
export type StationSettings = Schema.Schema.Type<typeof status>
/** One changed value, sent under the field named after its kind. */
export type SettingChange =
  | { readonly key: string; readonly boolean: boolean }
  | { readonly key: string; readonly integer: number }
  | { readonly key: string; readonly text: string }
/** Switches hold booleans; integer and text fields hold what the operator typed. */
export type SettingsDraft = Readonly<Record<string, boolean | string>>
export type SettingsPlan =
  | { readonly kind: 'valid'; readonly changes: readonly SettingChange[] }
  | { readonly kind: 'invalid'; readonly keys: readonly string[]; readonly outOfRange: readonly string[] }

const INTEGER = /^-?\d+$/

export function parseStationSettings(value: unknown): StationSettings {
  const parsed = Schema.decodeUnknownResult(status, { onExcessProperty: 'error' })(value)
  if (!parsed.ok) throw new Error('방송국 설정 형식을 확인할 수 없습니다. Add-on 버전을 확인해 주세요.')
  const { settings } = parsed.value
  if (new Set(settings.map(item => item.key)).size !== settings.length
      || settings.some(item => item.kind === 'integer' && !Number.isSafeInteger(item.value))) {
    throw new Error('방송국 설정 값을 확인할 수 없습니다. 설정을 다시 읽어 주세요.')
  }
  return parsed.value
}

export function draftOf(settings: StationSettings): SettingsDraft {
  return Object.fromEntries(settings.settings.map(item =>
    [item.key, item.kind === 'integer' ? String(item.value) : item.value]))
}

function changeOf(item: StationSetting, entry: boolean | string | undefined): SettingChange | 'same' | 'invalid' | 'outOfRange' {
  switch (item.kind) {
    case 'boolean':
      if (typeof entry !== 'boolean') return 'invalid'
      return entry === item.value ? 'same' : { key: item.key, boolean: entry }
    case 'text':
      if (typeof entry !== 'string') return 'invalid'
      return entry === item.value ? 'same' : { key: item.key, text: entry }
    case 'integer': {
      const text = typeof entry === 'string' ? entry.trim() : ''
      const number = Number(text)
      if (!INTEGER.test(text)) return 'invalid'
      if (!Number.isSafeInteger(number)) return 'outOfRange'
      return number === item.value ? 'same' : { key: item.key, integer: number }
    }
  }
}

/** Only values that differ from the last read go to the station. */
export function planOf(settings: StationSettings, draft: SettingsDraft): SettingsPlan {
  const changes: SettingChange[] = []
  const invalid: string[] = []
  const outOfRange: string[] = []
  for (const item of settings.settings) {
    const change = changeOf(item, draft[item.key])
    if (change === 'outOfRange') outOfRange.push(item.key)
    else if (change === 'invalid') invalid.push(item.key)
    else if (change !== 'same') changes.push(change)
  }
  return invalid.length || outOfRange.length
    ? { kind: 'invalid', keys: invalid, outOfRange }
    : { kind: 'valid', changes }
}
