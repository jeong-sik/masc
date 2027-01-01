/** The alphabet, length and path segment rules of lib/auth/authz_id.ml. */
export const SAFE_AUTHZ_ID_RE = /^[A-Za-z0-9._:-]{1,255}$/

export function isAuthzId(value: unknown): value is string {
  return typeof value === 'string' && value !== '.' && value !== '..' && SAFE_AUTHZ_ID_RE.test(value)
}
