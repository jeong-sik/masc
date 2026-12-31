/** Presentation names shared by independent surfaces. No screen imports another screen's catalogue. */
export const PICTURE_NAMES = {
  glass: { ko: '유리', en: 'Stained glass' },
  cult: { ko: '촛불', en: 'Candlelight' },
  btop: { ko: '터미널', en: 'Terminal' },
  machine: { ko: '기계', en: 'Machine' },
  ink: { ko: '먹', en: 'Ink' },
  news: { ko: '촛불일보', en: 'Candle Daily' },
  metro: { ko: '노선도', en: 'Transit map' },
  stitch: { ko: '조각보', en: 'Patchwork' },
  najeon: { ko: '자개', en: 'Mother of pearl' },
  city: { ko: '촛불시티', en: 'Candle City' },
  samguk: { ko: '촛불지', en: 'Candle provinces' },
  lodge: { ko: '심야극장', en: 'Midnight Lodge' },
  quiet: { ko: '여백', en: 'Still landscape' },
  dusk: { ko: '잔광', en: 'Afterglow' },
  cloud: { ko: '클라우드', en: 'Cloud' },
  carbon: { ko: '카본', en: 'Carbon' },
} as const

export type PictureId = keyof typeof PICTURE_NAMES
export const PICTURE_IDS: readonly PictureId[] = Object.keys(PICTURE_NAMES) as PictureId[]

/** Route values and form input must refer to a registered picture. */
export function pictureId(raw: unknown): PictureId | null {
  return PICTURE_IDS.find(id => id === raw) ?? null
}
