// The room that Korean has between two words. Some fonts have a wider space for
// it than for Latin, by a rule that asks for the language. A browser knows that
// from the page. iOS asked for it only from 27 on, so a file that is made for a
// phone has that room as its own.
import { type Font, glyphOf } from '../sfnt.ts'

const RULES = 'GSUB', LOCAL = 'locl', HANGUL = 'hang', KOREAN = 'KOR ', SINGLE = 1, EXTENDED = 7
/** The glyph that Korean has in the place of another. */
function koreanFor({ bytes, tables }: Font, glyph: number): number {
  const rules = tables.get(RULES), at = (from: number) => bytes.readUInt16BE(from)
  if (rules === undefined) return glyph
  /** Where the entry of that name leads, in a list of names and places. */
  const under = (list: number, name: string): number | undefined => { for (let row = list + 2, end = row + 6 * at(list); row < end; row += 6) if (bytes.toString('latin1', row, row + 4) === name) return at(row + 4); return undefined }
  const scripts = rules + at(rules + 4), features = rules + at(rules + 6), lookups = rules + at(rules + 8), script = under(scripts, HANGUL)
  const language = script === undefined ? undefined : under(scripts + script + 2, KOREAN) ?? at(scripts + script)
  if (script === undefined || !language) return glyph
  const asked = scripts + script + language, many = (list: number) => Array.from({ length: at(list) }, (_, i) => at(list + 2 + 2 * i))
  /** Its place among those that a rule is for. */
  const placeIn = (covered: number): number => {
    const count = at(covered + 2)
    if (at(covered) === 1) return Array.from({ length: count }, (_, i) => at(covered + 4 + 2 * i)).indexOf(glyph)
    for (let row = covered + 4, end = row + 6 * count; row < end; row += 6) if (glyph >= at(row) && glyph <= at(row + 2)) return at(row + 4) + glyph - at(row)
    return -1
  }
  for (const feature of many(asked + 4)) {
    const row = features + 2 + 6 * feature
    if (bytes.toString('latin1', row, row + 4) !== LOCAL) continue
    for (const lookup of many(features + at(row + 4) + 2)) {
      const table = lookups + at(lookups + 2 + 2 * lookup), kind = at(table)
      for (const offset of many(table + 4)) {
        const extended = kind === EXTENDED, rule = table + offset + (extended ? bytes.readUInt32BE(table + offset + 4) : 0)
        if ((extended ? at(table + offset + 2) : kind) !== SINGLE) continue
        const place = placeIn(rule + at(rule + 2))
        if (place >= 0) return at(rule) === 1 ? (glyph + bytes.readInt16BE(rule + 4)) & 0xffff : at(rule + 6 + 2 * place)
      }
    }
  }
  return glyph
}

/** The glyph of a space, and how wide Korean has it. None where that is as wide as it is by itself. */
export function koreanSpace(font: Font): { readonly glyph: number; readonly width: number } | undefined {
  const { bytes, tables } = font, widths = tables.get('hmtx'), hhea = tables.get('hhea'), glyph = glyphOf(font, ' ')
  if (widths === undefined || hhea === undefined || !glyph) return undefined
  const told = bytes.readUInt16BE(hhea + 34), widthOf = (one: number) => bytes.readUInt16BE(widths + 4 * Math.min(one, told - 1)), width = widthOf(koreanFor(font, glyph))
  return glyph < told && width !== widthOf(glyph) ? { glyph, width } : undefined
}
