// What the stand-in for the model says to one request. All of it is read from the
// request, so that a request which masc sends twice gets the same answer twice.
import { DESIGN_TOOLS, type Scene } from './script.ts'

export interface Message { readonly role: string; readonly content?: unknown; readonly tool_call_id?: string }
export interface Offered { readonly function: { readonly name: string; readonly description?: string } }
export interface Asked {
  readonly messages?: readonly Message[]; readonly tools?: readonly Offered[]; readonly stream?: boolean
  readonly response_format?: { readonly type: string; readonly json_schema?: { readonly name?: string; readonly schema?: Schema } }
}
interface Call { readonly id: string; readonly name: string; readonly args: object }
export type Answer = { readonly say: string; /** The tool that it was not given. */ readonly lacks?: string } | { readonly call: Call }

export const textOf = (content: unknown): string => typeof content === 'string' ? content
  : Array.isArray(content) ? content.map((piece: { readonly text?: unknown }) => (typeof piece.text === 'string' ? piece.text : '')).join('\n') : ''
export const said = (asked: Asked, role: string) => (asked.messages ?? []).filter(message => message.role === role)

// -- A Keeper's turn. --

/** A tool that is still at work says so, and that the same call is to be sent again. */
const LATER = /Send the same call again|The same call shows it later/
const MOST_TRIES = 12
export const isLater = (told: string): boolean => LATER.test(told)

export function next(asked: Asked, scene: Scene): Answer {
  const told = new Map(said(asked, 'tool').map(({ tool_call_id = '', content }) => [tool_call_id, textOf(content)]))
  const offered = new Set((asked.tools ?? []).map(tool => tool.function.name)), answers: string[] = []
  const words = said(asked, 'user').map(({ content }) => textOf(content)).findLast(text => text.includes(scene.starts)) ?? ''
  for (const [i, { tool, args }] of scene.steps.entries()) {
    for (let turn = 1; turn <= MOST_TRIES; turn++) {
      const id = `${scene.name}-${i + 1}-${turn}`, answer = told.get(id)
      if (answer !== undefined && LATER.test(answer)) continue
      if (answer !== undefined) { answers[i] = answer; break }
      if (offered.has(tool)) return { call: { id, name: tool, args: typeof args === 'function' ? args({ answers, words }) : args } }
      const load = `${scene.name}-${i + 1}-load`
      if (!told.has(load)) return { call: { id: load, name: 'keeper_tool_search', args: { names: DESIGN_TOOLS } } }
      return { say: `${tool} 도구가 없어서 멈췄습니다.`, lacks: `${tool}; it was told: ${told.get(load)?.slice(0, 300) ?? ''}` }
    }
  }
  return { say: scene.says }
}

// -- The jobs that masc gives a model beside the Keepers, such as judging a call. They get the plainest answer that fits. --

interface Schema { readonly [word: string]: unknown }
const AGREES = /^(approve|allow|accept|yes|ok|low|none)/i

/** The plainest value that fits a schema. */
export function fill(schema: Schema, whole: Schema = schema): unknown {
  const at = typeof schema['$ref'] === 'string' ? schema['$ref'].split('/').slice(1) : undefined
  if (at) return fill(at.reduce<Schema>((from, name) => (from[name] ?? {}) as Schema, whole), whole)
  if ('const' in schema) return schema['const']
  if (Array.isArray(schema['enum'])) return schema['enum'].find(one => AGREES.test(String(one))) ?? schema['enum'][0]
  for (const word of ['anyOf', 'oneOf', 'allOf']) if (Array.isArray(schema[word])) return fill((schema[word] as Schema[])[0] ?? {}, whole)
  const type = Array.isArray(schema['type']) ? schema['type'].find(one => one !== 'null') : schema['type']
  switch (type) {
    case 'object': return Object.fromEntries(Object.entries((schema['properties'] ?? {}) as Record<string, Schema>).map(([name, of]) => [name, fill(of, whole)]))
    case 'array': return Number(schema['minItems'] ?? 0) > 0 ? [fill((schema['items'] ?? {}) as Schema, whole)] : []
    case 'integer': case 'number': return Number(schema['minimum'] ?? 0)
    case 'boolean': return true
    case 'null': return null
    default: return 'This is a stand-in for a model.'
  }
}
