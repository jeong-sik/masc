/**
 * Client-side User Preferences store (`masc:user-prefs:v1`).
 *
 * Covers Appearance (theme presets, accents, contrast, UI/chat/code scale,
 * density, chat layout/measure, reduce motion) and microphone capture settings.
 *
 * The preference record contains a theme key. The browser stores imported
 * files separately so another tab can change preferences without losing them.
 */

import { batch, computed, effect, signal, type ReadonlySignal } from '@preact/signals-react'
import { isPictureTheme, THEMES, type ThemePreset } from './appearance-names'
import { DEFAULT_UI_LANG, parseUiLang, setUiLang, type UiLang } from './copy'
import { FLOW_VIEW_IDS } from './flow-view-ids'
import { ensureLookThemeLoaded, isLookThemeLoaded } from './look-theme-loader'
import type { PictureId } from './picture-names'
import { applyLocalPalette, paletteKey, parseChoice, selectedChoice, type ThemeChoice } from './local-palettes'
import { parsePalette, type LocalPalette, type PaletteIssue } from './palette-format'
import { deletePaletteFile, isPaletteFile, readPaletteLibrary, savePaletteFile, type PaletteFile, type PaletteLibrary, type PaletteStorageError } from './palette-storage'
import { readPersistedValue } from './persisted-ui-signal'
import { ok, type Result } from './result'
import { isRecord } from './type-guards'

export const USER_PREFS_STORAGE_KEY = 'masc:user-prefs:v1'

type ConcreteThemePreset = Exclude<ThemePreset, 'system'>
type ThemeId = 'dark' | 'light'
type ContrastId = 'normal' | 'high'
export const ACCENT_IDS = ['brass', 'steel', 'jade', 'rose', 'iris'] as const
export const CONTRAST_PREFS = ['auto', 'normal', 'high'] as const
export const DENSITY_PREFS = ['compact', 'normal', 'comfortable'] as const
export const CHAT_LAYOUT_PREFS = ['cozy', 'compact'] as const
export const CHAT_MEASURE_PREFS = ['standard', 'wide'] as const
export const REDUCE_MOTION_PREFS = ['system', 'on', 'off'] as const
export const UI_FONT_PREFS = ['system', 'mono', 'serif'] as const
export const CODE_FONT_PREFS = ['mono', 'sans'] as const

export type AccentId = typeof ACCENT_IDS[number]
export type ContrastPref = typeof CONTRAST_PREFS[number]
export type DensityPref = typeof DENSITY_PREFS[number]
export type ChatLayoutPref = typeof CHAT_LAYOUT_PREFS[number]
export type ChatMeasurePref = typeof CHAT_MEASURE_PREFS[number]
export type ReduceMotionPref = typeof REDUCE_MOTION_PREFS[number]
export type UiFontPref = typeof UI_FONT_PREFS[number]
export type CodeFontPref = typeof CODE_FONT_PREFS[number]
export type LanguagePref = UiLang
/** Each scene has its own renderer. Adding a dashboard theme does not register a scene. */
export const LANES_LOOK_PREFS = ['list', ...FLOW_VIEW_IDS] as const
export type LanesLookPref = typeof LANES_LOOK_PREFS[number]
/** What the picture button offers until this tab has shown a picture. */
export const FIRST_LANES_PICTURE = 'glass' satisfies Exclude<LanesLookPref, 'list'>

export interface UserPrefs {
  // Appearance
  readonly theme: ThemeChoice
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
  readonly lanesLook: LanesLookPref

  // Microphone
  readonly inputDeviceId: string
  readonly noiseSuppression: boolean
  readonly echoCancellation: boolean
  readonly autoGainControl: boolean
}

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
  lanesLook: 'list',

  inputDeviceId: '',
  noiseSuppression: true,
  echoCancellation: true,
  autoGainControl: true,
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

export function sanitizeUserPrefs(raw: unknown, palettes: readonly LocalPalette[] = []): UserPrefs {
  if (!isRecord(raw)) return DEFAULT_USER_PREFS
  return {
    theme: parseChoice(raw.theme, palettes, DEFAULT_USER_PREFS.theme),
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
    lanesLook: pickEnum(raw.lanesLook, LANES_LOOK_PREFS, DEFAULT_USER_PREFS.lanesLook),

    inputDeviceId: pickDeviceId(raw.inputDeviceId),
    noiseSuppression: pickBoolean(raw.noiseSuppression, DEFAULT_USER_PREFS.noiseSuppression),
    echoCancellation: pickBoolean(raw.echoCancellation, DEFAULT_USER_PREFS.echoCancellation),
    autoGainControl: pickBoolean(raw.autoGainControl, DEFAULT_USER_PREFS.autoGainControl),
  }
}

const library = signal<PaletteLibrary>({ palettes: [], unreadable: [] })
const storageAvailable = signal(true)
const prefsSaved = signal(true)
export const userPrefsSaved: ReadonlySignal<boolean> = prefsSaved
export const paletteStorageAvailable: ReadonlySignal<boolean> = storageAvailable
export const unreadablePalettes = computed(() => library.value.unreadable)

function refreshLibrary(): void {
  const loaded = readPaletteLibrary()
  storageAvailable.value = loaded.ok
  if (loaded.ok) library.value = loaded.value
}

function readPreferences(fallback: UserPrefs): UserPrefs {
  try {
    const raw = window.localStorage.getItem(USER_PREFS_STORAGE_KEY)
    return readPersistedValue(raw, fallback, text => {
      const prefs: unknown = JSON.parse(text)
      // A preference write from a different tab may be visible before
      // its storage event. Recover a just-installed choice before saving.
      if (isRecord(prefs) && typeof prefs.theme === 'string' && prefs.theme.startsWith('palette:')
          && !library.peek().palettes.some(p => paletteKey(p) === prefs.theme)) refreshLibrary()
      return sanitizeUserPrefs(prefs, library.peek().palettes)
    })
  } catch {
    return fallback
  }
}

if (typeof window !== 'undefined') refreshLibrary()
const storedPrefs = signal<UserPrefs>(typeof window === 'undefined'
  ? DEFAULT_USER_PREFS
  : readPreferences(DEFAULT_USER_PREFS))

export const userPrefs = computed(() => ({ ...storedPrefs.value, palettes: library.value.palettes }))

/** The screen can reflect a change that did not reach storage. Share only a
 * readable preference, dropping a stale cache entry if access was revoked. */
export function savedUiLanguage(): UiLang | null {
  let raw: string | null
  try {
    raw = window.localStorage.getItem(USER_PREFS_STORAGE_KEY)
  } catch {
    return null
  }
  return readPersistedValue<UiLang | null>(raw, null, text => {
    const value: unknown = JSON.parse(text)
    return isRecord(value) && typeof value.language === 'string' ? parseUiLang(value.language) : null
  })
}

function receivePreferences(event: StorageEvent): void {
  if (event.key !== null && event.key !== USER_PREFS_STORAGE_KEY && !isPaletteFile(event.key)) return
  batch(() => {
    const before = userPrefs.peek()
    if (event.key !== USER_PREFS_STORAGE_KEY) refreshLibrary()
    const latest = prefsSaved.peek() ? readPreferences(DEFAULT_USER_PREFS) : storedPrefs.peek()
    // Apply another tab's writes in memory. Echoing the event back to
    // storage would let a delayed notification overwrite a newer choice.
    const theme = parseChoice(latest.theme, library.peek().palettes, selectedChoice(before).base)
    storedPrefs.value = { ...latest, theme }
  })
}

const systemLight = signal(false)
const systemHighContrast = signal(false)
const forcedColors = signal(false)
const systemReducedMotion = signal(false)

/** The OS can request less motion independently of the saved dashboard choice. */
export const reducedMotion = computed(() => systemReducedMotion.value || userPrefs.value.reduceMotion === 'on')

export function resolveThemePreset(preset: ThemePreset): ConcreteThemePreset {
  return preset === 'system' ? (systemLight.value ? 'light' : 'dark') : preset
}

export const concreteTheme = computed(() => resolveThemePreset(selectedChoice(userPrefs.value).base))

export const activeTheme = computed<ThemeId>(() => THEMES[concreteTheme.value].scheme)

/** The picker needs to explain this even before the first picture is chosen. */
export const contrastHidesArtwork = computed(() => {
  const { contrast } = userPrefs.value
  return forcedColors.value || contrast === 'high' || (contrast === 'auto' && systemHighContrast.value)
})

/** High contrast hides the illustration. Keep the selection available to
 * controls such as the jump to a visible message in a conversation. */
export function pictureChoice(override: PictureId | null = null) {
  const preset = concreteTheme.value
  const selected = override ?? (isPictureTheme(preset) ? preset : null)
  return { selected, artwork: contrastHidesArtwork.value ? null : selected }
}

export const activeContrast = computed<ContrastId | null>(() => {
  const contrast = userPrefs.value.contrast
  return contrast === 'auto' ? null : contrast
})

let lookLoadVersion = 0
let lookLoadErrorHandler: ((look: PictureId) => void) | null = null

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
  const picture = pictureChoice().artwork
  const hidden = contrastHidesArtwork.value
  const loadVersion = ++lookLoadVersion
  applyLocalPalette(root, hidden ? undefined : prefs.palettes.find(p => paletteKey(p) === prefs.theme))
  if (picture !== null) root.dataset.dashboardLook = picture
  else delete root.dataset.dashboardLook
  root.dataset.accent = prefs.accent
  root.dataset.lang = prefs.language
  root.lang = prefs.language
  setUiLang(prefs.language)
  root.dataset.density = prefs.density
  root.dataset.chatLayout = prefs.chatLayout
  root.dataset.chatMeasure = prefs.chatMeasure
  root.dataset.reduceMotion = reducedMotion.value ? 'on' : prefs.reduceMotion
  root.dataset.uiFont = prefs.uiFont
  root.dataset.codeFont = prefs.codeFont

  root.style.setProperty('--ui-scale', String(prefs.uiScale))
  root.style.setProperty('--chat-font-size', `${prefs.chatFontSize}px`)
  root.style.setProperty('--code-font-size', `${prefs.codeFontSize}px`)
  root.style.setProperty('--density-scale', String(DENSITY_SCALE_MAP[prefs.density]))
  root.style.setProperty('--chat-measure', CHAT_MEASURE_MAP[prefs.chatMeasure])
  root.style.setProperty('--ui-font-family', UI_FONT_MAP[prefs.uiFont])
  root.style.setProperty('--code-font-family', CODE_FONT_MAP[prefs.codeFont])

  syncBrowserBar()
  if (picture !== null && !isLookThemeLoaded(picture)) {
    root.dataset.dashboardLookLoading = 'true'
    void ensureLookThemeLoaded(picture).then(
      () => {
        if (lookLoadVersion === loadVersion) {
          delete root.dataset.dashboardLookLoading
          syncBrowserBar()
        }
      },
      () => {
        // Keep base theme tokens if the look stylesheet chunk fails to arrive.
        if (lookLoadVersion === loadVersion) {
          delete root.dataset.dashboardLookLoading
          lookLoadErrorHandler?.(picture)
        }
      },
    )
  } else {
    delete root.dataset.dashboardLookLoading
  }
}

/** The installed app starts with the manifest's default. Once CSS is
 * present the browser bar follows the same surface as the document. */
function syncBrowserBar(): void {
  const chrome = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')
  if (!chrome) return
  const surface = getComputedStyle(document.documentElement).getPropertyValue('--bg-0').trim()
  if (surface && surface !== chrome.content) chrome.content = surface
}

export function updateUserPrefs(patch: Partial<UserPrefs>): UserPrefs {
  const current = storedPrefs.peek()
  const base = prefsSaved.peek() ? readPreferences(current) : current
  const next = sanitizeUserPrefs({ ...base, ...patch }, library.peek().palettes)
  let saved = false
  try {
    window.localStorage.setItem(USER_PREFS_STORAGE_KEY, JSON.stringify(next))
    saved = true
  } catch {
    // Preferences remain usable when storage is unavailable.
  }
  batch(() => {
    prefsSaved.value = saved
    storedPrefs.value = next
  })
  return next
}

export function installPalette(raw: unknown, select = true): Result<LocalPalette, PaletteIssue | PaletteStorageError> {
  const parsed = parsePalette(raw)
  if (!parsed.ok) return parsed
  const next = parsed.value
  const saved = savePaletteFile(next)
  if (!saved.ok) {
    if (saved.error === 'duplicate') refreshLibrary()
    return saved
  }
  batch(() => {
    refreshLibrary()
    if (select) updateUserPrefs({ theme: paletteKey(next) })
  })
  return ok(next)
}

export function removePalette(palette: PaletteFile): Result<void, PaletteStorageError> {
  const current = userPrefs.peek()
  const removed = deletePaletteFile(palette)
  if (!removed.ok) {
    if (removed.error === 'changed') refreshLibrary()
    return removed
  }
  batch(() => {
    refreshLibrary()
    if ('base' in palette && current.theme === paletteKey(palette)) updateUserPrefs({ theme: palette.base })
  })
  return removed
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
    lanesLook: DEFAULT_USER_PREFS.lanesLook,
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
  return updateUserPrefs(DEFAULT_USER_PREFS)
}

export function cycleDensityPref(): DensityPref {
  const cur = userPrefs.peek().density
  const idx = DENSITY_PREFS.indexOf(cur)
  const next = DENSITY_PREFS[(idx + 1) % DENSITY_PREFS.length] ?? DEFAULT_USER_PREFS.density
  updateUserPrefs({ density: next })
  return next
}

export function stepUiScale(delta: number): number {
  const cur = userPrefs.peek().uiScale
  const updated = updateUserPrefs({ uiScale: cur + delta })
  return updated.uiScale
}

export function initUserPrefs(options?: {
  readonly onLookLoadError?: (look: PictureId) => void
}): () => void {
  if (typeof window === 'undefined') return () => {}
  lookLoadErrorHandler = options?.onLookLoadError ?? null
  refreshLibrary()
  window.addEventListener('storage', receivePreferences)
  const params = new URLSearchParams(window.location.search)
  const prefs = userPrefs.peek()
  const theme = parseChoice(params.get('theme'), prefs.palettes, prefs.theme)
  const contrast = pickEnum(params.get('contrast'), CONTRAST_PREFS, prefs.contrast)
  const language = pickLanguage(params.get('lang'), prefs.language)
  const scheme = window.matchMedia?.('(prefers-color-scheme: light)')
  const high = window.matchMedia?.('(prefers-contrast: more)')
  const forced = window.matchMedia?.('(forced-colors: active)')
  const reduce = window.matchMedia?.('(prefers-reduced-motion: reduce)')
  const syncDisplay = () => batch(() => {
    systemLight.value = scheme?.matches ?? false
    systemHighContrast.value = high?.matches ?? false
    forcedColors.value = forced?.matches ?? false
    systemReducedMotion.value = reduce?.matches ?? false
  })

  batch(() => {
    syncDisplay()
    if (theme !== prefs.theme || contrast !== prefs.contrast || language !== prefs.language) {
      updateUserPrefs({ theme, contrast, language })
    }
  })

  const queries = [scheme, high, forced, reduce]
  for (const query of queries) query?.addEventListener('change', syncDisplay)
  const disposeEffect = effect(applyDocumentPrefs)
  // Safari can run this module before the style sheet has loaded.
  window.addEventListener('load', syncBrowserBar)
  return () => {
    lookLoadVersion += 1
    lookLoadErrorHandler = null
    if (typeof document !== 'undefined') delete document.documentElement.dataset.dashboardLookLoading
    disposeEffect()
    window.removeEventListener('load', syncBrowserBar)
    window.removeEventListener('storage', receivePreferences)
    for (const query of queries) query?.removeEventListener('change', syncDisplay)
  }
}
