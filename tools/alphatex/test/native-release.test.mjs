import test from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { chmod, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { installedPrograms } from '../native-programs.mjs'
import { installReleased, sourcesDigest } from '../native-release.mjs'

// A release on disk whose programs are shell scripts.
async function release(t, { sources, program = 'echo "usage: masc-music-native"; exit 1', sum } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'masc-native-release-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const content = join(root, 'content'), folder = join(root, 'v1.2.3'), directory = join(root, 'runtime')
  for (const path of [join(content, 'lib'), folder, directory]) await mkdir(path, { recursive: true })
  for (const name of installedPrograms()) {
    await writeFile(join(content, name), `#!/bin/sh\n${program}\n`); await chmod(join(content, name), 0o755)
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
  assert.equal(spawnSync(join(directory, rest[0])).status, 1)
  assert.equal(await readFile(join(directory, 'lib/libshared.so'), 'utf8'), 'library')
})

for (const [what, options, arch] of [
  ['built from other sources', { sources: 'f'.repeat(64) }],
  ['whose archive differs from its checksum', { sum: 'f'.repeat(64) }],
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
