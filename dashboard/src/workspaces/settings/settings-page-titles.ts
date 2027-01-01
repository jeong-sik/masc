/**
 * Single-source-of-truth titles for every Settings page id, kept free of
 * `settings-catalog.ts` section tables so `routes/screen-name.ts` and
 * `shell/top-bar.ts` never bundle the full settings catalog into `app-core`.
 */

import { NAV_SUBTAB_COPY, type BilingualCopy } from '../../lib/copy'
import { ROUTE } from '../../routes/paths'
import type { ResolvedRoute } from '../../routes/router'

export const SETTINGS_PAGE_TITLES = {
  connectors: { ko: '메신저 · 웹훅', en: 'Messengers & webhooks' },
  storage: { ko: '공유 폴더', en: 'Shared folders' },
  repositories: { ko: 'Git 저장소', en: 'Git repositories' },
  'web-search': { ko: '웹 검색', en: 'Web search' },
  keepers: { ko: 'Keeper가 일하는 때 · 한 턴', en: 'When Keepers work & turns' },
  access: { ko: '승인 · 시크릿 · 공개 범위', en: 'Approvals, secrets & who sees what' },
  memory: { ko: 'Keeper 기억 · 스킬 · Wiki', en: 'Keeper memory, Skills & Wiki' },
  prompts: { ko: '공유 프롬프트', en: 'Shared prompts' },
  presets: { ko: '저장해 둔 모델과 지시문 (프리셋)', en: 'Saved models & instructions (presets)' },
  system_one: { ko: '판단 맡기기 (System One)', en: 'System One decisions' },
  media: { ko: '파일 · 이미지 · 음성의 한도', en: 'Limits of files, images & voice' },
  sandbox: { ko: '샌드박스', en: 'Sandbox' },
  server: { ko: '서버 · 네트워크', en: 'Server & Network' },
  records: { ko: '기록 남기기 · 지표 보내기', en: 'Keeping records & sending metrics' },
  workflow: { ko: '워크플로 TOML', en: 'Workflow TOML' },
  file: { ko: '설정 파일', en: 'Settings file' },
  answers: NAV_SUBTAB_COPY['model-answers'],
} as const satisfies Record<string, BilingualCopy>

export type SettingsPageId = keyof typeof SETTINGS_PAGE_TITLES

const SETTINGS_PAGE_CUSTOM_PATHS: Readonly<Partial<Record<SettingsPageId, string>>> = {
  answers: ROUTE.modelAnswers,
}

/** What the settings menu calls the page. */
export function settingsPageTitle(id: SettingsPageId): BilingualCopy {
  return SETTINGS_PAGE_TITLES[id]
}

/** The address of the page, with one of its sections open and in sight when it is named. */
export function settingsPagePath(id: SettingsPageId, section?: string): string {
  const path = SETTINGS_PAGE_CUSTOM_PATHS[id]
  const open = section === undefined ? '' : `open=${section}`
  if (path !== undefined) return open ? `${path}?${open}` : path
  return `${ROUTE.settings}?section=${id}${open && `&${open}`}`
}

/** The settings page id opened by a settings route, or undefined on Settings home. */
export function settingsPageIdOf(route: Pick<ResolvedRoute, 'subroute' | 'query'>): SettingsPageId | undefined {
  const named = route.subroute === 'runtime' ? route.query.section : route.subroute
  const id = named === 'toml' ? 'file' : named
  if (id !== undefined && Object.prototype.hasOwnProperty.call(SETTINGS_PAGE_TITLES, id)) {
    return id as SettingsPageId
  }
  return undefined
}

/** The title of the page a settings address opens; undefined on Settings home. */
export function settingsPageTitleOf(route: Pick<ResolvedRoute, 'subroute' | 'query'>): BilingualCopy | undefined {
  const id = settingsPageIdOf(route)
  return id === undefined ? undefined : SETTINGS_PAGE_TITLES[id]
}
