import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { transformRelayGraphql } from '../../dev/relay-plugin'

const source = resolve('src/Example.ts')
const output = resolve('src/__generated__')

function transform(body: string, declaration = "import { graphql as tag } from 'relay-runtime'") {
  return transformRelayGraphql(`${declaration}\n${body}`, source, output)?.code
}

describe('Relay template binding', () => {
  it.each([
    'for (const tag of tags) use(tag`local`)',
    'for (const tag in tags) use(tag`local`)',
    'function run() { if (flag) { var tag = other } return tag`local` }',
    'const klass = class tag { run() { return tag`local` } }',
    'switch (n) { case 1: const tag = other; use(tag`local`) }',
    'try { run() } catch ({ tag }) { use(tag`local`) }',
  ])('keeps a local tag in %s', body => {
    expect(transform(body)).toBeUndefined()
  })

  it.each([
    'const value = { tag() { return tag`query ExampleQuery { id }` } }',
    'function run(value = tag`query ExampleQuery { id }`) { var tag = other; return value }',
    'function run() { type tag = number; return tag`query ExampleQuery { id }` }',
    'const value = tag`query # the name follows this comment\n ExampleQuery { id }`',
    'const value = tag`query, ExampleQuery { id }`',
    'const value = tag`query ExampleQuery { note(text: "line\\nbreak") }`',
  ])('selects the imported artifact in %s', body => {
    expect(transform(body)).toContain('./__generated__/ExampleQuery.graphql.ts')
  })

  it.each([
    String.raw`import { "gr\x61phql" as tag } from 'rel\x61y-runtime'`,
    String.raw`import { gr\u0061phql as tag } from 'relay-runtime'`,
    String.raw`import { "grap\hql" as tag } from 'react-relay'`,
    "import { 'grap\\\nhql' as tag } from 'relay-runtime'",
  ])('parses escaped imports even after a regex containing a backtick in %s', declaration => {
    expect(transform('tag`query ExampleQuery { id }`', 'const tick = /`/\n' + declaration))
      .toContain('./__generated__/ExampleQuery.graphql.ts')
  })

  it('resolves each use in its own scope', () => {
    const local = 'for (const tag of tags) use(tag`local`)'
    const result = transform(local + '\nconst query = tag`fragment Example_query on Query { id }`')
    expect(result).toContain(local)
    expect(result).toContain('./__generated__/Example_query.graphql.ts')
  })

  it.each([
    'tag`query First { id } query Second { id }`',
    'tag`fragment MissingType { id }`',
    'tag`{ id }`',
    'tag`query Dynamic { ${name} }`',
  ])('refuses a tag that cannot name one static artifact in %s', body => {
    expect(() => transform(body)).toThrow()
  })
})
