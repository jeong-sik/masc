// What the stand-in for the model says to one request. How far a Keeper has come is read from the request itself:
// the calls that it has made lie there with their answers.
import { DESIGN_TOOLS, KEEPER, type Scene, SCENES } from './script.ts'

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

// -- Whose turn it is, and what about. --

const WHO = /<identity>\s*당신은 (\S+?)이다/
/** The sign with which masc begins what somebody sent to a Keeper. Whatever else stands there is of masc itself. */
const SENT = '§'

export interface Turn { readonly who: string; readonly scene: Scene; /** Its calls are named after it. */ readonly name: string; readonly words: string }
const turns = new Map<string, Turn>()

function begin(who: string, scene: Scene, words: string): Turn {
  const before = [...turns.values()].filter(turn => turn.scene === scene && turn.who === who).length
  const turn = { who, scene, name: scene.often ? `${scene.name}-${who}-${before + 1}` : scene.name, words }
  turns.set(turn.name, turn)
  return turn
}

export const whoIs = (asked: Asked): string => said(asked, 'system').map(({ content }) => WHO.exec(textOf(content))?.[1]).find(name => name !== undefined) ?? KEEPER

/** What the turn is about. The words of a cable are there only in its first request, so the calls tell it afterwards. */
export function turnOf(asked: Asked): Turn | undefined {
  const messages = asked.messages ?? [], last = messages.findLastIndex(({ role }) => role === 'assistant' || role === 'tool'), who = whoIs(asked)
  const news = messages.slice(last + 1).filter(({ role }) => role === 'user').map(({ content }) => textOf(content))
  // Two messages that waited come as one, and the later scene is what they end with.
  const theirs = SCENES.filter(({ who: names = [KEEPER] }) => names.includes(who)), startedBy = (text: string) => theirs.findLast(({ starts }) => text.includes(starts))
  for (const text of news.filter(one => one.startsWith(SENT)).toReversed()) {
    const scene = startedBy(text)
    if (scene) return begin(who, scene, text)
  }
  const { role, tool_call_id: id = '' } = messages[last] ?? { role: 'nobody' }
  if (role === 'tool') return turns.get(id.replace(/-\d+-(\d+|load)$/, ''))
  for (const line of news.flatMap(text => text.split('\n'))) {
    const scene = startedBy(line)
    if (scene?.often) return begin(who, scene, line)
  }
  return undefined
}

// -- What comes next in it. --

/** A tool that is still at work says so, and that the same call is to be sent again. */
const LATER = /Send the same call again|The same call shows it later/
const MOST_TRIES = 12
export const isLater = (told: string): boolean => LATER.test(told)

export function next(asked: Asked, { scene, name, words }: Turn): Answer {
  const told = new Map(said(asked, 'tool').map(({ tool_call_id = '', content }) => [tool_call_id, textOf(content)]))
  const offered = new Set((asked.tools ?? []).map(tool => tool.function.name)), answers: string[] = []
  for (const [i, { tool, args }] of scene.steps.entries()) {
    for (let turn = 1; turn <= MOST_TRIES; turn++) {
      const id = `${name}-${i + 1}-${turn}`, answer = told.get(id)
      if (answer !== undefined && LATER.test(answer)) continue
      if (answer !== undefined) { answers[i] = answer; break }
      if (offered.has(tool)) return { call: { id, name: tool, args: typeof args === 'function' ? args({ answers, words }) : args } }
      const load = `${name}-${i + 1}-load`
      if (!told.has(load)) return { call: { id: load, name: 'keeper_tool_search', args: { names: DESIGN_TOOLS.includes(tool) ? DESIGN_TOOLS : [tool] } } }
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
