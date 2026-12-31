import type { LookId } from '../../../../lib/flow-view-ids'

// Only the Lanes host uses these cards. Loading the drawing by itself never
// fetches a card stylesheet or needs to know the structure of a dialog.
export const cardStyles: Readonly<Record<LookId, () => Promise<string>>> = {
  glass: async () => (await import('./glass')).cards,
  cult: async () => (await import('./cult')).cards,
  btop: async () => (await import('./btop')).cards,
  machine: async () => (await import('./machine')).cards,
  ink: async () => (await import('./ink')).cards,
  news: async () => (await import('./news.css?inline')).default,
  metro: async () => (await import('./metro.css?inline')).default,
  stitch: async () => (await import('./stitch.css?inline')).default,
  najeon: async () => (await import('./najeon.css?inline')).default,
  city: async () => (await import('./city.css?inline')).default,
  samguk: async () => (await import('./samguk.css?inline')).default,
  lodge: async () => (await import('./lodge.css?inline')).default,
  quiet: async () => (await import('./ambient.css?inline')).default,
  dusk: async () => (await import('./ambient.css?inline')).default,
  cloud: async () => (await import('./cloud.css?inline')).default,
  carbon: async () => (await import('./carbon.css?inline')).default,
}
