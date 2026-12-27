import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { test } from 'vitest'

test('measure paced comparison layout, navigation to the last line and retry in Chrome', async () => {
  const { stdout } = await promisify(execFile)(process.execPath, ['e2e/measure-wiki-input.mjs'])
  console.log(stdout)
}, 240_000)
