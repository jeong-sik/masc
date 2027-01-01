import type { SettingsItem } from '../../api/settings-transfer'
import type { SecretGroup } from '../../api/settings-secrets'

/** What the settings export and import call each item. */
export const SETTINGS_ITEM_LABEL: Readonly<Record<SettingsItem, string>> = {
  identity_overrides: '서비스 연결 정의',
  groups: '그룹',
  runtime: '모델·계정·배정 (runtime.toml)',
  prompt_overrides: '바꾼 프롬프트',
  skills: '스킬',
  keepers: 'Keeper 선언',
  patches: '패치',
  lane_addons: 'Lane Add-on 선언',
  candle_policy: 'Candle 정책',
  repositories: '저장소 목록',
  presets: '프리셋',
  approval_modes: '승인 모드',
  lane_subscriptions: 'Lane 구독',
  channel_bindings: '채널 연결',
  schedules: '예약',
}

/** Workflow TOML only accepts the named output tables from the runtime file. */
export const WORKFLOW_MODEL_LABEL = 'Add-on 출력별 모델 배정'

export const SECRET_GROUP_LABEL: Readonly<Record<SecretGroup, string>> = {
  keeper_values: 'Keeper 시크릿',
  provider_keys: 'API 키',
  connector_tokens: 'Discord·Telegram·Slack 토큰',
}
