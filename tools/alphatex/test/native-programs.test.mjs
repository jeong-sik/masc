import test from 'node:test'
import assert from 'node:assert/strict'
import { chmod, mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises'
import { spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { programs, sourceGroups, sourcePaths } from '../native-programs.mjs'

const script = fileURLToPath(new URL('../native-programs.mjs', import.meta.url))

// A stand-in compiler: it writes the output it is asked for, then fails for
// the program named in REFUSE, as a compiler can after a partial write.
async function installation(t) {
  const root = await mkdtemp(join(tmpdir(), 'masc-native-programs-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const bin = join(root, 'bin'), runtime = join(root, 'runtime')
  await mkdir(bin); await mkdir(runtime)
  await writeFile(join(bin, 'xcrun'), `#!/bin/sh
while [ "$#" -gt 0 ]; do [ "$1" = -o ] && output=$2; shift; done
printf 'built' > "$output"
case $output in */"\${REFUSE:-none}") exit 1 ;; esac
`)
  await chmod(join(bin, 'xcrun'), 0o755)
  const install = (refuse, command = script) => spawnSync(process.execPath, [command, 'install', runtime],
    { encoding: 'utf8', env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, REFUSE: refuse ?? '' } })
  return { root, runtime, install }
}

test('an install adds the missing programs and leaves a program already there alone', async t => {
  const { runtime, install } = await installation(t)
  await writeFile(join(runtime, 'music-midi'), 'running'); await chmod(join(runtime, 'music-midi'), 0o755)
  const result = install()
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual((await readdir(runtime)).sort(), Object.keys(programs).sort())
  assert.equal(await readFile(join(runtime, 'music-midi'), 'utf8'), 'running')
  assert.equal(await readFile(join(runtime, 'music-native'), 'utf8'), 'built')
})

test('a program that does not compile fails the install, leaves nothing partial and is built by the next one', async t => {
  const { runtime, install } = await installation(t)
  const refused = install('music-arrangement')
  assert.equal(refused.status, 1)
  const left = await readdir(runtime)
  assert.ok(!left.some(name => name.includes('music-arrangement')), left.join(' '))
  assert.equal(install().status, 0)
  assert.deepEqual((await readdir(runtime)).sort(), Object.keys(programs).sort())
})

test('an install started through a linked folder adds the programs', async t => {
  const { root, runtime, install } = await installation(t)
  await symlink(dirname(script), join(root, 'linked'))
  const result = install(undefined, join(root, 'linked', 'native-programs.mjs'))
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual((await readdir(runtime)).sort(), Object.keys(programs).sort())
})

test('a harness cannot replace a source its program does not hold', () => {
  assert.throws(() => sourcePaths(sourceGroups.ump, { without: ['UmpRegions'] }), /UmpRegions/)
})
