// Validates the shape of SheetEdit inputs before they reach `nodes.ts`.
// Shared by the CLI (`cli.ts`) and the protocol reader (`serve/questions.ts`).
import type { SheetEdit } from './protocol.ts'

const PLACES = ['before', 'after', 'first', 'last'] as const
type Place = (typeof PLACES)[number]

const isPlace = (value: unknown): value is Place => PLACES.some(p => p === value)

const asText = (value: unknown, at: string, fail: (why: string) => never): string =>
  (typeof value === 'string' ? value : fail(`${at} has to be a text`))

const asPlace = (value: unknown, at: string, fail: (why: string) => never): Place =>
  (isPlace(value) ? value : fail(`${at} has to be ${PLACES.map(p => JSON.stringify(p)).join(' or ')}`))

function checkFields(value: unknown, at: string, allowed: readonly string[], fail: (why: string) => never): ReadonlyMap<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return fail(`${at} has to be an object`)
  const given = new Map(Object.entries(value))
  const odd = [...given.keys()].find(name => !allowed.includes(name))
  if (odd !== undefined) return fail(`${at} has a field "${odd}" that this program does not know`)
  return given
}

function required(given: ReadonlyMap<string, unknown>, name: string, at: string, fail: (why: string) => never): unknown {
  return given.has(name) ? given.get(name) : fail(`${at} has no "${name}"`)
}

export function readSheetEdit(value: unknown, at: string, fail: (why: string) => never): SheetEdit {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return fail(`${at} has to be an object`)
  if ('put' in value) {
    const given = checkFields(value, at, ['put', 'where', 'of'], fail)
    return {
      put: asText(required(given, 'put', at, fail), `${at}.put`, fail),
      where: asPlace(required(given, 'where', at, fail), `${at}.where`, fail),
      of: asText(required(given, 'of', at, fail), `${at}.of`, fail),
    }
  }
  if ('move' in value) {
    const given = checkFields(value, at, ['move', 'where', 'of'], fail)
    return {
      move: asText(required(given, 'move', at, fail), `${at}.move`, fail),
      where: asPlace(required(given, 'where', at, fail), `${at}.where`, fail),
      of: asText(required(given, 'of', at, fail), `${at}.of`, fail),
    }
  }
  if ('remove' in value) {
    const given = checkFields(value, at, ['remove'], fail)
    return { remove: asText(required(given, 'remove', at, fail), `${at}.remove`, fail) }
  }
  const given = checkFields(value, at, ['in', 'old', 'new'], fail)
  return {
    ...(given.has('in') ? { in: asText(given.get('in'), `${at}.in`, fail) } : {}),
    old: asText(required(given, 'old', at, fail), `${at}.old`, fail),
    new: asText(required(given, 'new', at, fail), `${at}.new`, fail),
  }
}

export function readSheetEdits(value: unknown, at: string, fail: (why: string) => never): SheetEdit[] {
  if (!Array.isArray(value)) return fail(`${at} has to be a list`)
  return value.map((item, i) => readSheetEdit(item, `${at}[${i}]`, fail))
}
