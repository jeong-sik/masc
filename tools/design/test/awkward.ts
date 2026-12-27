// Reads long texts that are awkward to read. A program of its own, because one
// that reads a text again from each of its signs can only be ended from outside.
import { compose } from '../src/compose.ts'
import { unnamed } from '../src/names.ts'
import { edit } from '../src/nodes.ts'
import { usesIn } from '../src/uses.ts'
import { wantedBy } from '../src/wanted.ts'

const LONG = 200_000
for (const sign of ['<!-- ', '<style>', '<title ', '< ', '\n', ' ', '-', '--a', 'a ', '"', '\\', '{', '/*']) {
  const text = sign.repeat(LONG / sign.length), sheet = `<main><h1>빵</h1><p>${text}글</p></main><style>p{font:${text}}</style>`
  edit(sheet, [], [{ old: '<h1>빵</h1>', new: '<h1>느린빵</h1>' }])
  unnamed(sheet, undefined)
  usesIn({ rules: [], dresses: [], looks: { e1: { dress: 0, attributes: { style: text } } }, text: '', shared: [] })
  wantedBy([sheet], new Map())
  compose({ html: sheet, lang: 'ko', css: '', parts: [], assets: new Map() })
}
