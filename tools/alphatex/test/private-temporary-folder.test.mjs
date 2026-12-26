import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, realpathSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { usePrivateTemporaryFolder } from '../private-temporary-folder.mjs'

const viewer = fileURLToPath(new URL('../viewer.mjs', import.meta.url))

// `own` is the place of the private folder in a temporary folder made for the test.
function withTemporaryFolder(use) {
  const given = process.env.TMPDIR
  const shared = realpathSync(mkdtempSync(join(tmpdir(), 'masc-shared-')))
  process.env.TMPDIR = shared
  try { use(shared, join(shared, `masc-${process.geteuid()}`)) }
  finally {
    if (given === undefined) delete process.env.TMPDIR
    else process.env.TMPDIR = given
    rmSync(shared, { recursive: true, force: true })
  }
}

function check(shared) {
  const score = join(shared, 'riff.atex')
  writeFileSync(score, '\\title "Riff"\n.\n:4 3.6 5.6 7.6 5.6\n')
  return spawnSync(process.execPath, [viewer, score, '--check'], { encoding: 'utf8' })
}

test('a music program that a person starts takes the folder that no Keeper enters', () => withTemporaryFolder((shared, own) => {
  mkdirSync(own, { mode: 0o755 })
  const run = check(shared)
  assert.equal(run.status, 0, run.stderr)
  assert.equal(statSync(own).mode & 0o777, 0o700)
  usePrivateTemporaryFolder()
  assert.equal(tmpdir(), own)
  usePrivateTemporaryFolder()
  assert.equal(tmpdir(), own, 'a program that has it already stays in it')
}))

test('a music program does not follow a link put in the place of that folder', () => withTemporaryFolder((shared, own) => {
  const elsewhere = join(shared, 'elsewhere')
  mkdirSync(elsewhere)
  symlinkSync(elsewhere, own)
  const run = check(shared)
  assert.equal(run.status, 1, run.stdout)
  assert.ok(run.stderr.includes(own), run.stderr)
}))
