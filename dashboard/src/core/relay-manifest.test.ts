import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { afterEach, expect, it } from 'vitest'
import project from '../../package.json' with { type: 'json' }

const roots: string[] = []
afterEach(() => {
  for (const dir of roots.splice(0)) rmSync(dir, { recursive: true, force: true })
})

function fixture() {
  const root = mkdtempSync(join(tmpdir(), 'relay-persistence-'))
  roots.push(root)
  const src = join(root, 'operations')
  const script = join(root, 'scripts', 'persisted-documents.mjs')
  const file = join(root, 'artifacts', 'bundle.json')
  const compiler = dirname(createRequire(import.meta.url).resolve('relay-compiler'))
  for (const dir of [src, dirname(script), join(root, 'node_modules')]) mkdirSync(dir)
  symlinkSync(compiler, join(root, 'node_modules', 'relay-compiler'), 'dir')
  copyFileSync(resolve(import.meta.dirname, '../../scripts/persisted-documents.mjs'), script)
  writeFileSync(join(root, 'schema.graphql'), 'type Query { greeting: String }')
  const relay = {
    ...project.relay, src: './operations', schema: './schema.graphql', artifactDirectory: './generated',
    persistConfig: { ...project.relay.persistConfig, file: './artifacts/bundle.json' },
  }
  writeFileSync(join(root, 'package.json'), JSON.stringify({ type: 'module', relay }))
  const add = (name: string, field = 'greeting') => {
    const operation = `query ${name}Query { ${field} }`
    const path = join(src, `${name}.ts`)
    writeFileSync(path, `export const op = graphql\`${operation}\`;\n`)
    return path
  }
  const compile = (...args: string[]) => execFileSync(process.execPath, [script, ...args], { cwd: root, stdio: 'pipe' })
  const bytes = () => readFileSync(file, 'utf8')
  return { add, bytes, compile, file }
}

it('generates the active operation set from an empty tree and drops removed operations', () => {
  const { add, bytes, compile } = fixture()
  add('Welcome')
  const retired = add('Older')
  compile()
  expect(Object.keys(JSON.parse(bytes()))).toHaveLength(2)
  rmSync(retired)
  compile()
  const entries = Object.entries(JSON.parse(bytes()) as Record<string, string>)
  expect(entries).toHaveLength(1)
  const [id, text] = entries[0]!
  expect(text).toContain('query WelcomeQuery')
  expect(id).toBe(createHash('sha256').update(text).digest('hex'))
  compile('--check')
})

it('rejects stale documents without changing them and keeps the previous file on compiler failure', () => {
  const { add, bytes, compile, file } = fixture()
  add('Welcome')
  compile()
  const valid = bytes()
  writeFileSync(file, '{}\n')
  expect(() => compile('--check')).toThrow()
  expect(bytes()).toBe('{}\n')
  writeFileSync(file, valid)
  add('Broken', 'missingField')
  expect(() => compile()).toThrow()
  expect(bytes()).toBe(valid)
})
