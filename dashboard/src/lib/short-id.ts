/**
 * An opaque identifier (a UUID, or 24 to 64 hex characters) is unreadable at full length. It is shortened to its
 * first eight characters; anything else (a name, a slug) is left as it is.
 */
const OPAQUE_ID_RE = /^(?:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[0-9a-f]{24,64})$/i

export function shortIdentifier(value: string): string {
  return OPAQUE_ID_RE.test(value) ? `${value.slice(0, 8)}…` : value
}
