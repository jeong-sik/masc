// The name of this program: a hash of its own code and data. Two drawings are
// held against each other only when one program made both.
import { createHash } from 'node:crypto'
import { readdir, readFile } from 'node:fs/promises'
import { join } from 'node:path'

/** They are here when the program runs from its sources, and decide no drawing. */
const ASIDE = new Set(['node_modules', 'test', 'scripts'])

export async function engineId(folder: string): Promise<string> {
  const files = async (at: string): Promise<string[]> => (await Promise.all((await readdir(join(folder, at), { withFileTypes: true })).map(async entry => {
    const path = join(at, entry.name)
    // One of them can be a link to a folder elsewhere, which is no folder here.
    if (at === '' && ASIDE.has(entry.name)) return []
    return entry.isDirectory() ? files(path) : [path]
  }))).flat()
  const hash = createHash('sha256')
  for (const path of (await files('')).sort()) hash.update(path).update('\0').update(createHash('sha256').update(await readFile(join(folder, path))).digest())
  return hash.digest('hex')
}
