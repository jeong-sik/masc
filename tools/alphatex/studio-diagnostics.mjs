import { execFile } from 'node:child_process'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const store = fileURLToPath(new URL('./studio_diagnostics.py', import.meta.url))

export function recordStudioDiagnostic(projectRoot, surface, event, outcome, reason) {
  const payload = JSON.stringify({ surface, event, outcome, reason })
  return new Promise((accept, reject) => {
    const child = execFile('python3', ['-I', '-B', store, resolve(projectRoot)], (error, stdout) => {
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
    // Failure before the helper reads stdin is reported by execFile above.
    child.stdin.on('error', () => {})
    child.stdin.end(payload)
  })
}
