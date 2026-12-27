// node run/engine.mjs OUT: what the engine's own browser does when somebody presses and types in a page whose scripts do not run.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { readFrame } from '../src/frames.ts'
import { browser, GOES, HUNG, open, tell, within } from './press.mjs'
import { FIELDS, site } from './site.mjs'

const out = process.argv[2], WIDE = readFrame('1280'), PHONE = readFrame('390'), kept = {}
await mkdir(out, { recursive: true })
let from = await browser(), wrong = 0
console.log(from.product)
const say = line => console.log(line), short = v => JSON.stringify(v)
/** Says what came, and marks it when something else was expected. */
const held = (what, came, expected) => { const same = short(came) === short(expected); if (!same) wrong++; say(`${same ? '  ok ' : '  OTHERWISE '} ${what}: ${short(came)}${same ? '' : `, expected ${short(expected)}`}`) }
async function part(name, work, most = 240_000) {
  say(`\n==== ${name}`)
  const began = performance.now(), came = await within(most, work().catch(problem => { wrong++; say(`  FAILED: ${problem?.stack ?? problem}`) }))
  if (came === HUNG) { wrong++; say('  HUNG'); await from.close(); from = await browser() }
  say(`  (${Math.round((performance.now() - began) / 100) / 10} s)`)
}
/** A fresh page for one thing to try. */
async function fresh(start, frame, work, pages = site) {
  const now = await open(from, pages, start, frame)
  try { return await work(now) } finally { await within(3000, now.close().catch(() => undefined)) }
}
const brief = ({ at, here, focus, wrong, open, aim, scroll, hover, ran }) => ({ at, here, ...(focus && { focus }), ...(wrong.length && { wrong }), ...(open.length && { open }), ...(aim.length && { aim }), ...(scroll && { scroll }), ...(hover && { hover }), ...(ran && { ran }) })

// -- What of ours is heard while the scripts of a page are off --
await part('what can be waited for inside the page', () => fresh('links', WIDE, async ({ page, call }) => {
  const { frameTree } = await call('Page.getFrameTree'), { executionContextId } = await call('Page.createIsolatedWorld', { frameId: frameTree.frame.id, worldName: 'ours' })
  const waits = {
    'a promise': 'Promise.resolve("came")', 'the fonts': 'document.fonts.ready.then(() => "came")', 'a timer': 'new Promise(r => setTimeout(() => r("came"), 20))',
    'two frames': 'new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r("came"))))', 'a listener': 'new Promise(r => { addEventListener("ours", () => r("came"), { once: true }); dispatchEvent(new Event("ours")) })',
    'an animation': 'document.body.animate(null, 20).finished.then(() => "came")', 'an observer': 'new Promise(r => { new MutationObserver(() => r("came")).observe(document.body, { attributes: true }); document.body.setAttribute("data-x", "1") })',
  }
  for (const [world, more] of [['the page', {}], ['a world of its own', { contextId: executionContextId }]]) for (const [what, expression] of Object.entries(waits)) {
    const came = await within(1500, call('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, ...more }).catch(problem => ({ result: { value: String(problem) } })))
    say(`  ${world}, ${what}: ${came === HUNG ? 'NEVER CAME' : short(came.result?.value ?? came.exceptionDetails?.text)}`)
  }
}))

// -- Links --
const GOES_TO = { go: ['menu.html', 'menu'], deep: ['menu.html#today', 'menu'], query: ['menu.html?size=2', 'menu'], self: ['links.html', 'links'], inside: ['links.html#faq', 'links'], gone: ['links.html', 'links'], away: ['links.html', 'links'], up: ['menu.html', 'menu'], mail: ['links.html', 'links'], call: ['links.html', 'links'], js: ['links.html', 'links'],
  top: ['menu.html', 'menu'], down: ['links.html', 'links'], broken: ['menu.html', 'menu'], covered: ['links.html', 'links'], through: ['menu.html', 'menu'], card: ['menu.html', 'menu'], drawn: ['menu.html', 'menu'], wide: ['menu.html', 'menu'], dead: ['links.html', 'links'], far: ['menu.html', 'menu'] }
for (const [size, frame] of [['1280', WIDE], ['390', PHONE]]) await part(`links pressed at ${size}`, async () => {
  for (const [id, [at, here]] of Object.entries(GOES_TO)) await fresh('links', frame, async now => {
    const { spot, told, asked } = await now.press(`#${id}`, { anyway: true }), stands = await within(5000, now.state())
    if (stands === HUNG) { wrong++; say(`  OTHERWISE  ${id}: the page does not answer any more`); return }
    held(`${id}`, [stands.at, stands.here, stands.ran], [at, here, ''])
    say(`      ${short(brief(stands))} asked ${short(asked)} spot ${short(spot)}`)
    if (stands.width !== frame.width || stands.coarse !== (size === '390')) { wrong++; say(`  OTHERWISE  the page is ${stands.width} wide and its pointer is ${stands.coarse ? 'coarse' : 'fine'}`) }
    ;(kept.links ??= {})[`${size} ${id}`] = { spot, told, asked, stands }
    if (['go', 'gone', 'away', 'inside', 'down', 'mail', 'dead'].includes(id)) say(`      ${tell(told)}`)
  })
})
await part('a link that wants another window', async () => {
  for (const [how, set] of [['as it is', false], ['with its new windows held', true]]) for (const id of ['fresh', 'named']) await fresh('links', WIDE, async now => {
    if (set) await now.call('Target.setAutoAttach', { autoAttach: true, waitForDebuggerOnStart: true, flatten: true })
    const { told, asked } = await now.press(`#${id}`, { wait: 1000 })
    say(`  ${id}, ${how}: ${short(brief(await now.state()))} asked ${short(asked)}\n      ${tell(told)}`)
  })
})
await part('is a journey known of once the press and one round trip are answered', async () => {
  for (const [size, frame] of [['1280', WIDE], ['390', PHONE]]) for (const [what, start, id] of [['a link', 'links', '#go'], ['a link to nowhere', 'links', '#gone'], ['a form', 'forms', '#send-post'], ['a place in the page', 'links', '#inside'], ['nothing', 'links', '#dead']]) {
    const TIMES = 25, first = new Map()
    let before = 0, after = 0
    const took = []
    for (let i = 0; i < TIMES; i++) await fresh(start, frame, async now => {
      const { told } = await now.press(id, { wait: 150 }), trip = told.findIndex(e => e.what === '— a round trip'), goes = told.findIndex(e => GOES.test(e.what)), load = told.find(e => e.what === 'lifecycle load')
      if (goes >= 0) { first.set(told[goes].what, (first.get(told[goes].what) ?? 0) + 1); if (goes < trip) before++; else after++ }
      if (load) took.push(load.ms)
    })
    took.sort((a, b) => a - b)
    say(`  ${size}, ${what}: known before the round trip ended ${before}, only after it ${after}, never ${TIMES - before - after}; first heard ${short([...first])}; loaded after ${took[0] ?? '–'} to ${took.at(-1) ?? '–'} ms, ${took.length} times`)
  }
})

// -- Ways to press on a phone --
await part('a mouse that is made a finger, a finger, and a tap, at 390', async () => {
  for (const by of ['mouse', 'touch', 'tap']) for (const [start, id, look] of [['links', '#go', s => [s.here, s.hover]], ['forms', '#send', s => [s.at, s.wrong.length, s.focus]], ['things', '#s1', s => s.open], ['things', '#open-pop', s => s.open], ['things', '#open-ask', s => s.open], ['things', '#big-label', s => s.hover]]) {
    const came = await within(20_000, fresh(start, PHONE, async now => {
      const { told } = await now.press(id, { by, wait: 700 }), answered = told.find(e => e.what === '— the press is answered')
      return `${short(look(await now.state()))}, answered after ${answered?.ms} ms ${answered?.more ?? ''}`
    }).catch(problem => `FAILED ${problem}`))
    say(`  ${by} on ${id}: ${came === HUNG ? 'HUNG' : came}`)
  }
})
await part('what stays under the pointer after a press', async () => {
  const site2 = new Map([...site, ['links', site.get('links').replace('<h1>links</h1>', '<a id="same" href="under.html" style="position: absolute; left: 20px; top: 20px; width: 200px">next</a><h1 style="margin-top: 80px">links</h1>')], ['under', site.get('menu').replace('<h1>menu</h1>', '<a id="below" href="order.html" style="position: absolute; left: 20px; top: 20px; width: 200px">lies there too</a><h1 style="margin-top: 80px">under</h1>')]])
  for (const [size, frame] of [['1280', WIDE], ['390', PHONE]]) await fresh('links', frame, async now => {
    await now.press('#same')
    const stays = await now.state(); await now.leave(); const left = await now.state()
    say(`  ${size}: over ${short(stays.hover)} on the next page, and after the pointer has left over ${short(left.hover)}`)
    const { width, height } = await now.page.run(() => ({ width: innerWidth, height: innerHeight }))
    await writeFile(join(out, `under-${size}.png`), await now.shot(false)); say(`  ${size}: still ${width}x${height}`)
  }, site2)
})

// -- Forms --
for (const [size, frame] of [['1280', WIDE], ['390', PHONE]]) await part(`forms at ${size}`, async () => {
  await fresh('forms', frame, async now => {
    await now.press('#send')
    const refused = await now.state()
    held('nothing filled in: it stays', [refused.at, refused.here], ['forms.html', 'forms'])
    held('nothing filled in: what is wrong', refused.wrong, ['input#email', 'input#name', 'select#plan', 'input#agree'])
    say(`      focus ${refused.focus}, with a ring ${refused.ring}, "${refused.says}"`)
    await writeFile(join(out, `refused-${size}-screen.png`), await now.shot(false)); await writeFile(join(out, `refused-${size}-whole.png`), await now.shot(true))
    await now.fill('#email', 'mina@'); await now.press('#send')
    const half = await now.state()
    held('mina@: it stays, and the email is wrong', [half.at, half.wrong.includes('input#email')], ['forms.html', true])
    say(`      "${half.says}"`)
    await now.fill('#email', 'mina@example.com'); await now.fill('#name', '김미나')
    await now.page.run(() => { document.querySelector('#plan').value = 'year' }); await now.press('#agree')
    say(`      before the last press: wrong ${short((await now.state()).wrong)}, unfit ${short((await now.state()).unfit)}`)
    const { asked, told } = await now.press('#send'), done = await now.state()
    held('all right: it goes', [done.here, done.ran], ['confirm', ''])
    say(`      ${done.at} asked ${short(asked)}\n      ${tell(told)}`)
  })
  for (const [id, here] of Object.entries({ late: 'order', 'send-post': 'confirm', 'send-none': 'forms', 'send-gone': 'forms', 'send-out': 'forms', 'send-fresh': 'forms', beside: 'forms' })) await fresh('forms', frame, async now => {
    const { asked } = await now.press(`#${id}`), stands = await now.state()
    held(id, [stands.here, stands.ran], [here, ''])
    say(`      ${stands.at}, wrong ${short(stands.wrong)}, asked ${short(asked)}`)
  })
  await fresh('forms', frame, async now => {
    await now.fill('#email', 'mina@')
    const typing = await now.state(); await now.fill('#name', '김')
    const next = await now.state(); await now.key('Enter', 'Enter', '\r'); await pause(300)
    const entered = await now.state()
    say(`  typed mina@: wrong ${short(typing.wrong)}; and gone on to the next field: ${short(next.wrong)}; and Enter pressed there: ${short(entered.wrong)} at ${entered.at}`)
  })
})
await part('asked by a script of ours instead of pressed', async () => {
  for (const how of ['checkValidity', 'reportValidity', 'requestSubmit']) await fresh('forms', WIDE, async now => {
    const gave = await now.page.run(how => document.querySelector('#f')[how]() ?? null, how)
    await pause(200)
    const stands = await now.state()
    say(`  ${how}() gave ${short(gave)}; wrong now ${short(stands.wrong)}; focus ${short(stands.focus)}`)
  })
})
await part('the words that the browser hangs under a field that is wrong', async () => {
  for (const [size, frame] of [['1280', WIDE], ['390', PHONE]]) await fresh('forms', frame, async now => {
    await now.press('#send', { wait: 0 })
    const shots = []
    for (const [what, before] of [['at once', async () => undefined], ['after 1 s', () => pause(1000)], ['whole', async () => undefined], ['after 7 s', () => pause(6000)]]) { await before(); shots.push([what, await now.shot(what === 'whole')]) }
    for (const [what, png] of shots) await writeFile(join(out, `words-${size}-${what.replaceAll(' ', '-')}.png`), png)
    say(`  ${size}: ${shots.map(([what, png]) => `${what} ${png.length} bytes`).join(', ')}; the first and the last ${shots[0][1].equals(shots[3][1]) ? 'are the same' : 'differ'}`)
  })
})

// -- What opens and shuts --
const STEPS = [
  ['a fold opens, shuts, and shuts its twin', [['#s1', ['details#one']], ['#s1', []], ['#s1', ['details#one']], ['#s2', ['details#two']]]],
  ['a link in an open fold', [['#s1', ['details#one']], ['#in-one', 'menu']]],
  ['a popover opens and shuts by its button', [['#open-pop', ['div#pop']], ['#open-pop', []]]],
  ['a popover shuts when words beside it are pressed', [['#open-pop', ['div#pop']], ['#plain', []]]],
  ['a link beside an open popover', [['#open-pop', ['div#pop']], ['#beside', 'order']]],
  ['a link in a popover', [['#open-pop', ['div#pop']], ['#in-pop', 'menu']]],
  ['a popover that only its button shuts', [['#open-hand', ['div#hand']], ['#plain', ['div#hand']], ['#open-hand', []]]],
  ['a popover, and then a fold', [['#open-pop', ['div#pop']], ['#s1', ['details#one']]]],
  ['a dialog, shut by its button', [['#open-ask', ['dialog#ask']], ['#shut', []]]],
  ['a dialog, shut by its form', [['#open-ask', ['dialog#ask']], ['#no', []]]],
  ['a link in a dialog', [['#open-ask', ['dialog#ask']], ['#yes', 'confirm']]],
  ['a link behind a dialog', [['#open-ask', ['dialog#ask']], ['#beside', ['dialog#ask']]]],
  ['beside a dialog that any press shuts', [['#open-soft', ['dialog#soft']], ['#plain', []]]],
]
for (const [size, frame] of [['1280', WIDE], ['390', PHONE]]) await part(`what opens and shuts at ${size}`, async () => {
  for (const [what, steps] of STEPS) await fresh('things', frame, async now => {
    for (const [i, [id, expected]] of steps.entries()) {
      const { spot, asked } = await now.press(id, { anyway: true, wait: 350 }), stands = await now.state()
      held(`${what}, step ${i + 1}, ${id}`, typeof expected === 'string' ? stands.here : stands.open, expected)
      if (!spot.own) say(`      ${id} lies under ${spot.top}`)
      if (asked.length) say(`      asked ${short(asked)}`)
      if (i === steps.length - 1 && size === '390') await writeFile(join(out, `things-${what.replace(/[^a-z]+/g, '-')}.png`), await now.shot(false))
    }
  })
  await fresh('things', frame, async now => {
    say(`  a box without a size: ${short(await now.spot('#hidden-box'))}, its label ${short(await now.spot('#big-label'))}`)
    await now.press('#big-label'); say(`  its label pressed: ${await now.page.run(() => document.querySelector('#hidden-box').checked)}`)
  })
})

// -- Fields --
await part('what a field takes', async () => {
  for (const [id, , text] of FIELDS) await fresh('fields', WIDE, async now => {
    const value = () => now.page.run(id => { const e = document.getElementById(id); return 'checked' in e && e.type === 'checkbox' ? e.checked : e.value ?? e.textContent }, id), was = await value()
    const came = await within(6000, now.fill(`#${id}`, text))
    const typed = came === HUNG ? 'HUNG' : await value()
    const set = await now.page.run((id, text) => { const e = document.getElementById(id); try { if ('value' in e && e.type !== 'file') e.value = text; else return 'cannot'; return e.value } catch (problem) { return String(problem) } }, id, text)
    say(`  ${id}: was ${short(was)}, asked for ${short(text)}, typed in gives ${short(typed)}${came && came !== HUNG ? ` (${came})` : ''}, set by a script gives ${short(set)}, fits ${await now.page.run(id => document.getElementById(id).validity?.valid ?? null, id)}`)
  })
  await fresh('fields', WIDE, async now => {
    await now.fill('#text-had', '')
    const empty = await now.page.run(() => document.querySelector('#text-had').value)
    await now.page.run(() => { document.execCommand('delete') })
    say(`  nothing written over what stood there leaves ${short(empty)}, and then deleted ${short(await now.page.run(() => document.querySelector('#text-had').value))}`)
    await now.fill('#choice', 'year'); await now.page.run(() => { document.querySelector('#choice').focus() })
    for (const letter of 'ye') await now.key(letter, `Key${letter.toUpperCase()}`, letter)
    say(`  a choice after typing "ye" on it: ${short(await now.page.run(() => document.querySelector('#choice').value))}`)
  })
})
await part('fields that open something of the browser when they are pressed', async () => {
  for (const [size, frame] of [['1280', WIDE], ['390', PHONE]]) for (const id of ['choice', 'date', 'time', 'colour', 'file', 'list']) {
    const came = await within(25_000, fresh('fields', frame, async now => {
      const { told } = await now.press(`#${id}`), answered = told.find(e => e.what === '— the press is answered'), stands = await within(5000, now.state()), shot = stands === HUNG ? HUNG : await within(8000, now.shot(false))
      if (Buffer.isBuffer(shot)) await writeFile(join(out, `field-${size}-${id}.png`), shot)
      const later = await within(8000, now.press('#send', { anyway: true, wait: 500 })), end = later === HUNG ? HUNG : await within(5000, now.state())
      return `pressed ${answered?.ms} ms ${answered?.more ?? ''}, then ${stands === HUNG ? 'NO ANSWER' : `focus ${stands.focus}`}, picture ${shot === HUNG ? 'NONE' : 'taken'}, and the next press ${end === HUNG ? 'HUNG' : `leads to ${end.at}`}; ${told.filter(e => /file|window|Target/i.test(e.what)).map(e => e.what).join()}`
    }).catch(problem => `FAILED ${problem}`))
    say(`  ${size}, ${id}: ${came === HUNG ? 'HUNG' : came}`)
    if (came === HUNG) { wrong++; await from.close(); from = await browser() }
  }
}, 400_000)

await from.close()
await writeFile(join(out, 'engine.json'), JSON.stringify(kept, null, 1))
say(`\n${wrong} times otherwise than expected`)
