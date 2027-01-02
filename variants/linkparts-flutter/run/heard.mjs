// Lets the links in the code of a release say that somebody pressed them, where whoever takes the code would write what they do: in the page itself, and where a component stands that takes it.
import { existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'
const root = process.argv[2], at = join(root, 'links')
/** What each place of a component is given, in the order of the page, by the names that it has for that. */
const PLACES = { BreadNote: [{ action: '/rye' }, { action: '/oat' }], ShopRules: [{ terms: '/terms', more: '/shop' }, { terms: '/terms', more: '/parcel' }], WeekCard: [{ action: '/barley' }] }
const each = (folder, ending, change) => { const count = { links: 0, places: 0 }; if (!existsSync(join(at, folder))) return count; for (const file of readdirSync(join(at, folder), { recursive: true })) { if (!file.endsWith(ending)) continue; const was = readFileSync(join(at, folder, file), 'utf8'), is = change(was, count, /screen/i.test(basename(file))); if (is !== was) writeFileSync(join(at, folder, file), is) } return count }
/** Where a call ends that begins with the bracket there. */
function endOf(code, from) {
  for (let i = from, deep = 0, quote = ''; i < code.length; i++) {
    const one = code[i]
    if (quote) { if (one === '\\') i++; else if (one === quote) quote = ''; continue }
    if (one === '"' || one === "'") quote = one
    else if (one === '(') deep++
    else if (one === ')' && --deep === 0) return i
  }
  throw new Error('a call that does not end')
}
/** `write` has what stands before the call, its name, what it is given, and what each of its links is to say. */
function atPlaces(code, count, before, write) {
  for (const [name, places] of Object.entries(PLACES)) {
    let from = 0
    for (const says of places) {
      const found = new RegExp(`${before}${name}\\(`, 'g'); found.lastIndex = from
      const one = found.exec(code)
      if (!one) break
      const open = one.index + one[0].length - 1, end = endOf(code, open), put = write(one[0].slice(0, -1), code.slice(open + 1, end), says)
      code = code.slice(0, one.index) + put + code.slice(end + 1); from = one.index + put.length; count.places++
    }
  }
  return code
}
const capped = name => name[0].toUpperCase() + name.slice(1), given = (own, more) => [own.trim().replace(/,$/, ''), ...more].filter(Boolean).join(', ')
const KOTLIN = said => `{ android.util.Log.i("links", "HEARD «" + ${said} + "»") }`
const kotlin = each('compose', '.kt', (code, count, isScreen) => {
  const own = code.replace(/\bappend\(\s*("(?:[^"\\]|\\.)*"|\w+)((?:(?!\bappend\()[\s\S])*?)onClick = \{\}/g, (_, words, between) => { count.links++; return `append(${words}${between}onClick = ${KOTLIN(words)}` })
  return isScreen ? atPlaces(own, count, '(?<!fun )\\b', (name, its, says) => `${name}(${given(its, Object.entries(says).map(([what, to]) => `${what === 'action' ? 'onClick' : `on${capped(what)}`} = ${KOTLIN(JSON.stringify(to))}`))})`) : own
})
const dart = each('lib', '.dart', (code, count, isScreen) => {
  const own = code.replace(/\bRun\(\s*('(?:[^'\\]|\\.)*'|\w+)((?:(?!\bRun\()[\s\S])*?)onTap: \(\) \{\}/g, (whole, words) => { count.links++; return whole.replace(/\(\) \{\}$/, `() => debugPrint('HEARD «' + ${words} + '»')`) })
  return isScreen ? atPlaces(own, count, '(?:const )?\\bLinks', (name, its, says) => `${name.replace('const ', '')}(${given(its, Object.entries(says).map(([what, to]) => `${what === 'action' ? 'onPressed' : `on${capped(what)}`}: () => debugPrint('HEARD «${to}»')`))})`) : own
})
/** What stands between a tag and the one that ends it, without the tags inside. */
function within(code, from) {
  const tag = /<(\/?)(?:Text|Words)\b[^>]*>/g
  tag.lastIndex = from
  for (let deep = 1, one; (one = tag.exec(code));) { deep += one[1] ? -1 : 1; if (!deep) return code.slice(from, one.index).replace(/<[^>]*>/g, '').trim() }
}
const tsx = each('react-native', '.tsx', (code, count, isScreen) => {
  let own = code.replace(/(<(?:Text|Words) [^>]*role="link")>/g, (open, its, at) => { count.links++; const words = within(code, at + open.length); return `${its} onPress={() => console.log('HEARD «' + ${words.startsWith('{') ? words.slice(1, -1) : JSON.stringify(words)} + '»')}>` })
  if (isScreen) for (const [name, places] of Object.entries(PLACES)) { let nth = 0; own = own.replace(new RegExp(`<${name}\\b`, 'g'), open => { count.places++; return `${open}${Object.entries(places[nth++]).map(([what, to]) => ` ${what === 'action' ? 'onPress' : `on${capped(what)}`}={() => console.log('HEARD «${to}»')}`).join('')}` }) }
  return own
})
const swift = each('swift', '.swift', (code, count, isScreen) => {
  const own = code.replace(/\.onLink \{ to in \}/g, () => { count.links++; return '.onLink { to in heard(to) }' })
  return isScreen ? atPlaces(own, count, '(?<!struct )\\b', (name, its, says) => `${name}(${given(its, Object.entries(says).map(([what, to]) => `${what}: { heard("${to}") }`))})`) : own
})
if (swift.links) writeFileSync(join(at, 'swift/Heard.swift'), `import Foundation\n\nfunc heard(_ to: String) {\n  let file = URL(fileURLWithPath: "/tmp/out/heard.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""\n  try? (before + "«\\(to)»\\n").write(to: file, atomically: true, encoding: .utf8)\n}\n`)
console.log(JSON.stringify({ kotlin, dart, tsx, swift }))
