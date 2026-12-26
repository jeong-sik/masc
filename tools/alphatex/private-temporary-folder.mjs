import { chmodSync, lstatSync, mkdirSync, realpathSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, join } from 'node:path'

// The commands of a Keeper may write in the temporary folder that every
// program shares, and the music programs play, load and give back what they
// wrote there a moment ago. masc keeps a folder in it that those commands do
// not enter, and names it to the programs that it starts
// (lib/process/runtime_process_folder.ml). A program that a person started
// from a shell takes the same one here.
export function usePrivateTemporaryFolder() {
  const uid = process.geteuid(), name = `masc-${uid}`
  const shared = realpathSync(tmpdir())
  if (basename(shared) === name) return
  const folder = join(shared, name)
  try { mkdirSync(folder, { mode: 0o700 }) } catch (error) { if (error.code !== 'EEXIST') throw error }
  const found = lstatSync(folder)
  if (!found.isDirectory() || found.uid !== uid) {
    throw new Error(`${folder} is not a folder of the current user, and the music programs keep there what they read`)
  }
  chmodSync(folder, 0o700)
  process.env.TMPDIR = folder
}
