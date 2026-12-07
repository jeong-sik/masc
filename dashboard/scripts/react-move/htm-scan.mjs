// Reads an htm template the way htm's own parser does (htm/src/build.mjs) and
// reports where each opening tag's attributes sit in the source text.
//
// The mode numbers and the order of the branches below follow build.mjs line
// for line. htm compares modes numerically (`mode < MODE_PROP_SET`), so the
// numbers are part of its grammar.

const SLASH = 0
const TEXT = 1
const WHITESPACE = 2
const TAGNAME = 3
const COMMENT = 4
const PROP_SET = 5
const PROP_APPEND = 6

/**
 * @typedef {object} Attribute
 * @property {string} name
 * @property {number} nameStart  source offset, or -1 when the name is not one unbroken run of source text
 * @property {number} nameEnd
 * @property {boolean} bare      `<input disabled>`: no `=`, htm passes `true`
 * @property {number} valueStart source offset just after `=`; -1 for a bare attribute
 * @property {number} valueEnd
 * @property {string} staticText the value's literal text with quotes removed
 * @property {number[]} holes    indexes of the `${…}` holes that make up the value
 *
 * @typedef {object} Element
 * @property {string | null} tag null when the tag is a `${Component}` hole
 * @property {number} tagHole    index of that hole, or 0
 * @property {Attribute[]} attrs
 * @property {number[]} spreads  indexes of `...${props}` holes
 */

/**
 * @param {{ text: string, offset: number }[]} parts raw text between holes, in order, with source offsets
 * @returns {Element[]} one entry per opening tag
 */
export function scanTemplate(parts) {
  /** @type {Element[]} */
  const elements = []
  let mode = TEXT
  let buffer = ''
  let bufferStart = -1
  let bufferEnd = -1
  let unbroken = true
  let quote = ''
  /** @type {Element} */
  let element = { tag: '', tagHole: 0, attrs: [], spreads: [] }
  /** @type {Attribute | null} */
  let open = null

  const push = (/** @type {string} */ char, /** @type {number} */ pos) => {
    if (buffer === '') {
      bufferStart = pos
      unbroken = true
    } else if (pos !== bufferEnd) {
      unbroken = false
    }
    buffer += char
    bufferEnd = pos + 1
  }
  const nameSpan = () => ({ nameStart: unbroken ? bufferStart : -1, nameEnd: bufferEnd })
  const endValue = (/** @type {number} */ pos) => {
    if (open) open.valueEnd = pos
    open = null
  }

  const commit = (/** @type {number} */ hole) => {
    if (mode === TAGNAME && (hole || buffer)) {
      element = { tag: hole ? null : buffer, tagHole: hole, attrs: [], spreads: [] }
      elements.push(element)
      mode = WHITESPACE
    } else if (mode === WHITESPACE && buffer === '...' && hole) {
      element.spreads.push(hole)
    } else if (mode === WHITESPACE && buffer && !hole) {
      element.attrs.push({
        name: buffer, ...nameSpan(), bare: true, valueStart: -1, valueEnd: -1, staticText: '', holes: [],
      })
    } else if (mode >= PROP_SET && open) {
      if (buffer || (!hole && mode === PROP_SET)) {
        open.staticText += buffer
        mode = PROP_APPEND
      }
      if (hole) {
        open.holes.push(hole)
        mode = PROP_APPEND
      }
    }
    buffer = ''
  }

  parts.forEach(({ text, offset }, index) => {
    if (index) {
      if (mode === TEXT) commit(0)
      commit(index)
    }
    for (let j = 0; j < text.length; j++) {
      const char = text[j]
      const pos = offset + j
      if (mode === TEXT) {
        if (char === '<') {
          commit(0)
          mode = TAGNAME
        } else {
          push(char, pos)
        }
      } else if (mode === COMMENT) {
        if (buffer === '--' && char === '>') {
          mode = TEXT
          buffer = ''
        } else {
          buffer = char + buffer[0]
        }
      } else if (quote) {
        if (char === quote) quote = ''
        else push(char, pos)
      } else if (char === '"' || char === "'") {
        quote = char
      } else if (char === '>') {
        commit(0)
        endValue(pos)
        mode = TEXT
      } else if (mode === SLASH) {
        // htm ignores everything up to the end of a closing tag.
      } else if (char === '=') {
        mode = PROP_SET
        open = {
          name: buffer, ...nameSpan(), bare: false, valueStart: pos + 1, valueEnd: -1, staticText: '', holes: [],
        }
        element.attrs.push(open)
        buffer = ''
      } else if (char === '/' && (mode < PROP_SET || text[j + 1] === '>')) {
        commit(0)
        endValue(pos)
        mode = SLASH
      } else if (char === ' ' || char === '\t' || char === '\n' || char === '\r') {
        commit(0)
        endValue(pos)
        mode = WHITESPACE
      } else {
        push(char, pos)
      }
      if (mode === TAGNAME && buffer === '!--') mode = COMMENT
    }
  })
  commit(0)
  return elements
}
