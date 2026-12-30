const LONE_SURROGATE = /\p{Cs}/gu

/**
 * Format a TOML 1.0 basic string literal.
 * Replaces unpaired UTF-16 surrogates with U+FFFD and escapes U+007F DEL,
 * which `JSON.stringify` otherwise emits raw.
 */
export function tomlBasicString(value: string): string {
  const safe = value.replace(LONE_SURROGATE, '\uFFFD')
  return JSON.stringify(safe).replace(/\u007f/g, '\\u007f')
}
