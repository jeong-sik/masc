// A foundation read off a DESIGN.md: what stands in its YAML, what only its
// words say, and what cannot come along.
import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { guide } from '../src/carry/guide.ts'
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

/** What a file comes to: each line as its value, how it is made and why, and what was told of. */
async function read(source: string) {
  const { foundation, lost } = await lift('design.md', Buffer.from(source), 'clay', 'en', eyes), { read: { definitions, about }, values } = decided(foundation)
  const lines = new Map(definitions.map(d => [d.name, { because: d.because, made: d.light, is: values.get(d.name) }]))
  const is = (name: string) => { const value = lines.get(name)?.is; return value && `${textOf(value.light)}${value.dark ? ` | dark: ${textOf(value.dark)}` : ''}` }
  return { foundation, about, is, because: (name: string) => lines.get(name)?.because, told: lost.map(l => `${l.what}. ${l.say}`).join('\n') }
}

const KILN = `---
version: alpha
name: Kiln
description: A shop for bowls. It opens in October.
colors:
  ink: "#2a211b"
  glaze: "#2f4a7a"
  glaze-wash: "#d9e0ec"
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
  assert.deepEqual(['glaze', 'title.size', 'title.weight', 'text.size', 'radius', 'space.md'].map(is), ['#2f4a7a', '40px', '700', '17px', '6px', '16px'])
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
  assert.deepEqual(['deep-water', 'paper', 'body.face', 'title.size', 'title.lead', 'space.1'].map(is), ['#12324a', '#ffffff | dark: #101418', '"Pretendard"', '48px', '1.1', '8px'])
  assert.equal(because('deep-water'), 'the ground of every page')
  // A name in letters that a name here cannot have is kept in the words.
  assert.match(foundation, /^ +red += #c10007 +because 등대: the lamp$/m)
  assert.doesNotMatch(foundation, /2026|#ff00ff|51\.2|76\.8/)
  for (const left of ['Foam (#3b82f6 at 50% opacity)', 'Between cards (16–24px)']) assert.ok(told.includes(left), `${left} is not in\n${told}`)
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

test('a file that nothing can be read off says so, and one of ours says where its foundation is', PATIENT, async () => {
  const refused = (source: string, why: RegExp) => assert.rejects(read(source), (error: unknown) => error instanceof Refusal && why.test(error.message))
  await refused('# Notes\n\nWe like blue.', /no value that can be read/)
  await refused('---\ncolors: { ink: "#222" }\n---\n\n```yaml\ncolors: { ink: "#333" }\n```\n', /colors stands in the YAML that begins at line 2 and in that at line 6/)
  await refused(guide({ name: 'clay', version: '1.0.0', decided: decided('foundation clay\ncolour\n  ink = #222222\n'), components: new Map(), called: new Map(), files: new Set(), lost: [] }), /foundation\.txt/)
})
