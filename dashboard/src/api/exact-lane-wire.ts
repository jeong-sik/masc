import { isRecord } from '../components/common/normalize'

export interface ExactLaneUsage {
  inputTokens: number
  outputTokens: number
  cacheCreationInputTokens: number
  cacheReadInputTokens: number
  costUsd?: number
}

export function fail(message: string): never {
  throw new Error(`Invalid exact lane runs response: ${message}`)
}

export function number(value: unknown, context: string): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
    fail(`${context} must be a non-negative finite number`)
  }
  return value
}

export function exactFields(
  value: Record<string, unknown>,
  required: readonly string[],
  optional: readonly string[],
  context: string,
): void {
  const expected = new Set([...required, ...optional])
  const missing = required.filter(key => !(key in value))
  const unknown = Object.keys(value).filter(key => !expected.has(key))
  if (missing.length > 0 || unknown.length > 0) {
    fail(`${context} fields mismatch (missing=[${missing.join(',')}], unknown=[${unknown.join(',')}])`)
  }
}

export function parseUsage(raw: unknown, context: string): ExactLaneUsage | null {
  if (raw === null) return null
  if (!isRecord(raw)) fail(`${context} must be an object or null`)
  exactFields(raw, ['input_tokens', 'output_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens'], ['cost_usd'], context)
  const count = (key: string): number => {
    const value = number(raw[key], `${context}.${key}`)
    if (!Number.isSafeInteger(value)) fail(`${context}.${key} must be a safe integer`)
    return value
  }
  return {
    inputTokens: count('input_tokens'), outputTokens: count('output_tokens'),
    cacheCreationInputTokens: count('cache_creation_input_tokens'), cacheReadInputTokens: count('cache_read_input_tokens'),
    ...(raw.cost_usd === undefined ? {} : { costUsd: number(raw.cost_usd, `${context}.cost_usd`) }),
  }
}
