// Edits an Excel attachment of an installed masc in ONLYOFFICE Docs, as a person
// does: open the post, press 「엑셀 편집」, type, close. No answer is mocked. It
// also prints what masc recorded of each edit, in the order the editor told it.
//
//   node e2e/excel-attachment.mjs <masc binary> <built dashboard> <folder to save to> <workbook>
import assert from 'node:assert/strict'
import { execFileSync, spawn } from 'node:child_process'
import { createHash, randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { appendFile, mkdir, mkdtemp, open as openFile, readFile, readdir, rm, unlink, writeFile } from 'node:fs/promises'
import { connect, createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { basename, extname, join, resolve } from 'node:path'
import * as playwright from 'playwright'
import {
  compared, docker, editorStarts, MASC_SETTINGS, OPEN_MS, root, SAVE_MS, serverProcess, START_MS, startEditor, typeOneInZ1, until,
} from './onlyoffice.mjs'

const [binary, dashboard, folder, workbook] = process.argv.slice(2).map(path => resolve(path))
if (workbook === undefined) throw new Error('Give masc, its dashboard, a folder to save to and a workbook')
await mkdir(folder, { recursive: true })
const home = await mkdtemp(join(tmpdir(), 'masc-excel-'))
const workspace = join(home, 'workspace'), prefix = join(home, 'prefix')
const digest = bytes => createHash('sha256').update(bytes).digest('hex')

const listening = async (server, host) => {
  server.listen(0, host)
  await once(server, 'listening')
  return server.address().port
}
let port, origin, carrier, editor, log, masc, stopped
const sockets = new Set()

async function start() {
  await mkdir(workspace)
  const reserved = createServer()
  try { port = await listening(reserved, '127.0.0.1') }
  finally { if (reserved.listening) await new Promise(done => reserved.close(done)) }

  // masc listens on this machine alone. Docker Desktop carries a container's
  // calls of the host to there, and this does it where Docker does not.
  carrier = createServer((from) => {
    const to = connect(port, '127.0.0.1')
    for (const [one, other] of [[from, to], [to, from]]) {
      sockets.add(one)
      one.once('close', () => sockets.delete(one))
      one.on('error', () => other.destroy()).pipe(other)
    }
  })
  const carried = await listening(carrier, '0.0.0.0')

  const secret = randomUUID() + randomUUID()
  editor = startEditor(secret, ...MASC_SETTINGS)
  origin = `http://localhost:${port}`
  assert.notEqual(new URL(editor.where).hostname, new URL(origin).hostname)

  // The installer's own step puts the dashboard beside the binary.
  execFileSync('bash', ['-c', `
set -euo pipefail
source "$1/scripts/lib/install-dashboard-beside-binary.sh"
source_identity_of() { printf '%s/clean\\n' "$("$1" build-commit)"; }
workspace() { :; }
lock_local_install_prefix "$3"
install_server_and_dashboard "$2" "$3" "$4" workspace
`, 'install', root, dashboard, prefix, binary], { stdio: 'inherit' })
  const installed = join(prefix, 'masc')
  const env = {
    PATH: process.env.PATH, HOME: home, LANG: 'C.UTF-8', MASC_OTEL_ENABLED: '0',
  }
  const secretFile = join(home, 'office-editor-secret')
  await writeFile(secretFile, secret, { mode: 0o600 })
  execFileSync(installed, ['init', '--config-only', '--base-path', workspace], { env, stdio: 'inherit' })
  const config = join(workspace, '.masc/config')
  await writeFile(join(config, 'runtime.toml'), `${await readFile(`${root}test/fixtures/item-http/runtime.toml`, 'utf8')}
[transport]
host = "127.0.0.1"
https_port = 0
[reactive]
enabled = false
[dashboard]
office_editor_url = "${editor.where}"
office_editor_masc_url = "http://masc.internal:${carried}"
office_editor_secret_file = "${secretFile}"
`)
  // It compares the workbook with the one the editor saves before anyone types.
  execFileSync(installed, ['document-renderer-setup'], { env, stdio: 'inherit' })
  const keepers = join(config, 'keepers')
  for (const name of await readdir(keepers).catch(() => [])) if (name.endsWith('.toml')) await unlink(join(keepers, name))

  log = await openFile(join(folder, 'server.log'), 'w')
  masc = spawn(installed, ['--port', String(port), '--base-path', workspace],
    { env: { ...env, MASC_CONFIG_BOOTSTRAP: 'skip' }, stdio: ['ignore', log.fd, log.fd] })
  stopped = new Promise(resolve => {
    masc.once('close', () => resolve())
    masc.on('error', error => console.error('masc process error', error))
  })
}

/** The browser's own request, with the cookie and the token of its session. */
const ask = (view, csrf, path, { method = 'GET', headers = {}, body = null, base64 = false } = {}) =>
  view.evaluate(async ([to, how, given, content, encoded]) => {
    const answer = await fetch(to, {
      method: how, credentials: 'same-origin', headers: given,
      body: encoded ? Uint8Array.from(atob(content), letter => letter.charCodeAt(0)) : content,
    })
    const bytes = new Uint8Array(await answer.arrayBuffer())
    return { status: answer.status, bytes: btoa(Array.from(bytes, byte => String.fromCharCode(byte)).join('')) }
  }, [path, method, { ...(method === 'GET' ? {} : { 'x-masc-csrf-token': csrf }), ...headers }, body, base64])
    .then(({ status, bytes }) => ({ status, bytes: Buffer.from(bytes, 'base64') }))

async function posted(view, csrf, title) {
  const upload = await ask(view, csrf, '/api/v1/attachments', {
    method: 'POST', base64: true, body: (await readFile(workbook)).toString('base64'),
    headers: { 'content-type': 'application/octet-stream', 'x-filename': basename(workbook) },
  })
  assert.ok([200, 201].includes(upload.status), `the upload was answered ${upload.status}: ${upload.bytes}`)
  const { data: { attachment_id: id } } = JSON.parse(upload.bytes)
  const written = await ask(view, csrf, '/graphql', {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({
      query: 'mutation Post($input: CreateBoardPostInput!) { createBoardPost(input: $input) { __typename ... on BoardPostCreated { post { postId } } ... on BoardPostCreationUnconfirmed { detail } ... on BoardWriteFailed { detail } } }',
      variables: { input: { title, body: 'A workbook to edit', attachmentIds: [id] } },
    }),
  })
  const { data, errors } = JSON.parse(written.bytes)
  assert.equal(data?.createBoardPost?.__typename, 'BoardPostCreated', JSON.stringify(errors ?? data))
  return { id, post: data.createBoardPost.post.postId }
}

async function boardPost(view, csrf, post) {
  const response = await ask(view, csrf, '/graphql', {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({
      query: `query ExcelPost($post: String!) {
        boardPost(id: $post) {
          __typename
          ... on BoardPost {
            attachments { ... on Attachment { attachmentId } }
            comments(first: 10) {
              edges { node { id attachments { ... on Attachment { attachmentId } } } }
            }
          }
        }
      }`,
      variables: { post },
    }),
  })
  assert.equal(response.status, 200)
  const { data, errors } = JSON.parse(response.bytes)
  assert.equal(errors, undefined, JSON.stringify(errors))
  assert.equal(data?.boardPost?.__typename, 'BoardPost')
  return data.boardPost
}

const records = async () => {
  const kept = join(workspace, '.masc/office_edits')
  const names = (await readdir(kept).catch(() => [])).filter(name => name.endsWith('.jsonl'))
  return new Map(await Promise.all(names.map(async name =>
    [name, (await readFile(join(kept, name), 'utf8')).trim().split('\n').map(line => JSON.parse(line))])))
}
const seen = new Set()

/** One edit from the post to the copy under it. [while_open] is what the person does before closing. */
async function edit(view, csrf, name, whileOpen) {
  const { id, post } = await posted(view, csrf, name)
  const before = await boardPost(view, csrf, post)
  const existingComments = new Set(before.comments.edges.map(({ node }) => node.id))
  await view.goto(`${origin}/dashboard#/knowledge/board/${encodeURIComponent(post)}`)
  await view.getByTestId('dpv-edit-excel-btn').first().click()
  const accept = view.getByTestId('excel-editor-accept')
  await accept.waitFor({ timeout: OPEN_MS })
  const foretold = await view.getByTestId('excel-save-losses').textContent()
  await view.screenshot({ path: join(folder, `${name}-warned.png`) })
  await accept.click()
  await view.getByTestId('excel-editor-frame').waitFor({ timeout: OPEN_MS })
  await view.getByText('엑셀 편집기를 여는 중…').waitFor({ state: 'detached', timeout: OPEN_MS })
  await typeOneInZ1(view)
  const close = view.getByTestId('excel-editor-close-btn')
  await until('the edit to be noticed', SAVE_MS, async () => (await close.textContent()).trim() === '저장하고 닫기')
  await whileOpen()
  await view.screenshot({ path: join(folder, `${name}-open.png`) })
  await close.click()
  await view.getByText('편집을 마쳤습니다').waitFor({ timeout: SAVE_MS })
  await until('the copy to be posted', SAVE_MS, async () => (await view.getByTestId('excel-editor-saved').textContent()).includes('원글에 올렸습니다'))
  await view.screenshot({ path: join(folder, `${name}-closed.png`) })
  await close.click()
  await view.getByText(`${basename(workbook, extname(workbook))}-edited${extname(workbook)}`).first().waitFor({ timeout: SAVE_MS })

  const [[file, rows]] = [...await records()].filter(([key]) => !seen.has(key))
  seen.add(file)
  const told = rows.map(({ event, still_open: open, edited_at, saved, failed, unchanged }) =>
    ({ event, open, edited_at, result: saved?.slice(0, 8) ?? failed ?? (unchanged && 'the original') }))
  const text = `== ${name}\n${told.map(row => JSON.stringify(row)).join('\n')}\n`
  console.log(text)
  await appendFile(join(folder, 'records.txt'), text)

  assert.equal(rows.some(row => Object.hasOwn(row, 'failed')), false, 'no save callback failed')
  const copies = rows.flatMap(({ saved }) => saved ?? [])
  assert.ok(copies.length > 0, 'a save callback recorded a copy')
  const after = await boardPost(view, csrf, post)
  assert.deepEqual(after.attachments.map(item => item.attachmentId), [id], 'the post retains the original')
  const newComments = after.comments.edges.map(({ node }) => node).filter(node => !existingComments.has(node.id))
  const postedCopies = newComments.flatMap(node => node.attachments.map(item => item.attachmentId))
  assert.deepEqual(postedCopies, [`att_${copies.at(-1)}`], 'the comment links the latest saved copy')
  const original = await ask(view, csrf, `/api/v1/attachments/${id}`)
  assert.equal(original.status, 200)
  assert.equal(digest(original.bytes), digest(await readFile(workbook)), 'the original is the same file')
  const newest = await ask(view, csrf, `/api/v1/attachments/${postedCopies[0]}`)
  assert.equal(newest.status, 200)
  const edited = join(folder, `${name}${extname(workbook)}`)
  await writeFile(edited, newest.bytes)
  const kept = compared(workbook, edited)
  console.log(kept)
  await appendFile(join(folder, 'records.txt'), kept)
  const gone = /^no longer in the file: (.+)$/m.exec(kept)?.[1].split(', ') ?? []
  assert.ok(gone.length > 0, 'this workbook loses something, so the warning is tried')
  for (const element of gone) assert.ok(foretold.includes(element), `the loss of ${element} was foretold`)
  return new Set(copies).size
}

async function exitsWithin(ms) {
  let timer
  try {
    return await Promise.race([
      stopped.then(() => true),
      new Promise(resolve => { timer = setTimeout(() => resolve(false), ms) }),
    ])
  } finally { clearTimeout(timer) }
}

const cleanupErrors = []
async function attempt(label, action) {
  try { await action() }
  catch (error) {
    console.error(label, error)
    cleanupErrors.push(error)
  }
}

let browser, view, failed = false
try {
  await start()
  const ended = () => masc.exitCode !== null || masc.signalCode !== null
  await Promise.all([
    editorStarts(editor),
    until('masc to be ready', START_MS, () => {
      if (ended()) throw new Error('masc stopped before it was ready')
      return fetch(`${origin}/health/ready`).then(answer => answer.status === 200, () => false)
    }),
  ])
  const serving = serverProcess(editor)
  browser = await playwright.chromium.launch()
  const context = await browser.newContext({ viewport: { width: 1280, height: 860 }, locale: 'ko-KR' })
  view = await context.newPage()
  const key = (await readFile(join(workspace, '.masc/auth/local-operator.key'), 'utf8')).trim()
  const login = await context.request.post(`${origin}/api/v1/auth/local-login`, { headers: { origin }, data: { key }, maxRedirects: 0 })
  assert.equal(login.status(), 200, 'the operator signs in')
  const { csrf_token: csrf } = await login.json()
  await view.goto(`${origin}/dashboard`)

  await edit(view, csrf, 'typed-and-closed', async () => {})
  const copies = await edit(view, csrf, 'saved-then-closed', async () => {
    await view.keyboard.press('Control+s')
    await view.getByTestId('excel-editor-saved').waitFor({ timeout: SAVE_MS })
  })
  console.log(`saving and then closing with nothing more made ${copies} different copies`)
  assert.equal(serverProcess(editor), serving, 'the editor served every edit without a restart')
} catch (error) {
  failed = true
  await attempt('take failure screenshot', () => view?.screenshot({ path: join(folder, 'failed.png') }))
  await attempt('read save records', async () => console.error('masc recorded', JSON.stringify([...await records()])))
  if (editor) await attempt('read editor logs', () => console.error(docker('logs', '--tail', '60', editor.id)))
  throw error
} finally {
  await attempt('close browser', () => browser?.close())
  if (editor) await attempt('remove editor', () => docker('rm', '--force', '--volumes', editor.id))
  if (masc) await attempt('stop masc', async () => {
    masc.kill('SIGTERM')
    if (await exitsWithin(5_000)) return
    masc.kill('SIGKILL')
    if (!await exitsWithin(5_000)) throw new Error('masc did not exit after SIGKILL')
  })
  await attempt('close carrier', async () => {
    for (const socket of sockets) socket.destroy()
    if (carrier?.listening) await new Promise((resolve, reject) => {
      carrier.close(error => error ? reject(error) : resolve())
    })
  })
  await attempt('close server log', () => log?.close())
  await attempt('remove temporary home', () => rm(home, { recursive: true, force: true }))
  if (!failed && cleanupErrors.length) throw new AggregateError(cleanupErrors, 'Excel journey cleanup failed')
}
