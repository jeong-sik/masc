// What a person takes home from the board: the tar of a release, unpacked and
// opened from a disk, where there is no masc.
import { execFileSync, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, found, out, say } from './journal.ts'
import { button, me, openFile, picture } from './looks.ts'
import { base } from './masc.ts'
import { DESIGN } from './script.ts'

const LONGEST_DOWNLOAD_MS = 60_000

/** The design's story, from the board. */
export async function openStory(): Promise<void> {
  await me.locator(`a.db-bundle[href$="design=${DESIGN}"]`).first().click()
  await me.getByRole('list', { name: '내력, 새것부터' }).locator('li').first().waitFor()
}

export async function takeHome(): Promise<void> {
  await openStory()
  await picture('story', { ready: page => page.locator('.db-story li') })
  const comes = me.waitForEvent('download', { timeout: LONGEST_DOWNLOAD_MS })
  await button('내려받기').click()
  const download = await comes, name = download.suggestedFilename(), tar = join(out, name)
  await download.saveAs(tar)
  const bytes = readFileSync(tar), hash = createHash('sha256').update(bytes).digest('hex')
  say(`  ${name}: ${bytes.length} bytes, sha256 ${hash.slice(0, 12)}`)
  // The studio names what it keeps by its hash.
  expect('it is, byte for byte, what the studio keeps', spawnSync('find', [base, '-type', 'f', '-name', `*${hash}*`]).stdout.length > 0)
  const folder = join(out, 'taken-home')
  mkdirSync(folder, { recursive: true })
  execFileSync('tar', ['-xf', tar, '-C', folder])
  const files = readdirSync(folder, { recursive: true, withFileTypes: true }).filter(entry => entry.isFile()).map(entry => join(entry.parentPath, entry.name))
  say(`  in it: ${files.map(file => file.slice(folder.length + 1)).join(', ')}`)
  const page = files.find(file => file.endsWith('/page.html'))
  if (page === undefined || !existsSync(page)) { found('there is no page.html in the release'); return }
  await openFile(page, 'taken-home')
}
