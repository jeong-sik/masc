import { refusal } from './studio-node-version.mjs'

if (refusal) {
  process.stdout.write(JSON.stringify({ ok: false, code: refusal.code, error: refusal.message, save_disposition: 'rejected' }) + '\n')
} else await import('./studio-command-cli.mjs')
