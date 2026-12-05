// Decides what changes inside one htm template, given what htm-scan found.

import ts from 'typescript'
import { DOM_ATTRIBUTES, DOM_EVENTS, SAME_CHANGE_INPUT_TYPES } from './names.mjs'

const SPREAD = '...'
const DETAIL_LENGTH = 80

/** Splits CSS declarations at each `;` that is outside parentheses and quotes. */
function declarations(/** @type {string} */ css) {
  /** @type {string[]} */
  const found = []
  let depth = 0
  let quote = ''
  let start = 0
  for (let index = 0; index < css.length; index++) {
    const char = css[index]
    if (quote) {
      if (char === quote) quote = ''
    } else if (char === '"' || char === "'") {
      quote = char
    } else if (char === '(') {
      depth += 1
    } else if (char === ')') {
      depth -= 1
    } else if (char === ';' && depth === 0) {
      found.push(css.slice(start, index))
      start = index + 1
    }
  }
  found.push(css.slice(start))
  return found
}

/** `color: red; --gap: 2px` -> `${{ color: 'red', '--gap': '2px' }}`, or null when a declaration has no `property: value` shape. */
function styleObject(/** @type {string} */ css) {
  /** @type {string[]} */
  const entries = []
  for (const declaration of declarations(css)) {
    const text = declaration.trim()
    if (text === '') continue
    const colon = text.indexOf(':')
    if (colon < 1) return null
    const property = text.slice(0, colon).trim()
    const value = text.slice(colon + 1).trim().replace(/\\/g, '\\\\').replace(/'/g, "\\'")
    // React takes custom properties as written and every other property in camelCase.
    const key = property.startsWith('--') ? `'${property}'` : property.replace(/-([a-z])/g, (_, letter) => letter.toUpperCase())
    entries.push(`${key}: '${value}'`)
  }
  return entries.length > 0 ? `\${{ ${entries.join(', ')} }}` : null
}

/**
 * @param {object} input
 * @param {import('./htm-scan.mjs').Element[]} input.elements
 * @param {ts.Expression[]} input.holes
 * @param {string} input.source
 * @param {{ start: number, end: number, text: string }[]} input.edits
 * @param {(pos: number, kind: string, detail: string) => void} input.report
 * @param {(name: string) => void} input.countDom
 * @param {(name: string) => void} input.countComponent
 */
export function templateEdits({ elements, holes, source, edits, report, countDom, countComponent }) {
  for (const element of elements) {
    if (element.tag === null) {
      // A component decides what its own props are called; only count the names that would matter on a DOM node.
      for (const attr of element.attrs) {
        if (attr.name in DOM_ATTRIBUTES || attr.name in DOM_EVENTS) countComponent(attr.name)
      }
      continue
    }
    const where = element.attrs[0]?.nameEnd ?? holes[0]?.pos ?? 0
    if (element.tag.includes('-')) {
      report(where, 'custom-element', `<${element.tag}>`)
      continue
    }
    for (let index = 0; index < element.spreads.length; index++) countDom(SPREAD)

    const names = new Set(element.attrs.map((attr) => attr.name))
    const staticType = element.attrs.find((attr) => attr.name === 'type' && attr.holes.length === 0)?.staticText
    for (const attr of element.attrs) {
      const next = DOM_ATTRIBUTES[attr.name] ?? DOM_EVENTS[attr.name]
      const name = next ?? attr.name
      countDom(name)
      if (next !== undefined) {
        if (names.has(next)) report(attr.nameEnd, 'duplicate', `<${element.tag}> has both ${attr.name} and ${next}`)
        else if (attr.nameStart < 0) report(attr.nameEnd, 'broken-name', `${attr.name} is not one run of source text`)
        else edits.push({ start: attr.nameStart, end: attr.nameEnd, text: next })
      }

      if (attr.name === 'onFocus' || attr.name === 'onBlur') {
        report(attr.nameEnd, 'focus-bubbles', `<${element.tag} ${attr.name}> did not hear its children in Preact and does in React`)
      }
      if (attr.name === 'onChange' && (element.tag === 'textarea'
        || (element.tag === 'input' && !SAME_CHANGE_INPUT_TYPES.has(staticType ?? '')))) {
        report(attr.nameEnd, 'onChange', `<${element.tag} type=${staticType ?? '?'}> fired on commit in Preact and fires on every edit in React`)
      }
      if (name !== 'style' || attr.bare) continue

      if (attr.holes.length === 0) {
        const object = styleObject(attr.staticText)
        if (object === null) report(attr.nameEnd, 'style-string', attr.staticText.slice(0, DETAIL_LENGTH))
        else edits.push({ start: attr.valueStart, end: attr.valueEnd, text: object })
        continue
      }
      const expression = attr.holes.length === 1 && attr.staticText === '' ? holes[attr.holes[0] - 1] : undefined
      if (expression === undefined || ts.isStringLiteralLike(expression) || ts.isTemplateExpression(expression)) {
        report(attr.nameEnd, 'style-string', source.slice(attr.valueStart, attr.valueStart + DETAIL_LENGTH))
      } else if (!ts.isObjectLiteralExpression(expression)) {
        // A variable or a call: its value may be an object or a string. Listed so each is read once.
        report(attr.nameEnd, 'style-expression', expression.getText().slice(0, DETAIL_LENGTH))
      }
    }
  }
}
