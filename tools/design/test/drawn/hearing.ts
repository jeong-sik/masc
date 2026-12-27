// What the tests of pages share that look at what is heard of them.
import { compose } from '../../src/compose.ts'
import type { Part } from '../../src/expand.ts'
import type { Browser } from '../../src/eyes/browser.ts'
import { draw, type Seen } from '../../src/eyes/look.ts'

/** The kinds of faults that somebody meets who hears a page, or goes through it with a keyboard. All others are seen. */
export const HEARD: ReadonlySet<string> = new Set(['named', 'keyboard', 'heading', 'main', 'table', 'spelled', 'language'])

export const TEXT = 'The dough rests for a night, and we bake it before the sun comes up over the bridge.'
/** A drawing that only its author can tell the meaning of. */
export const CROSS = '<svg width="20" height="20"><path d="M2 2L18 18M18 2L2 18" stroke="#222"/></svg>'
export const OVEN = `data:image/svg+xml,${encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="80" height="50"><path fill="#b5532a" d="M0 0h80v50H0z"/></svg>')}`
export const column = (inside: string): string => `<div style="display:flex;flex-direction:column">${inside}</div>`

export async function see(browser: Browser, body: string, { parts = [], fixed = false }: { readonly parts?: readonly Part[]; readonly fixed?: boolean } = {}): Promise<Seen> {
  const page = compose({ html: `<body style="margin:20px;font:16px/1.5 sans-serif">${body}</body>`, lang: 'en', css: '', parts, assets: new Map() })
  const drawing = await draw(browser, page.drawn, { built: page.parts.built })
  try { return await drawing.see({ width: 390, height: 500, fixed, dark: false }) } finally { await drawing.close() }
}
