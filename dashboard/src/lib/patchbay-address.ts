/**
 * How the patchbay writes a module and a jack: a module is `<kind>:<name>`, a jack is `<module>.out.<port>` or
 * `<module>.in.<port>`.
 *
 * The server owns this grammar (`lib/patchbay_stage/patchbay_first_class.mli`), and this file is the only one in
 * the dashboard that spells the jack markers (`lint/patchbay-jack-literal.ts`). Other files build a jack with
 * `outJack` and `inJack`, and ask `parseOutJack` and `parseInJack` of the model what one is.
 */

import { validatePatchSlug } from './patchbay-slug'

export type PatchbayDomainSource =
  | 'tasks'
  | 'goals'
  | 'verifier'
  | 'board'

export type ParsedModuleAddr =
  | { readonly kind: 'keeper'; readonly name: string }
  | { readonly kind: 'group'; readonly id: string }
  | { readonly kind: 'goal'; readonly id: string }
  | { readonly kind: 'addon'; readonly runId: string; readonly installationId: string }
  | { readonly kind: 'domain'; readonly source: Exclude<PatchbayDomainSource, 'board'> }
  | { readonly kind: 'domain'; readonly source: 'board'; readonly subBoard?: string }
  | { readonly kind: 'utility'; readonly id: string }
  | { readonly kind: 'tool'; readonly name: string }
  | { readonly kind: 'panel'; readonly id: string }
  | { readonly kind: 'schedule'; readonly id: string }
  /** A walk the patch declares in `[[walks]]`. Like a utility, the id is the patch's own. */
  | { readonly kind: 'walk'; readonly id: string }

export function isBlank(value: string): boolean {
  return value.trim().length === 0
}

function parseDomainSource(raw: string): PatchbayDomainSource | null {
  switch (raw) {
    case 'tasks':
    case 'goals':
    case 'verifier':
    case 'board':
      return raw
    default:
      return null
  }
}

// Keep the raw ID in the model. Only the dot-tagged form decodes escapes, so
// the literal ID "radio%2Eam" cannot alias "radio.am".
function taggedComponent(id: string): string {
  return `.${encodeURIComponent(id).replaceAll('.', '%2E')}`
}

function scheduleComponent(id: string): string {
  return /[.\x00-\x20\x7f]/.test(id) ? taggedComponent(id) : id
}

/** The first slash of an Add-on's address ends its run id. */
function addonComponent(id: string): string {
  return /[ \t\r\n./]/.test(id) ? taggedComponent(id) : id
}

function parseComponent(component: string, write: (id: string) => string): string | null {
  try {
    const id = component.startsWith('.') ? decodeURIComponent(component.slice(1)) : component
    return /^[ \t\r\n\f]*$/.test(id) || write(id) !== component ? null : id
  } catch (error) {
    if (error instanceof URIError) return null
    throw error
  }
}

export function parseModuleAddr(raw: string): ParsedModuleAddr | null {
  const colon = raw.indexOf(':')
  if (colon <= 0) return null
  const prefix = raw.slice(0, colon)
  const rest = raw.slice(colon + 1)
  if (prefix === 'schedule') {
    const id = parseComponent(rest, scheduleComponent)
    return id === null ? null : { kind: 'schedule', id }
  }
  if (isBlank(rest)) return null
  switch (prefix) {
    case 'keeper':
      return rest === '.' || rest === '..' || /[ \t\r\n/]/.test(rest)
        ? null : { kind: 'keeper', name: rest }
    case 'panel':
      return validatePatchSlug(rest) ? { kind: 'panel', id: rest } : null
    case 'group':
      return validatePatchSlug(rest) ? { kind: 'group', id: rest } : null
    case 'goal':
      return /^[ \t\r\n\f]|[ \t\r\n\f]$/.test(rest) ? null : { kind: 'goal', id: rest }
    case 'addon': {
      const slash = rest.indexOf('/')
      if (slash < 0) return null
      const runId = parseComponent(rest.slice(0, slash), addonComponent)
      const installationId = parseComponent(rest.slice(slash + 1), addonComponent)
      return runId === null || installationId === null ? null : { kind: 'addon', runId, installationId }
    }
    case 'board':
      return validatePatchSlug(rest) ? { kind: 'domain', source: 'board', subBoard: rest } : null
    case 'domain': {
      const source = parseDomainSource(rest)
      return source !== null ? { kind: 'domain', source } : null
    }
    case 'utility':
      return { kind: 'utility', id: rest }
    case 'tool':
      return { kind: 'tool', name: rest }
    case 'walk':
      return validatePatchSlug(rest) ? { kind: 'walk', id: rest } : null
    default:
      return null
  }
}

export function moduleAddrKey(addr: ParsedModuleAddr): string {
  switch (addr.kind) {
    case 'keeper':
      return `keeper:${addr.name}`
    case 'group':
      return `group:${addr.id}`
    case 'goal':
      return `goal:${addr.id}`
    case 'panel':
      return `panel:${addr.id}`
    case 'addon':
      return `addon:${addonComponent(addr.runId)}/${addonComponent(addr.installationId)}`
    case 'domain':
      return addr.source === 'board' && addr.subBoard !== undefined
        ? `board:${addr.subBoard}`
        : `domain:${addr.source}`
    case 'utility':
      return `utility:${addr.id}`
    case 'tool':
      return `tool:${addr.name}`
    case 'schedule':
      return `schedule:${scheduleComponent(addr.id)}`
    case 'walk':
      return `walk:${addr.id}`
  }
}

const OUT_MARKER = '.out.'
const IN_MARKER = '.in.'

/** The external jacks are the same for every panel, regardless of its seat graph. */
export const panelPorts = { input: 'deliberate', settled: 'settled', degraded: 'degraded' } as const

/** The ports a cable can enter a module by, as a jack writes them. */
export type InPortName =
  | 'inbox'
  | 'dispatch_one'
  | 'route_owner'
  | 'broadcast'
  | `quorum:${number}`
  | 'trigger'
  | 'refresh'
  | `act:${string}`
  | typeof panelPorts.input
  | 'run'
  | 'connector_turn'
  | 'connector_reply'
  | 'tool_run'

/** A jack a module sends from. An Add-on names its own outputs, so a port can be any name. */
export function outJack(module: string, port: string): string {
  return `${module}${OUT_MARKER}${port}`
}

export function inJack(module: string, port: InPortName): string {
  return `${module}${IN_MARKER}${port}`
}

/** A jack's two halves as written. Nothing checks that the module has such a port. */
export interface JackParts {
  readonly module: string
  readonly port: string
}

/** As on the server, the marker ends at the last dot: a Keeper's name can hold one, a port cannot. */
function splitJack(raw: string, marker: string): JackParts | null {
  const portStart = raw.lastIndexOf('.') + 1
  const markerStart = portStart - marker.length
  if (markerStart <= 0 || !raw.startsWith(marker, markerStart)) return null
  const parts = { module: raw.slice(0, markerStart), port: raw.slice(portStart) }
  return isBlank(parts.module) || isBlank(parts.port) ? null : parts
}

export function splitOutJack(raw: string): JackParts | null {
  return splitJack(raw, OUT_MARKER)
}

export function splitInJack(raw: string): JackParts | null {
  return splitJack(raw, IN_MARKER)
}

/** A cable's modules are known even if this build does not know the port. */
export function senderOf(raw: string): ParsedModuleAddr | null {
  const parts = splitOutJack(raw)
  return parts === null ? null : parseModuleAddr(parts.module)
}

export function receiverOf(raw: string): ParsedModuleAddr | null {
  const parts = splitInJack(raw)
  return parts === null ? null : parseModuleAddr(parts.module)
}
