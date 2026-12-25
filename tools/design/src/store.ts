// Bytes by their SHA-256. The add-on and this program hand each other names,
// never the bytes, and a name always means the same bytes.
import { createHash } from 'node:crypto'
import { mkdir, readFile, rename, stat, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

const NAME = /^[0-9a-f]{64}$/

export interface Store { put(data: Buffer | string): Promise<string>; get(name: string): Promise<Buffer> }

export function openStore(folder: string): Store {
  const place = (name: string) => {
    if (!NAME.test(name)) throw new Error(`"${name}" is not the name of stored bytes`)
    return { folder: join(folder, name.slice(0, 2)), file: join(folder, name.slice(0, 2), name) }
  }
  return {
    async put(data) {
      const name = createHash('sha256').update(data).digest('hex'), at = place(name)
      const kept = await stat(at.file).then(s => s.isFile(), () => false)
      if (kept) return name
      await mkdir(at.folder, { recursive: true })
      const stage = `${at.file}.${process.pid}.${Math.trunc(performance.now() * 1000)}`
      await writeFile(stage, data, { mode: 0o600 })
      await rename(stage, at.file)
      return name
    },
    async get(name) { return readFile(place(name).file) },
  }
}
