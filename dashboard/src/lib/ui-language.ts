/** Dashboard language values shared by the page and the service worker. */
export type UiLang = 'ko' | 'en'

export interface BilingualCopy {
  readonly ko: string
  readonly en: string
}

export const DEFAULT_UI_LANG: UiLang = 'ko'

/** Strict parser aligned with `Say.lang_of_code` (`lib/masc_tui/core/say.ml`). */
export function parseUiLang(raw: string): UiLang | null {
  switch (raw.trim().toLowerCase()) {
    case 'ko':
    case 'ko-kr':
      return 'ko'
    case 'en':
    case 'en-us':
      return 'en'
    default:
      return null
  }
}

export const INBOX_COPY = { ko: '승인 · 질문', en: 'Inbox' } as const
