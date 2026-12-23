import { parse, stringify, type TomlTable } from 'smol-toml'

/** Only these fields are editable. The file stays in the administrator's tab. */
export interface RoleRoute {
  readonly output: string
  /** For an order these are the server's admitted calls, never a TOML slots field. */
  readonly slots: readonly string[]
  readonly order?: 'steps' | 'default'
  readonly enabled: boolean
  readonly budget?: number
}

export interface RouteEdit {
  readonly output: string
  readonly slots: readonly string[]
  /** New supplemental seats inherit their primary's explicit output reserve. */
  readonly primary: string
}

export class RoleError extends Error {}

const BARE_TOML_KEY = /^[A-Za-z0-9_-]+$/

/** One part of a table's name, quoted when TOML asks for it. */
function renderTomlKeySegment(segment: string): string {
  return BARE_TOML_KEY.test(segment) ? segment : JSON.stringify(segment)
}

const unsupported = () => new Error('이 설정은 안전하게 부분 변경할 수 없습니다. 설정 → 고급에서 runtime.toml 원문을 확인하세요.')

function table(value: unknown): value is TomlTable {
  return !!value && typeof value === 'object' && !Array.isArray(value) && !(value instanceof Date)
}

function documentOf(text: string) {
  try {
    return parse(text, { integersAsBigInt: 'asNeeded', unsafeKeyBehaviour: 'throw' })
  } catch {
    // TOML parser messages include source lines. Do not put them in notices or logs.
    throw unsupported()
  }
}

export function antigravityClients(text: string): ReadonlyMap<string, string | null> {
  const providers = documentOf(text).providers
  const clients = new Map<string, string | null>()
  if (table(providers)) for (const [id, p] of Object.entries(providers)) {
    if (table(p) && p.protocol === 'acp' && p.driver === 'antigravity') {
      clients.set(id, typeof p.effort === 'string' ? p.effort : null)
    }
  }
  return clients
}

function section(file: TomlTable, id: string, create = false): TomlTable {
  let node = file
  for (const part of ['runtime', 'addon_exact_lanes', id]) {
    if (part === '__proto__' || part === 'constructor' || !part) throw unsupported()
    if (!Object.hasOwn(node, part)) {
      if (!create) return {}
      node[part] = {}
    }
    const next = node[part]
    if (!table(next)) throw unsupported()
    node = next
  }
  return node
}

function hasDefaultOrder(file: TomlTable) {
  const runtime = file.runtime
  return table(runtime) && typeof runtime.default === 'string' && table(runtime.orders)
    && Object.hasOwn(runtime.orders, runtime.default)
}

function readRoute(node: TomlTable, output: string, followsDefault: boolean): RoleRoute | null {
  if (!Object.hasOwn(node, output)) return null
  const row = node[output]
  if (!table(row)) throw unsupported()
  const { slots = [], max_output_tokens: budget, enabled = true } = row
  if (!Array.isArray(slots) || !slots.every((s): s is string => typeof s === 'string' && !!s.trim())
    || typeof enabled !== 'boolean'
    || (budget !== undefined && (typeof budget !== 'number' || !Number.isSafeInteger(budget) || budget < 1))) throw unsupported()
  const steps = Object.hasOwn(row, 'steps')
  if (steps && (!Array.isArray(row.steps) || !row.steps.length || Object.hasOwn(row, 'slots'))) throw unsupported()
  const order = steps ? 'steps' : followsDefault && !slots.length ? 'default' : undefined
  return { output, slots, enabled, ...(order ? { order } : {}), ...(budget !== undefined ? { budget } : {}) }
}

export function readRoles(text: string, id: string, outputs: readonly string[], admitted?: ReadonlyMap<string, readonly string[]>) {
  const file = documentOf(text)
  const node = section(file, id)
  const followsDefault = hasDefaultOrder(file)
  const routes = new Map<string, RoleRoute>()
  for (const name of outputs) {
    const route = readRoute(node, name, followsDefault)
    if (route) routes.set(name, route.order ? { ...route, slots: admitted?.get(name) ?? [] } : route)
  }
  return routes
}

// Keep notes inside a multiline list even when a fallback is removed. Never
// treat a # inside a quoted slot name as an operator comment.
function slotArray(source: string, slots: readonly string[]) {
  if (!source.includes('#')) return JSON.stringify(slots)
  const notes: string[] = []
  for (const [token] of source.matchAll(/"{3}|'{3}|"(?:\\[^\r\n]|[^"\\\r\n])*"|'[^'\r\n]*'|#[^\r\n]*/g)) {
    if (token === "'".repeat(3) || token === '"'.repeat(3)) throw unsupported()
    if (token.startsWith('#')) notes.push(token)
  }
  if (!notes.length) return JSON.stringify(slots)
  const nl = source.includes('\r\n') ? '\r\n' : '\n'
  return ['[', ...notes.map(note => '  ' + note), ...slots.map(slot => '  ' + JSON.stringify(slot) + ','), ']'].join(nl)
}

function replaceSlots(source: string, id: string, output: string, slots: readonly string[]) {
  // Match a dedicated table, including quoted keys. Refuse inline tables rather
  // than regenerating a file that may contain comments and unrelated secrets.
  const heads = [...source.matchAll(/^[ \t]*\[[^\r\n]*$/gm)]
  const matching = heads.filter(([header]) => {
    if (!header.includes('addon_exact_lanes')) return false
    try {
      const parsed = documentOf(header)
      return Object.hasOwn(section(parsed, id), output)
    } catch { return false }
  })
  if (matching.length !== 1) throw unsupported()
  const start = matching[0]!.index! + matching[0]![0].length
  const end = heads.find(head => head.index! >= start)?.index ?? source.length
  const block = source.slice(start, end)
  const field = /^[ \t]*(?:slots|"slots"|'slots')[ \t]*=[ \t]*(?=\[)/m.exec(block)
  if (!field) throw unsupported()
  const offset = field.index + field[0].length
  // A closing bracket inside a comment or string cannot complete a TOML array.
  for (const match of block.slice(offset).matchAll(/\][ \t]*(?=#|$)/gm)) {
    const last = offset + match.index! + 1
    try {
      if (!Array.isArray(documentOf('value = ' + block.slice(offset, last)).value)) continue
    } catch { continue }
    return source.slice(0, start + offset) + slotArray(block.slice(offset, last), slots) + source.slice(start + last)
  }
  throw unsupported()
}

interface ClientSlot {
  readonly id: string
  readonly provider_id: string
  readonly binding_table_key?: string | null
  readonly exact_slot_kind?: string
}

export interface SeatLimit {
  readonly provider: string
  readonly binding: string
  readonly limit: number
  readonly id: string
}

function maxConcurrent(row: unknown) {
  if (!table(row) || !Object.hasOwn(row, 'max-concurrent')) return undefined
  const value = row['max-concurrent']
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 1) throw unsupported()
  return value
}

// Only the CLI bindings materialized by the runtime contribute to an
// account's capacity. An inactive table can still be present on disk.
function sharedLimits(doc: TomlTable, catalog: readonly ClientSlot[]) {
  const limits = new Map<string, Set<number>>()
  for (const { binding_table_key: key, provider_id: id, exact_slot_kind: kind } of catalog) {
    if (kind !== 'cli' || !key) continue
    const account = doc[id]
    const row = table(account) && Object.hasOwn(account, key) ? account[key] : undefined
    if (!table(row) || row.enabled === false) continue
    const value = maxConcurrent(row)
    if (value === undefined) continue
    const declared = limits.get(id) ?? new Set<number>()
    declared.add(value)
    limits.set(id, declared)
  }
  return limits
}

/** Runtime_toml.with_account_limit also covers clients generated from orders,
 * which have no binding table. Never synthesize one or change a whole account. */
function bindingWithoutLimit(doc: TomlTable, rt: ClientSlot, shared: ReturnType<typeof sharedLimits>) {
  if (rt.exact_slot_kind !== 'cli') return null
  const provider = rt.provider_id
  if (!provider || !rt.id.startsWith(provider + '.')) throw unsupported()
  const inherited = maxConcurrent(table(doc.providers) ? doc.providers[provider] : undefined)
  const account = doc[provider]
  // A model and its binding can have different table names. Only the
  // runtime knows which binding was expanded to produce this connection.
  const binding = rt.binding_table_key
  if (!binding) return inherited === undefined ? 'account_required' as const : null
  const row = table(account) && Object.hasOwn(account, binding) ? account[binding] : undefined
  if (table(row) && row.enabled === false) return 'account_required' as const
  const declared = maxConcurrent(row)
  if (inherited !== undefined && declared !== undefined && inherited !== declared) throw unsupported()
  if (inherited !== undefined || declared !== undefined) return null
  if (!table(account) || !table(row)) return 'account_required' as const
  // Offer a binding only when we can preview a limit already declared by
  // its account. Never invent a limit or select between conflicting limits.
  const limits = shared.get(provider)
  if (limits?.size !== 1) return 'account_required' as const
  return { provider, binding, limit: [...limits][0]! }
}

export function clientsNeedingAccountLimit(text: string, clients: readonly ClientSlot[]) {
  const file = documentOf(text)
  const limits = sharedLimits(file, clients)
  return new Set(clients.filter(rt => bindingWithoutLimit(file, rt, limits) === 'account_required').map(rt => rt.id))
}

export function missingLimits(text: string, clients: readonly ClientSlot[], catalog = clients): SeatLimit[] {
  const doc = documentOf(text)
  const limits = sharedLimits(doc, catalog)
  const changes = new Map<string, SeatLimit>()
  for (const rt of clients) {
    const change = bindingWithoutLimit(doc, rt, limits)
    if (change === 'account_required') {
      throw new RoleError(`${rt.provider_id} 계정의 동시 실행 한도를 모델 화면의 「한 번에 부르는 수」에서 먼저 정하세요.`)
    }
    if (!change) continue
    const { provider, binding, limit } = change
    changes.set(JSON.stringify([provider, binding]), { provider, binding, limit, id: rt.id })
  }
  return [...changes.values()]
}

function addLimit(text: string, file: TomlTable, change: SeatLimit): string {
  const { provider, binding, limit } = change
  const account = file[provider]
  if (!table(account) || !Object.hasOwn(account, binding)) throw unsupported()
  const row = account[binding]
  if (!table(row) || Object.hasOwn(row, 'max-concurrent')
    || (table(file.providers) && maxConcurrent(file.providers[provider]) !== undefined)) throw unsupported()
  const matches = [...text.matchAll(/^[ \t]*\[[^\r\n]*$/gm)].filter(([header]) => {
    if (!header.includes(provider)) return false
    try {
      const value = documentOf(header)[provider]
      return table(value) && table(value[binding]) && !Object.keys(value[binding]).length
    } catch { return false }
  })
  if (matches.length !== 1) throw unsupported()
  const end = matches[0]!.index! + matches[0]![0].length
  // The source inserts the limit first. Keep that order in the independently
  // serialized expectation, including when this binding already has efforts.
  account[binding] = { 'max-concurrent': limit, ...row }
  return text.slice(0, end) + (text.includes('\r\n') ? '\r\n' : '\n') + 'max-concurrent = ' + limit + text.slice(end)
}

/** Reparse and verify all unrelated fields, including account capacity. */
export function writeRoles(text: string, id: string, allowed: readonly string[], edits: readonly RouteEdit[], limits: readonly SeatLimit[] = []): string {
  const expected = documentOf(text)
  const node = section(expected, id, !!edits.length)
  const followsDefault = hasDefaultOrder(expected)
  const seen = new Set<string>()
  let next = text
  for (const edit of edits) {
    const { output, primary, slots } = edit
    if (!allowed.includes(output) || !allowed.includes(primary) || !/^[a-z][a-z0-9_]*$/.test(output)
      || seen.has(output) || !slots.length || new Set(slots).size !== slots.length || slots.some(s => !s.trim())) throw unsupported()
    seen.add(output)
    const original = readRoute(node, output, followsDefault)
    if (original?.order) throw unsupported()
    if (original && !original.enabled) throw new Error('꺼 둔 역할은 설정 → 고급의 runtime.toml 원문에서 먼저 켜세요.')
    if (original && sameSlots(original.slots, slots)) continue
    if (original) {
      next = replaceSlots(next, id, output, slots)
      const row = node[output]
      if (!table(row)) throw unsupported()
      row.slots = [...slots]
    } else {
      const reserve = readRoute(node, primary, followsDefault)?.budget
      const lines = ['[runtime.addon_exact_lanes.' + renderTomlKeySegment(id) + '.' + output + ']', 'slots = ' + JSON.stringify(slots)]
      if (reserve) lines.push('max_output_tokens = ' + reserve)
      const nl = text.includes('\r\n') ? '\r\n' : '\n'
      next += (next.endsWith(nl) ? nl : nl + nl) + lines.join(nl) + nl
      node[output] = { slots: [...slots], ...(reserve ? { max_output_tokens: reserve } : {}) }
    }
  }
  for (const limit of limits) {
    if (!edits.some(edit => edit.slots.includes(limit.id))) throw unsupported()
    next = addLimit(next, expected, limit)
  }
  if (stringify(documentOf(next)) !== stringify(expected)) throw unsupported()
  return next
}

export function sameSlots(a: readonly string[], b: readonly string[]) {
  return a.length === b.length && a.every((s, i) => s === b[i])
}
