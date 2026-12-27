// Writes XML so that no word of a design can break it. PowerPoint offers to
// repair a file with one wrong letter in it, and that throws things away.

declare const WHOLE: unique symbol
/** A piece of XML that is whole in itself. Only this module makes one. */
export type Xml = string & { readonly [WHOLE]: true }

/** Letters that XML has no place for, not even by their number: https://www.w3.org/TR/xml/#charsets. */
const NO_PLACE = /[^\t\n\r\u{20}-\u{d7ff}\u{e000}-\u{fffd}\u{10000}-\u{10ffff}]/gu
const safe = (words: string): string => words.replace(NO_PLACE, '').replace(/[&<>"\t\n\r]/g, c => `&#${c.charCodeAt(0)};`)

export const text = (words: string): Xml => safe(words) as Xml

/** An attribute without a value is left out. */
export function tag(name: string, attributes: Readonly<Record<string, string | number | undefined>> = {}, ...inside: readonly (Xml | undefined)[]): Xml {
  const said = Object.entries(attributes).map(([key, value]) => {
    // DrawingML has whole numbers alone, and what is not one was reckoned wrong.
    if (typeof value === 'number' && !Number.isInteger(value)) throw new Error(`${key} of ${name} is ${value}, which is no whole number`)
    return value === undefined ? '' : ` ${key}="${safe(String(value))}"`
  }).join(''), held = inside.join('')
  return `<${name}${said}${held ? `>${held}</${name}>` : '/>'}` as Xml
}

/** A file of its own. */
export const whole = (root: Xml): Buffer => Buffer.from(`<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n${root}`)
