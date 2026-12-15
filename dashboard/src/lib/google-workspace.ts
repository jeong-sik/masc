import { isRecord } from './type-guards'

export const GOOGLE_WORKSPACE_SERVICES = [
  'googledrive', 'googledocs', 'googlesheets', 'googleslides',
  'gmail', 'googlecalendar', 'googlecontacts', 'googlechat', 'googletasks',
] as const

export interface GoogleWebClient {
  readonly clientId: string
  readonly clientSecret: string
}

/** Read just the web client fields used by the app form. Never return the
 * original file or a parser error that could include credential material. */
export function googleWebClient(text: string, callback: string):
  | { readonly ok: true; readonly value: GoogleWebClient }
  | { readonly ok: false; readonly message: string } {
  let raw: unknown
  try {
    raw = JSON.parse(text)
  } catch {
    return { ok: false, message: 'JSON을 읽을 수 없습니다. Google Cloud에서 받은 파일을 확인하세요.' }
  }
  if (!isRecord(raw) || !isRecord(raw.web) || 'installed' in raw || 'type' in raw) {
    return { ok: false, message: 'Google Cloud에서 웹 애플리케이션 유형의 OAuth 클라이언트 JSON을 선택하세요.' }
  }
  const { client_id: id, client_secret: secret, redirect_uris: redirects } = raw.web
  if (typeof id !== 'string' || !id.trim() || typeof secret !== 'string' || !secret.trim()) {
    return { ok: false, message: '파일에 Client ID 또는 Client Secret이 없습니다. 두 값을 직접 입력할 수도 있습니다.' }
  }
  if (!Array.isArray(redirects) || !redirects.includes(callback)) {
    return { ok: false, message: 'Google Cloud의 승인된 리디렉션 URI에 이 화면의 Callback URL을 그대로 추가한 후 다시 내려받으세요.' }
  }
  return { ok: true, value: { clientId: id.trim(), clientSecret: secret.trim() } }
}
