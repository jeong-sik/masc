// Has the engine beside this folder write down every call to its browser: what it was, when it was sent and answered.
import { readFileSync, writeFileSync } from 'node:fs'
const file = 'src/eyes/browser.ts'
let text = readFileSync(file, 'utf8')
const swap = (was, is) => { if (text.split(was).length !== 2) throw new Error(`the engine has another shape: ${was}`); text = text.replace(was, () => is) }
swap("import { join } from 'node:path'", `import { join } from 'node:path'
import { appendFileSync } from 'node:fs'
const clock = () => performance.timeOrigin + performance.now()
const labelOf = (method: string, params: Record<string, any>): string => {
  if (method === 'Page.captureScreenshot') return \`picture \${params.format} at \${params.clip.scale}\${params.clip.width * params.clip.height < 200_000 ? ', a small part' : ''}\`
  if (method !== 'Runtime.evaluate') return method
  const work = /return JSON\\.stringify\\(await \\((?:async )?(?:function (\\w+))?/.exec(params.expression)
  return \`in the page: \${work?.[1] ?? 'a few lines'}\`
}`)
swap('    waiting.set(id, { method, sessionId, resolve, reject })\n    write?.write(', `    const began = clock()
    waiting.set(id, { method, sessionId, resolve: answer => { if (process.env.TRACE) appendFileSync(process.env.TRACE, \`\${JSON.stringify([labelOf(method, params), began, clock()])}\\n\`); resolve(answer) }, reject })
    write?.write(`)
writeFileSync(file, text)
