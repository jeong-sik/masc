// Pages that were made elsewhere have `data-page` for other things, such as the
// numbers under a list. In a sheet each element with it is a page of its own.
import { PAGE_NAME } from '../page-name.ts'
import { isElement, nodesOf, pageOf } from '../tree.ts'
import { type Edit, regionsOf, spliced } from './places.ts'

/** What it is called in the sheet, where nothing asks for it but the styles that came along. */
const WAS = 'data-was-page'
export const WHY_ONE = `Here each element with it is a page of the sheet, and what was read is one page. So it is called ${WAS} now, also in the styles.`

/** In a selector it stands after a bracket, and where a style takes its value, in attr(). */
const IN_STYLES = new RegExp(String.raw`(?<=[[(]\s*)${PAGE_NAME}(?![\w-])`, 'gi')

/** The same page, in which nothing names a page of a sheet. */
export function asOnePage(source: string): string {
  const page = pageOf(source), renamed = (from: number): Edit => ({ from, to: from + PAGE_NAME.length, text: WAS })
  // An element that a browser opens once more is written once.
  const named = new Set([...nodesOf(page)].flatMap(n => (isElement(n) ? n.sourceCodeLocation?.attrs?.[PAGE_NAME]?.startOffset ?? [] : [])))
  if (!named.size) return source
  const styles = regionsOf(page, source).filter(({ kind }) => kind === 'sheet').flatMap(({ at, text }) => [...text.matchAll(IN_STYLES)].map(({ index }) => at.from + index))
  return spliced(source, [...named, ...styles].map(renamed))
}
