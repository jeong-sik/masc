import { createInterface } from 'node:readline'
import { refusal } from './studio-node-version.mjs'

if (refusal) {
  for await (const _question of createInterface({ input: process.stdin })) {
    process.stdout.write(JSON.stringify({ status: 'failed_before_effect', result: refusal }) + '\n')
  }
} else await import('./studio-action.mjs')
