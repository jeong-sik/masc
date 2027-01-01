import test from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { chmod, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { checkProgram, installedPrograms } from '../native-programs.mjs'
import { runtimeProgram } from './helpers/native-program.mjs'
import { installReleased, sourcesDigest } from '../native-release.mjs'

// A release on disk whose programs are shell scripts.
async function release(t, { sources, program = runtimeProgram, broken, sum } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'masc-native-release-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const content = join(root, 'content'), folder = join(root, 'v1.2.3'), directory = join(root, 'runtime')
  for (const path of [join(content, 'lib'), folder, directory]) await mkdir(path, { recursive: true })
  for (const name of installedPrograms()) {
    const body = broken?.name === name ? broken.body : program
    await writeFile(join(content, name), `#!/bin/sh\n${body}\n`); await chmod(join(content, name), 0o755)
  }
  await writeFile(join(content, 'lib/libshared.so'), 'library')
  await writeFile(join(content, 'sources.sha256'), `${sources ?? await sourcesDigest()}\n`)
  const asset = 'masc-alphatex-programs-linux-x64.tar.gz'
  assert.equal(spawnSync('tar', ['-czf', join(folder, asset), '-C', content, '.']).status, 0)
  const digest = sum ?? createHash('sha256').update(await readFile(join(folder, asset))).digest('hex')
  await writeFile(join(folder, 'SHA256SUMS'), `${'0'.repeat(64)}  install.sh\n${digest}  ${asset}\n`)
  return { directory, install: (arch = 'x64') => installReleased(directory, '1.2.3', { arch, base: pathToFileURL(root).href }) }
}

test('an install takes the programs of its release and keeps one that is already there', async t => {
  const { directory, install } = await release(t)
  const [kept, ...rest] = installedPrograms()
  await writeFile(join(directory, kept), 'kept'); await chmod(join(directory, kept), 0o755)
  await install()
  assert.deepEqual((await readdir(directory)).sort(), [...installedPrograms(), 'lib'].sort())
  assert.equal(await readFile(join(directory, kept), 'utf8'), 'kept')
  for (const name of rest) checkProgram(join(directory, name), name)
  assert.equal(await readFile(join(directory, 'lib/libshared.so'), 'utf8'), 'library')
})

test('the last helper must start before even the old libraries are replaced', async t => {
  const name = installedPrograms().at(-1)
  const { directory, install } = await release(t, { broken: { name, body: 'echo "usage: masc-music-native"; exit 1' } })
  await mkdir(join(directory, 'lib'))
  const old = join(directory, 'lib', 'old')
  await writeFile(old, 'working')
  await assert.rejects(install(), new RegExp(name))
  assert.deepEqual(await readdir(directory), ['lib'])
  assert.equal(await readFile(old, 'utf8'), 'working')
})

for (const [what, options, arch] of [
  ['built from other sources', { sources: 'f'.repeat(64) }],
  ['whose archive differs from its checksum', { sum: 'f'.repeat(64) }],
  ['which prints usage and exits zero', { program: 'echo "usage: masc-music-native"' }],
  ['which exits unsuccessfully after its answer', { program: runtimeProgram + '\nexit 1' }],
  ['returning a different program name', { program: runtimeProgram.replace('${0##*/}', 'other') }],
  ['returning a conflicting failure', { program: runtimeProgram.replace('"pid":', '"error":"failed","pid":') }],
  ['returning an old process identity', { program: runtimeProgram.replace('$$', '0') }],
  ['whose programs cannot load a library', { program: 'exit 127' }],
  ['whose programs need a newer glibc', { program: 'echo "version GLIBC_2.35 not found" >&2; exit 1' }],
  ['without an archive for this machine', {}, 'riscv64'],
]) {
  test(`a release ${what} is refused and leaves nothing`, async t => {
    const { directory, install } = await release(t, options)
    await assert.rejects(install(arch))
    assert.deepEqual(await readdir(directory), [])
  })
}
