import { createStylesheetRetryTracker, type StylesheetRetryTracker } from './lazy-component'
import type { PictureId } from './picture-names'

type LookThemeImporter = (look: PictureId) => Promise<unknown>

/**
 * Exhaustive literal dynamic imports for all dashboard picture look stylesheets.
 * Each branch uses a static string specifier so Vite emits an isolated CSS chunk
 * per look and `scripts/check-unreached-modules.mjs` verifies full reachability.
 */
function importLookThemeCss(look: PictureId): Promise<unknown> {
  switch (look) {
    case 'glass':
      return import('../styles/looks/glass/theme.css')
    case 'cult':
      return import('../styles/looks/cult/theme.css')
    case 'btop':
      return import('../styles/looks/btop/theme.css')
    case 'machine':
      return import('../styles/looks/machine/theme.css')
    case 'ink':
      return import('../styles/looks/ink/theme.css')
    case 'news':
      return import('../styles/looks/news/theme.css')
    case 'metro':
      return import('../styles/looks/metro/theme.css')
    case 'stitch':
      return import('../styles/looks/stitch/theme.css')
    case 'najeon':
      return import('../styles/looks/najeon/theme.css')
    case 'city':
      return import('../styles/looks/city/theme.css')
    case 'samguk':
      return import('../styles/looks/samguk/theme.css')
    case 'lodge':
      return import('../styles/looks/lodge/theme.css')
    case 'quiet':
      return import('../styles/looks/quiet/theme.css')
    case 'dusk':
      return import('../styles/looks/dusk/theme.css')
    case 'cloud':
      return import('../styles/looks/cloud/theme.css')
    case 'carbon':
      return import('../styles/looks/carbon/theme.css')
    default: {
      const exhaustive: never = look
      return Promise.reject(new Error(`Unknown dashboard look theme: ${String(exhaustive)}`))
    }
  }
}

let activeImporter: LookThemeImporter = importLookThemeCss
const loadedLooks = new Set<PictureId>()
const inFlightLooks = new Map<PictureId, Promise<void>>()
const lookTrackers = new Map<PictureId, StylesheetRetryTracker>()

function trackerFor(look: PictureId): StylesheetRetryTracker {
  let tracker = lookTrackers.get(look)
  if (!tracker) {
    tracker = createStylesheetRetryTracker()
    lookTrackers.set(look, tracker)
  }
  return tracker
}

export function isLookThemeLoaded(look: PictureId): boolean {
  return loadedLooks.has(look)
}

/**
 * Loads the stylesheet for `look` on demand, deduplicating concurrent requests
 * and re-requesting failed Vite `<link>` elements so retries recover cleanly.
 */
export function ensureLookThemeLoaded(look: PictureId): Promise<void> {
  if (loadedLooks.has(look)) return Promise.resolve()
  const existing = inFlightLooks.get(look)
  if (existing !== undefined) return existing

  const flight = trackerFor(look).run(() => activeImporter(look)).then(
    () => {
      loadedLooks.add(look)
      if (inFlightLooks.get(look) === flight) inFlightLooks.delete(look)
    },
    (cause: unknown) => {
      if (inFlightLooks.get(look) === flight) inFlightLooks.delete(look)
      throw cause
    },
  )
  inFlightLooks.set(look, flight)
  return flight
}

/** Fire-and-forget hover/focus preload for a picture look stylesheet. */
export function preloadLookTheme(look: PictureId): void {
  void ensureLookThemeLoaded(look).catch(() => {})
}

export function setLookThemeImporterForTests(importer: LookThemeImporter | null): void {
  activeImporter = importer ?? importLookThemeCss
}

export function resetLookThemeLoaderForTests(): void {
  activeImporter = importLookThemeCss
  loadedLooks.clear()
  inFlightLooks.clear()
  for (const tracker of lookTrackers.values()) tracker.clear()
  lookTrackers.clear()
}
