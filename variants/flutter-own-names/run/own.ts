// One page whose parts are called as widgets of Flutter are, and whose words are called as Dart or our own files call something, as a package.
import { mkdir, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { componentsOf } from '../src/carry/components/part.ts'
import { laidOn, nativeOf, phoneAmong } from '../src/carry/native.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts, withCustomFound } from '../src/fonts.ts'
import { packageFor } from '../src/native/flutter/code.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'

const [out] = process.argv.slice(2) as [string], PHONE = phoneAmong([])!, name = 'slow-bread'
const parts = Object.entries({
  'app-bar': '<style>.top { padding: 12px 0; font-weight: 700 }</style><header class="top">{title}</header>',
  'tab-bar': '<style>.tabs { display: flex; gap: 16px } .tabs span { color: #777777 }</style><nav class="tabs"><b>{title}</b><span>{context}</span></nav>',
  'icon-button': '<button class="icon" aria-label="{label}"><svg width="24" height="24" viewBox="0 0 9 9"><path d="M1 1h7v7z"/></svg></button>',
  'list-tile': '<style>.tile { display: flex; justify-content: space-between; padding: 8px 0 }</style><div class="tile"><b>{build}</b><span>{plain}kg</span></div>',
  'search-bar': '<style>.find { display: grid; gap: 4px }</style><label class="find">{key}<input placeholder="{final}"></label>',
  'progress-indicator': '<style>.bar { appearance: none; display: block; width: 100%; height: 8px; border: 0 } .bar::-webkit-progress-bar { background: #eeeeee } .bar::-webkit-progress-value { background: #b06c34 }</style><progress class="bar" max="100" value="{percent}" aria-label="굽는 중"></progress>',
  'filter-chip': '<style>.chip { display: inline-block; padding: 4px 8px; border: 1px solid #cccccc } .chip[data-on="on"] { padding: 6px 12px; font-weight: 700; background: #f2dfcf }</style><span class="chip" data-on="{on}">{name}</span>',
  'text-field': '<label class="find">{label}<input></label>',
  'day-tag': '<style>.tag[data-tone="급함"] { padding: 12px; font-weight: 700; background: #f2dfcf }</style><p class="tag" data-tone="{tone}">{name}</p>',
  // Widgets of Flutter that no list of ours had.
  'animated-container': '<p>{name}</p>', 'bottom-navigation-bar': '<p>{name}</p>', 'linear-progress-indicator': '<p>{name}</p>',
}).map(([name, html]) => ({ name, html }))
const html = `<style>body { margin: 0; font: 400 16px/24px "Noto Sans KR"; color: #2b1a10; background: #ffffff } * { margin: 0 } main { display: grid; gap: 16px; padding: 20px } button { border: 0; padding: 8px; background: #f2dfcf } input { font: inherit; padding: 8px; border: 1px solid #cccccc }</style><main>
<app-bar title="느린 빵"></app-bar><tab-bar title="오늘" context="내일"></tab-bar><icon-button label="담기"></icon-button><list-tile build="호밀빵" plain="1.5"></list-tile><list-tile build="식빵" plain="0.75"></list-tile>
<search-bar key="찾기" final="빵 이름"></search-bar><progress-indicator percent="40"></progress-indicator><p><filter-chip name="호밀"></filter-chip> <filter-chip name="통밀" on="on"></filter-chip></p><text-field label="메모"></text-field><day-tag name="오늘 구운 빵이에요"></day-tag><day-tag name="곧 떨어져요" tone="급함"></day-tag><animated-container name="움직이는 칸"></animated-container><bottom-navigation-bar name="아래 막대"></bottom-navigation-bar><linear-progress-indicator name="굽는 중"></linear-progress-indicator></main>`
const browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/design-fonts'), hand = openHand(browser, fonts)
const job = { html, lang: 'ko', foundation: undefined, parts, assets: new Map(), frames: [] }
await openFetcher(fonts).bring(wantedBy([html, ...parts.map(one => one.html)], new Map()))
const laid = await laidOn(PHONE, frame => hand.layout(job, frame)), components = componentsOf(parts, html).components
const { files, lost } = await nativeOf({ name, phone: { ...laid, fonts: withCustomFound(fonts, []) }, source: { sheet: html, lang: job.lang, parts, components }, values: undefined, tells: false, pictures: new Map(), svgs: new Map() })
for (const [file, data] of files) if (/^(?:lib|fonts|pictures)\/|^pubspec\.yaml$|^screen\.json$/.test(file)) { const to = join(out, name, file); await mkdir(dirname(to), { recursive: true }); await writeFile(to, data) }
for (const one of lost) console.log('lost', JSON.stringify(one))
const kept = JSON.parse(files.get('screen.json')!.toString()).components as { name: string; part: string; takes: { name: string }[] }[], text = (file: string) => files.get(file)!.toString()
for (const one of kept) console.log('in screen.json', one.part, one.name, one.takes.map(it => it.name).join(' '))
// Everything that the package gives an app, beside all that Material does.
const given = [...text(`lib/${packageFor(name)}.dart`).matchAll(/export '([^']+)'(?: show ([^;]+))?;/g)].flatMap(([, file = '', only]) => only?.split(', ') ?? [...text(`lib/${file}`).matchAll(/^(?:abstract final )?class ([A-Z]\w*)/gm)].map(([, its = '']) => its))
console.log('gives', given.join(' '))
const theirs = ['AppBar', 'TabBar', 'TabBarView', 'IconButton', 'ListTile', 'SearchBar', 'ProgressIndicator', 'FilterChip', 'TextField', 'AnimatedContainer', 'BottomNavigationBar', 'LinearProgressIndicator']
await writeFile(join(out, 'main.dart'), `import 'package:flutter/material.dart';\nimport 'package:${packageFor(name)}/${packageFor(name)}.dart';\n\n/// What the design has, and what Material has.\nconst all = <Type>[${given.join(', ')}, ${theirs.join(', ')}];\n\nvoid main() => runApp(const MaterialApp(home: SlowBreadScreen()));\n`)
await writeFile(join(out, 'package.txt'), packageFor(name))
await browser.close()
