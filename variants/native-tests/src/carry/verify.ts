// verify.mjs: a zero-dependency Node ESM verification script shipped inside
// every release so consumers can check SHA-256 hashes, file completeness, and
// token consistency in CI without installing Design Studio.

export const VERIFY = 'verify.mjs'

const SCRIPT = String.raw`#!/usr/bin/env node
// Verifies a Design Studio release folder against release.json:
// SHA-256 hashes, byte sizes, file completeness, and token consistency.
// Usage: node verify.mjs [release-dir]
import { createHash } from 'node:crypto'
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { dirname, join, relative, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'

const MANIFEST = 'release.json'
const root = resolve(process.argv[2] ?? dirname(fileURLToPath(import.meta.url)))
const problems = []

const fail = message => {
  process.stderr.write('FAIL: ' + message + '\n')
  process.exit(1)
}

const manifestPath = join(root, MANIFEST)
if (!existsSync(manifestPath)) fail(MANIFEST + ' not found in ' + root)

let manifest
try {
  manifest = JSON.parse(readFileSync(manifestPath, 'utf8'))
} catch (error) {
  fail('could not parse ' + MANIFEST + ': ' + (error instanceof Error ? error.message : String(error)))
}

if (
  !manifest ||
  typeof manifest !== 'object' ||
  typeof manifest.name !== 'string' ||
  !manifest.name ||
  ('version' in manifest && (typeof manifest.version !== 'string' || !manifest.version)) ||
  !manifest.files ||
  typeof manifest.files !== 'object' ||
  Array.isArray(manifest.files)
) {
  fail(MANIFEST + ' must contain non-empty string "name" and object "files", and "version" only as a non-empty string')
}
// A draft that somebody took without giving it out has no version.
const called = 'version' in manifest ? manifest.name + '@' + manifest.version : manifest.name

const entries = Object.entries(manifest.files).filter(([file]) => file !== MANIFEST)
if (!entries.length) problems.push(MANIFEST + ' lists no files')

const isSafe = file => {
  if (!file || file.startsWith('/') || file.includes('\\') || file.includes('\0')) return false
  const parts = file.split('/')
  if (parts.some(part => !part || part === '.' || part === '..')) return false
  const full = resolve(root, file)
  const rel = relative(root, full)
  return rel !== '' && rel !== '..' && !rel.startsWith('..' + sep) && !rel.startsWith(sep)
}

const listed = new Set()
const contents = new Map()
for (const [file, meta] of entries) {
  listed.add(file)
  if (!isSafe(file)) {
    problems.push('unsafe manifest path: ' + file)
    continue
  }
  if (!meta || typeof meta !== 'object' || typeof meta.sha256 !== 'string' || !/^[0-9a-f]{64}$/.test(meta.sha256)) {
    problems.push('invalid sha256 entry in ' + MANIFEST + ': ' + file)
    continue
  }
  const full = resolve(root, file)
  if (!existsSync(full) || !statSync(full).isFile()) {
    problems.push('missing file: ' + file)
    continue
  }
  const data = readFileSync(full)
  contents.set(file, data)
  if (typeof meta.bytes === 'number' && meta.bytes !== data.length) {
    problems.push('size mismatch: ' + file + ' (expected ' + meta.bytes + ' bytes, got ' + data.length + ' bytes)')
  }
  const actual = createHash('sha256').update(data).digest('hex')
  if (actual !== meta.sha256) {
    problems.push('hash mismatch: ' + file + ' (expected ' + meta.sha256 + ', got ' + actual + ')')
  }
}

// Detect untracked or stale files left behind inside the release directory (ignoring dotfiles and release.json).
const walk = dir => {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue
    const full = join(dir, entry.name)
    if (entry.isDirectory()) {
      walk(full)
    } else if (entry.isFile()) {
      const rel = relative(root, full).split(sep).join('/')
      if (rel !== MANIFEST && !listed.has(rel)) problems.push('unexpected file: ' + rel)
    }
  }
}
walk(root)

// Token completeness: verify JSON structure, alias targets, dark/light parity, and CSS custom properties.
const readTokens = file => {
  const raw = contents.get(file)
  if (!raw) return undefined
  let parsed
  try {
    parsed = JSON.parse(raw.toString('utf8'))
  } catch (error) {
    problems.push('invalid JSON in ' + file + ': ' + (error instanceof Error ? error.message : String(error)))
    return undefined
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    problems.push(file + ' must be a JSON object')
    return undefined
  }
  const keys = new Set()
  const cssKeys = new Set()
  const refs = []
  const collectRefs = (from, value) => {
    if (typeof value === 'string' && /^\{[^}]+\}$/.test(value)) refs.push({ from, target: value.slice(1, -1) })
    else if (Array.isArray(value)) for (const item of value) collectRefs(from, item)
    else if (value && typeof value === 'object') for (const item of Object.values(value)) collectRefs(from, item)
  }
  for (const [group, groupEntries] of Object.entries(parsed)) {
    if (group.startsWith('$')) continue
    if (!groupEntries || typeof groupEntries !== 'object' || Array.isArray(groupEntries)) {
      problems.push(file + ': group "' + group + '" must be an object')
      continue
    }
    for (const [name, token] of Object.entries(groupEntries)) {
      if (name.startsWith('$')) continue
      keys.add(group + '.' + name)
      cssKeys.add(name)
      if (!token || typeof token !== 'object' || !('$value' in token)) {
        problems.push(file + ': token "' + group + '.' + name + '" is missing $value')
      } else {
        collectRefs(group + '.' + name, token.$value)
      }
    }
  }
  for (const { from, target } of refs) {
    if (!keys.has(target)) problems.push(file + ': token "' + from + '" references missing token "{' + target + '}"')
  }
  return { keys, cssKeys }
}

let tokenCount = 0
if (listed.has('tokens.json')) {
  const light = readTokens('tokens.json')
  if (light) {
    tokenCount = light.keys.size
    if (listed.has('foundation.css') && contents.has('foundation.css')) {
      const stripped = contents.get('foundation.css').toString('utf8').replace(/\/\*[^]*?\*\//g, '')
      const declared = new Set([...stripped.matchAll(/--([a-z][a-z0-9-]*)\s*:/gi)].map(m => m[1]))
      for (const name of light.cssKeys) {
        if (!declared.has(name)) problems.push('foundation.css: missing custom property "--' + name + '" declared in tokens.json')
      }
    }
    if (listed.has('tokens.dark.json')) {
      const dark = readTokens('tokens.dark.json')
      if (dark) {
        for (const key of light.keys) if (!dark.keys.has(key)) problems.push('tokens.dark.json: missing token "' + key + '" present in tokens.json')
        for (const key of dark.keys) if (!light.keys.has(key)) problems.push('tokens.dark.json: extra token "' + key + '" absent from tokens.json')
      }
    }
  }
}

if (problems.length) {
  process.stderr.write('FAIL ' + called + ': ' + problems.length + ' problem(s)\n')
  for (const problem of problems) process.stderr.write('  - ' + problem + '\n')
  process.exit(1)
}
process.stdout.write(
  'OK ' + called + ': ' + entries.length + ' files verified' + (tokenCount ? ', ' + tokenCount + ' tokens' : '') + '\n'
)
`

export const verifyFile = (): string => SCRIPT
