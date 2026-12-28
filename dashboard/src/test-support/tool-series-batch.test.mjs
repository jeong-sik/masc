// @vitest-environment node
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { copyFile, mkdir, mkdtemp, readFile, realpath, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { promisify } from 'node:util'
import { fileURLToPath } from 'node:url'
import { onTestFinished, test } from 'vitest'
import { runToolSeriesBatch, SEOUL_OFFSET_MIN } from '../../e2e/tool-series-batch.mjs'
import { toolSeriesStreamBody } from './tool-series-graphql.ts'

const scriptName = 'harness_dashboard_tool_series_e2e.sh'
const script = join(dirname(fileURLToPath(import.meta.url)), '../../../scripts', scriptName)

async function temporary() {
  const path = await mkdtemp(join(await realpath(tmpdir()), 'tool series '))
  onTestFinished(() => rm(path, { recursive: true, force: true }))
  return path
}

test('one browser, isolated serial contexts, no duplicate replay, and a failure still fails the batch', async () => {
  const dir = await temporary()
  const first = join(dir, 'first.json')
  const alias = join(dir, 'first link.json')
  const second = join(dir, 'second.json')
  await writeFile(first, JSON.stringify(toolSeriesStreamBody(SEOUL_OFFSET_MIN, 1, 0)))
  await symlink(first, alias)
  await writeFile(second, JSON.stringify(toolSeriesStreamBody(SEOUL_OFFSET_MIN, 2, 30)))

  let launches = 0
  let open = 0
  let closed = 0
  const chromium = {
    async launch() {
      launches++
      return {
        async newContext() {
          assert.equal(open++, 0, 'previous context is still active')
          return { cookies: [], async close() { open-- } }
        },
        async close() { assert.equal(open, 0); closed++ },
      }
    },
  }
  const evidence = []
  await assert.rejects(runToolSeriesBatch(chromium, [first, alias, second], dir,
    async (context, input, folder) => {
      assert.deepEqual(context.cookies, [])
      context.cookies.push('private')
      const path = join(folder, 'point')
      await writeFile(path, String(input.total.call_count), { flag: 'wx' })
      evidence.push(path)
      if (input.total.call_count === 1) throw new Error('first recording failed')
    }), error => error instanceof AggregateError && error.errors.length === 1)
  assert.equal(launches, 1)
  assert.equal(closed, 1)
  assert.deepEqual(await Promise.all(evidence.map(file => readFile(file, 'utf8'))), ['1', '2'])
})

test('invalid input fails before launch, and no recording keeps the single synthetic case', async () => {
  const dir = await temporary()
  const valid = join(dir, 'valid.json')
  const invalid = join(dir, 'bad.json')
  const sample = toolSeriesStreamBody(SEOUL_OFFSET_MIN, 1, 0)
  await writeFile(valid, JSON.stringify(sample))
  sample.total.call_count++
  await writeFile(invalid, JSON.stringify(sample))
  let launches = 0
  let closed = false
  const chromium = {
    async launch() {
      launches++
      return {
        async newContext() { return { async close() { closed = true } } },
        async close() { assert.equal(closed, true) },
      }
    },
  }
  await assert.rejects(runToolSeriesBatch(chromium, [valid, invalid], dir, assert.fail))
  assert.equal(launches, 0)
  let visits = 0
  await runToolSeriesBatch(chromium, [], dir, async (_context, recording, folder) => {
    visits++
    assert.equal(recording, null)
    assert.equal(folder, dir)
  })
  assert.equal(launches, 1)
  assert.equal(visits, 1)
  assert.equal(closed, true)
})

test('a busy host stops the harness before pnpm or Vite starts', async () => {
  const home = await temporary()
  const bin = join(home, '.local/bin')
  await mkdir(bin, { recursive: true })
  await writeFile(join(bin, 'agent-check'), '#!/bin/sh\nexit 75\n', { mode: 0o700 })
  await writeFile(join(bin, 'pnpm'), '#!/bin/sh\ntouch started\nexit 17\n', { mode: 0o700 })
  await assert.rejects(promisify(execFile)('bash', [script], {
    cwd: home, env: { HOME: home, PATH: `${bin}:/usr/bin:/bin` },
  }), { code: 75 })
  await assert.rejects(readFile(join(home, 'started')), { code: 'ENOENT' })
})

test('one admission covers all arguments and a failed replay shuts down its server', async () => {
  const home = await temporary()
  const bin = join(home, '.local/bin')
  const scripts = join(home, 'scripts')
  await mkdir(bin, { recursive: true })
  await mkdir(join(scripts, 'harness/lib'), { recursive: true })
  const harness = join(scripts, scriptName)
  await copyFile(script, harness)
  // The fixtures return before any package manager, network or browser access.
  await writeFile(join(bin, 'agent-check'), `#!/bin/sh
[ "$1" = -- ] && [ ! -e admitted ] || exit 64
shift
echo yes > admitted
exec "$@"
`, { mode: 0o700 })
  await writeFile(join(scripts, 'harness/lib/dashboard_dev_server.sh'), `
harness_dashboard_dev_server_start() { test -e admitted && echo yes > running; }
harness_dashboard_dev_server_stop_on_exit() { mv running stopped; }
`)
  await writeFile(join(bin, 'pnpm'), `#!/bin/sh
if [ "$4" = playwright ]; then exit 0; fi
[ -e running ] || exit 65
shift 5
printf '%s\\n' "$TOOL_SERIES_ARTIFACT_DIR" "$@" > recorded
exit 17
`, { mode: 0o700 })
  const paths = ['one input.json', 'another file.json']
  for (const path of paths) await writeFile(join(home, path), '{}')
  await assert.rejects(promisify(execFile)('bash', [harness, ...paths], {
    cwd: home, env: { HOME: home, PATH: `${bin}:/usr/bin:/bin`, TOOL_SERIES_ARTIFACT_DIR: 'our output' },
  }), { code: 17 })
  assert.deepEqual((await readFile(join(home, 'recorded'), 'utf8')).trim().split('\n'),
    ['our output', ...paths].map(path => join(home, path)))
  await readFile(join(home, 'stopped'))
})
