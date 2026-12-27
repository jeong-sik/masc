// Which fonts drew the words of a draft, held against those that its styles ask for.
import type { Drawn } from './eyes/look.ts'
import { families } from './faces.ts'
import type { CustomFontReport, FontLoadStatus } from './fonts.ts'

export interface Font {
  readonly asked: string
  readonly drew: string
  /** Browser-used platform families for words requesting this family, ordered by glyph count. */
  readonly used?: readonly string[]
  /** Its letters are inside the page, so it looks the same everywhere. */
  readonly carried: boolean
  /** Somebody wrote its name. Any other is what a browser takes for words that no style gives a font. */
  readonly named: boolean
  /** Load status when resolved from uploaded custom/brand font assets. */
  readonly status?: FontLoadStatus
  /** Diagnostic detail for corrupt, partial_fallback, or partial_hangul_fallback custom fonts. */
  readonly detail?: string
}

const SYSTEM = /^(-apple-system|blinkmacsystemfont|system-ui|ui-\w+(-\w+)?|serif|sans-serif|monospace|cursive|fantasy|math|emoji)$/i

const same = (asked: string, drew: string) => {
  const plain = (name: string) => name.toLowerCase().replace(/[\s_-]/g, '')
  return plain(drew).startsWith(plain(asked)) || plain(asked).startsWith(plain(drew))
}

/**
 * Classifies a custom/brand font family by combining static font-load status
 * with the platform font families actually reported by the browser.
 * Cleanly distinguishes `loaded`, `partial_fallback`, `partial_hangul_fallback`, and `corrupt`.
 */
export function classifyCustomFontUsage(
  asked: string,
  drew: readonly string[],
  report: CustomFontReport,
): { readonly status: FontLoadStatus; readonly drew: string; readonly used: readonly string[]; readonly detail?: string } {
  const own = drew.find(d => same(asked, d))
  const others = drew.filter(d => !same(asked, d))
  if (report.status === 'corrupt') {
    return {
      status: 'corrupt',
      drew: drew[0] ?? '',
      used: drew,
      ...(report.detail === undefined ? {} : { detail: report.detail }),
    }
  }
  if (own === undefined) {
    // A valid custom font that covered 0 glyphs of the requested text (e.g. a
    // Latin-only font on Hangul-only text, or a Hangul-only font on Latin-only
    // text) leaves Chromium rendering exclusively with the fallback family.
    // Keep this distinct from corrupt font load failure.
    if (
      (report.status === 'partial_hangul_fallback' || report.status === 'partial_fallback')
      && report.covered === false
      && drew.length > 0
    ) {
      return {
        status: report.status,
        drew: drew[0]!,
        used: drew,
        ...(report.detail === undefined ? {} : { detail: report.detail }),
      }
    }
    const fallback = drew[0]
    return {
      status: 'corrupt',
      drew: fallback ?? '',
      used: drew,
      detail: fallback ? `browser did not use "${asked}" and fell back to "${fallback}"` : (report.detail ?? `browser did not render with "${asked}"`),
    }
  }
  if (report.status === 'partial_hangul_fallback' || report.status === 'partial_fallback') {
    return {
      status: report.status,
      drew: own,
      used: drew,
      ...(report.detail === undefined ? {} : { detail: report.detail }),
    }
  }
  if (others.length > 0) {
    return {
      status: 'partial_fallback',
      drew: own,
      used: drew,
      detail: `browser fell back to ${others.join(', ')} for uncovered glyphs`,
    }
  }
  return { status: 'loaded', drew: own, used: drew }
}

/** Every family that words ask for, and the uploaded ones that no word came to. `carried` are those that the page has the fonts of, and `names` all that is written, both in small letters. */
export function fontsIn(drawn: readonly Drawn[], custom: readonly CustomFontReport[], carried: ReadonlySet<string>, names: string): Font[] {
  const customByFamily = new Map(custom.map(r => [r.family.toLowerCase(), r]))
  const seenCustom = new Set<string>()
  const resolvedFonts: Font[] = drawn.map(({ asked, drew }): Font => {
    const report = customByFamily.get(asked.toLowerCase())
    const named = SYSTEM.test(asked) || names.includes(asked.toLowerCase())
    if (report) {
      seenCustom.add(asked.toLowerCase())
      const classified = classifyCustomFontUsage(asked, drew, report)
      return {
        asked, drew: classified.drew, used: classified.used,
        carried: carried.has(asked.toLowerCase()) && classified.status !== 'corrupt',
        named, status: classified.status,
        ...(classified.detail === undefined ? {} : { detail: classified.detail }),
      }
    }
    const own = drew.find(d => same(asked, d))
    // A family draws the letters that it has, which can be the fewer ones on a page.
    return { asked, drew: own ?? drew[0] ?? '', used: drew, carried: carried.has(asked.toLowerCase()) && own !== undefined, named }
  })
  // Surface custom font load results even when the family sat later in a fallback stack.
  for (const report of custom) {
    if (seenCustom.has(report.family.toLowerCase())) continue
    resolvedFonts.push({
      asked: report.family,
      drew: report.status === 'corrupt' ? '' : report.family,
      used: report.status === 'corrupt' ? [] : [report.family],
      carried: carried.has(report.family.toLowerCase()) && report.status !== 'corrupt',
      named: true,
      status: report.status,
      ...(report.detail === undefined ? {} : { detail: report.detail }),
    })
  }
  return resolvedFonts
}

/** Whether a family was drawn by another one, which its author should know. */
export const swapped = ({ asked, drew }: Font): boolean => !SYSTEM.test(asked) && !same(asked, drew)
/** Whether a font is only on this machine. */
export const local = ({ asked, carried }: Font): boolean => !carried && !SYSTEM.test(asked) && !families.has(asked.toLowerCase())
