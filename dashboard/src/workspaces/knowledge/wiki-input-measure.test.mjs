import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { test } from 'vitest'

test('check paced typing and retry in the production Wiki comparison with Chrome', async () => {
  try {
    const { stdout } = await promisify(execFile)(process.execPath, ['e2e/measure-wiki-input.mjs'])
    console.log(stdout)
  } catch (error) {
    if (error.stdout) console.log(error.stdout)
    throw error
  }
}, 540_000)
