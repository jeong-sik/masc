import type { BilingualCopy } from './copy'
import { PICTURE_IDS, PICTURE_NAMES, type PictureId } from './picture-names'
import type { AccentId, DensityPref } from './user-prefs'

export const COLOR_THEMES = ['system', 'dark', 'midnight', 'ash', 'light', 'paper-sepia'] as const

/** The picker follows the shared picture order but only offers dashboard
 * presets. It doesn't load any workflow or chat modules. */
const pictures = {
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
  quiet: { name: PICTURE_NAMES.quiet, scheme: 'light', keywords: ['안개', '아침', '미니멀', '앰비언트', 'minimal', 'ambient'] },
  dusk: { name: PICTURE_NAMES.dusk, scheme: 'dark', keywords: ['수면', '노을', '미니멀', '앰비언트', 'minimal', 'ambient'] },
  cloud: { name: PICTURE_NAMES.cloud, scheme: 'light', keywords: ['구글', 'google', '머티리얼', 'material', '워크스페이스', 'workspace', '클라우드', '깔끔', 'clean', 'gemini', '화이트'] },
  carbon: { name: PICTURE_NAMES.carbon, scheme: 'dark', keywords: ['구글', 'google', '제미나이', 'gemini', '카본', 'carbon', '다크', '머티리얼', 'material', '깔끔', 'clean'] },
} as const satisfies {
  readonly [Id in PictureId]?: {
    readonly name: typeof PICTURE_NAMES[Id]
    readonly scheme: 'dark' | 'light'
    readonly keywords: readonly string[]
  }
}

export type ColorTheme = typeof COLOR_THEMES[number]
export type PictureTheme = keyof typeof pictures
export type ThemePreset = ColorTheme | PictureTheme

export function isPictureTheme(theme: ColorTheme | PictureId): theme is PictureTheme {
  return Object.hasOwn(pictures, theme)
}

export const PICTURE_THEMES: readonly PictureTheme[] = PICTURE_IDS.filter(isPictureTheme)
export const THEME_PRESETS = [...COLOR_THEMES, ...PICTURE_THEMES] as const

export const THEMES = {
  system: { name: { ko: '시스템 설정대로', en: 'System' }, scheme: 'system', keywords: ['auto', 'os', '자동'] },
  dark: { name: { ko: '어둡게', en: 'Dark' }, scheme: 'dark', keywords: ['slate', '다크', '기본', 'default'] },
  midnight: { name: { ko: '검정', en: 'Midnight' }, scheme: 'dark', keywords: ['oled', 'black', '미드나잇'] },
  ash: { name: { ko: '회색', en: 'Ash' }, scheme: 'dark', keywords: ['gray', 'grey', '애쉬'] },
  light: { name: { ko: '밝게', en: 'Light' }, scheme: 'light', keywords: ['white', '라이트', '흰색'] },
  'paper-sepia': { name: { ko: '종이색', en: 'Sepia' }, scheme: 'light', keywords: ['paper', 'sepia', '세피아'] },
  ...pictures,
} as const satisfies Readonly<Record<ThemePreset, {
  readonly name: BilingualCopy
  readonly scheme: 'dark' | 'light' | 'system'
  readonly keywords: readonly string[]
}>>

export const THEME_LABEL = { ko: '테마', en: 'Theme' } as const

export const ACCENT_NAME: Readonly<Record<AccentId, BilingualCopy>> = {
  brass: { ko: '테마 기본색', en: 'Theme default' },
  steel: { ko: '파랑', en: 'Blue' },
  jade: { ko: '초록', en: 'Green' },
  rose: { ko: '분홍', en: 'Pink' },
  iris: { ko: '보라', en: 'Purple' },
}

export const DENSITY_NAME: Readonly<Record<DensityPref, BilingualCopy>> = {
  compact: { ko: '좁게', en: 'Compact' },
  normal: { ko: '보통', en: 'Normal' },
  comfortable: { ko: '넓게', en: 'Roomy' },
}

export const scalePercent = (scale: number): string => `${Math.round(scale * 100)}%`
