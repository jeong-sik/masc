/**
 * How the arguments of a request under review are read for a person: every key, in the order it was sent, and
 * no value that looks like another one. Only the line breaks that end a string are left out. What does not fit
 * returns null, and the caller shows the JSON itself.
 */

import { parseTree, type Node, type ParseError } from 'jsonc-parser'
import {
  argumentFields,
  argumentLabels,
  argumentToken,
  drawnText,
  hasPlainKeys,
  readsAsAnother,
  withCodes,
} from '../../components/common/approval-payload-view'
import { html } from '../../lib/html'

export { argumentFields, argumentLabels, argumentToken, drawnText, hasPlainKeys }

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
