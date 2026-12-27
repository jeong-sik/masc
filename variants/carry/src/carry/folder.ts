// A release on a disk, for whoever runs the program by hand: the folder that
// goes out, and all of it as one file. Every version has a place of its own, so
// nothing of an older one stays among the files of the next.
import { mkdir, mkdtemp, rename, rm, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import type { Release } from './carry.ts'
import { type Parcel, tar } from './tar.ts'

type Called = Pick<Release, 'name' | 'version'>

const called = ({ name, version }: Called) => `${name}-${version}`
export const placeOf = (out: string, release: Called): string => join(out, called(release))

/** Everything comes to its place in one move, so there is a whole release or none. One that is there already stays as it is. */
export async function put(out: string, release: Called, files: readonly Parcel[]): Promise<void> {
  const made = await mkdtemp(join(out, '.release-')), whole = placeOf(made, release)
  try {
    for (const { name, data } of [...files, { name: `${called(release)}.tar`, data: tar(files) }]) {
      const file = join(whole, name)
      await mkdir(dirname(file), { recursive: true })
      await writeFile(file, data)
    }
    // Nothing moves a folder onto one that has files in it.
    await rename(whole, placeOf(out, release))
  } finally { await rm(made, { recursive: true, force: true }) }
}
