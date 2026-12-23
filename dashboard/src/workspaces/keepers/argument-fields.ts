/**
 * How the arguments of a request under review are read for a person: every key, in the order it was sent, and
 * no value that looks like another one. What does not fit returns null, and the caller shows the JSON itself.
 */

import { parseTree, type Node, type ParseError } from 'jsonc-parser'
import { html } from '../../lib/html'

export const argumentLabels: ReadonlyMap<string, string> = new Map([
  ['channel', '채널'], ['channel_id', '채널 ID'], ['text', '내용'], ['thread_ts', '스레드'],
  ['owner', '소유자'], ['repo', '저장소'], ['branch', '브랜치'], ['path', '경로'],
  ['title', '제목'], ['subject', '제목'], ['body', '본문'], ['message', '메시지'],
  ['to', '받는 사람'], ['cc', '참조'], ['bcc', '숨은 참조'], ['query', '쿼리'], ['secret', '민감값'],
])

const PLAIN_KEY = /^[a-zA-Z_][\w.-]*$/u

/** The object's fields. Null for a duplicate key, so that a request being reviewed never loses one. */
export function argumentFields(node?: Node): ReadonlyMap<string, Node> | null {
  if (node?.type !== 'object') return null
  const result = new Map<string, Node>()
  for (const property of node.children ?? []) {
    const [key, value] = property.children ?? []
    if (typeof key?.value !== 'string' || !value || result.has(key.value)) return null
    result.set(key.value, value)
  }
  return result
}

/** Whether every key can stand as a label. */
export const hasPlainKeys = (args: ReadonlyMap<string, Node>): boolean =>
  args.size > 0 && [...args.keys()].every((key) => PLAIN_KEY.test(key))

/** A string a person could take for another value: padded, empty, or spelled like a JSON scalar or container. */
const looksLikeAnother = (value: string): boolean =>
  value === '' || value !== value.trim() || /^(?:null|true|false|-?\d|\[|\{)/u.test(value)

/** The value as sent: a string without its quotes when it has no escape, anything else as its JSON bytes. */
export function argumentToken(source: string, node: Node): string {
  const raw = source.slice(node.offset, node.offset + node.length)
  return node.type === 'string' && !looksLikeAnother(node.value) && raw.slice(1, -1) === node.value ? node.value : raw
}

// A character that takes no ink or turns the text around. The line breaks and tabs of a message are not among them.
const UNSEEN = /[^\P{C}\n\t]|[\u2028\u2029]/gu
// The joiner inside one emoji, such as a person at a laptop.
const EMOJI_JOINER = /(?<=\p{Extended_Pictographic}[\ufe0f\u{1f3fb}-\u{1f3ff}]?)\u200d(?=\p{Extended_Pictographic})/gu

const hasUnseen = (text: string): boolean => text.replace(EMOJI_JOINER, '').search(UNSEEN) >= 0

/** JSON bytes with an unseen character written as its code. JSON allows most of them to stand unescaped. */
const seenJson = (json: string): string =>
  json.replace(UNSEEN, (char) => `\\u{${char.codePointAt(0)!.toString(16)}}`)

/** The value as a person reads it: a string with its line breaks, tabs and quotes drawn, anything else as its JSON.
 *  A string that looks like another value, or holds a character that could not be seen, stays JSON too. */
function readableValue(source: string, node: Node): string {
  if (node.type === 'string') {
    const text = (node.value as string).replace(/\n+$/, '')
    if (!looksLikeAnother(text) && !hasUnseen(text)) return text
  }
  return seenJson(source.slice(node.offset, node.offset + node.length))
}

/** The arguments of one call as rows, for `ApprovalInputPreview`, which keeps the JSON itself one click away. */
export function formatCallArguments(masked: string) {
  const errors: ParseError[] = []
  const args = argumentFields(parseTree(masked, errors, { disallowComments: true }))
  if (!args || errors.length > 0 || !hasPlainKeys(args)) return null
  return html`<dl className="kp-call-args">${[...args].map(([key, node]) => html`<div key=${key} data-field=${key}>
    <dt>${argumentLabels.get(key) ?? html`<code>${key}</code>`}</dt>
    <dd><bdi>${readableValue(masked, node)}</bdi></dd>
  </div>`)}</dl>`
}
