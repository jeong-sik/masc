const EXACT_NON_SECRET_KEYS = new Set([
  'tokens', 'token_usage', 'token_count', 'tokens_per_sec',
  'input_tokens', 'output_tokens', 'cache_read_tokens', 'cache_write_tokens',
  'max_tokens', 'total_tokens', 'prompt_tokens', 'completion_tokens',
  'context_tokens',
])

const SAFE_METADATA_SUFFIXES = [
  '_env', '-env', '_file', '-file', '_path', '-path', '_count', '-count',
  '_counts', '_limit', '-limit', '_budget', '_rate', '_per_sec', '_usage',
  '-usage', '_tokens', '-tokens', '_len', '_length', '_size', '_hash',
  '_sha256', '_id', '_ids', '_name', '_names', '_type', '_kind', '_mode',
  '_source', '_header', '_prefix', '_set', '_present', '_configured',
] as const

const AUTHORIZATION_HEADERS = new Set(['proxy-authorization', 'authorization'])
/** Matches Secret_patterns.sensitive_header_names in the server and TUI. */
const SENSITIVE_HEADER_NAMES = [
  'x-goog-api-key', 'x-auth-token', 'x-api-key', 'api-key',
  ...AUTHORIZATION_HEADERS, 'set-cookie', 'cookie',
]
const SENSITIVE_HEADER = new RegExp(
  String.raw`\b(?:${SENSITIVE_HEADER_NAMES.join('|')})[ \t]*:[^\r\n]+`, 'gi',
)

export function hasSensitiveHeaderValue(text: string): boolean {
  if (!text.includes(':')) return false
  for (const field of text.match(SENSITIVE_HEADER) ?? []) {
    const colon = field.indexOf(':')
    const name = field.slice(0, colon).trim().toLowerCase()
    const value = field.slice(colon + 1).trim()
    if (!value || value === '[REDACTED]') continue
    if (AUTHORIZATION_HEADERS.has(name) && value.toLowerCase() === 'bearer') continue
    return true
  }
  return false
}

/** The names OCaml `Secret_patterns.is_sensitive_key` answers true for. */
const EXACT_SENSITIVE_KEYS = new Set([
  ...SENSITIVE_HEADER_NAMES,
  'access_key', 'access_key_id', 'access_token', 'api_key', 'api_secret',
  'api_token', 'apikey', 'auth_token', 'bearer_token',
  'client_secret', 'credential', 'credentials', 'id_token',
  'passphrase', 'password', 'passwd', 'private_key',
  'refresh_token', 'secret', 'secret_access_key', 'secret_key',
  'secretaccesskey', 'session_token', 'token',
  'www-authenticate', 'proxy-authenticate', 'authentication-info',
  'proxy-authentication-info',
])

const SECRET_KEY_NEEDLES = [
  'secret', 'password', 'passwd', 'passphrase', 'credential',
  'api_key', 'api-key', 'apikey', 'access_key', 'access-key',
  'private_key', 'private-key', 'signing_key', 'signing-key',
  'encryption_key', 'encryption-key', 'authorization', 'bearer',
] as const

/** `accessToken` and `service.access.token` as `access_token` is written. */
function snakeCase(name: string): string {
  return name
    .replace(/([A-Z])([A-Z][a-z])/g, '$1_$2')
    .replace(/([a-z0-9])([A-Z])/g, '$1_$2')
    .replace(/[.-]/g, '_')
    .toLowerCase()
}

function namesASecret(name: string): boolean {
  if (EXACT_NON_SECRET_KEYS.has(name)) return false
  if (SAFE_METADATA_SUFFIXES.some(suffix => name.endsWith(suffix))) return false
  if (EXACT_SENSITIVE_KEYS.has(name)) return true
  if (SECRET_KEY_NEEDLES.some(word => name.includes(word))) return true
  if (name.endsWith('_token') || name.endsWith('-token')) return true
  return name.split(/[_\-.\s/:]+/).includes('pat')
}

/** Matches Secret_key_name.is_secret. Both consumers read test/fixtures/secret-display.json. */
export function isSecretJsonKey(key: string): boolean {
  const name = key.trim()
  return namesASecret(name.toLowerCase()) || namesASecret(snakeCase(name))
}
