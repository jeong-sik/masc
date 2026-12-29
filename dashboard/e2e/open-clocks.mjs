import { readFile } from 'node:fs/promises'

// Use the same source file and page as the real editor. Record boundaries
// in the isolated test context; never ship a benchmarking clock to Studio.
export async function serveWithTiming(page, url) {
  let body = await readFile(new URL('../../tools/alphatex/studio-web/studio.mjs', import.meta.url), 'utf8')
  const start = 'export function mountStudio(host, bridge) {'
  const clocks = [
    '  const readings = window.__openReadings = {}',
    '  function time(object, key, label){',
    '    const call = object[key]',
    '    object[key] = function(...args){',
    '      const start = performance.now()',
    '      try {return call.apply(this, args)}',
    '      finally {readings[label] = (readings[label] || 0) + performance.now() - start}',
    '    }',
    '  }',
    '  const mark = key=>{ readings[key] = performance.now() }',
    '  time(bridge.notationEngine.importer.ScoreLoader, "loadScoreFromBytes", "scoreBytes")',
    '  time(bridge.notationEngine.rendering.ScoreRenderer.prototype, "renderScore", "notationLayout")',
    '  time(bridge.notationEngine.rendering.ScoreRenderer.prototype, "renderResult", "renderFragment")',
    '  time(bridge, "drawScore", "drawScore")',
  ]
  body = body.replace(start, start + '\n' + clocks.join('\n'))
    .replace('    install(result)\n    if (prior?.draft)', '    mark("install")\n    install(result)\n    mark("installed")\n    if (prior?.draft)')
    .replace('    notePlayer.prepare?.()', '    mark("prepare")\n    notePlayer.prepare?.()')
    .replace('    const file = notationFile(song)\n    if (song.kind', '    mark("parse")\n    const file = notationFile(song)\n    if (song.kind')
    .replace('    ui.warningList.replaceChildren(', '    mark("parsed")\n    ui.warningList.replaceChildren(')
    .replace('    render()\n    drawScore()\n  }\n  function updateArrangement', '    mark("show")\n    render()\n    mark("draw")\n    drawScore()\n    mark("shown")\n  }\n  function updateArrangement')
  await page.route(url+'studio-web/studio.mjs', route => route.fulfill({ contentType:'text/javascript', body }))
}
