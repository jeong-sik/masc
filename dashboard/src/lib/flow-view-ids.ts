import type { PictureId } from './picture-names'

/** Serializable ids only. Reading settings must not load any drawings or their assets. */
export const FLOW_VIEW_IDS = [
  'glass', 'cult', 'btop', 'machine', 'ink',
  'news', 'metro', 'stitch', 'najeon', 'city', 'samguk', 'lodge',
  'quiet', 'dusk', 'cloud', 'carbon',
] as const satisfies readonly PictureId[]
export type LookId = typeof FLOW_VIEW_IDS[number]
