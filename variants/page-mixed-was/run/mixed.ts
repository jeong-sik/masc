// Makes up pages that say something of html and of body, and holds what each wears in a drawing against what it wears in a site.
// What differs and is not told is made as short as it can be, and written once for each kind.
import { componentsOf, PAGE } from '../src/carry/components/part.ts'
import { pageCss } from '../src/carry/page.ts'
import { foundationCss } from '../src/carry/styles.ts'
import { toCss } from '../src/css.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { emulate } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { ground } from '../src/ground.ts'
import { frameOf } from '../src/serve/draft.ts'
import { written } from '../src/tree.ts'
import { decided } from '../test/decided.ts'

const seed = Number(process.argv[3] ?? 1), CASES = Number(process.env['CASES'] ?? 2500)
let state = seed * 2654435761 >>> 0
const chance = () => { state = (state + 0x6d2b79f5) >>> 0; let t = Math.imul(state ^ (state >>> 15), 1 | state); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296 }
const one = <T>(all: readonly T[]): T => all[Math.floor(chance() * all.length)]!

const HELD = '<h1 class="mine">Rye</h1><p class="x">One <b>two</b></p><section class="x list"><h1>In</h1><ul><li>a</li></ul></section>'
const OF_HTML = ['html', ':root', 'html.day', '.day', ':root.day', 'html:not(.x)'], OF_BODY = ['body', '.night', 'body.night', 'html > body', '.day .night', ':root body', 'body:not(.x)'], OF_BOTH = ['*', 'html, body', ':is(html, body)', ':where(html, body)', ':not(p)']
const CONDITIONS = ['@media (min-width: 600px)', '@media (max-width: 600px)', '@media (prefers-color-scheme: dark)', '@supports (order: 1)']
const BACK = ['inherit', 'unset', 'initial', 'revert', 'revert-layer']
const SAYS: Readonly<Record<string, readonly string[]>> = {
  'color': ['rgb(200, 0, 0)', 'rgb(0, 90, 0)', 'currentcolor'], 'font-size': ['20px', '120%', '1.5em', '1.25rem', '62.5%', 'calc(1em + 2px)'], 'font': ['500 20px/1.4 serif', '1.2em/150% serif', 'italic 110% sans-serif'],
  'font-weight': ['700', '300'], 'line-height': ['1.5', '150%', '1.5em', '24px', 'normal'], 'letter-spacing': ['1px', '0.1em', 'normal'], 'text-indent': ['1em', '10px'], 'text-align': ['center', 'right'], 'word-break': ['break-all', 'normal'],
  'background': ['none', 'rgb(240, 230, 220)', 'linear-gradient(rgb(255, 0, 0), transparent)', 'linear-gradient(rgb(0, 0, 255), transparent) rgb(1, 2, 3)', 'transparent'], 'background-color': ['rgb(10, 20, 30)', 'transparent'], 'background-image': ['none', 'linear-gradient(rgb(0, 255, 0), transparent)'],
  'padding': ['8px', '0', '1em', '1rem'], 'padding-top': ['4px', '0'], 'border': ['2px solid', 'none'], 'opacity': ['0.5', '1'], '--gap': ['4px', '2em'], 'color-scheme': ['dark', 'light', 'normal'], 'all': [],
}
/** What body has when nothing else is said of it. */
const INHERITED = ['color', 'font-family', 'font-size', 'font-weight', 'font-style', 'line-height', 'letter-spacing', 'text-indent', 'text-align', 'word-break', 'color-scheme', '--gap']
const EACH = ['padding-top', 'padding-left', 'border-top-width', 'border-left-width', 'opacity'], GROUND = ['background-image', 'background-color'], NAMES = [...INHERITED, ...EACH, ...GROUND]

interface Said { readonly property: string; readonly value: string; readonly important: boolean }
interface Rule { readonly selector: string; readonly within: string | undefined; readonly said: readonly Said[] }
/** These find what stands in the page as well. A size gets as small there as a browser allows, a ground that is taken over shows as well on the paper itself, and nothing lies below the rules of a site. */
const REACHING = ['*', ':not(p)'], isLeftOut = (selector: string, { property, value }: Said) => (property === 'all' && /^in/.test(value) && !OF_HTML.includes(selector)) || REACHING.includes(selector) && (value === 'revert-layer' || value === '62.5%' || (value === 'inherit' && /^(?:all|background)/.test(property)))
const saying = (): Said => { const property = one(Object.keys(SAYS)), values = SAYS[property]!; return { property, value: !values.length || chance() < 0.3 ? one(BACK) : one(values), important: chance() < 0.08 } }
const ruling = (): Rule => { const made: Rule = { selector: one(chance() < 0.4 ? OF_HTML : chance() < 0.75 ? OF_BODY : OF_BOTH), within: chance() < 0.25 ? one(CONDITIONS) : undefined, said: Array.from({ length: chance() < 0.6 ? 1 : 2 }, saying) }; return { ...made, said: made.said.filter(one => !isLeftOut(made.selector, one)) } }
const text = (rules: readonly Rule[]): string => rules.map(({ selector, within, said }) => { const rule = `${selector} { ${said.map(({ property, value, important }) => `${property}: ${value}${important ? ' !important' : ''}`).join('; ')} }`; return within ? `${within} { ${rule} }` : rule }).join('\n')

const PLAIN = 'foundation bread "slow"\nscreen = 390px..1440px\ncolour\n  paper = #fdf6ea\n  ink = #221a12\ntype\n  text.face = "Gowun Batang", serif\n  text.size = 17px\n  text.lead = 1.6'
const DARK = PLAIN.replace('#fdf6ea', '#fdf6ea | dark: #1b1410').replace('#221a12', '#221a12 | dark: #f0e6d8')
const FOUNDATIONS = [undefined, undefined, decided(PLAIN), decided(DARK)].map(made => made && { css: toCss(made.read, made.values) + ground(made.values), foundation: { ...made, ...foundationCss(made, []) } })
interface Case { readonly rules: readonly Rule[]; readonly on: number; readonly isFirst: boolean }
const SITE = ':root { font: 18px/1.45 sans-serif; letter-spacing: 0.2px; color: #6b6375; color-scheme: dark; text-align: right; word-break: break-all; text-indent: 3px } body { font-size: 20px; line-height: 2 } *, ::before, ::after { padding: 1px; border: 3px dotted; opacity: 0.9 } h1, main h1 { font-size: 50px }'

const eyes = await startBrowser((await findBrowser(undefined))!), page = await eyes.open()
interface Made { readonly css: string; readonly sheet: string; readonly stands: string; readonly isFirst: boolean; readonly lost: readonly string[] }
function make({ rules, on, isFirst }: Case): Made {
  const css = text(rules), with_ = FOUNDATIONS[on]
  const { components } = componentsOf([], `<html class="day"><head><style>${css}</style></head><body class="night">${HELD}</body></html>`, { design: 'slow-bread', lang: 'ko' })
  const made = pageCss(components, { design: 'slow-bread', file: 'components/Page.css', faces: [], foundation: with_?.foundation, address: () => undefined })!
  return { css: `${with_?.css ?? ''}\n${css}`, sheet: made.css, stands: written(components.get(PAGE)!.tree), isFirst, lost: made.lost.map(({ what }) => what) }
}
const look = (cases: readonly Made[]) => page.run((cases: readonly { css: string; sheet: string; stands: string; isFirst: boolean }[], held: string, site: string, names: readonly string[]) => cases.map(({ css, sheet, stands, isFirst }) => {
  const root = document.documentElement, { body } = document, of = (e: Element) => { const style = getComputedStyle(e); return Object.fromEntries(names.map(name => [name, style.getPropertyValue(name)])) }
  root.lang = 'ko'; root.className = 'day'; body.className = 'night'
  document.head.innerHTML = `<style>${css}</style>`; body.innerHTML = held
  const all = [...body.querySelectorAll('*')].map(of), html = of(root), its = of(body), probe = body.appendChild(document.createElement('i'))
  probe.style.cssText = `background-color: Canvas !important; background-image: none !important; color-scheme: ${html['color-scheme']} !important`
  const empty = getComputedStyle(probe).backgroundColor
  root.lang = 'de'; root.className = ''; body.className = ''
  document.head.innerHTML = (isFirst ? [sheet, site] : [site, sheet]).map(one => `<style>${one}</style>`).join('')
  body.innerHTML = `<main><div id="root">${stands}</div></main>`
  const box = document.querySelector('#root > div')!
  return { html, body: its, held: all, empty, box: of(box), stood: [...box.querySelectorAll('*')].map(of) }
}), cases.map(({ css, sheet, stands, isFirst }) => ({ css, sheet, stands, isFirst })), HELD, SITE, NAMES)
type Look = Awaited<ReturnType<typeof look>>[number]

interface Other { readonly who: string; readonly property: string; readonly was: string; readonly is: string }
const isClear = (colour: string) => colour === 'rgba(0, 0, 0, 0)', same = (value: string) => (value === 'normal' ? 'light' : value)
/** What the page has otherwise in a site. */
function others({ html, body, held, empty, box, stood }: Look): Other[] {
  const found: Other[] = [], hold = (who: string, property: string, was: string, is: string) => { if (was !== is) found.push({ who, property, was, is }) }
  for (const name of INHERITED) hold('page', name, name === 'color-scheme' ? same(body[name]!) : body[name]!, name === 'color-scheme' ? same(box[name]!) : box[name]!)
  for (const name of EACH) { const [outer, inner] = [html[name]!, body[name]!], none = name === 'opacity' ? '1' : '0px'; if (outer === none || inner === none) hold('page', name, inner === none ? outer : inner, box[name]!); else hold('page', name, 'both', box[name]!) }
  const [hImage, hColour, image, colour] = [html['background-image']!, html['background-color']!, body['background-image']!, body['background-color']!]
  if (image !== 'none' && isClear(colour) && hImage !== 'none') hold('page', 'background-image', 'both', box['background-image']!)
  else {
    const isAll = image === 'none' && isClear(colour)
    hold('page', 'background-image', isAll ? hImage : image, box['background-image']!)
    hold('page', 'background-color', !isClear(colour) ? colour : isClear(hColour) ? empty : hColour, box['background-color']!)
  }
  held.forEach((was, i) => { for (const name of NAMES) hold(`held ${i}`, name, name === 'color-scheme' ? same(was[name]!) : was[name]!, name === 'color-scheme' ? same(stood[i]![name]!) : stood[i]![name]!) })
  return found
}
const wholeOf = (property: string) => property.replace(/^(background|padding|border|font)-.*/, '$1').replace(/^line-height$/, 'font')
const isTold = ({ property }: Other, lost: readonly string[]) => lost.some(what => { const [of = ''] = what.split(' '); return what === 'the size of html' || (/^font(?:-size)?$/.test(of) && /spacing|indent|padding/.test(property)) ? /size|height|spacing|indent|padding/.test(property) : of === 'all' || wholeOf(of) === wholeOf(property) || (of === 'color-scheme' && /color$/.test(property)) })
const seen = async (cases: readonly Case[]) => { const made = cases.map(make), looks = await look(made); return looks.map((one, i) => others(one).filter(other => !isTold(other, made[i]!.lost))) }

/** The shortest page that still has this otherwise. */
async function shortest(from: Case, property: string): Promise<{ readonly at: Case; readonly other: Other }> {
  let at = from, other = (await seen([at]))[0]!.find(one => one.property === property)!
  for (let isShorter = true; isShorter;) {
    const tries: Case[] = [...(at.on ? [{ ...at, on: 0 }] : []), ...at.rules.flatMap((rule, i): Case[] => [
      { ...at, rules: at.rules.toSpliced(i, 1) }, ...(rule.within ? [{ ...at, rules: at.rules.with(i, { ...rule, within: undefined }) }] : []),
      ...(rule.said.length > 1 ? rule.said.map((_, j) => ({ ...at, rules: at.rules.with(i, { ...rule, said: rule.said.toSpliced(j, 1) }) })) : []),
      ...rule.said.flatMap((said, j) => (said.important ? [{ ...at, rules: at.rules.with(i, { ...rule, said: rule.said.with(j, { ...said, important: false }) }) }] : [])),
      ...(OF_HTML.indexOf(rule.selector) > 0 ? [{ ...at, rules: at.rules.with(i, { ...rule, selector: 'html' }) }] : OF_BODY.indexOf(rule.selector) > 0 ? [{ ...at, rules: at.rules.with(i, { ...rule, selector: 'body' }) }] : []),
    ])]
    const all = await seen(tries), good = all.findIndex(some => some.some(one => one.property === property))
    isShorter = good >= 0
    if (isShorter) { at = tries[good]!; other = all[good]!.find(one => one.property === property)! }
  }
  return { at, other }
}

let bad = 0, made = 0
const kinds = new Map<string, { n: number; readonly text: string }>()
for (const frame of ['390', '1000 dark']) {
  await emulate(page, frameOf(frame))
  for (let from = 0; from < CASES; from += 100) {
    const cases = Array.from({ length: 100 }, (): Case => ({ rules: Array.from({ length: 1 + Math.floor(chance() * 5) }, ruling), on: Math.floor(chance() * FOUNDATIONS.length), isFirst: chance() < 0.5 }))
    const found = await seen(cases)
    for (const [i, some] of found.entries()) {
      if (!some.length) continue
      bad++
      if (kinds.size > 60 || made++ > 250) continue
      // The outermost of what differs is what the rest comes from.
      const { at, other } = await shortest(cases[i]!, some[0]!.property), key = `${other.property} | ${at.on ? `foundation ${at.on} | ` : ''}${text(at.rules).replace(/\n/g, ' ')}`, before = kinds.get(key)
      if (before) before.n++
      else kinds.set(key, { n: 1, text: `${other.who} ${other.property}: was ${other.was}, is ${other.is} at ${frame}` })
    }
  }
}
console.log(`${2 * CASES} pages, ${bad} have something otherwise that is not told, of ${kinds.size} kinds`)
for (const [key, { n, text }] of [...kinds].sort((a, b) => b[1].n - a[1].n)) console.log(`${String(n).padStart(4)}  ${key}\n        ${text}`)
await eyes.close()
