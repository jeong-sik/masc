// alphaTab lays out MusicXML text with non-breaking spaces. A normal space
// and a real U+00A0 are indistinguishable afterwards. Keep the source text
// for the project list, the converted GP, and the check before publishing.
export function hasXmlOpening(bytes) {
  if (bytes[0] === 254 && bytes[1] === 255 || bytes[0] === 255 && bytes[1] === 254) return true
  let i = bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf ? 3 : 0
  while ([9, 10, 13, 32].includes(bytes[i])) i++
  return bytes[i] === 0x3c
}

export function xmlText(bytes) {
  const encoding = bytes[0] === 254 && bytes[1] === 255 ? 'utf-16be'
    : bytes[0] === 255 && bytes[1] === 254 ? 'utf-16le' : 'utf-8'
  return new TextDecoder(encoding, { fatal: true }).decode(bytes)
}

export function scoreHeadings() {
  let work, movement, rootFile
  const parts = [], creators = new Map()
  return {
    field(parent, tag, value, attribute) {
      if (parent === 'rootfiles' && tag === 'rootfile') rootFile ??= attribute('full-path')
      if (parent === 'work' && tag === 'work-title') work = value
      if (['score-partwise', 'score-timewise'].includes(parent) && tag === 'movement-title') movement = value
      if (parent === 'part-list' && tag === 'score-part') parts.push({})
      const part = parts.at(-1)
      if (parent === 'score-part' && part) {
        if (tag === 'part-name') part.name = value
        if (tag === 'part-abbreviation') part.shortName = value
      }
      if (parent === 'identification' && tag === 'creator' && value) {
        const type = attribute('type')
        if (!creators.has(type)) creators.set(type, [])
        creators.get(type).push(value)
      }
    },
    rootFile() {
      if (!rootFile) throw new Error('압축 MusicXML의 첫 악보 경로를 찾지 못했습니다.')
      return rootFile
    },
    apply(score) {
      if (work || movement) score.title = work || movement
      if (work && movement) score.subTitle = movement
      if (parts.length === score.tracks.length) parts.forEach(({ name, shortName }, index) => {
        if (name) score.tracks[index].name = name
        if (shortName) score.tracks[index].shortName = shortName
      })
      for (const [type, property] of [['artist', 'artist'], ['composer', 'music'], ['lyricist', 'words']]) {
        const values = creators.get(type)
        if (values?.length) score[property] = values.join(', ')
      }
      return score
    },
  }
}

function readFields(bytes) {
  const document = new DOMParser().parseFromString(xmlText(bytes), 'application/xml')
  const root = document.documentElement
  if (root.localName === 'parsererror' || root.getElementsByTagName('parsererror').length)
    throw new Error('MusicXML의 곡 정보를 읽지 못했습니다.')
  const result = scoreHeadings()
  function read(parent) {
    for (const child of parent.children) {
      const tag = child.localName
      if (['part', 'measure'].includes(tag)) continue
      if (['work', 'identification', 'part-list', 'score-part', 'rootfiles'].includes(tag)) {
        result.field(parent.localName, tag, '', key => child.getAttribute(key))
        read(child)
      } else if (['movement-title', 'work-title', 'part-name', 'part-abbreviation', 'creator', 'rootfile'].includes(tag))
        result.field(parent.localName, tag, child.textContent, key => child.getAttribute(key))
    }
  }
  read(root)
  return result
}

export function sourceHeadings(score, bytes, files) {
  if (files) {
    const path = readFields(files['META-INF/container.xml']).rootFile()
    if (!Object.hasOwn(files, path)) throw new Error('압축 파일에 지정한 MusicXML 악보가 없습니다.')
    bytes = files[path]
  }
  return readFields(bytes).apply(score)
}
