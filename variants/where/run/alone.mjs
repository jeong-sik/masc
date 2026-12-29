// The functions of the engine's own that took the most time, from the profile of the whole run.
import { readdirSync, readFileSync } from 'node:fs'
const folder = process.argv[2]
for (const name of readdirSync(folder)) {
  const { nodes, samples, timeDeltas } = JSON.parse(readFileSync(`${folder}/${name}`, 'utf8')), at = new Map(nodes.map(n => [n.id, n])), by = new Map()
  let all = 0
  samples.forEach((id, i) => {
    const { functionName, url, lineNumber } = at.get(id).callFrame, what = `${functionName || '(no name)'} ${url.split('/').slice(-2).join('/')}:${lineNumber + 1}`
    if (functionName === '(idle)' || functionName === '(program)') return
    all += timeDeltas[i]; by.set(what, (by.get(what) ?? 0) + timeDeltas[i])
  })
  console.log(`ALONE ${Math.round(all / 1000)} ms of work in all`)
  for (const [what, us] of [...by].sort((a, b) => b[1] - a[1]).slice(0, 22)) console.log(`ALONE ${String(Math.round(us / 1000)).padStart(6)} ms  ${what}`)
}
