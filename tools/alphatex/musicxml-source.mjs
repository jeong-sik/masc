import { withScoreFiles } from './score-archive.mjs'
import { SaxesParser } from 'saxes'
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
  return withScoreFiles(bytes, async read => {
    const manifest = headings(await read('META-INF/container.xml'))
    return read(manifest.rootFile())
  })
}

export async function musicXmlSource(original) {
  const bytes = original[0] === 0x50 && original[1] === 0x4b ? await scoreFile(original) : original
  return { bytes, headings: headings(bytes) }
}
