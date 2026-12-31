// The pictures of a release, as files that a disk and an app can take.
import type { Asset } from '../compose.ts'
import type { Loss } from '../loss.ts'
import { still } from '../still.ts'
import { partOf, xmlOf } from '../tree.ts'
import { lossesOf } from './components/part.ts'

export const SVG = 'image/svg+xml'
const ENDINGS: Readonly<Record<string, readonly string[]>> = { 'image/jpeg': ['jpg', 'jpeg'], [SVG]: ['svg'] }
export const endingsOf = (type: string): readonly string[] => ENDINGS[type] ?? [type.slice('image/'.length).replace(/\W/g, '-')]
const LONGEST_NAME = 60
/** A file for every picture. Its ending is that of its type, since a page that lies on a disk has nothing else to go by. */
export function picturesOf(pictures: readonly Asset[]): ReadonlyMap<string, string> {
  const taken = new Set<string>()
  return new Map(pictures.map(({ name, type }) => {
    const endings = endingsOf(type), plain = name.split('/').map(folder => folder.replace(/^\.+/, '')).filter(Boolean).join('-').slice(0, LONGEST_NAME)
    let file = endings.some(e => plain.toLowerCase().endsWith(`.${e}`)) ? plain : `${plain}.${endings[0]}`
    // Many disks take Photo.jpg and photo.jpg for one file.
    while (taken.has(file.toLowerCase())) file = `other-${file}`
    taken.add(file.toLowerCase())
    return [name, file]
  }))
}

/** What goes out of a picture. A drawing runs nothing as one, and somebody can open the file itself. */
export function handed(file: string, { type, data }: Pick<Asset, 'type' | 'data'>): { readonly data: string | Buffer; readonly lost: readonly Loss[] } {
  const drawing = type === SVG ? partOf(data.toString('utf8')) : undefined, lost = drawing ? lossesOf(still(drawing), file) : []
  return { data: drawing && lost.length ? xmlOf(drawing) : data, lost }
}
