// Lets the links in the code of some releases say that somebody pressed them, where whoever takes the code would write what they do.
import { existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
const root = process.argv[2], page = 'links', at = join(root, page)
const each = (folder, ending, change) => { let n = 0; if (!existsSync(join(at, folder))) return 0; for (const file of readdirSync(join(at, folder), { recursive: true })) { if (!file.endsWith(ending)) continue; const was = readFileSync(join(at, folder, file), 'utf8'), is = change(was, () => n++); if (is !== was) writeFileSync(join(at, folder, file), is) } return n }
// Each has its words as the first thing that it is given. None of them has another one inside.
const kotlin = each('compose', '.kt', (code, count) => code.replace(/\bappend\(\s*("(?:[^"\\]|\\.)*"|\w+)((?:(?!\bappend\()[\s\S])*?)onClick = \{\}/g, (_, words, between) => { count(); return `append(${words}${between}onClick = { android.util.Log.i("links", "HEARD «" + ${words} + "»") }` }))
const dart = each('lib', '.dart', (code, count) => code.replace(/\bRun\(\s*('(?:[^'\\]|\\.)*'|\w+)((?:(?!\bRun\()[\s\S])*?)onTap: \(\) \{\}/g, (whole, words) => { count(); return whole.replace(/\(\) \{\}$/, `() => debugPrint('HEARD «' + ${words} + '»')`) }))
/** What stands between a tag and the one that ends it, without the tags inside. */
function within(code, from) {
  const tag = /<(\/?)(?:Text|Words)\b[^>]*>/g
  tag.lastIndex = from
  for (let deep = 1, one; (one = tag.exec(code));) { deep += one[1] ? -1 : 1; if (!deep) return code.slice(from, one.index).replace(/<[^>]*>/g, '').trim() }
}
const tsx = each('react-native', '.tsx', (code, count) => code.replace(/(<(?:Text|Words) [^>]*role="link")>/g, (open, its, at) => { count(); const words = within(code, at + open.length); return `${its} onPress={() => console.log('HEARD «' + ${words.startsWith('{') ? words.slice(1, -1) : JSON.stringify(words)} + '»')}>` }))
const swift = each('swift', '.swift', (code, count) => code.replace(/\.onLink \{ to in \}/g, () => { count(); return '.onLink { to in heard(to) }' }))
if (swift) writeFileSync(join(at, 'swift/Heard.swift'), `import Foundation\n\nfunc heard(_ to: String) {\n  let file = URL(fileURLWithPath: "/tmp/out/heard.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""\n  try? (before + "«\\(to)»\\n").write(to: file, atomically: true, encoding: .utf8)\n}\n`)
console.log(JSON.stringify({ kotlin, dart, tsx, swift }))
