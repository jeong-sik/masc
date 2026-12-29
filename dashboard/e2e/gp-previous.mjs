import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFile, appendFile } from 'node:fs/promises'
import { join } from 'node:path'

// A shallow CI checkout contains only the candidate. Undo the PR's four
// hunks in memory for the control and verify both files against Git.
export async function versions() {
  const change = await readFile(new URL('../../tools/alphatex/studio-web/studio.mjs', import.meta.url), 'utf8')
  const lines = change.split('\n')
  const hunks = [
  [
    2496,
    1
  ],
  [
    1596,
    4,
    "        const input = scoreSource(file.name, decode(file.data), { gpEncoding: file.gpEncoding })",
    "        if (input instanceof GpBinarySource) score = input.read(bridge.notationEngine).score",
    "        else score = typeof input === 'string' ? parseAlphaTex(bridge.notationEngine, input)",
    "          : scoreArchive && gpArchive(song)",
    "            ? readStudioScore(bridge.notationEngine, scoreArchive, input, new bridge.notationEngine.Settings())",
    "            : bridge.score(input)",
    "        if (bridge.loadScoreArchive && gpArchive(song)) backing.source(score)"
  ],
  [
    1567,
    1
  ],
  [
    1515,
    25
  ]
]
  for (const part of hunks) lines.splice(...part)
  const base = lines.join('\n')
  const identify = input => execFileSync('git', ['hash-object', '--stdin'], { input, encoding: 'utf8' }).trim()
  assert.equal(identify(base), '88c7e7803d114735c26750bf5ea630ea61a9fbcc')
  assert.equal(identify(change), '692d55ffe3a20f3ed30d6d29b236e76ddf4cff23')
  console.info('GP_VERSIONS', JSON.stringify({ base: identify(base), change: identify(change) }))
  return { change, base }
}

export async function returnStudy(page,app,{ mode, n, history, projects, first, other, replaced, directory }){
  const el=name=>app.locator('[data-el="'+name+'"]')
  const start = el('recent').getByRole('button').first()
  await start.click()
  await el('score').locator('svg path').first().waitFor({ state: 'attached' })
  await el('tracks').locator('.ms-track-lane canvas').nth(11).waitFor({state:'attached'})
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  const verifiedDownload = async () => {
    await el('fileMenu').locator('summary').click()
    const [download] = await Promise.all([page.waitForEvent('download'), el('original').click()])
    const data = await readFile(await download.path())
    assert.equal(download.suggestedFilename(), projects.get('preview').source.name)
    assert(data.equals(Buffer.from(projects.get('preview').source.data, 'base64')))
    await download.delete()
  }
  const at=async(value,check)=>{
    await el('libraryMenu').locator('summary').click()
    await el('library').evaluate((select,id)=>{
      delete window.__restore
      select.addEventListener('change',e=>{
        if(e.target.value!==id)throw new Error('Wrong song')
        const d=window.__restore={start:e.timeStamp,layouts:[],gaps:[]}
        const holder=document.querySelector('[data-el=score]')
        const host=document.querySelector('[data-el=document]')
        const observer=new MutationObserver(events=>{
          for(const ev of events)if(ev.target===holder&&Array.from(ev.addedNodes).some(node=>node.localName==='svg'))d.layouts.push([...ev.addedNodes].length)
          if(!host.hasAttribute('aria-busy')&&events.some(ev=>ev.attributeName==='aria-busy')){
            d.ready=+(performance.now()-d.start).toFixed(1)
            d.profile=document.querySelector('[data-el=profile]').value
            d.track=document.querySelector('[data-el=trackName]').textContent
            d.view=['source','roll','score'].find(name=>document.querySelector('[data-el='+name+'View]').getAttribute('aria-pressed')==='true')
            d.ink=!!holder.querySelector('svg path')
            observer.disconnect()
            requestAnimationFrame(()=>requestAnimationFrame(()=>{d.next=+(performance.now()-d.start).toFixed(1)}))
          }
        })
        observer.observe(host,{attributes:true,childList:true,subtree:true,attributeFilter:['aria-busy']})
        let last=performance.now()
        function step(){
          const now=performance.now()
          d.gaps.push(+(now-last).toFixed(1))
          last=now
          if(d.next===undefined)requestAnimationFrame(step)
        }
        requestAnimationFrame(step)
      },{once:true,capture:true})
    },value)
    await el('library').selectOption(value)
    await page.waitForFunction(()=>window.__restore?.next!==undefined)
    const d=await page.evaluate(()=>window.__restore)
    if(check){
      console.info('FRAME_REOPEN '+JSON.stringify({mode,n,kind:check,...d}))
      assert.equal(d.track,'Part 12')
      assert.equal(d.view,check)
      assert.equal(d.profile,'tab')
      if(check==='source')assert(d.ink)
    }
    return d
  }
  await app.locator('.ms-track-row').last().locator('.ms-track-info button').first().click()
  await el('profile').selectOption('tab')
  const savedTop=await el('score').evaluate(el=>el.scrollHeight-el.clientHeight)
  await at('other')
  await el('profile').selectOption('score-tab')
  const switches = []
  if (history !== 'direct') {
    for (let i=1; i<=2; i++) {
      if (history==='revision') {
        projects.set('preview', { ...first, revision: String(i).repeat(64) })
        projects.set('other', { ...other, revision: String(i).repeat(64) })
      }
      switches.push(await at('preview',i===1?'source':'roll'))
      if (i===1) {
        await el('score').evaluate(el=>{el.scrollTop=el.scrollHeight})
        await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve()))))
        await verifiedDownload()
        await el('rollView').click()
      } else {
        await el('sourceView').click()
        await el('score').locator('svg path').first().waitFor({state:'attached'})
      }
      switches.push(await at('other'))
    }
  }
  const before=await page.evaluate(()=>window.__records.slice())
  assert.equal(before.length, history==='direct'||(history==='repeat'&&mode==='change')?2:6)
  const replacedVersion={...replaced, revision: projects.get('preview').revision}
  projects.set('preview',replacedVersion)
  const refreshed=await at('preview','source')
  const firstRead=await page.evaluate(()=>window.__records.at(-1))
  const shorter=await el('score').evaluate(host=>host.scrollHeight-host.clientHeight)
  assert(shorter<savedTop)
  assert.equal(firstRead.bars,20)
  await verifiedDownload()

  // Keep memory sampling and the non-GP handoff out of the timings above.
  let retained
  if (history==='direct') {
    projects.set('preview',first)
    await at('other')
    await at('preview','source')
    await at('other')
    const startCount=await page.evaluate(()=>window.__records.length)
    const browser=await page.context().newCDPSession(page)
    const usage=async()=>{
      await browser.send('HeapProfiler.collectGarbage')
      const { usedSize, embedderHeapUsedSize, backingStorageSize }=await browser.send('Runtime.getHeapUsage')
      return {usedSize, embedderHeapUsedSize, backingStorageSize}
    }
    try {
      const afterGP=await usage()
      await at('midi')
      assert.equal(await el('sourceView').isVisible(),false)
      const afterMIDI=await usage()
      await at('preview','source')
      const loaded=await page.evaluate(()=>window.__records.slice())
      assert.equal(loaded.length,startCount+1)
      assert.equal(loaded.at(-1).bars,152)
      retained={afterGP,afterMIDI,reread:loaded.at(-1)}
    } finally {await browser.detach()}
  }
  const result={mode,n,history,before,refreshed,firstRead,shorter,retained,
    timing:switches.map(s=>s.ready)}
  console.info('REPLACEMENT_GP '+JSON.stringify(result))
  await appendFile(join(directory,'replaced-gp.jsonl'), JSON.stringify(result)+'\n')
}
