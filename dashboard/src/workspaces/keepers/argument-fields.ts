/**
 * How the arguments of a request under review are read for a person: every key, in the order it was sent, and
 * no value that looks like another one. Only the line breaks that end a string are left out. What does not fit
 * returns null, and the caller shows the JSON itself.
 */

import { parseTree, type Node, type ParseError } from 'jsonc-parser'
import type { ReactNode } from 'react'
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

const PICTURE = String.raw`(?:\p{Extended_Pictographic}|\p{Regional_Indicator}{2})[\ufe0e\ufe0f\u{1f3fb}-\u{1f3ff}]?`
const EMOJI = String.raw`${PICTURE}(?:\u200d${PICTURE})*|[0-9#*]\ufe0f\u20e3`
// A character that takes no ink or turns the text around. The line breaks and tabs of a message are not among them.
const UNSEEN = String.raw`[^\P{C}\n\t]|[\p{Default_Ignorable_Code_Point}\u2028\u2029\u2800]`
// The joiners and selectors inside one emoji are part of its picture, so an emoji is matched whole and first.
const EMOJI_OR_UNSEEN = new RegExp(`(${EMOJI})|(?:${UNSEEN})`, 'gu')

/** The text with each unseen character written as its code. JSON lets most of them stand unescaped. */
const withCodes = (text: string): string =>
  text.replace(EMOJI_OR_UNSEEN, (char, emoji?: string) => emoji ?? `\\u{${char.codePointAt(0)!.toString(16)}}`)

// Blank enough to push what follows it out of the card: three blank lines, or forty spaces. The indentation of the
// line after a gap is not part of it.
const LONG_GAP = /((?:[^\S\n]*\n){4,}|[^\S\n]{40,})/

/** A gap's length. What follows blank lines still starts a line: after `# comment` it would read as part of it. */
function gapNote(gap: string, key: number): ReactNode {
  const lineBreaks = gap.split('\n').length - 1
  return lineBreaks === 0
    ? html`<em key=${key} className="kp-call-gap">빈칸 ${gap.length}자</em>`
    : html`<em key=${key} className="kp-call-gap">${'\n'}빈 줄 ${lineBreaks - 1}개${'\n'}</em>`
}

/** Text of a request as a person can check it: nothing in it is unseen, and a long gap says how long it is. */
export function drawnText(text: string): ReactNode {
  const parts = withCodes(text).split(LONG_GAP)
  if (parts.length === 1) return parts[0]
  // `split` puts what the group matched at the odd places.
  return parts.map((part, i) => (i % 2 === 0 ? part : gapNote(part, i)))
}

/** Whether a string, drawn without its quotes, could be taken for another value: padded, empty, quoted, or JSON. */
function readsAsAnother(text: string): boolean {
  if (text === '' || text !== text.trim() || /^".*"$/su.test(text)) return true
  try {
    JSON.parse(text)
    return true
  } catch {
    return false
  }
}

/** The value as a person reads it: a string with its line breaks, tabs and quotes drawn, anything else as its JSON.
 *  A string that reads as another value, or holds an unseen character, stays JSON too. */
function readableValue(source: string, node: Node): string {
  if (node.type === 'string') {
    const text = (node.value as string).replace(/(?<!\n)\n+$/, '')
    if (!readsAsAnother(text) && withCodes(text) === text) return text
  }
  return source.slice(node.offset, node.offset + node.length)
}

/** The arguments of one call as rows, for `ApprovalInputPreview`, which keeps the JSON itself one click away. */
export function formatCallArguments(masked: string) {
  const errors: ParseError[] = []
  const args = argumentFields(parseTree(masked, errors, { disallowComments: true }))
  if (!args || errors.length > 0) return null
  if (args.size === 0) return html`<p className="kp-call-none">함께 보내는 값이 없습니다.</p>`
  if (!hasPlainKeys(args)) return null
  return html`<dl className="kp-call-args">${[...args].map(([key, node]) => html`<div key=${key} data-field=${key}>
    <dt>${argumentLabels.get(key)} <code>${key}</code></dt>
    <dd><bdi>${drawnText(readableValue(masked, node))}</bdi></dd>
  </div>`)}</dl>`
}
