import { readFile } from 'node:fs/promises'

// Use the same source file and page as the real editor. Record boundaries
// in the isolated test context; never ship a benchmarking clock to Studio.
export async function serveWithTiming(page, url, mode) {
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
  body=addExperiment(body,mode,url)
  await page.route(url+'studio-web/studio.mjs', route => route.fulfill({ contentType:'text/javascript', body }))
}

// Run in an isolated fixture. No real workspace or user files are used.
export function addExperiment(body,mode,url) {
  const boot = [
    '  let preparedScore, simulatedReader',
    '  const fixtureStrategy=' + JSON.stringify(mode),
    '  const readerUrl='+JSON.stringify(url+'studio-web/simulation.mjs'),
    '  async function breakForFrame(){await new Promise(done=>requestAnimationFrame(()=>setTimeout(done,0)))}',
    '  function launchReader(){',
    '    return new Promise((resolve,reject)=>{',
    '      const worker=new Worker(readerUrl,{type:"module"})',
    '      worker.onmessage=()=>resolve(worker)',
    '      worker.onerror=()=>reject(new Error("GP experiment worker could not initialize"))',
    '    })',
    '  }',
    '  if (fixtureStrategy==="warm") window.__readyForGP=simulatedReader=launchReader()',
    '  async function simulate(result){',
    '    if(fixtureStrategy==="base")return',
    '    const file=notationFile(result),bytes=decode(file.data),engine=bridge.notationEngine',
    '    mark("preStart")',
    '    if(fixtureStrategy==="split"){',
    '      preparedScore=readStudioScore(engine,scoreArchive,bytes,new engine.Settings())',
    '      mark("model")',
    '    }else{',
    '      const worker=await (simulatedReader??launchReader())',
    '      mark("workerStarted")',
    '      const outcome=await new Promise((resolve,reject)=>{',
    '        worker.onmessage=e=>resolve(e.data)',
    '        worker.onerror=()=>reject(new Error("reader failure"))',
    '        worker.postMessage(bytes,[bytes.buffer])',
    '      })',
    '      mark("received")',
    '      worker.terminate()',
    '      preparedScore=engine.model.JsonConverter.jsObjectToScore(outcome.value,new engine.Settings())',
    '      mark("model")',
    '      readings.workerParse=outcome.parse;readings.workerCopy=outcome.copy',
    '    }',
    '    if(preparedScore.tracks.length!==12||preparedScore.masterBars.length!==152)throw Error("unexpected fixture")',
    '    await breakForFrame()',
    '  }',
  ]
  return body.replace('  const readings = window.__openReadings = {}','  const readings = window.__openReadings = {}\n'+boot.join('\n'))
    .replace('    mark("install")','    await simulate(result)\n    mark("install")')
    .replace('const input = scoreSource(file.name, decode(file.data), { gpEncoding: file.gpEncoding })','const input = !preparedScore && scoreSource(file.name, decode(file.data), { gpEncoding: file.gpEncoding })')
    .replace('if (input instanceof GpBinarySource) score = input.read(bridge.notationEngine).score','if (preparedScore) {score=preparedScore;preparedScore=null}\n        else if (input instanceof GpBinarySource) score = input.read(bridge.notationEngine).score')
}

export const workerText = [
  'import * as engine from "../alphaTab.core.mjs"',
  'self.onmessage=({data})=>{',
  '  const a=performance.now()',
  '  const score=engine.importer.ScoreLoader.loadScoreFromBytes(data,new engine.Settings())',
  '  const b=performance.now()',
  '  const value=engine.model.JsonConverter.scoreToJsObject(score)',
  '  self.postMessage({value,parse:b-a,copy:performance.now()-b})',
  '}',
  'self.postMessage("ready")'
].join('\n')
