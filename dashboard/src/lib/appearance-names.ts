import type { BilingualCopy } from './copy'
import { PICTURE_NAMES, type PictureId } from './picture-names'
import type { DensityPref } from './user-prefs'

export const COLOR_THEMES = ['system', 'dark', 'midnight', 'ash', 'light', 'paper-sepia'] as const
export const PICTURE_THEMES = [
  'glass', 'cult', 'btop', 'machine', 'ink',
  'news', 'metro', 'stitch', 'najeon', 'city', 'samguk',
  'lodge',
] as const satisfies readonly PictureId[]
export const THEME_PRESETS = [...COLOR_THEMES, ...PICTURE_THEMES] as const
export type ColorTheme = typeof COLOR_THEMES[number]
export type PictureTheme = typeof PICTURE_THEMES[number]
export type ThemePreset = typeof THEME_PRESETS[number]

/** The dashboard can list themes without loading artwork or any workspace. */
export const THEMES = {
  system: { name: { ko: '시스템 설정대로', en: 'System' }, scheme: 'system', keywords: ['auto', 'os', '자동'] },
  dark: { name: { ko: '어둡게', en: 'Dark' }, scheme: 'dark', keywords: ['slate', '다크', '기본', 'default'] },
  midnight: { name: { ko: '검정', en: 'Midnight' }, scheme: 'dark', keywords: ['oled', 'black', '미드나잇'] },
  ash: { name: { ko: '회색', en: 'Ash' }, scheme: 'dark', keywords: ['gray', 'grey', '애쉬'] },
  light: { name: { ko: '밝게', en: 'Light' }, scheme: 'light', keywords: ['white', '라이트', '흰색'] },
  'paper-sepia': { name: { ko: '종이색', en: 'Sepia' }, scheme: 'light', keywords: ['paper', 'sepia', '세피아'] },
  glass: { name: PICTURE_NAMES.glass, scheme: 'dark', keywords: ['색유리', '스테인드글라스'] },
  cult: { name: PICTURE_NAMES.cult, scheme: 'dark', keywords: ['제단', 'altar', 'candle'] },
  btop: { name: PICTURE_NAMES.btop, scheme: 'dark', keywords: ['모니터', 'crt'] },
  machine: { name: PICTURE_NAMES.machine, scheme: 'light', keywords: ['랙', 'rack', 'cable'] },
  ink: { name: PICTURE_NAMES.ink, scheme: 'light', keywords: ['수묵화', '한지', 'brush'] },
  news: { name: PICTURE_NAMES.news, scheme: 'light', keywords: ['신문', '활판', 'newspaper', 'print'] },
  metro: { name: PICTURE_NAMES.metro, scheme: 'light', keywords: ['지하철', '환승', 'subway', 'transit'] },
  stitch: { name: PICTURE_NAMES.stitch, scheme: 'dark', keywords: ['비단', '바느질', 'patchwork', 'silk'] },
  najeon: { name: PICTURE_NAMES.najeon, scheme: 'dark', keywords: ['나전칠기', '옻칠', 'nacre', 'inlay'] },
  city: { name: PICTURE_NAMES.city, scheme: 'dark', keywords: ['항구', '야경', 'harbor', 'skyline'] },
  samguk: { name: PICTURE_NAMES.samguk, scheme: 'dark', keywords: ['성문', '지도', '삼국', 'pixel', 'fortress'] },
  lodge: { name: PICTURE_NAMES.lodge, scheme: 'dark', keywords: ['심야', '오컬트', '라디오', '숲', 'occult', 'radio', 'lodge'] },
} as const satisfies Readonly<Record<ThemePreset, {
  readonly name: BilingualCopy
  readonly scheme: 'dark' | 'light' | 'system'
  readonly keywords: readonly string[]
}>>

export function isPictureTheme(theme: ThemePreset): theme is PictureTheme {
  return PICTURE_THEMES.some(id => id === theme)
}

export const DENSITY_NAME: Readonly<Record<DensityPref, string>> = {
  compact: '좁게',
  normal: '보통',
  comfortable: '넓게',
}
