// node run/again.ts OUT: goes on from what run/lift.ts read off the pages, as a
// Keeper does with a page of a release and with a site that was built with one.
// Each page is put together with its foundation in both ways, and read once
// more. A line that begins with FAILED
// is a page that came back as another picture, or a name of its foundation that
// came back with another value, or not at all and without a word about it.
import { readdir, readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { foundationCss, groundCss } from '../src/carry/styles.ts'
import { compose } from '../src/compose.ts'
import { cssName, toCss } from '../src/css.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { ground } from '../src/ground.ts'
import { lift } from '../src/lift/lift.ts'
import { textOf } from '../src/lift/value.ts'
import type { Values } from '../src/values.ts'
import { decided } from '../test/decided.ts'
import { ended } from './held.ts'

const from = join(process.argv[2]!, 'pages'), browser = await startBrowser((await findBrowser(undefined))!)
/** The pages that were made for this, and some of those that models drew. */
const EVERY = 6
const all = (await readdir(from)).sort(), pages = [...all.filter(name => !/^(?:plain|tasteful)-/.test(name) && name !== 'long'), ...all.filter(name => /^(?:plain|tasteful)-/.test(name)).filter((_, i) => i % EVERY === 0)]
/** By their names in CSS, where a full stop is a hyphen. */
const saidIn = (values: Values) => new Map([...values].map(([name, { light, dark }]) => [cssName(name), `${textOf(light)}${dark ? ` | dark: ${textOf(dark)}` : ''}`]))

/** Where a page that came back begins. What it stands on is loaded before that. */
const BEGINS = '<style>\n/* This page was made without the ground'
/** A page of a release, and a site that loads the style sheets of one. */
const WAYS = {
  page: ({ read, values }: ReturnType<typeof decided>, html: string) => compose({ html, css: toCss(read, values) + ground(values), lang: 'en', parts: [], assets: new Map() }).leaving(''),
  site: (made: ReturnType<typeof decided>, html: string) => {
    if (!html.includes(BEGINS)) throw new Error('nothing says where the page begins')
    return html.replace(BEGINS, begins => `<style>${groundCss(made)}</style><style>${foundationCss(made, []).css}</style>${begins}`)
  },
}

let failed = 0
for (const page of pages) for (const [way, wearing] of Object.entries(WAYS)) {
  const name = `${page}, as a ${way}`
  try {
    const made = decided(await readFile(join(from, page, 'foundation.txt'), 'utf8')), { values } = made, html = await readFile(join(from, page, 'lifted.html'), 'utf8')
    const { foundation = '', say, lost } = await lift('page', Buffer.from(wearing(made, html)), page, 'en', browser)
    const was = saidIn(values), is = saidIn(decided(foundation).values), held = say.find(line => line.startsWith('The page was drawn again')) ?? 'nothing of the picture'
    const anew = new Map(lost.flatMap(l => [...l.what.matchAll(/(--[\w-]+) is ([a-z][\w.-]*)/g)].map(([, own = '', now = '']) => [own, cssName(now)] as const))), told = lost.map(l => l.what).join(' ')
    const other = [...was].flatMap(([own, value]) => { const now = is.get(anew.get(own) ?? own); return now === value ? [] : [`${own} was ${value} and is ${now ?? 'gone'}`] }), untold = other.filter(line => !line.endsWith('is gone') || !told.includes(line.split(' ')[0]!))
    const more = [...is.keys()].filter(own => !was.has(own) && ![...anew.values()].includes(own)), isSame = held.includes('It is the same picture.')
    if (untold.length || !isSame) failed++
    console.log(`${untold.length || !isSame ? 'FAILED ' : ''}${name}: ${was.size} names, ${anew.size} with another name now${more.length ? `; new ones: ${more.join(', ')}` : ''}${isSame ? '' : `; ${held}`}`)
    for (const line of other) console.log(`  ${untold.includes(line) ? 'UNTOLD: ' : 'told: '}${line}`)
  } catch (problem) { failed++; console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
}
await browser.close()
ended(failed, pages.length * Object.keys(WAYS).length, 'pages did not come back as they went out')
