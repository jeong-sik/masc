// What is told of small pages as they are heard and gone through with a
// keyboard, and what only looks as if something was wrong there.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { startBrowser } from '../../src/eyes/browser.ts'
import { CHECKS } from '../../src/eyes/checks.ts'
import type { Seen } from '../../src/eyes/look.ts'
import { readFrame } from '../../src/frames.ts'
import { openHand } from '../../src/studio.ts'
import { verdictOf } from '../../src/verdict.ts'
import { browser as program } from '../program.ts'
import { column, CROSS, HEARD, OVEN, see, TEXT } from './hearing.ts'

/** What is told: the check, and the marks that it names. */
const PAGES: readonly (readonly [what: string, told: readonly string[], html: string])[] = [
  ['a button with nothing on it but a drawing', ['named e1'], `<button>${CROSS}</button>`],
  ['drawings on what is pressed, with words for them', [],
    `<button aria-label="Close">${CROSS}</button> <a href="#"><img src="${OVEN}" alt="To the oven"></a> <button>${CROSS} Close</button> <button><svg role="img" aria-label="Close" width="20" height="20"><path d="M2 2L18 18"/></svg></button>`],
  ['fields with their words beside them, one of them with an example in it', ['named e2', 'named e4'], '<div>Name</div><input><div>Mail</div><input placeholder="name@example.com">'],
  ['a field for a file with its words beside it', ['named e2'], '<div>A picture of the loaf</div><input type="file">'],
  ['fields that are named in every way there is', [],
    `<label>Name <input></label> <label for="mail">Mail</label> <input id="mail" placeholder="name@example.com"> <input type="search" aria-label="Look for a loaf"> <b id="so">Loaves</b> <select aria-labelledby="so"><option>One</option></select>
      <fieldset><legend>When</legend><label><input type="radio" name="day" checked> Friday</label></fieldset> <label>A picture <input type="file"></label>`],
  ['how many are done, by a bar without words', ['named e1'], '<progress value="2" max="6"></progress>'],
  ['a title of which nothing is left but a drawing', ['named e1'], `<h1>${CROSS}</h1>`],
  ['a link that only the keyboard finds', ['named e2'], '<div aria-hidden="true"><a href="#">More bread</a></div>'],
  ['cards that show a page, and nobody can go into them', [], '<div aria-hidden="true" inert><a href="#">More bread</a></div><div aria-hidden="true"><a href="#" tabindex="-1">Less</a></div>'],
  ['a button that is called otherwise than it says', ['named.seen e1'], '<button aria-label="Submit">Order bread</button>'],
  ['names that say more than what is seen', [], '<button aria-label="Order bread, six loaves">Order bread</button> <a href="#" aria-label="Rye: read on">Rye</a>'],
  ['something that is a button by its role alone, and is told as one', ['keyboard e1'], '<span role="button">Order</span>'],
  ['a link that the keyboard comes to first', ['keyboard e2'], '<a href="#">Home</a> <a href="#" tabindex="3">Order</a>'],
  ['a button by its role that the keyboard comes to, and tabs that it goes through by arrows', [],
    '<span role="button" tabindex="0">Order</span><div role="tablist"><b role="tab" aria-selected="true" tabindex="0">Today</b> <b role="tab" aria-selected="false">Friday</b></div>'],
  ['a page whose largest words are a heading below the first', ['heading.first e1'], `<h2>Bread of today</h2><p>${TEXT}</p>`],
  ['a page with a name that is drawn over headings of one size', ['heading.first e1'], `<svg role="img" aria-label="Slow bread" width="200" height="60"><path d="M0 0h200v60H0z"/></svg><h2>Rye</h2><p>${TEXT}</p><h2>Spelt</h2>`],
  ['a long page without a heading', ['heading.first e1'], `<p style="font-size:40px">Slow bread</p><p style="margin-top:900px">${TEXT}</p>`],
  ['a piece of a page that fits on a screen', [], `<p>${TEXT}</p>`],
  ['headings that skip a level', ['heading.levels e2 e3'], '<h1>Slow bread</h1><h3>Rye</h3><h3>Spelt</h3>'],
  ['headings that go down one by one, and up again by two', [], '<h1>Slow bread</h1><h2>Today</h2><h3>Rye</h3><h4>With seeds</h4><h2>Friday</h2>'],
  ['a card with its name written after its text', ['heading.late e4 e3'], `<h1>Slow bread</h1>${column(`<p>${TEXT}</p><h2 style="order:-1">Rye</h2>`)}`],
  ['a line over a heading, and a heading beside a column of text', [],
    `<h1>Slow bread</h1><p>From the oven</p><h2>Rye</h2><p>${TEXT}</p><div style="display:grid;grid-template-columns:1fr 1fr;gap:20px"><p>${TEXT}</p><div><h2>Spelt</h2><p>${TEXT}</p></div></div>`],
  ['a title that is drawn over a chart, which is written before it', [],
    `<div style="position:relative;padding-top:100px"><ol style="margin:0;padding:0;list-style:none"><li>In 2019: 6.1</li><li>In 2026: 1.4</li></ol><p style="position:absolute;top:0;left:240px">Million litres</p><h1 style="position:absolute;top:0;left:0;margin:0">Less diesel</h1></div>`],
  ['a table without heads', ['table e1'], '<table><tr><td>Rye</td><td>9,000</td></tr><tr><td>Spelt</td><td>8,000</td></tr></table>'],
  ['a table whose rows have heads, and a list that is set as a table', [], '<table><tr><th>Rye</th><td>9,000</td></tr><tr><th>Spelt</th><td>8,000</td></tr></table><table><tr><td>Rye</td></tr><tr><td>Spelt</td></tr></table>'],
  ['a word that is set apart with spaces', ['spelled e1'], '<p>S L O W &nbsp; B R E A D</p>'],
  ['letters that stand for themselves, and a word that a style sets apart', [], '<p>M T W T F S S</p><p>C D E F G A B</p><p>X O X X O</p><p style="letter-spacing:.4em">SLOW BREAD</p>'],
  ['Korean on a page that is read as English', ['language e1'], '<p>오늘의 빵은 호밀빵입니다</p>'],
  ['a text that is read as Korean and has no letter of it', ['language e1'], `<p lang="ko">${TEXT}</p>`],
  ['words in other languages that are named, or are at home in this one', [], '<p lang="ko">오늘의 빵은 호밀빵입니다 (rye)</p><p>Crème brûlée à la carte</p><p lang="ko">Slow Bread</p>'],
]

const LIMITS = CHECKS.filter(({ check, kind }) => HEARD.has(kind) || check === 'picture.named')
const brokenIn = ({ measured }: Seen) => measured.filter(m => LIMITS.some(limit => limit.check === m.check && verdictOf(limit, [m]).kind === 'broken'))
const marksIn = (say: string): readonly string[] => say.match(/\be\d+(?:\/e\d+)*\b/g) ?? []

test('what somebody misses who does not see a page is told, and what only looks like it is not', { skip: !program }, async () => {
  const browser = await startBrowser(program!), amiss: string[] = []
  try {
    for (const [what, told, body] of PAGES) {
      const broken = brokenIn(await see(browser, body)), is = broken.map(m => [m.check, ...marksIn(m.say)].join(' '))
      if (JSON.stringify(is) !== JSON.stringify(told)) amiss.push(`${what}: ${JSON.stringify(told)} was to be told, and there is ${JSON.stringify(broken.map(m => `${m.check}: ${m.say}`))}`)
    }
  } finally { await browser.close() }
  assert.deepEqual(amiss, [])
})

test('a page that is drawn as a sample can have headings of its own, once its author says so', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const seen = await see(browser, `<h1>Letters</h1><div data-meant="heading: a letter that is shown as a sample"><h4>Dear reader</h4><p>${TEXT}</p></div><h3>How we write</h3>`)
    assert.deepEqual(brokenIn(seen).map(m => [m.check, m.at, m.meant]), [['heading.levels', 'e3', 'a letter that is shown as a sample'], ['heading.levels', 'e5', undefined]])
  } finally { await browser.close() }
})

test('a button that a part draws without a name is told with the part, and with what the part was not given', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  const parts = [{ name: 'icon-button', html: `<button aria-label="{label}">${CROSS}</button>` }, { name: 'menu-button', html: `<div><button>${CROSS}</button></div>` }]
  try {
    const broken = brokenIn(await see(browser, '<icon-button></icon-button> <icon-button label="Close"></icon-button> <menu-button></menu-button>', { parts }))
    assert.deepEqual(broken.map(m => [m.at, ['icon-button', 'label', 'menu-button'].filter(name => new RegExp(`\\b${name}\\b(?!-)`).test(m.say.replaceAll('aria-label', '')))]), [['e1', ['icon-button', 'label']], ['e3/e2', ['menu-button']]])
  } finally { await browser.close() }
})

test('a frame of a fixed size is a picture in the end, so that only its pictures have to say what they show', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const seen = await see(browser, `<h3>A night of bread</h3><button>${CROSS}</button><img src="${OVEN}"><img src="${OVEN}" alt="The oven">`, { fixed: true })
    assert.deepEqual(brokenIn(seen).map(m => [m.check, m.at]), [['picture.named', 'e4']])
  } finally { await browser.close() }
})

test('the main part of a page is known by its element or by its role, and has to be there at every width', { skip: !program }, async () => {
  const browser = await startBrowser(program!), hand = openHand(browser, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) })
  const mainOf = async (html: string) => {
    const { a11y } = await hand.make({ html, lang: 'en', foundation: undefined, parts: [], assets: new Map(), frames: ['390', '1440'].map(name => readFrame(name)!) })
    return a11y.find(({ id }) => id === 'a11y.landmark-main')?.status
  }
  try {
    const pages = [`<main><p>${TEXT}</p></main>`, `<div role="main"><p>${TEXT}</p></div>`, `<div><p>${TEXT}</p></div>`, `<style>@media (min-width: 900px) { main { display: none } }</style><main><p>${TEXT}</p></main><p>${TEXT}</p>`], found: unknown[] = []
    for (const page of pages) found.push(await mainOf(page))
    assert.deepEqual(found, ['pass', 'pass', 'fail', 'fail'])
  } finally { await browser.close() }
})
