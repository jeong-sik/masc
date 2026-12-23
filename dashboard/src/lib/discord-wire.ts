// Discord serializes snowflakes as unsigned decimal strings. Keep the
// full range without Number conversion, including values above 2^63.
const maxSnowflake = ((1n << 64n) - 1n).toString()

export function isDiscordSnowflake(raw: unknown): raw is string {
  return typeof raw === 'string'
    && raw.length <= maxSnowflake.length
    && /^[1-9][0-9]*$/.test(raw)
    && (raw.length < maxSnowflake.length || raw <= maxSnowflake)
}
