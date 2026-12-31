// What a save would lose has to be known before a person edits, so masc has to
// make the editor save the file once with nothing changed. The editor's server
// has two services that hand back an .xlsx for an .xlsx. This asks both and
// compares each with the same file edited and saved by the browser editor.
//
//   node e2e/excel-losses.mjs <folder to save to> <folder of workbooks> <folder of browser editor saves>
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { extname, join, resolve } from 'node:path'
import { docker, editorStarts, fetchFrom, MASC_SETTINGS, report, signer, startEditor } from './onlyoffice.mjs'

const [folder, before, saved] = process.argv.slice(2).map(path => resolve(path))
if (saved === undefined) throw new Error('Give a folder to save to, a folder of workbooks and a folder of the same, saved')
const names = (await readdir(before)).filter(name => /^\.xls[xm]$/.test(extname(name))).sort()
assert.ok(names.length > 0, 'there are workbooks')

const secret = randomUUID() + randomUUID()
const { signed, said } = signer(secret)
const tickets = new Map() // ticket -> the name of its workbook
const unsigned = new Set() // kinds of address that the editor's server asked for without a signature
const inside = (kind, ticket) => `http://masc.internal:${port}/${kind}/${ticket}/${encodeURIComponent(tickets.get(ticket))}`
// The editor loads a workbook at the first line that is not builder's own. With
// no such line, builder writes the file without the editor, and loses less.
const script = ticket => `builder.OpenFile(${JSON.stringify(inside('documents', ticket))}, "");
Api.GetActiveSheet();
builder.SaveFile(${JSON.stringify(extname(tickets.get(ticket)).slice(1))}, ${JSON.stringify(`saved${extname(tickets.get(ticket))}`)});
builder.CloseFile();
`
const masc = createServer(async (request, response) => {
  const [, kind, ticket] = new URL(request.url, 'http://masc').pathname.split('/')
  if (!tickets.has(ticket)) return response.writeHead(404).end()
  if (said(request)?.url !== inside(kind, ticket)) {
    unsigned.add(kind)
    if (kind === 'scripts') return response.writeHead(403).end()
  }
  response.end(kind === 'scripts' ? script(ticket) : await readFile(join(before, tickets.get(ticket))))
})
await new Promise(done => masc.listen(0, '0.0.0.0', done))
const { port } = masc.address()
const editor = startEditor(secret, ...MASC_SETTINGS)

async function asked(service, order) {
  const answer = await fetch(`${editor.where}/${service}`, {
    method: 'POST', headers: { 'content-type': 'application/json', accept: 'application/json' }, body: JSON.stringify({ token: signed(order) }),
  })
  const told = await answer.json()
  assert.ok(answer.status === 200 && !told.error, `${service} answered ${answer.status} ${JSON.stringify(told)}`)
  return told
}

const services = {
  converter: async (ticket, type) =>
    (await asked('converter', { async: false, key: randomUUID(), filetype: type, outputtype: type, url: inside('documents', ticket) })).fileUrl,
  docbuilder: async (ticket, type) =>
    (await asked('docbuilder', { async: false, url: inside('scripts', ticket) })).urls?.[`saved.${type}`],
}

const rows = []
try {
  await editorStarts(editor)
  for (const name of names) {
    const original = join(before, name), wanted = report(original, join(saved, name))
    for (const [service, save] of Object.entries(services)) {
      const ticket = randomUUID(), to = join(folder, service)
      tickets.set(ticket, name)
      await mkdir(to, { recursive: true })
      const start = performance.now()
      const named = await save(ticket, extname(name).slice(1)).catch(error => { console.error(name, error.message) })
      const took = performance.now() - start
      let told = 'was not saved'
      if (named !== undefined) {
        await writeFile(join(to, name), await fetchFrom(editor, named))
        told = report(original, join(to, name))
      }
      rows.push({ name, service, outcome: named === undefined ? 'not_saved' : told === wanted ? 'same' : 'different',
        seconds: (took / 1_000).toFixed(1) })
      if (told !== wanted) console.log(`== ${name} by ${service}\n${told}\n-- and by the editor\n${wanted}`)
    }
  }
  console.table(rows)
  console.log('asked for without a signature:', [...unsigned])
  await writeFile(join(folder, 'comparison.json'), JSON.stringify(rows, null, 2) + '\n')
  const differ = rows.filter(({ service, outcome }) => service === 'docbuilder' && outcome !== 'same').map(({ name }) => name)
  assert.deepEqual(differ, [], 'docbuilder loses what the browser editor loses')
} catch (error) {
  console.error(docker('logs', '--tail', '60', editor.id))
  throw error
} finally {
  docker('rm', '--force', '--volumes', editor.id)
  masc.close()
}
