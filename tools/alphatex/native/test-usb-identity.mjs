// Which USB devices the Linux MIDI programs take for the same one, on a copy of
// the files that the kernel shows for a sound card.
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { sourcePaths } from '../native-programs.mjs'
import { runSwift } from '../test/helpers/swift-harness.mjs'

const root = await mkdtemp(join(tmpdir(), 'masc-usb-identity-'))
try {
  const cases = {
    'no serial': { boot: 'one', files: { busnum: 1, devnum: 7 } },
    'no serial, read again': { boot: 'one', files: { busnum: 1, devnum: 7 } },
    'no serial, connected again': { boot: 'one', files: { busnum: 1, devnum: 8 } },
    'no serial, after a restart': { boot: 'two', files: { busnum: 1, devnum: 7 } },
    'serial A': { boot: 'one', files: { busnum: 1, devnum: 7, serial: 'A' } },
    'serial A, connected again': { boot: 'two', files: { busnum: 2, devnum: 9, serial: 'A' } },
    'serial B': { boot: 'one', files: { busnum: 1, devnum: 7, serial: 'B' } },
    'not on USB': { boot: 'one', files: {} },
  }
  const folders = await Promise.all(Object.values(cases).map(async ({ boot, files }, index) => {
    const folder = join(root, String(index)), device = join(folder, 'devices/1-2')
    await mkdir(join(device, '1-2:1.0/sound/card3'), { recursive: true })
    await symlink('../..', join(device, '1-2:1.0/sound/card3/device'))
    await mkdir(join(folder, 'sound'))
    await symlink('../devices/1-2/1-2:1.0/sound/card3', join(folder, 'sound/card3'))
    await writeFile(join(folder, 'boot'), `${boot}\n`)
    for (const [name, value] of Object.entries(files)) await writeFile(join(device, name), `${value}\n`)
    return folder
  }))
  const main = join(root, 'main.swift')
  await writeFile(main, `import Foundation
for folder in CommandLine.arguments.dropFirst() {
    let found = UsbIdentity(card: 3, sound: folder + "/sound", boot: folder + "/boot")
    print(String(decoding: try JSONEncoder().encode([found.value, found.label]), as: UTF8.self))
}
`)
  const lines = runSwift([main, ...sourcePaths(['UsbIdentity'])], join(root, 'identity'), folders).trim().split('\n')
  const found = Object.fromEntries(Object.keys(cases).map((name, index) => [name, JSON.parse(lines[index])]))
  const value = name => found[name][0]
  assert.equal(value('no serial'), value('no serial, read again'))
  assert.notEqual(value('no serial'), value('no serial, connected again'))
  assert.notEqual(value('no serial'), value('no serial, after a restart'))
  assert.equal(value('serial A'), value('serial A, connected again'))
  assert.notEqual(value('serial A'), value('serial B'))
  assert.deepEqual(found['not on USB'], ['', ''])
  assert.equal(found['no serial'][1], 'USB 1:7')
  console.log('USB_IDENTITY_PASS')
} finally { await rm(root, { recursive: true, force: true }) }
