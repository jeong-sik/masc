import type { DensityPref, ThemePreset } from './user-prefs'

/** What the account screen and the command palette call each theme. */
export const THEME_NAME: Readonly<Record<ThemePreset, string>> = {
  system: '시스템 설정대로',
  dark: '어둡게',
  midnight: '검정',
  ash: '회색',
  light: '밝게',
  'paper-sepia': '종이색',
}

export const DENSITY_NAME: Readonly<Record<DensityPref, string>> = {
  compact: '좁게',
  normal: '보통',
  comfortable: '넓게',
}
