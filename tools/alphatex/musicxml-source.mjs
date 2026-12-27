import { crc32 } from 'node:zlib'
import { SaxesParser } from 'saxes'
import yauzl from 'yauzl'
import { Settings } from '@coderline/alphatab'
import { scoreHeadings, xmlText } from './studio-web/musicxml-header.mjs'

// Only collect text belonging to the document head. Do not build a second
// tree of the score's measures alongside the notation reader.
function headings(bytes) {
  const headings = scoreHeadings(), stack = []
  const parser = new SaxesParser({ xmlns: true })
  const text = value => {
    const frame = stack.at(-1)
    if (frame?.capture) frame.text += value
  }
  parser.on('opentag', ({ local: tag, attributes }) => {
    const parent = stack.at(-1)?.tag
    const attribute = name => attributes[name]?.value
    if (tag === 'score-part') headings.field(parent, tag, '', attribute)
    stack.push({ tag, parent, attribute, text: '', capture:
      ['work-title', 'movement-title', 'part-name', 'part-abbreviation', 'creator', 'rootfile'].includes(tag) })
  })
  parser.on('text', text)
  parser.on('cdata', text)
  parser.on('closetag', () => {
    const { capture, parent, tag, text, attribute } = stack.pop()
    if (capture) headings.field(parent, tag, text, attribute)
  })
  parser.write(xmlText(bytes)).close()
  return headings
}

async function scoreFile(bytes) {
  const limit = new Settings().importer.maxDecodingBufferSize
  const zip = await yauzl.fromBufferPromise(bytes, { strictFileNames: true })
  const entries = new Map()
  try {
    for await (const entry of zip.eachEntry()) {
      if (entries.has(entry.fileName)) throw new Error('중복된 압축 MusicXML 항목입니다.')
      entries.set(entry.fileName, entry)
    }
    let remaining = limit
    async function read(path) {
      const entry = entries.get(path)
      if (!entry || entry.isEncrypted() || entry.uncompressedSize > remaining)
        throw new Error('압축 MusicXML의 경로나 크기를 확인하세요.')
      const chunks = []
      for await (const chunk of await zip.openReadStreamPromise(entry)) {
        remaining -= chunk.length
        if (remaining < 0) throw new Error('압축을 푼 MusicXML이 읽기 한도를 넘습니다.')
        chunks.push(chunk)
      }
      const data = Buffer.concat(chunks)
      if (data.length !== entry.uncompressedSize || crc32(data) !== entry.crc32)
        throw new Error('손상된 압축 MusicXML 파일입니다.')
      return data
    }
    const manifest = headings(await read('META-INF/container.xml'))
    return await read(manifest.rootFile())
  } finally { zip.close() }
}

export async function musicXmlSource(original) {
  const bytes = original[0] === 0x50 && original[1] === 0x4b ? await scoreFile(original) : original
  return { bytes, headings: headings(bytes) }
}
