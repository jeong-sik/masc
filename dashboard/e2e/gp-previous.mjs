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

export async function returnStudy(page,app,{ mode, n, projects, replaced, directory }){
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
  await at('other')
  await el('profile').selectOption('score-tab')
  const original=await at('preview','source')
  const distant=await el('score').evaluate(async el=>{
    const svgs=Array.from(el.querySelectorAll(':scope>svg'))
    const loaded=()=>svgs.filter(s=>s.hasChildNodes()).length
    const first=loaded()
    const top=el.scrollHeight-el.clientHeight
    let started,spent
    el.addEventListener('scroll',()=>{started=performance.now()},{capture:true,once:true})
    el.addEventListener('scroll',()=>{spent=performance.now()-started},{once:true})
    el.scrollTop=top
    await new Promise(requestAnimationFrame)
    await new Promise(requestAnimationFrame)
    const h=el.clientHeight
    const visible=svgs.filter(s=>parseFloat(s.style.top)+parseFloat(s.getAttribute('height'))>el.scrollTop+1&&parseFloat(s.style.top)<el.scrollTop+h-1)
    return {first,after:loaded(),all:svgs.length,top,y:el.scrollTop,spent,cnt:visible.length,blank:visible.filter(s=>!s.hasChildNodes()).length}
  })
  console.info('FRAME_JUMP '+JSON.stringify({mode,n,...distant}))
  assert(distant.top>0&&distant.cnt&&distant.y>distant.top-1&&!distant.blank)
  await verifiedDownload()
  await el('rollView').click()
  await at('other')
  const roll=await at('preview','roll')
  await el('sourceView').click()
  await el('score').locator('svg path').first().waitFor({state:'attached'})
  assert(await el('score').isVisible())
  if(n<2) await el('score').screenshot({path:join(directory,mode+'-part-12.png')})
  await at('other')
  // Return the same project, name and revision with different GP data.
  projects.set('preview', replaced)
  const refreshed=await at('preview','source')
  const shorter=await el('score').evaluate(host=>host.scrollHeight-host.clientHeight)
  assert(shorter<distant.top)
  await verifiedDownload()
  const result = {mode,n,original,roll,distant,refreshed,shorter}
  console.info('PREVIOUS_GP '+JSON.stringify(result))
  await appendFile(join(directory,'return-to-gp.jsonl'), JSON.stringify(result)+'\n')
}
