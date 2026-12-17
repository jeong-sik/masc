/** One-line [station] values the Radio operator reads and saves. The kind comes from the value in station.toml. */
import { Schema } from '../../lib/wire-schema'

const key = Schema.NonEmptyString
const revision = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const setting = Schema.Union(
  Schema.Struct({ key, kind: Schema.Literal('boolean'), value: Schema.Boolean }),
  Schema.Struct({ key, kind: Schema.Literal('integer'), value: Schema.Int }),
  Schema.Struct({ key, kind: Schema.Literal('number'), value: Schema.Finite }),
  Schema.Struct({ key, kind: Schema.Literal('text'), value: Schema.String }),
)
const status = Schema.Struct({ revision, settings: Schema.Array(setting) })

export type StationSetting = Schema.Schema.Type<typeof setting>
export type StationSettings = Schema.Schema.Type<typeof status>
export type SettingValue = boolean | number | string
/** Switches hold booleans; number and text fields hold what the operator typed. */
export type SettingsDraft = Readonly<Record<string, boolean | string>>
export type SettingsPlan =
  | { readonly kind: 'valid'; readonly values: Readonly<Record<string, SettingValue>> }
  | { readonly kind: 'invalid'; readonly keys: readonly string[] }

const INTEGER = /^-?\d+$/

export function parseStationSettings(value: unknown): StationSettings {
  const parsed = Schema.decodeUnknownResult(status, { onExcessProperty: 'error' })(value)
  if (!parsed.ok) throw new Error('방송국 설정 형식을 확인할 수 없습니다. 애드온 버전을 확인해 주세요.')
  if (new Set(parsed.value.settings.map(item => item.key)).size !== parsed.value.settings.length) {
    throw new Error('같은 설정이 두 번 왔습니다. 설정을 다시 읽어 주세요.')
  }
  return parsed.value
}

export function draftOf(settings: StationSettings): SettingsDraft {
  return Object.fromEntries(settings.settings.map(item =>
    [item.key, item.kind === 'boolean' || item.kind === 'text' ? item.value : String(item.value)]))
}

function read(item: StationSetting, entry: boolean | string | undefined): SettingValue | null {
  switch (item.kind) {
    case 'boolean': return typeof entry === 'boolean' ? entry : null
    case 'text': return typeof entry === 'string' ? entry : null
    case 'integer': {
      const text = typeof entry === 'string' ? entry.trim() : ''
      const number = Number(text)
      return INTEGER.test(text) && Number.isSafeInteger(number) ? number : null
    }
    case 'number': {
      const text = typeof entry === 'string' ? entry.trim() : ''
      const number = Number(text)
      return text && Number.isFinite(number) ? number : null
    }
  }
}

/** Only values that differ from the last read go to the station. */
export function planOf(settings: StationSettings, draft: SettingsDraft): SettingsPlan {
  const values: Record<string, SettingValue> = {}
  const invalid: string[] = []
  for (const item of settings.settings) {
    const value = read(item, draft[item.key])
    if (value === null) invalid.push(item.key)
    else if (value !== item.value) values[item.key] = value
  }
  return invalid.length ? { kind: 'invalid', keys: invalid } : { kind: 'valid', values }
}
