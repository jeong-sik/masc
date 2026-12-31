// Does in an app what the window of the board says for one kind of code, line by line, and nothing else.
// follow.mjs <kit> <app> [--without-expo]
// The app gets the files that the board saves for that kind of code. With WHOLE=1 it gets all of them, as from a release that does not say which.
import { execFileSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

const [kit, app, bare] = process.argv.slice(2), released = process.env.RELEASED ?? '/tmp/released/slow-bread'
const { writes, needs, takes } = JSON.parse(readFileSync(join(released, 'release.json'), 'utf8')).begin.find(one => one.kit === kit)
const change = (file, how) => {
  const path = join(app, file), was = existsSync(path) ? readFileSync(path, 'utf8') : '', is = how(was)
  if (is === was) throw new Error(`${file} stays as it was`)
  writeFileSync(path, is); console.log(`--- ${file}\n${is.length > 2500 ? `${is.slice(0, 2500)}\n…` : is}`)
}
const once = (text, old, by) => { if (!(typeof old === 'string' ? text.includes(old) : old.test(text))) throw new Error(`no ${old}`); return text.replace(old, () => by) }
/** The imports go to those of the file, and the rest where it belongs. */
const parted = code => { const lines = code.split('\n'), isTop = line => /^import /.test(line); return { top: lines.filter(isTop), rest: lines.filter(line => !isTop(line)).join('\n').trim() } }
const imported = (text, top) => { const own = top.filter(line => !text.split('\n').includes(line)); return own.length ? once(text, /^import /m, `${own.join('\n')}\nimport `) : text }
const indented = (code, by) => code.split('\n').map(line => (line ? ' '.repeat(by) + line : line)).join('\n')

const append = code => text => `${text.trimEnd()}\n${code}\n`
const KITS = {
  'web': { folder: '', address: code => writeFileSync('/tmp/address.txt', code), part: code => change('index.html', text => once(text, '<!-- here -->', code)) },
  'react': {
    folder: 'src', start: code => change('src/main.tsx', text => `${code}\n${text}`),
    page: code => { const { top, rest } = parted(code); change('src/App.tsx', () => `${top.join('\n')}\n\nexport default function App() {\n  return ${rest}\n}\n`) },
  },
  'swiftui': { folder: '', page: code => { const { top, rest } = parted(code); change('App/ContentView.swift', text => imported(once(text, /VStack \{[\s\S]*?\.padding\(\)/, rest), top)) } },
  'compose': {
    folder: '', files: {
      'settings.gradle.kts': append, 'app/build.gradle.kts': append,
      // The activity is there already, and gets what it does not have.
      'app/src/main/AndroidManifest.xml': code => text => { const own = [...code.matchAll(/android:\w+="[^"]*"/g)].map(([one]) => one).filter(one => !text.includes(one)); if (!code.startsWith('<activity')) throw new Error(code); return once(text, '<activity', `<activity\n            ${own.join('\n            ')}`) },
      'MainActivity.kt': code => text => { const { top, rest } = parted(code); return imported(once(text, /    override fun onCreate[\s\S]*?\n    \}\n/, `${indented(rest, 4)}\n`), top) },
    }, where: { 'MainActivity.kt': 'app/src/main/java/com/example/myapplication/MainActivity.kt' },
    page: code => { throw new Error(`a page that nobody types in: ${code}`) },
  },
  'react-native': { folder: '', start: code => change('App.tsx', () => `${code}\n`) },
  'flutter': { folder: '', page: code => { const { top, rest } = parted(code); change('lib/main.dart', text => imported(once(text, /home: const MyHomePage\([^)]*\)/, `home: ${rest}`), top)) } },
}[kit]
/** Where the page and its styles go in the project of Next.js, by the router that it has. */
const isCss = line => /\.css'$/.test(line), shown = (file, name, code) => { const { top, rest } = parted(code); change(file, () => `${top.join('\n')}\n\nexport default function ${name}() {\n  return ${rest}\n}\n`) }
const SITES = {
  'app': { folder: 'app', page: code => shown('app/page.tsx', 'Home', code) },
  // As the guide says it for a site with Tailwind: the styles in the sheet of the site, and a class of Tailwind on something in the page.
  'tailwind': { folder: 'app', page: code => {
    const [, line] = /`(@import "[^"]+" layer\(components\);)`/.exec(readFileSync(join(released, 'DESIGN.md'), 'utf8')) ?? []
    if (!line) throw new Error('the guide says nothing of Tailwind')
    change('app/globals.css', text => once(text, '@import "tailwindcss";\n', `@import "tailwindcss";\n${line}\n`))
    shown('app/page.tsx', 'Home', code.split('\n').filter(one => !isCss(one)).join('\n'))
    change('app/slow-bread/components/Page.tsx', text => once(text, '<h1>', '<h1 className="text-red-600 underline">'))
  } },
  'pages': { folder: '', page: code => {
    const here = code.replaceAll("'./slow-bread/", "'../slow-bread/"), lines = here.split('\n')
    change('pages/_app.tsx', text => `${lines.filter(isCss).join('\n')}\n${text}`)
    shown('pages/index.tsx', 'Home', lines.filter(one => !isCss(one)).join('\n'))
  } },
}
if (process.env.SITE) Object.assign(KITS, SITES[process.env.SITE])
console.log(`${kit} needs ${JSON.stringify(needs)}`)
const folder = join(app, KITS.folder, 'slow-bread')
if (process.env.WHOLE === '1' || !takes) { cpSync(released, folder, { recursive: true }); console.log('takes all files') }
else {
  for (const file of takes) { mkdirSync(dirname(join(folder, file)), { recursive: true }); cpSync(join(released, file), join(folder, file)) }
  console.log(`takes ${takes.length} files, ${(takes.reduce((sum, file) => sum + statSync(join(released, file)).size, 0) / 1e6).toFixed(1)} MB:\n${takes.join('\n')}`)
}
for (const { at, code } of writes) {
  console.log(`\n=== ${typeof at === 'string' ? at : at.file}`)
  if (at === 'shell' || at === 'shell-without-expo') {
    if (at === 'shell-without-expo' && !bare) { console.log('has Expo already'); continue }
    console.log(`$ ${code}`); execFileSync('bash', ['-c', code], { cwd: app, stdio: 'inherit' })
  } else if (typeof at === 'string') KITS[at](code)
  else change(KITS.where?.[at.file] ?? at.file, KITS.files[at.file](code))
}
console.log(readdirSync(app).join(' '))
