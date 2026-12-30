import { apiMutate, apiReadOnce } from '../../core/transport'
import { Schema } from '../../lib/wire-schema'

const endpoint = '/api/v1/skills/marketplaces'
const text = Schema.NonEmptyString
const strings = Schema.Array(text)
const provider = Schema.Literal('codex', 'claude', 'antigravity')
const registered = Schema.Struct({ provider, path: text, id: text, plugins: strings })
const discovered = Schema.Struct({ provider, path: text, label: text })
const inventory = Schema.Struct({
  revision: text,
  registered: Schema.Array(registered),
  discovered: Schema.Array(discovered),
  warnings: strings,
})
const plugin = Schema.Struct({
  name: text,
  display_name: Schema.optional(Schema.NullOr(text)),
  description: Schema.optional(Schema.NullOr(text)),
  state: Schema.Literal('available', 'no_skills', 'disabled', 'remote', 'unavailable'),
  packages: strings,
  reason: Schema.NullOr(text),
})
const catalog = Schema.Struct({
  title: text, plugins: Schema.Array(plugin),
  warnings: Schema.Array(Schema.Struct({ entry: text, reason: text })),
})
const receipt = Schema.Struct({
  revision: text,
  published: Schema.NullOr(Schema.Struct({
    active: Schema.NonNegativeInt, shadowed: Schema.NonNegativeInt,
    rejected: Schema.NonNegativeInt, unavailable: Schema.NonNegativeInt,
  })),
  warnings: strings,
})

export type Inventory = Schema.Schema.Type<typeof inventory>
export type Provider = Schema.Schema.Type<typeof provider>
export type Registered = Schema.Schema.Type<typeof registered>
export type Location = { readonly provider: Provider; readonly path: string }
export type Plugin = Schema.Schema.Type<typeof plugin>
export type Catalog = Schema.Schema.Type<typeof catalog>
export type Receipt = Schema.Schema.Type<typeof receipt>
export type Change =
  | (Registered & { readonly action: 'register' })
  | { readonly action: 'select'; readonly id: string; readonly plugins: readonly string[] }
  | { readonly action: 'remove'; readonly id: string }

export const providers = { codex: 'Codex', claude: 'Claude Code', antigravity: 'Antigravity' } satisfies Record<Provider, string>

export const listMarkets = (signal: AbortSignal) => apiReadOnce(
  { method: 'GET', path: endpoint, cache: 'no-store' },
  { signal, decode: Schema.decodeUnknownSync(inventory) },
)

export const inspectMarket = ({ provider, path }: Location, signal: AbortSignal) => apiReadOnce(
  { method: 'POST', path: `${endpoint}/inspect`, body: { provider, path } },
  { signal, decode: Schema.decodeUnknownSync(catalog) },
)

export const saveMarket = (revision: string, change: Change) => apiMutate(
  'POST', endpoint, { ...change, expected_revision: revision }, { decode: Schema.decodeUnknownSync(receipt) },
)
