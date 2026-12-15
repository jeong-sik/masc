import { parse } from 'smol-toml'
import type { Plugin } from 'vite'
import { Schema } from '../src/lib/wire-schema'

const text = Schema.String.pipe(Schema.pattern(/\S/))
const id = Schema.String.pipe(Schema.pattern(/^[a-z][a-z0-9_-]*$/))
const identifier = /^[a-zA-Z][a-zA-Z0-9_-]*$/
const common = {
  id,
  label: text,
  help: text.pipe(Schema.pattern(/^[^{}]*(?:\{provider\}[^{}]*)*$/)),
}
const argument = Schema.Union(
  Schema.Literal('{provider}', '{url}'),
  Schema.String.pipe(Schema.pattern(/^[a-zA-Z0-9_-]+$/)),
)
const argv = Schema.NonEmptyArray(argument).pipe(Schema.filter(args => {
  if (!identifier.test(args[0])) return 'Expected an executable name'
  return ['{provider}', '{url}'].every(slot => args.filter(arg => arg === slot).length === 1)
    || 'Expected one {provider} and one {url} argument'
}))
const client = Schema.Union(
  Schema.Struct({ ...common, format: Schema.Literal('command'), argv }),
  Schema.Struct({
    ...common, format: Schema.Literal('json'), section: Schema.String.pipe(Schema.pattern(identifier)),
    transport: Schema.optional(Schema.Literal('http')),
  }),
  Schema.Struct({ ...common, format: Schema.Literal('url') }),
)
const publicLink = Schema.String.pipe(Schema.filter(value => {
  // A bare "https:host" parses alone but resolves relative to an HTTPS page.
  if (!/^https:\/\/[^/\\?#\s]/i.test(value) || !URL.canParse(value)) return 'Expected an absolute HTTPS URL'
  const url = new URL(value)
  return (!url.username && !url.password)
    || 'Expected an HTTPS link without credentials'
}))
const decode = Schema.decodeUnknownSync(Schema.Struct({
  clients: Schema.NonEmptyArray(client).pipe(Schema.filter(rows =>
    new Set(rows.map(row => row.id)).size === rows.length || 'Duplicate MCP client id')),
  catalogs: Schema.optional(Schema.Record({
    key: id,
    value: Schema.Struct({ notice: text, guide_url: publicLink, request_url: publicLink }),
  })),
}), { onExcessProperty: 'error', errors: 'all' })

export function parseRemoteMcp(source: string) {
  return decode(parse(source))
}

// Ship only validated settings. The TOML parser stays in the build process.
export function remoteMcpPlugin(): Plugin {
  return {
    name: 'masc-remote-mcp',
    enforce: 'pre',
    transform(source, path) {
      if (!path.endsWith('/config/remote-mcp.toml')) return
      return { code: `export default ${JSON.stringify(parseRemoteMcp(source))}`, map: null }
    },
  }
}
