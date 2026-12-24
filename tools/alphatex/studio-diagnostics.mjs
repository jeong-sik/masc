import { execFile } from 'node:child_process'
import { resolve } from 'node:path'

// The Music Studio Lane worker, which is installed with masc, keeps the records.
export function recordStudioDiagnostic(projectRoot, surface, event, outcome, reason) {
  const payload = JSON.stringify({ surface, event, outcome, reason })
  return new Promise((accept, reject) => {
    const child = execFile('masc-addon-worker', ['music-diagnostic', resolve(projectRoot)], (error, stdout) => {
      if (!error) {
        try {
          const receipt = JSON.parse(stdout)
          if (receipt?.ok === true) return accept({ recorded: true })
        } catch {
          // A lost or unreadable receipt does not confirm the write.
        }
      }
      const invalid = error?.code === 2
      reject(Object.assign(new Error(invalid ? 'Invalid Studio diagnostic' : 'Could not confirm the Studio diagnostic'), {
        studioCode: invalid ? 'invalid' : 'unavailable',
      }))
    })
    // Failure before the worker reads stdin is reported by execFile above.
    child.stdin.on('error', () => {})
    child.stdin.end(payload)
  })
}
