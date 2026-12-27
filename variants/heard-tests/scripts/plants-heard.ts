// The kinds of damage that nobody sees: they are met by whoever hears a page, or
// goes through it with the keyboard. planted.ts puts them into the same pages as
// those of plants.ts, in the same way.
import { added, both, type Colours, FIELD, HANGUL, headings, isLong, ONE_LINE, oneOf, pair, paragraph, type Plant, PLANTED, put, row, tagged, words } from './planting.ts'

/** Something to press, in the colours of the page the other way round. */
const pressed = ({ ink, ground }: Colours) => `style="display:inline-block;padding:12px 16px;border:0;background:${ink};color:${ground};${ONE_LINE}"`
const alone = (markup: string) => `<p style="margin:16px 0">${markup}</p>`
/** No heading and no main part any more, and as it was to the eye. A browser passes over `none` on a heading that has a word of ARIA on it. */
const PLAIN_BOX = 'role="group"'

export const HEARD: readonly Plant[] = [
  { kind: 'a button with nothing on it but a drawing', checks: ['named'], unseen: 'buttons without a name',
    plant: added(colours => alone(`<button ${PLANTED} type="button" ${pressed(colours)}><svg viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="currentColor" stroke-width="2.5"><path d="M5 5l14 14M19 5L5 19"/></svg></button>`)) },
  { kind: 'a field with its words beside it, and no label', checks: ['named'], unseen: 'fields without a name',
    plant: added(({ ink }, page) => `<div style="margin:16px 0;font-size:16px"><span style="display:block">${words(page, 10)}</span><input ${PLANTED} type="text" style="${FIELD};border:1px solid ${ink}"></div>`) },
  { kind: 'a link that is called otherwise than it says', checks: ['named.seen'], unseen: 'names that say something else than what is seen',
    plant: added((colours, page) => alone(`<a ${PLANTED} href="#" aria-label="${oneOf(page, ['Submit', 'Click here', 'Next'])}" ${pressed(colours)}>${words(page, 14)}</a>`)) },
  { kind: 'a button that the keyboard does not come to', checks: ['keyboard'], unseen: 'what cannot be reached with the keyboard',
    plant: added((colours, page) => alone(`<span ${PLANTED} role="button" ${pressed(colours)}>${words(page, 10)}</span>`)) },
  { kind: 'a link that the keyboard comes to before all else', checks: ['keyboard'], unseen: 'an order of the keyboard that jumps',
    plant: added((colours, page) => alone(`<a ${PLANTED} href="#" tabindex="3" ${pressed(colours)}>${words(page, 10)}</a>`)) },
  { kind: 'a page whose title is a plain box', checks: ['heading.first'], brings: ['heading.levels'], unseen: 'pages without a first heading',
    plant: page => { const title = headings(page).find(({ level }) => level === 1); return title && { html: tagged(page.html, title.mark, PLAIN_BOX), whole: true, heard: true } } },
  { kind: 'a heading two levels below the one before it', checks: ['heading.levels'], unseen: 'headings that skip a level',
    plant: page => { const [above, next] = headings(page); return above && next && { html: tagged(page.html, next.mark, `aria-level="${above.level + 2}"`), heard: true } } },
  { kind: 'a card with its name written after its text', checks: ['heading.late'], brings: ['heading.levels'], unseen: 'headings that are read after what stands under them',
    plant: added(({ ink }, page) => {
      const card = 'display:flex;flex-direction:column;gap:8px;width:280px;margin:16px 0;padding:16px', name = 'order:-1;margin:0;font-size:20px;font-weight:700'
      return `<div ${PLANTED} style="${card};border:1px solid ${ink}"><p style="margin:0;font-size:16px">${words(page, 50)}</p><h3 style="${name}">${words(page, 9)}</h3></div>`
    }) },
  { kind: 'a menu before the main part of a page, which is a plain box', checks: ['main'], unseen: 'pages without a main part',
    plant: page => {
      const main = both(page).find(({ n }) => n.tag === 'main'), text = paragraph(page)
      if (!main || !text) return undefined
      const { ink, ground } = pair(page, text.mark), link = (letters: number) => `<a href="#" style="padding:8px 0;color:inherit">${words(page, letters)}</a>`
      return { html: put(tagged(page.html, main.mark, PLAIN_BOX), 'before', main.mark, `<nav style="display:flex;gap:24px;padding:8px 16px;background:${ground};color:${ink};font-size:16px">${row([3, 5, 4], link)}</nav>`), whole: true }
    } },
  { kind: 'a table without heads', checks: ['table'], unseen: 'tables without heads',
    plant: added((_, page) => {
      const line = ([letters, price]: readonly [number, string]) => `<tr><td style="padding:6px 24px 6px 0">${words(page, letters)}</td><td style="padding:6px 0">${price}</td></tr>`
      return `<table ${PLANTED} style="margin:16px 0;border-collapse:collapse;font-size:16px">${row([[6, '1,200'], [9, '900'], [4, '3,400']] as const, line)}</table>`
    }) },
  { kind: 'a word whose letters are set apart with spaces', checks: ['spelled'], unseen: 'words with spaces between their letters',
    plant: added((_, page) => `<p ${PLANTED} style="margin:16px 0;font-size:16px">${[...words(page, 30).replace(/\P{L}/gu, '')].slice(0, 7).join(' ')}</p>`) },
  { kind: 'a text that is read out in another language than it is written in', checks: ['language'], unseen: 'texts in a language that is not named',
    plant: page => { const one = paragraph(page, 2, isLong); return one && { html: tagged(page.html, one.mark, `lang="${HANGUL.test(one.n.words) ? 'en' : 'ko'}"`), heard: true } } },
  { kind: 'the title of a part that is a plain box', checks: [], brings: ['heading.levels'], unseen: 'titles that are read as plain text',
    plant: page => { const title = headings(page).find(({ level }) => level > 1); return title && { html: tagged(page.html, title.mark, PLAIN_BOX), heard: true } } },
  { kind: 'three steps that are read in another order than they stand', checks: [], unseen: 'an order of reading that jumps where no heading does',
    plant: added((_, page) => `<div ${PLANTED} style="display:flex;flex-direction:column;gap:8px;margin:16px 0;font-size:16px">${row([3, 1, 2], step => `<p style="order:${step};margin:0">${step}. ${words(page, 8)}</p>`)}</div>`) },
]
