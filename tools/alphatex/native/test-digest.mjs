// The digest the programs write must be the SHA-256 other tools read. The
// portable edition runs here on every system, beside the one macOS installs.
import assert from 'node:assert/strict'
import { createHash, randomBytes } from 'node:crypto'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { sourcePaths } from '../native-programs.mjs'
import { runSwift } from '../test/helpers/swift-harness.mjs'

const root = await mkdtemp(join(tmpdir(), 'masc-digest-'))
try {
  // Every length around the padding and block edges, then a streamed file.
  const inputs = [...Array.from({ length: 200 }, (_, length) => randomBytes(length)), randomBytes(1_000_003)]
  const paths = await Promise.all(inputs.map(async (bytes, index) => {
    const path = join(root, `input-${index}`)
    await writeFile(path, bytes)
    return path
  }))
  const main = join(root, 'main.swift')
  await writeFile(main, `import Foundation
for path in CommandLine.arguments.dropFirst() {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    for size in [1, 63, 64, 65, 4096] where data.count < 1000 || size > 1 {
        var digest = Digest(), offset = 0
        while offset < data.count { let end = min(offset + size, data.count); digest.update(data[offset..<end]); offset = end }
        print(digest.hexadecimal(), terminator: " ")
    }
    print()
}
`)
  for (const defines of process.platform === 'darwin' ? [[], ['PORTABLE_DIGEST']] : [[]]) {
    const lines = runSwift([main, ...sourcePaths(['Digest'])], join(root, `digest${defines.length}`), paths, defines).split('\n')
    assert.equal(lines.length, inputs.length)
    for (const [index, line] of lines.entries()) {
      const expected = createHash('sha256').update(inputs[index]).digest('hex')
      assert.deepEqual([...new Set(line.trim().split(' '))], [expected], `${inputs[index].length} bytes`)
    }
  }
  console.log(`DIGEST_PASS: ${inputs.length} inputs in five chunk sizes`)
} finally { await rm(root, { recursive: true, force: true }) }
