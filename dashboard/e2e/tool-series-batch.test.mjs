import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises'
import { mkdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'
import { fileURLToPath } from 'node:url'
import { runToolSeriesBatch } from './tool-series-batch.mjs'

async function temporary(t) {
  const path = await mkdtemp(join(tmpdir(), 'tool series '))
  t.after(() => rm(path, { recursive: true, force: true }))
  return path
}

test('one browser, isolated serial contexts, no duplicate replay, and a failure still fails the batch', async t => {
  const dir = await temporary(t)
  const first = join(dir, 'first.json')
  const alias = join(dir, 'first link.json')
  const second = join(dir, 'second.json')
  await writeFile(first, JSON.stringify({ buckets: [1], total: { calls: 1 } }))
  await symlink(first, alias)
  await writeFile(second, JSON.stringify({ buckets: [2], total: { calls: 2 } }))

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
      await writeFile(path, String(input.total.calls), { flag: 'wx' })
      evidence.push(path)
      if (input.total.calls === 1) throw new Error('first recording failed')
    }), error => error instanceof AggregateError && error.errors.length === 1)
  assert.equal(launches, 1)
  assert.equal(closed, 1)
  assert.deepEqual(await Promise.all(evidence.map(file => readFile(file, 'utf8'))), ['1', '2'])
})

test('invalid input fails before launch, and no recording keeps the single synthetic case', async t => {
  const dir = await temporary(t)
  const invalid = join(dir, 'bad.json')
  await writeFile(invalid, 'null')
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
  await assert.rejects(runToolSeriesBatch(chromium, [invalid], dir, assert.fail))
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

test('a busy host stops the harness before pnpm or Vite starts', async t => {
  const home = await temporary(t)
  const bin = join(home, '.local/bin')
  await mkdir(bin, { recursive: true })
  await writeFile(join(bin, 'agent-check'), '#!/bin/sh\nexit 75\n', { mode: 0o700 })
  await writeFile(join(bin, 'pnpm'), '#!/bin/sh\ntouch started\nexit 17\n', { mode: 0o700 })
  const script = fileURLToPath(new URL('../../scripts/harness_dashboard_tool_series_e2e.sh', import.meta.url))
  await assert.rejects(promisify(execFile)('bash', [script], {
    cwd: home, env: { HOME: home, PATH: `${bin}:/usr/bin:/bin` },
  }), { code: 75 })
  await assert.rejects(readFile(join(home, 'started')), { code: 'ENOENT' })
})
