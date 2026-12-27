import { crc32 } from 'node:zlib'
import yauzl from 'yauzl'
import { Settings } from '@coderline/alphatab'

export async function withScoreFiles(bytes, select) {
  const limit = new Settings().importer.maxDecodingBufferSize
  const zip = await yauzl.fromBufferPromise(bytes, { strictFileNames: true })
  const entries = new Map()
  try {
    for await (const entry of zip.eachEntry()) {
      if (entries.has(entry.fileName)) throw new Error('중복된 압축 악보 항목입니다.')
      entries.set(entry.fileName, entry)
    }
    let remaining = limit
    async function read(path) {
      const entry = entries.get(path)
      if (!entry || entry.isEncrypted() || entry.uncompressedSize > remaining)
        throw new Error('압축 악보의 경로나 크기를 확인하세요.')
      const chunks = []
      for await (const chunk of await zip.openReadStreamPromise(entry)) {
        remaining -= chunk.length
        if (remaining < 0) throw new Error('압축을 푼 MusicXML이 읽기 한도를 넘습니다.')
        chunks.push(chunk)
      }
      const data = Buffer.concat(chunks)
      if (data.length !== entry.uncompressedSize || crc32(data) !== entry.crc32)
        throw new Error('손상된 압축 악보 파일입니다.')
      return data
    }
    return await select(read, path => entries.has(path))
  } finally { zip.close() }
}
