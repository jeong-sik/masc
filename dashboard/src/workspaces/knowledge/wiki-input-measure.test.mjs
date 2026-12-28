import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { test } from 'vitest'

test('check paced typing and retry in the production Wiki comparison with Chrome', async () => {
  const { stdout } = await promisify(execFile)(process.execPath, ['e2e/measure-wiki-input.mjs'])
  console.log(stdout)
}, 360_000)
