// Bytes by their SHA-256. The add-on and this program hand each other names,
// never the bytes, and a name always means the same bytes.
import { createHash, randomUUID } from 'node:crypto'
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

const NAME = /^[0-9a-f]{64}$/
export const isSha = (name: string): boolean => NAME.test(name)
export const shaOf = (data: Buffer | string): string => createHash('sha256').update(data).digest('hex')

export interface Store {
  put(data: Buffer | string): Promise<string>
  /** The bytes of this name. None when they are gone, or when the file holds others by now. */
  get(name: string): Promise<Buffer | undefined>
}

export function openStore(folder: string): Store {
  const place = (name: string) => {
    if (!isSha(name)) throw new Error(`"${name}" is not the name of stored bytes`)
    return { folder: join(folder, name.slice(0, 2)), file: join(folder, name.slice(0, 2), name) }
  }
  const get = async (name: string): Promise<Buffer | undefined> => {
    const data = await readFile(place(name).file).catch((problem: NodeJS.ErrnoException) => { if (problem.code === 'ENOENT') return undefined; throw problem })
    return data && shaOf(data) === name ? data : undefined
  }
  return {
    get,
    async put(data) {
      const name = shaOf(data), at = place(name)
      // A file that was damaged since is written again.
      if (await get(name)) return name
      await mkdir(at.folder, { recursive: true })
      const stage = `${at.file}.${randomUUID()}`
      try { await writeFile(stage, data, { mode: 0o600 }); await rename(stage, at.file) }
      catch (problem) { await rm(stage, { force: true }); throw problem }
      return name
    },
  }
}
