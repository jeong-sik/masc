// A release on a disk, for whoever runs the program by hand: a folder, and the
// same as one file. Both come to their places when they are whole. Neither is
// written over another release, whose parts and pictures would stay among the new.
import { existsSync } from 'node:fs'
import { mkdir, mkdtemp, rename, rm, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import type { Release } from './carry.ts'
import { type Parcel, tar } from './tar.ts'

type Called = Pick<Release, 'name' | 'version'>

export const placesOf = ({ name, version }: Called) => ({ folder: name, file: `${name}-${version}.tar` })

/** What is there already in the place of this release. */
export const inTheWay = (out: string, release: Called): string | undefined =>
  Object.values(placesOf(release)).map(place => join(out, place)).find(place => existsSync(place))

/** To be called when nothing is in the way. When it fails, it leaves nothing. */
export async function put(out: string, release: Called, files: readonly Parcel[]): Promise<void> {
  const { folder, file } = placesOf(release), packed = tar(files), made = await mkdtemp(join(out, '.release-'))
  try {
    for (const { name, data } of files) { await mkdir(dirname(join(made, name)), { recursive: true }); await writeFile(join(made, name), data) }
    await writeFile(join(made, file), packed)
    // Nothing moves a folder onto one that has files in it, so the folder goes first.
    for (const place of [folder, file]) await rename(join(made, place), join(out, place))
  } finally { await rm(made, { recursive: true, force: true }) }
}
