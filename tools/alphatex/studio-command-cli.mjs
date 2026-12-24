// The Studio command as a program: one JSON request on stdin, one JSON answer
// on stdout. It is a file of its own because bundle-studio-package.mjs puts the
// command in a part it shares with studio-action.mjs, and a shared part cannot
// tell which program it was started as.
import { parseArgs } from 'node:util'
import { fault, publishes, studioCommand } from './studio-command.mjs'

let request
try {
  const { values } = parseArgs({ options: { 'project-root': { type: 'string' } } })
  if (!values['project-root']) throw fault('invalid', 'Music project root is required')
  const chunks = []
  for await (const chunk of process.stdin) chunks.push(chunk)
  request = JSON.parse(Buffer.concat(chunks).toString('utf8'))
  const value = await studioCommand(values['project-root'], request)
  process.stdout.write(JSON.stringify({ ok: true, value }) + '\n')
} catch (error) {
  const code = error.studioCode ?? (error.code === 'ENOENT' ? 'missing' : error.code ? 'unavailable' : 'invalid')
  const message = error.studioCode || !error.code ? error.message : code === 'missing' ? 'Music project not found' : 'Could not access the music project'
  const receipt = { ok: false, code, error: message }
  if (publishes.includes(request?.op)) receipt.save_disposition = error.studioSaveDisposition ?? 'unconfirmed'
  process.stdout.write(JSON.stringify(receipt) + '\n')
}
