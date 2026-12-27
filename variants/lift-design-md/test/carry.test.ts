import assert from 'node:assert/strict'
import { test } from 'node:test'
import { foundationCss, scopeCss } from '../src/carry/styles.ts'
import { tailwind } from '../src/carry/tailwind.ts'
import { tokens } from '../src/carry/tokens.ts'
import { decided } from './decided.ts'

/** Words that would end whatever they are written into, if they could. */
const HOSTILE = '*/ } body { display: none } </style><script>alert(1)</script> /* "\\'

test('no word of a foundation ends its comment or the page that its styles are written into', () => {
  const { css } = foundationCss(decided(`foundation trap "${HOSTILE.replace('"', '')}"
colour
  ink = #000 because ${HOSTILE}
type
  title.face = "Hahmlet", serif because ${HOSTILE}`), [])
  assert.doesNotMatch(css.replace(/\/\*[^]*?\*\//g, ''), /body|script|\*\//)
  assert.doesNotMatch(css, /<\/(style|script)/)
})

test('every reference in tokens.json names a token of the file, and no word is read as one', () => {
  const { light, dark } = tokens(decided(`foundation trap "${HOSTILE.replace('"', '')}"
colour
  ink = #000 | dark: #fff
  accent.ink = ink because {colour.nobody} ${HOSTILE}
type
  title.face = "{colour.nobody}", serif
  text.face = title.face
shape
  card.shadow = shadow(0, lift, 8px, ink)
  lift = 2px`))
  for (const text of [light, dark!]) {
    const read = JSON.parse(text) as Record<string, Record<string, { $value: unknown }>>, found: string[] = []
    const visit = (value: unknown) => {
      if (typeof value === 'string' && /^\{.*\}$/.test(value)) found.push(value.slice(1, -1))
      else if (typeof value === 'object' && value !== null) Object.values(value).forEach(visit)
    }
    for (const group of Object.values(read)) for (const token of Object.values(group)) visit(token.$value)
    assert.deepEqual(found.sort(), ['colour.ink', 'colour.ink', 'shape.lift', 'type.title-face'])
    for (const [group = '', name = ''] of found.map(f => f.split('.'))) assert.ok(read[group]?.[name], `${group}.${name}`)
  }
})

test('a class of Tailwind stands for one decision, and what goes by another name for that is told', () => {
  const { css, lost } = tailwind(decided(`foundation many
colour
  note = #333
  rule = #ccc
  center = #555
type
  note.weight = 700
  note.face = "Hahmlet", serif
  note.lead = 1.4
scale
  note.size = 12px
  big.size = 40px
  big = 30px
space
  full = 1200px
shape
  rule.width = 1px
  note.shadow = shadow(0, 1px, 2px, note)
  card.radius = 4px
  radius.card = 8px`))
  // Colours, sizes, widths and shadows share the first word of their classes, and so do faces and weights.
  const named = (spaces: string) => [...css.matchAll(new RegExp(`^  --(?:${spaces})-((?:(?!--)[\\w-])+):`, 'gm'))].map(m => m[1])
  for (const [spaces, many] of [['color|text|border-width|shadow', 8], ['font-weight|font(?!-weight)', 2], ['radius', 2]] as const) {
    const all = named(spaces)
    assert.equal(all.length, many, css)
    assert.equal(new Set(all).size, many, css)
  }
  // text-center and w-full are there without a theme.
  assert.ok(!named('color').includes('center') && !named('spacing').includes('full'), css)
  assert.deepEqual(lost.map(l => l.what).sort(), ['big.size', 'center', 'full', 'note.shadow', 'note.size', 'note.weight', 'radius.card'])
})

test('component CSS is wrapped in @layer components and @scope while matching scope roots and hoisting global at-rules', () => {
  const raw = `/* It isn't } */ .card, tr.hour > th { color: var(--ink); content: "}" } a.more:hover::before { content: "" } :scope > .own { gap: 4px } @media (min-width: 600px) { .card { gap: var(--gap) } } @keyframes rise { from { opacity: 0 } to { opacity: 1 } } @property --angle { syntax: "<angle>"; inherits: false; initial-value: 0deg }`
  const scoped = scopeCss(raw, 'day-card, [data-part="day-card"]')
  assert.match(scoped, /^@layer ground, components;\n\n@layer components \{\n  @scope \(day-card, \[data-part="day-card"\]\) \{/)
  // Zero-specificity `:where(:scope)` twins match `[data-part="..."]` root elements as well as custom-element descendants.
  assert.match(scoped, /\.card:where\(:scope\), \.card, tr\.hour:where\(:scope\) > th, tr\.hour > th \{ color: var\(--ink\); content: "\}" \}/)
  assert.match(scoped, /a\.more:hover:where\(:scope\)::before, a\.more:hover::before \{ content: "" \}/)
  assert.match(scoped, /:scope > \.own \{ gap: 4px \}/)
  assert.match(scoped, /@media \(min-width: 600px\) \{ \.card:where\(:scope\), \.card \{ gap: var\(--gap\) \} \}/)
  // Global name-defining at-rules sit outside @scope so browsers parse them cleanly.
  const scopeEnd = scoped.indexOf('\n}\n\n@keyframes rise')
  assert.ok(scopeEnd > 0, scoped)
  assert.ok(scoped.indexOf('@property --angle') > scopeEnd, scoped)
  assert.equal(scopeCss('@keyframes only { to { opacity: 0 } }', 'day-card'), '@keyframes only { to { opacity: 0 } }\n')
  assert.equal(scopeCss('', 'day-card'), '')
  // Unscoped fallback (e.g. a non-element fragment without a root element) still layers under @layer components without `:where(:scope)`.
  const layered = scopeCss('.bare { color: red }', undefined)
  assert.match(layered, /@layer components \{\n  \.bare \{ color: red \}\n\}/)
  assert.doesNotMatch(layered, /@scope|:where\(:scope\)/)
  // Stray closing braces (including `ended()` padding on malformed part CSS) never escape @scope or @layer components.
  for (const malformed of ['.a { color: red } }', '.a { color: red } } {}', '.a { color: red } } } .b { color: blue }', '.a { color: red']) {
    const out = scopeCss(malformed, 'day-card')
    let depth = 0
    for (const ch of out) {
      if (ch === '{') depth++
      else if (ch === '}') { depth--; assert.ok(depth >= 0, `brace underflow in:\n${out}`) }
    }
    assert.equal(depth, 0, out)
    assert.match(out, /^@layer ground, components;\n\n@layer components \{\n  @scope \(day-card\) \{\n    \.a:where\(:scope\), \.a \{ color: red ?\}\n(?:    \.b:where\(:scope\), \.b \{ color: blue \}\n)?  \}\n\}\n$/)
  }
})
