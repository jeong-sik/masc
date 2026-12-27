// node run/lifted.mjs OUT: reads a page that was made elsewhere, whose links carry the numbers of further pages in data-page, and draws what came of it.
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { engine } from './engine.mjs'

const out = process.argv[2], one = await engine()
const HTML = `<!doctype html><html lang="ko"><head><title>느린빵 소식</title><style>
body { margin: 0; background: #f3ead7; color: #2b1d14; font: 17px/1.6 serif } main { padding: 40px 24px; max-width: 720px } h1 { font-size: 40px }
.pages a { display: inline-block; padding: 8px 14px; border: 1px solid #2b1d14; border-radius: 999px; color: inherit; text-decoration: none }
.pages a[data-page="2"] { background: #b5713a; color: #fff }
</style></head><body><main><h1>오늘 구운 빵</h1><p>호밀빵과 바게트를 구웠어요.</p>
<p class="pages"><a data-page="1" href="?page=1">1</a> <a data-page="2" href="?page=2">2</a> <a data-page="3" href="?page=3">3</a></p></main></body></html>`
const bytes = await one.kept.put(HTML), { foundation, sheet, say, lost } = await one.told({ ask: 'lift', from: 'page', bytes, name: 'news', lang: 'ko' })
console.log(say.join('\n')); console.log(lost.filter(l => l.what === 'data-page').map(l => `  ${l.outcome}: ${l.what}. ${l.say}`).join('\n') || 'OTHERWISE: nothing is told of data-page')
const drawn = await one.told({ ask: 'draw', draft: await one.draftOf({ html: sheet, foundation, parts: [] }), frames: ['390', '1440'], brief: '' })
console.log(drawn.frames.map(({ frame, page, width, height }) => `${frame}${page ? ` of ${page}` : ''}: ${width}x${height}`).join('\n'))
if (drawn.pages.length !== 1 || drawn.pages[0].name !== undefined || drawn.frames.length !== 2) console.log(`OTHERWISE: ${JSON.stringify(drawn.pages)}`)
for (const { frame, picture } of drawn.frames) await writeFile(join(out, `lifted.${frame}.webp`), await one.drawn.get(picture))
for (const line of [...drawn.lacking, ...drawn.notes]) console.log(`  ${line}`)
await one.close()
