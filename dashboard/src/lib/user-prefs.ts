/**
 * Client-side User Preferences store (`masc:user-prefs:v1`).
 *
 * Covers Appearance (theme presets, accents, contrast, UI/chat/code scale,
 * density, chat layout/measure, reduce motion) and microphone capture settings.
 *
 * Uses `persistentSignal` with strict schema validation and clamping so
 * corrupt or partial `localStorage` payloads can never crash the dashboard.
 */

import { batch, computed, effect, signal, type ReadonlySignal } from '@preact/signals'
import { DEFAULT_UI_LANG, parseUiLang, setUiLang, type UiLang } from './copy'
import { persistentSignal } from './persisted-ui-signal'

export const USER_PREFS_STORAGE_KEY = 'masc:user-prefs:v1'
export const LEGACY_THEME_STORAGE_KEYS = ['masc-theme', 'masc-theme-v2', 'dashboardTheme'] as const
export const LEGACY_CONTRAST_STORAGE_KEY = 'masc-contrast'

export type ThemePreset = 'system' | 'dark' | 'midnight' | 'ash' | 'light' | 'paper-sepia'
type ConcreteThemePreset = Exclude<ThemePreset, 'system'>
type ThemeId = 'dark' | 'light'
type ContrastId = 'normal' | 'high'
export type AccentId = 'brass' | 'steel' | 'jade' | 'rose' | 'iris'
export type ContrastPref = 'auto' | 'normal' | 'high'
export type DensityPref = 'compact' | 'normal' | 'comfortable'
export type ChatLayoutPref = 'cozy' | 'compact'
export type ChatMeasurePref = 'standard' | 'wide'
export type ReduceMotionPref = 'system' | 'on' | 'off'
export type UiFontPref = 'system' | 'mono' | 'serif'
export type CodeFontPref = 'mono' | 'sans'
export type LanguagePref = UiLang

export interface UserPrefs {
  // Appearance
  readonly theme: ThemePreset
  readonly accent: AccentId
  readonly contrast: ContrastPref
  readonly language: LanguagePref
  readonly uiScale: number
  readonly chatFontSize: number
  readonly codeFontSize: number
  readonly density: DensityPref
  readonly chatLayout: ChatLayoutPref
  readonly chatMeasure: ChatMeasurePref
  readonly reduceMotion: ReduceMotionPref
  readonly uiFont: UiFontPref
  readonly codeFont: CodeFontPref

  // Microphone
  readonly inputDeviceId: string
  readonly noiseSuppression: boolean
  readonly echoCancellation: boolean
  readonly autoGainControl: boolean
}

export const THEME_PRESETS: readonly ThemePreset[] = [
  'system',
  'dark',
  'midnight',
  'ash',
  'light',
  'paper-sepia',
] as const

export const ACCENT_IDS: readonly AccentId[] = [
  'brass',
  'steel',
  'jade',
  'rose',
  'iris',
] as const

export const CONTRAST_PREFS: readonly ContrastPref[] = ['auto', 'normal', 'high'] as const
export const DENSITY_PREFS: readonly DensityPref[] = ['compact', 'normal', 'comfortable'] as const
export const CHAT_LAYOUT_PREFS: readonly ChatLayoutPref[] = ['cozy', 'compact'] as const
export const CHAT_MEASURE_PREFS: readonly ChatMeasurePref[] = ['standard', 'wide'] as const
export const REDUCE_MOTION_PREFS: readonly ReduceMotionPref[] = ['system', 'on', 'off'] as const
export const UI_FONT_PREFS: readonly UiFontPref[] = ['system', 'mono', 'serif'] as const
export const CODE_FONT_PREFS: readonly CodeFontPref[] = ['mono', 'sans'] as const
export const LANGUAGE_PREFS: readonly LanguagePref[] = ['ko', 'en'] as const

export const DENSITY_SCALE_MAP: Readonly<Record<DensityPref, number>> = {
  compact: 0.82,
  normal: 1,
  comfortable: 1.18,
}

export const CHAT_MEASURE_MAP: Readonly<Record<ChatMeasurePref, string>> = {
  standard: '78ch',
  wide: '110ch',
}

export const UI_FONT_MAP: Readonly<Record<UiFontPref, string>> = {
  system: 'var(--font-sans)',
  mono: 'var(--font-mono)',
  serif: 'ui-serif, Georgia, "Malgun Gothic", serif',
}

export const CODE_FONT_MAP: Readonly<Record<CodeFontPref, string>> = {
  mono: 'var(--font-mono)',
  sans: 'var(--font-sans)',
}

export const USER_PREFS_LIMITS = {
  uiScale: { min: 0.85, max: 1.35, step: 0.05 },
  chatFontSize: { min: 12, max: 20, step: 1 },
  codeFontSize: { min: 10, max: 18, step: 1 },
} as const

export const DEFAULT_USER_PREFS: UserPrefs = {
  theme: 'dark',
  accent: 'brass',
  contrast: 'auto',
  language: DEFAULT_UI_LANG,
  uiScale: 1,
  chatFontSize: 14,
  codeFontSize: 12,
  density: 'normal',
  chatLayout: 'cozy',
  chatMeasure: 'standard',
  reduceMotion: 'system',
  uiFont: 'system',
  codeFont: 'mono',

  inputDeviceId: '',
  noiseSuppression: true,
  echoCancellation: true,
  autoGainControl: true,
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function pickEnum<T extends string>(
  raw: unknown,
  allowed: readonly T[],
  fallback: T,
): T {
  return typeof raw === 'string' && (allowed as readonly string[]).includes(raw)
    ? (raw as T)
    : fallback
}

function clampNumber(
  raw: unknown,
  min: number,
  max: number,
  fallback: number,
  decimals: number,
): number {
  const num = typeof raw === 'number' ? raw : Number.NaN
  if (!Number.isFinite(num)) return fallback
  const clamped = Math.min(max, Math.max(min, num))
  const factor = 10 ** decimals
  return Math.round(clamped * factor) / factor
}

function pickBoolean(raw: unknown, fallback: boolean): boolean {
  return typeof raw === 'boolean' ? raw : fallback
}

function pickDeviceId(raw: unknown): string {
  return typeof raw === 'string' ? raw.slice(0, 256) : ''
}

function pickLanguage(raw: unknown, fallback: LanguagePref): LanguagePref {
  if (typeof raw !== 'string') return fallback
  return parseUiLang(raw) ?? fallback
}

export function sanitizeUserPrefs(raw: unknown): UserPrefs {
  if (!isRecord(raw)) return DEFAULT_USER_PREFS

  return {
    theme: pickEnum(raw.theme, THEME_PRESETS, DEFAULT_USER_PREFS.theme),
    accent: pickEnum(raw.accent, ACCENT_IDS, DEFAULT_USER_PREFS.accent),
    contrast: pickEnum(raw.contrast, CONTRAST_PREFS, DEFAULT_USER_PREFS.contrast),
    language: pickLanguage(raw.language, DEFAULT_USER_PREFS.language),
    uiScale: clampNumber(
      raw.uiScale,
      USER_PREFS_LIMITS.uiScale.min,
      USER_PREFS_LIMITS.uiScale.max,
      DEFAULT_USER_PREFS.uiScale,
      2,
    ),
    chatFontSize: clampNumber(
      raw.chatFontSize,
      USER_PREFS_LIMITS.chatFontSize.min,
      USER_PREFS_LIMITS.chatFontSize.max,
      DEFAULT_USER_PREFS.chatFontSize,
      0,
    ),
    codeFontSize: clampNumber(
      raw.codeFontSize,
      USER_PREFS_LIMITS.codeFontSize.min,
      USER_PREFS_LIMITS.codeFontSize.max,
      DEFAULT_USER_PREFS.codeFontSize,
      0,
    ),
    density: pickEnum(raw.density, DENSITY_PREFS, DEFAULT_USER_PREFS.density),
    chatLayout: pickEnum(raw.chatLayout, CHAT_LAYOUT_PREFS, DEFAULT_USER_PREFS.chatLayout),
    chatMeasure: pickEnum(raw.chatMeasure, CHAT_MEASURE_PREFS, DEFAULT_USER_PREFS.chatMeasure),
    reduceMotion: pickEnum(raw.reduceMotion, REDUCE_MOTION_PREFS, DEFAULT_USER_PREFS.reduceMotion),
    uiFont: pickEnum(raw.uiFont, UI_FONT_PREFS, DEFAULT_USER_PREFS.uiFont),
    codeFont: pickEnum(raw.codeFont, CODE_FONT_PREFS, DEFAULT_USER_PREFS.codeFont),

    inputDeviceId: pickDeviceId(raw.inputDeviceId),
    noiseSuppression: pickBoolean(raw.noiseSuppression, DEFAULT_USER_PREFS.noiseSuppression),
    echoCancellation: pickBoolean(raw.echoCancellation, DEFAULT_USER_PREFS.echoCancellation),
    autoGainControl: pickBoolean(raw.autoGainControl, DEFAULT_USER_PREFS.autoGainControl),
  }
}

const storedPrefs = persistentSignal<UserPrefs>({
  key: USER_PREFS_STORAGE_KEY,
  defaultValue: DEFAULT_USER_PREFS,
  deserialize: (raw: string) => sanitizeUserPrefs(JSON.parse(raw)),
})

export const userPrefs: ReadonlySignal<UserPrefs> = storedPrefs

const systemLight = signal(false)

export const concreteTheme = computed<ConcreteThemePreset>(() => {
  const preset = userPrefs.value.theme
  return preset === 'system' ? (systemLight.value ? 'light' : 'dark') : preset
})

export const activeTheme = computed<ThemeId>(() => {
  const preset = concreteTheme.value
  return preset === 'light' || preset === 'paper-sepia' ? 'light' : 'dark'
})

export const activeContrast = computed<ContrastId | null>(() => {
  const contrast = userPrefs.value.contrast
  return contrast === 'auto' ? null : contrast
})

function applyDocumentPrefs(): void {
  if (typeof document === 'undefined') return
  const prefs = userPrefs.value
  const root = document.documentElement
  if (activeTheme.value === 'light') root.dataset.theme = 'light'
  else delete root.dataset.theme

  const contrast = activeContrast.value
  if (contrast === null) delete root.dataset.contrast
  else root.dataset.contrast = contrast

  root.dataset.themePreset = concreteTheme.value
  root.dataset.accent = prefs.accent
  root.dataset.lang = prefs.language
  root.lang = prefs.language
  setUiLang(prefs.language)
  root.dataset.density = prefs.density
  root.dataset.chatLayout = prefs.chatLayout
  root.dataset.chatMeasure = prefs.chatMeasure
  root.dataset.reduceMotion = prefs.reduceMotion
  root.dataset.uiFont = prefs.uiFont
  root.dataset.codeFont = prefs.codeFont

  root.style.setProperty('--ui-scale', String(prefs.uiScale))
  root.style.setProperty('--chat-font-size', `${prefs.chatFontSize}px`)
  root.style.setProperty('--code-font-size', `${prefs.codeFontSize}px`)
  root.style.setProperty('--density-scale', String(DENSITY_SCALE_MAP[prefs.density]))
  root.style.setProperty('--chat-measure', CHAT_MEASURE_MAP[prefs.chatMeasure])
  root.style.setProperty('--ui-font-family', UI_FONT_MAP[prefs.uiFont])
  root.style.setProperty('--code-font-family', CODE_FONT_MAP[prefs.codeFont])
}

export function updateUserPrefs(patch: Partial<UserPrefs>): UserPrefs {
  const next = sanitizeUserPrefs({ ...userPrefs.peek(), ...patch })
  storedPrefs.value = next
  return next
}

export function resetAppearancePrefs(): UserPrefs {
  return updateUserPrefs({
    theme: DEFAULT_USER_PREFS.theme,
    accent: DEFAULT_USER_PREFS.accent,
    contrast: DEFAULT_USER_PREFS.contrast,
    language: DEFAULT_USER_PREFS.language,
    uiScale: DEFAULT_USER_PREFS.uiScale,
    chatFontSize: DEFAULT_USER_PREFS.chatFontSize,
    codeFontSize: DEFAULT_USER_PREFS.codeFontSize,
    density: DEFAULT_USER_PREFS.density,
    chatLayout: DEFAULT_USER_PREFS.chatLayout,
    chatMeasure: DEFAULT_USER_PREFS.chatMeasure,
    reduceMotion: DEFAULT_USER_PREFS.reduceMotion,
    uiFont: DEFAULT_USER_PREFS.uiFont,
    codeFont: DEFAULT_USER_PREFS.codeFont,
  })
}

export function resetMicrophonePrefs(): UserPrefs {
  return updateUserPrefs({
    inputDeviceId: DEFAULT_USER_PREFS.inputDeviceId,
    noiseSuppression: DEFAULT_USER_PREFS.noiseSuppression,
    echoCancellation: DEFAULT_USER_PREFS.echoCancellation,
    autoGainControl: DEFAULT_USER_PREFS.autoGainControl,
      })
}

export function resetUserPrefs(): UserPrefs {
  storedPrefs.value = DEFAULT_USER_PREFS
  return DEFAULT_USER_PREFS
}

export function cycleDensityPref(): DensityPref {
  const cur = userPrefs.peek().density
  const idx = DENSITY_PREFS.indexOf(cur)
  const next = DENSITY_PREFS[(idx + 1) % DENSITY_PREFS.length] ?? 'normal'
  updateUserPrefs({ density: next })
  return next
}

export function stepUiScale(delta: number): number {
  const cur = userPrefs.peek().uiScale
  const updated = updateUserPrefs({ uiScale: cur + delta })
  return updated.uiScale
}

export function readLegacyStoredTheme(): ThemePreset | null {
  try {
    if (typeof localStorage === 'undefined') return null
    for (const key of LEGACY_THEME_STORAGE_KEYS) {
      const raw = localStorage.getItem(key)
      if (raw !== null && (THEME_PRESETS as readonly string[]).includes(raw)) {
        return raw as ThemePreset
      }
    }
    return null
  } catch {
    return null
  }
}

export function readLegacyStoredContrast(): ContrastPref | null {
  try {
    if (typeof localStorage === 'undefined') return null
    const raw = localStorage.getItem(LEGACY_CONTRAST_STORAGE_KEY)
    if (raw !== null && (CONTRAST_PREFS as readonly string[]).includes(raw)) {
      return raw as ContrastPref
    }
    return null
  } catch {
    return null
  }
}

export function initUserPrefs(): () => void {
  if (typeof window === 'undefined') return () => {}
  const params = new URLSearchParams(window.location.search)
  const prefs = userPrefs.peek()
  let hasStoredV1 = false
  try {
    hasStoredV1 = typeof localStorage !== 'undefined' && localStorage.getItem(USER_PREFS_STORAGE_KEY) !== null
  } catch {
    hasStoredV1 = false
  }
  const seededTheme = hasStoredV1 ? prefs.theme : (readLegacyStoredTheme() ?? prefs.theme)
  const seededContrast = hasStoredV1 ? prefs.contrast : (readLegacyStoredContrast() ?? prefs.contrast)
  const theme = pickEnum(params.get('theme'), THEME_PRESETS, seededTheme)
  const contrast = pickEnum(params.get('contrast'), CONTRAST_PREFS, seededContrast)
  const language = pickLanguage(params.get('lang'), prefs.language)
  const scheme = window.matchMedia?.('(prefers-color-scheme: light)')

  batch(() => {
    systemLight.value = scheme?.matches ?? false
    if (theme !== prefs.theme || contrast !== prefs.contrast || language !== prefs.language) {
      updateUserPrefs({ theme, contrast, language })
    }
  })

  const onSchemeChange = (event: MediaQueryListEvent) => {
    systemLight.value = event.matches
  }
  scheme?.addEventListener('change', onSchemeChange)
  const disposeEffect = effect(applyDocumentPrefs)
  return () => {
    disposeEffect()
    scheme?.removeEventListener('change', onSchemeChange)
  }
}
