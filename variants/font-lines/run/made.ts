// A page whose foundation has these lines under `type`, drawn as Design Studio draws it, with the fonts that they name.
import { startBrowser } from '../src/eyes/browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { frameOf } from '../src/serve/draft.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'

const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts)
export const browser = await startBrowser((await findBrowser(undefined))!)
const hand = openHand(browser, fonts)

function decided(lines: readonly string[]) {
  const read = readFoundation(`foundation lines\nscreen = 390px..1440px\ncolour\n  paper = #ffffff\n  ink = #111111\ntype\n${lines.map(line => `  ${line}`).join('\n')}\n  text.lead = 1.6`)
  if (!read.ok) throw new Error(`${lines.join('; ')}: ${read.problems.map(p => p.why).join('; ')}`)
  const order = orderOf(needs(read.value)), values = settle(read.value, order.kind === 'ordered' ? order.names : [])
  if (!values.ok) throw new Error(`${lines.join('; ')}: ${values.problems.map(p => p.why).join('; ')}`)
  return { read: read.value, values: values.value }
}
/** The drawing, and the fonts that did not come. */
export async function made(lines: readonly string[], html: string) {
  const foundation = decided(lines), missing = await fetcher.bring(wantedBy([html], foundation.values))
  return { missing, drawn: await hand.make({ html: `<title>x</title>${html}`, lang: 'ko', foundation, parts: [], assets: new Map(), frames: [frameOf('900')] }) }
}
/** The fonts that drew its words, the one with the most letters first. */
export const usedIn = ({ fonts: all }: Awaited<ReturnType<typeof made>>['drawn']) => all.flatMap(f => f.used ?? [f.drew])
