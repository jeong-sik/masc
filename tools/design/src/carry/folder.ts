// A release on a disk, for whoever runs the program by hand: a folder, and the
// same as one file. Both come to their places when they are whole. Neither is
// written over another release, whose parts and pictures would stay among the new.
import { existsSync } from 'node:fs'
import { link, mkdir, mkdtemp, rename, rm, rmdir, unlink, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import type { Release } from './carry.ts'
import { type Parcel, tar } from './tar.ts'

type Called = Pick<Release, 'name' | 'version'>

export const placesOf = ({ name, version }: Called) => ({ folder: name, file: `${name}-${version}.tar` })

/** What is there already in the place of this release. */
export const inTheWay = (out: string, release: Called): string | undefined =>
  Object.values(placesOf(release)).map(place => join(out, place)).find(place => existsSync(place))

/** The check before drawing cannot reserve paths while a page is being drawn. */
export async function put(out: string, release: Called, files: readonly Parcel[]): Promise<void> {
  const { folder, file } = placesOf(release), packed = tar(files), made = await mkdtemp(join(out, '.release-'))
  try {
    for (const { name, data } of files) { await mkdir(dirname(join(made, name)), { recursive: true }); await writeFile(join(made, name), data) }
    await writeFile(join(made, file), packed)
    // Reserve the design across versions. An existing tar must also keep its
    // bytes, even when somebody placed it after the command line check.
    const destination = join(out, folder), archive = join(out, file)
    await mkdir(destination)
    try {
      await link(join(made, file), archive)
      try {
        await rename(join(made, folder), destination)
      } catch (error) {
        await unlink(archive)
        throw error
      }
    } catch (error) {
      // Only remove our empty reservation. Never recurse into a public path.
      await rmdir(destination)
      throw error
    }
  } finally { await rm(made, { recursive: true, force: true }) }
}
