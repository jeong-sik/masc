// Has the engine in this folder write down when each call to its browser was sent and when it was answered.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
const file = join(process.argv[2] ?? '', 'src/eyes/browser.ts')
let text = readFileSync(file, 'utf8')
const swap = (was, is) => { if (text.split(was).length !== 2) throw new Error(`the engine has another shape: ${was}`); text = text.replace(was, () => is) }
swap("import { join } from 'node:path'", `import { join } from 'node:path'
import { appendFileSync } from 'node:fs'
const note = (id: number, what: string) => { if (process.env.TRACE) appendFileSync(process.env.TRACE, \`\${JSON.stringify([id, what, Date.now()])}\\n\`) }
const labelOf = (method: string, params: Record<string, any>): string => {
  if (method === 'Page.captureScreenshot') return \`picture \${params.format} at \${params.clip?.scale}\`
  if (method !== 'Runtime.evaluate') return method
  return \`in the page: \${/return JSON\\.stringify\\(await \\((?:async )?(?:function (\\w+))?/.exec(params.expression)?.[1] ?? 'a few lines'}\`
}`)
swap('    waiting.set(id, { method, sessionId, resolve, reject })\n    write?.write(', `    note(id, \`\${labelOf(method, params as Record<string, any>)} of page \${sessionId?.slice(0, 4) ?? 'none'}\`)
    waiting.set(id, { method, sessionId, resolve: answer => { note(id, ''); resolve(answer) }, reject: problem => { note(id, ''); reject(problem) } })
    write?.write(`)
writeFileSync(file, text)
