// A foundation read off a DESIGN.md: what stands in its YAML, what only its
// words say, and what cannot come along.
import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { guide } from '../src/carry/guide.ts'
import { startsOf } from '../src/carry/starts.ts'
import { cssName } from '../src/css.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { Refusal } from '../src/expression.ts'
import { lift } from '../src/lift/lift.ts'
import { textOf } from '../src/lift/value.ts'
import { decided } from './decided.ts'
import { browser as program, drawing } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }
let eyes: Browser
before(async () => { if (program) eyes = await startBrowser(program) })
after(() => eyes?.close())

/** What a file comes to: its values and why they are so, and what was told of. */
async function read(source: string) {
  const { foundation = '', lost } = await lift('design.md', Buffer.from(source), 'clay', 'en', eyes), { read: { definitions, about }, values } = decided(foundation)
  const reasons = new Map(definitions.map(d => [d.name, d.because]))
  const is = (name: string) => { const value = values.get(name); return value && `${textOf(value.light)}${value.dark ? ` | dark: ${textOf(value.dark)}` : ''}` }
  return { foundation, about, is, because: (name: string) => reasons.get(name), told: lost.map(l => `${l.what}. ${l.say}`).join('\n') }
}

const KILN = `---
version: alpha
name: Kiln
description: A shop for bowls. It opens in October.
colors:
  ink: "#2a211b"
  glaze: "#2f4a7a"
  glaze-wash: "#d9e0ec"
  celadon: "#00ffcc"
  edge: "{colors.ink}"
typography:
  title:
    fontFamily: Gowun Batang, serif
    fontSize: 2.5rem
    fontWeight: "700"
    lineHeight: 1.1
    textTransform: uppercase
  text:
    fontFamily: "{typography.title.fontFamily}"
    fontSize: 17px
rounded:
  DEFAULT: 6px
  full: 9999px
spacing:
  md: 16px
components:
  button:
    backgroundColor: "{colors.glaze}"
---
# Kiln

## Colors

- **Glaze** (\`{colors.glaze}\` — #2f4a7a) and **Wash** (\`{colors.glaze-wash}\`): 1px lines and grounds in the blue of the bowls.
- **Ash** (\`#8a8178\`): the fired edges.

## Shapes

- Photographs sit in \`{rounded.DEFAULT}\` frames.

| Token | Value | Use |
|---|---|---|
| \`{rounded.full}\` | 9999px | the seal |
`

test('a DESIGN.md gives its values, and what its words say of each of them', PATIENT, async () => {
  const { is, because, about, foundation, told } = await read(KILN)
  // Without any red, celadon is one that comes back with some when a browser says it in another space.
  assert.deepEqual(['glaze', 'celadon', 'title.size', 'title.weight', 'text.size', 'radius', 'space.md'].map(is), ['#2f4a7a', '#00ffcc', '40px', '700', '17px', '6px', '16px'])
  assert.match(foundation, /^ +edge += ink$/m)
  assert.match(foundation, /^ +text\.face += title\.face$/m)
  assert.equal(about, 'Kiln: A shop for bowls.')
  // One sentence can be about two of them, and another can only name one.
  for (const name of ['glaze', 'glaze-wash']) assert.match(because(name) ?? '', /1px lines and grounds in the blue of the bowls\.$/)
  assert.equal(because('radius'), 'Photographs sit in {rounded.DEFAULT} frames.')
  assert.equal(because('radius.full'), 'the seal')
  // The YAML holds, and what is only in the words is told.
  for (const left of ['Ash (#8a8178)', 'typography.title.textTransform', 'components.button', 'description']) assert.ok(told.includes(left), `${left} is not in\n${told}`)
})

test('without YAML the lists and tables are read, and nothing else is taken for a value', PATIENT, async () => {
  const { is, because, foundation, told } = await read(`# Harbour

## Color Palette

- **Deep Water** (\`#12324a\`): the ground of every page
- **Foam** (\`#3b82f6\` at 50% opacity): the ring around a field
- 등대 (\`#c10007\`): the lamp

| Name | Value | Dark |
|---|---|---|
| Paper | \`#ffffff\` | \`#101418\` |

## Typography

### Font Family

- **Body**: \`Pretendard\`, and a font of the system before it is there
- **Dates** such as \`2026.8.14\` are set in the same

| Role | Font | Size | Weight | Line Height |
|---|---|---|---|---|
| Title | Pretendard | 4.8rem (48px) | 700 | 1.1 (52.8px) |

## Layout

### Spacing

| Step | rem | px |
|---|---|---|
| 1 | 0.8rem | 8px |

- **Between cards**: 16–24px

## Components

- **Alarm** (\`#ff00ff\`): the button that stops the crane
`)
  // This site has 10px to a rem.
  assert.deepEqual(['deep-water', 'paper', 'body.face', 'title.size', 'title.lead', 'space.1'].map(is), ['#12324a', '#ffffff | dark: #101418', 'own("Pretendard")', '48px', '1.1', '8px'])
  assert.equal(because('deep-water'), 'the ground of every page')
  // A name in letters that a name here cannot have is kept in the words.
  assert.match(foundation, /^ +red += #c10007 +because 등대: the lamp$/m)
  assert.doesNotMatch(foundation, /2026|#ff00ff|51\.2|76\.8/)
  for (const left of ['Foam (#3b82f6 at 50% opacity)', 'Between cards (16–24px)']) assert.ok(told.includes(left), `${left} is not in\n${told}`)
})

test('what stands under a heading that says nothing of values is told, and not said to have come along', PATIENT, async () => {
  const { foundation, told } = await read(`# Mill

- **Husk** (\`#d8c7a0\`): sacks

## Colors

- **Rye** (\`#8a5a2b\`): bread

## Farben

| Name | Hex |
|---|---|
| Mehl | \`#f7f0e6\` |

## Type

We set all of it in one size.
`)
  assert.doesNotMatch(foundation, /#d8c7a0|#f7f0e6/)
  assert.match(told, /^Colors, Type\. Of these sections the values came along/m)
  assert.match(told, /^Farben, Mill\. Nothing of these sections was read/m)
})

test('a value is found beside its custom property, and what is no single value is told by its name', PATIENT, async () => {
  const { is, because, told } = await read(`# Ferry

## Colors

### Surfaces and type

- **Hull** (\`#1c2940\` / \`--c-hull\`): the band at the top
- **Rope** (\`--c-rope\` = \`#c3a856\`): lines
- **Deck** (\`--c-deck\`): \`#f6f4f1\`
- **Buoy**: \`--c-buoy\` (\`#cf2e2e\`)
- **Lamp** (\`#ffd11a\`): 필요하면 더 어두운 \`#b86700\`, 곧 밤의 색
- **Foam** (\`#ffffff\` / \`#fdfdfc\`): over photographs
- **Success**: a green such as \`#4a6b4f\`

| Name | Use | Value |
|---|---|---|
| Night | the pages after the last ferry | \`#10131c\` |
| Dusk | the last ferry | \`linear-gradient(90deg, #1c2940, #cf2e2e)\` |

## Typography

- **Timetable**: \`line-height: 1.8\`

| Role | Font | Stands in for the font | Size | LH |
|---|---|---|---|---|
| Title | \`Gowun Batang\` | \`Noto Serif KR\` | 40px | 1.2 |
| Notes | \`Gowun Batang\` | \`Noto Serif KR\` | \`clamp()\` | 1.6 |

| Size | Font size | LH |
|---|---|---|
| 64 | 64px | 140 |

## Depth

| Level | Shadow | Use |
|---|---|---|
| 1 | background \`#f6f4f1\` | cards |

The fonts come by \`@font-face\`, and the buttons are in \`@parts/button.html\`.
`)
  assert.deepEqual(['hull', 'rope', 'deck', 'buoy', 'lamp', 'night', 'title.face', 'title.lead', 'type.64.size'].map(is), ['#1c2940', '#c3a856', '#f6f4f1', '#cf2e2e', '#ffd11a', '#10131c', 'own("Gowun Batang")', '1.2', '64px'])
  // What it is called in a style sheet stays with it, and no word of another script is lost.
  assert.deepEqual(['hull', 'deck', 'lamp', 'night'].map(because), ['--c-hull: the band at the top', '--c-deck', '필요하면 더 어두운 #b86700, 곧 밤의 색', 'the pages after the last ferry'])
  // 140 is a percentage that nobody wrote, and 140 times the letters to a browser.
  for (const left of ['Foam (#ffffff / #fdfdfc)', 'Success', 'Dusk', 'Timetable (line-height: 1.8)', 'typography.Notes (size)', '64 (140)', 'Level 1', 'parts/button.html']) assert.ok(told.includes(left), `${left} is not in\n${told}`)
  assert.doesNotMatch(told, /font-face/)
})

test('a group for the dark gives the same names another value there', PATIENT, async () => {
  const { is } = await read(`---
colors:
  light: { paper: "#ffffff", ink: "#222222" }
  dark: { paper: "#111111", ink: "#eeeeee" }
  seal: "{colors.dark.paper}"
---`)
  // What one of them says of the other theme is that value in both.
  assert.deepEqual(['paper', 'ink', 'seal'].map(is), ['#ffffff | dark: #111111', '#222222 | dark: #eeeeee', '#111111 | dark: #111111'])
})

test('a size that grows ends on the numbers that its author wrote', PATIENT, async () => {
  // Tools that make such sizes cut their digits, so that no two of them end on quite the same screen.
  const { is } = await read(`---
typography:
  title:
    fontSize: clamp(2rem, 1.4rem + 2.6vw, 3.75rem)
  text:
    fontSize: clamp(1rem, 0.9571rem + 0.1857vw, 1.125rem)
---
`)
  assert.deepEqual(['title.size', 'text.size'].map(is), ['32px..60px', '16px..18px'])
})

test('YAML that other programs read otherwise is told with its line', PATIENT, async () => {
  const { is, told } = await read(`---
colors:
  ink: #222222
  paper: "#ffffff" # as white as it gets
  ink: "#000000"
  seal: "#c1000
spacing: [4px, 8px]
---`)
  assert.deepEqual(['ink', 'paper'].map(is), ['#222222', '#ffffff'])
  for (const line of [/^line 3\. .*comment/m, /^line 5\. ink stands there twice/m, /^line 6\. .*never closed/m, /spacing.*a list/]) assert.match(told, line)
})

const BOWLS = `foundation bowls "a shop, open 10시~6시"
screen = 360px..1200px
colour
  paper    = oklch(0.96 0.004 174) | dark: oklch(0.2 0.01 50)  because [the] white of the porcelain!
  ink      = #2a211b | dark: mix(#ffffff, paper, 10%)
  ink.soft = alpha(ink, 70%)
  glaze    = clear(oklch(0.46 0.13 262), paper, 4.5)  because 1~2 *thin* glazes; they run, because it is hot
type
  title.face = "Gowun Batang", serif
  seal.face  = own("Pretendard", sans-serif)
  seal.lead  = 1.35
scale
  text.size = 16px..18px
  seal.size = text.size * (1.1..1.3)
space
  card.pad = 20px
  card.gap = card.pad - 4px
shape
  lift        = 2px
  card.shadow = shadow(0, lift, 8px, alpha(ink, 12%))
  tilt        = -2deg
keep contrast(ink, paper) >= 7  because it is read by candlelight
keep area(glaze) <= 4%
`
function ours(source: string): string {
  const given = decided(source), begins = { name: 'bowls', foundation: given.read.name, components: new Map(), called: new Map(), apps: undefined, isTyped: false, isLinked: false, files: new Set(['foundation.css']), takes: new Map(), address: () => undefined }
  return guide({ ...begins, version: '1.0.0', decided: given, starts: startsOf(begins), fonts: new Map(), lost: [] })
}

test('a DESIGN.md that went out from here comes back as the foundation that it tells of', async () => {
  // In CSS, and so in the file, a full stop is a hyphen.
  const whole = (source: string) => { const { about, definitions, promises } = decided(source).read; return { about, lines: definitions.map(d => [cssName(d.name), d.facet, d.text, d.because]), promises: promises.map(p => [p.text, p.because]) } }
  const { foundation } = await read(ours(BOWLS))
  assert.deepEqual(whole(foundation), whole(BOWLS))
  // A name that another line is made of has to stay the same word.
  assert.match(foundation, /^ +card\.pad += 20px$/m)
  // A poster is made for one width.
  const POSTER = 'foundation poster "seen from the pier"\nscreen = 1123px\nscale\n  text.size = 17px\n'
  assert.deepEqual(whole((await read(ours(POSTER))).foundation), whole(POSTER))
})

test('a DESIGN.md of ours that somebody changed holds how a value is made, and tells what it did not take', async () => {
  const file = ours(BOWLS), change = (from: string, to: string) => { assert.ok(file.includes(from), file); return file.replace(from, to) }
  const { is, told } = await read(change('`#2a211b`', '`#000000`').replace('## Layout\n', '## Layout\n\nLeave the left side free.\n'))
  assert.equal(is('ink.soft')?.split(' |')[0], 'alpha(#000000, 70%)')
  for (const left of ['--ink-soft', 'Leave the left side free.', 'Files']) assert.ok(told.includes(left), `${left} is not in\n${told}`)
  // The lines of the file, and not ours.
  const rows = file.split('\n'), line = rows.findIndex(row => row.includes('`--ink-soft`')) + 1
  const refused = (source: string, ...says: readonly string[]) => assert.rejects(read(source), (error: unknown) => error instanceof Refusal && says.every(say => error.message.includes(say)))
  await refused(change('alpha(ink, 70%)', 'alpha(inc, 70%)'), `Line ${line}: `, 'inc')
  await refused(rows.toSpliced(line, 0, rows[line - 1] ?? '').join('\n'), `Line ${line + 1}: `, `line ${line}`)
})

test('a file that nothing can be read off says so', PATIENT, async () => {
  const refused = (source: string, why: RegExp) => assert.rejects(read(source), (error: unknown) => error instanceof Refusal && why.test(error.message))
  await refused('# Notes\n\nWe like blue.', /no value that can be read/)
  await refused('---\ncolors: { ink: "#222" }\n---\n\n```yaml\ncolors: { ink: "#333" }\n```\n', /colors stands in the YAML that begins at line 2 and in that at line 6/)
})
