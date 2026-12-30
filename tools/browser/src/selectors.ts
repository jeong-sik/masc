// The target forms of the contract, written as Playwright's:
//   @21  ref=21  role:button[name="Save"]  href:/path  css:…  text=…  xpath=…
// Anything else is CSS. `loc=` in front says no more than that a locator follows.
import { selectors } from 'playwright-core'
import { SdkError } from './errors.ts'

/** Playwright numbers the elements of each frame anew. One number holds both. */
const PER_FRAME = 1_000_000
export function refNumber(ref: string): number | undefined {
  const [, frame, element] = /^(?:f(\d+))?e(\d+)$/.exec(ref) ?? []
  return element === undefined ? undefined : Number(frame ?? 0) * PER_FRAME + Number(element)
}
export function refOf(number: number): string {
  const frame = Math.floor(number / PER_FRAME)
  return `${frame === 0 ? '' : `f${frame}`}e${number % PER_FRAME}`
}

/** Links by the address they lead to, as written or as the page resolves it. */
const byAddress = () => {
  const leads = (link: Element, wanted: string) => {
    if (link.getAttribute('href') === wanted) return true
    const url = new URL((link as HTMLAnchorElement).href, document.baseURI)
    return url.href === wanted || url.pathname + url.search + url.hash === wanted
  }
  const all = (root: ParentNode, wanted: string) => [...root.querySelectorAll('a[href], area[href]')].filter(link => leads(link, wanted))
  return { query: (root: ParentNode, wanted: string) => all(root, wanted)[0] ?? null, queryAll: all }
}
let registered: Promise<void> | undefined
export const registerSelectors = () => registered ??= selectors.register('masc-href', byAddress, { contentScript: true })

export interface Target { selector: string; ref: boolean }

export function translate(written: string): Target {
  const text = written.trim().replace(/^loc=/, '')
  if (text === '') throw new SdkError('the selector is empty')
  const number = /^(?:@|ref=)(\d+)$/.exec(text)?.[1]
  if (number !== undefined) return { selector: `aria-ref=${refOf(Number(number))}`, ref: true }
  const [, form, rest] = /^(role|href|css):([\s\S]+)$/.exec(text) ?? []
  if (rest !== undefined) return { selector: `${form === 'href' ? 'masc-href' : form}=${rest}`, ref: false }
  if (/^(css|text|xpath|role)=/.test(text)) return { selector: text, ref: false }
  return { selector: `css=${text}`, ref: false }
}
