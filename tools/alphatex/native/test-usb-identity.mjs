// Which USB devices the Linux MIDI programs take for the same one, on a copy of
// the files that the kernel shows for a sound card.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdir, mkdtemp, rename, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { sourcePaths } from '../native-programs.mjs'
import { runSwift } from '../test/helpers/swift-harness.mjs'

const root = await mkdtemp(join(tmpdir(), 'masc-usb-identity-'))
try {
  // Every case has the same USB numbers: the kernel gives them out again.
  const cases = {
    'no serial': { boot: 'one' },
    'no serial, after a restart': { boot: 'two' },
    'serial A': { boot: 'one', serial: 'A' },
    'serial A, connected again': { boot: 'two', serial: 'A' },
    'serial B': { boot: 'one', serial: 'B' },
    'not on USB': { boot: 'one', bus: 'platform', numbers: false },
    'on USB, without its numbers': { boot: 'one', numbers: false },
    'on USB, without a boot ID': { boot: '' },
    'on a bus that cannot be read': { boot: 'one', bus: null, numbers: false },
  }
  // The folder of a device, as the kernel makes it when one is connected.
  async function connect(folder, { serial, bus = 'usb', numbers = true }) {
    const device = join(folder, 'devices/1-2')
    await mkdir(join(device, '1-2:1.0/sound/card3'), { recursive: true })
    await symlink('../..', join(device, '1-2:1.0/sound/card3/device'))
    if (bus) await symlink(`../../../bus/${bus}`, join(device, '1-2:1.0/subsystem'))
    for (const [name, value] of Object.entries({ ...(numbers && { busnum: 1, devnum: 7 }), ...(serial && { serial }) })) {
      await writeFile(join(device, name), `${value}\n`)
    }
  }
  const folders = await Promise.all(Object.values(cases).map(async (options, index) => {
    const folder = join(root, String(index))
    await connect(folder, options)
    await mkdir(join(folder, 'sound'))
    await symlink('../devices/1-2/1-2:1.0/sound/card3', join(folder, 'sound/card3'))
    await writeFile(join(folder, 'boot'), `${options.boot}\n`)
    return folder
  }))
  const main = join(root, 'main.swift'), program = join(root, 'identity')
  await writeFile(main, `import Foundation
for folder in CommandLine.arguments.dropFirst() {
    let found = UsbIdentity(card: 3, sound: folder + "/sound", boot: folder + "/boot")
    print(String(decoding: try JSONEncoder().encode([found.key, found.title("Keys", shared: true)]), as: UTF8.self))
}
`)
  const parse = output => output.trim().split('\n').map(line => JSON.parse(line))
  const found = Object.fromEntries(parse(runSwift([main, ...sourcePaths(['UsbIdentity'])], program, folders)).map((line, index) => [Object.keys(cases)[index], line]))
  const value = name => found[name][0], [plain] = folders
  const read = () => parse(spawnSync(program, [plain], { encoding: 'utf8' }).stdout)[0][0]
  assert.equal(read(), value('no serial'), 'a new process finds the same connection')
  // The next device takes the place and the numbers of the one that left.
  await rename(join(plain, 'devices'), join(plain, 'left'))
  await connect(plain, cases['no serial'])
  assert.notEqual(read(), value('no serial'))
  assert.notEqual(value('no serial, after a restart').split(' ').at(-1), value('no serial').split(' ').at(-1))
  assert.equal(value('serial A'), value('serial A, connected again'))
  assert.notEqual(value('serial A'), value('serial B'))
  assert.deepEqual(found['not on USB'], ['', 'Keys'])
  assert.equal(found['no serial'][1], 'Keys (USB 1:7)')
  // What cannot be told from the next device is neither of the others.
  const unknown = ['on USB, without its numbers', 'on USB, without a boot ID', 'on a bus that cannot be read'].map(name => found[name])
  assert.deepEqual(unknown, [unknown[0], unknown[0], unknown[0]])
  for (const [name, other] of Object.entries(found)) if (!unknown.includes(other)) assert.notEqual(other[0], unknown[0][0], name)
  assert.notEqual(unknown[0][1], 'Keys')
  console.log('USB_IDENTITY_PASS')
} finally { await rm(root, { recursive: true, force: true }) }
