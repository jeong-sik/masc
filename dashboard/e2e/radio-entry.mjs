import assert from 'node:assert/strict'
import { readFile, mkdir, writeFile } from 'node:fs/promises'
import { chromium } from 'playwright'
import { preview } from 'vite'
import { themeFixtures } from './theme-fixtures.mjs'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { laneAddonsRelayData } from '../src/test-support/lane-addons-graphql.ts'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
const {title,presentation,row} = JSON.parse(await readFile(process.argv[2], 'utf8'))
const entry = presentation.readings.find(reading=>reading.format==='url')
const address = row.fields[entry.path[0]]
const site = new URL(address).origin
const dir = '../artifacts/dashboard/looks'
await mkdir(dir,{recursive:true})
const data = [], failures = []
const id='radio', run='station-worker', rev='verified-radio'
const pkg={id,ui_category:'voice_media',exported_tools:['radio_status'],presentation}
const worker={instance_id:run,incarnation:'station-one',addon_id:id,run_id:id,revision:'0.2.0',title,
  phase:{kind:'attached'},runtime_presence:'live',stopping:false,action_schema:null,observation_seq:1,rows_count:1,
  configuration:{id, revision:rev},package:pkg}
const decl={id,instance_id:run,title,enabled:true,ui_category:'voice_media',source_path:'test/radio.toml',
  source_revision:'source-current',desired_revision:rev,applied_revision:rev,application:{kind:'applied',instance_id:run},
  package:pkg}
const rack=laneAddonsRelayData({configuration:{directory:'test',complete:true,issues:[],declarations:[decl]},
  instances:[worker],rows:[{...row,lane_id:run+'/'+row.lane_id}],coverage:[]})
const impact={installation_id:id,source_revision:decl.source_revision,desired_revision:rev,complete:true,
  items:[{kind:'page',effect:'provided',detail:entry.label,name:address}]}
const fixtures=await themeFixtures()
process.env.MASC_DASHBOARD_PROXY_TARGET=fixtures.origin
const server=await preview({preview:{host:'127.0.0.1',port:0},logLevel:'error'})
const dashboard='http://127.0.0.1:'+server.httpServer.address().port
const browser=await chromium.launch()
async function check(width,height,capability) {
  const viewport={width,height}
  const context=await browser.newContext({viewport,screen:viewport,locale:'ko-KR',timezoneId:'Asia/Seoul',
    reducedMotion:'reduce',serviceWorkers:'block'})
  const result={width,capability,contexts:0,calls:0,requests:0,mic:0,screens:{},outside:[]}
  const image=async(page,name)=>{
    await page.evaluate(()=>document.fonts.ready.then(()=>undefined))
    const ext=await page.evaluate(()=>({width:document.documentElement.scrollWidth,client:document.documentElement.clientWidth,
      over:[...document.querySelectorAll('dialog[open],dialog[open] > div:not([hidden]),.station-tools')].filter(el=>el.scrollWidth>el.clientWidth+1).map(el=>el.id||el.className)}))
    result.screens[name]=ext
    await page.screenshot({path:dir+'/'+width+'-'+capability+'-'+name+'.png',animations:'disabled'})
    assert(ext.width<=ext.client+1 && !ext.over.length,JSON.stringify(ext))
  }
  let target
  try {
    await context.exposeFunction('micBlocked',()=>{result.mic++})
    await context.addInitScript(()=>{
      if(navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices,'getUserMedia',{value:async()=>{await window.micBlocked();throw new Error('Mic disabled')}})
    })
    context.on('page',p=>{
      p.on('pageerror',err=>failures.push('page: '+err))
      p.setDefaultTimeout(12500)
    })
    await context.route('**/*',async route=>{
      const request=route.request(), u=new URL(request.url())
      if(u.origin===dashboard){
        if(u.pathname===DASHBOARD_WORKER_URL)return route.abort()
        if(u.pathname==='/api/v1/lane-addons/impact')return route.fulfill({json:impact})
        if(u.pathname==='/graphql'&&graphqlOperation(u.href,{body:request.postData()})==='LaneAddonsRelayQuery')return route.fulfill({json:rack})
        if(['/api/v1/auth/whoami','/auth/session'].includes(u.pathname)){
          const response=await route.fetch(),auth=await response.json()
          delete auth.workspace_id
          return route.fulfill({response,json:auth})
        }
        return route.continue()
      }
      if(u.origin!==site){result.outside.push(u.hostname);return route.abort()}
      if(u.pathname==='/live/session'){result.calls++;return route.abort()}
      if(u.pathname==='/request'){result.requests++;return route.abort()}
      if(u.pathname==='/live/context')result.contexts++
      if(u.pathname==='/station'&&capability!=='preview'){
        const response = await route.fetch()
        const station = await response.json()
        if(capability==='relay')delete station.capabilities.live_voice
        else station.capabilities.live_voice=capability
        return route.fulfill({response,json:station})
      }
      if(u.pathname==='/discover')return route.fulfill({json:{items:[]}})
      return route.continue()
    })
    const page=target=await context.newPage()
    if(capability==='preview'){
      await page.goto(dashboard+'/dashboard/#/lanes/addons/radio',{waitUntil:'domcontentloaded'})
      const nav=page.getByTestId('addon-overview').getByRole('link',{name:entry.label,exact:false})
      await nav.waitFor()
      assert.equal(await nav.getAttribute('href'),address)
      const change=page.getByTestId('addon-impact').getByRole('link',{name:entry.label,exact:false})
      await change.waitFor({state:'attached'})
      assert.equal(await change.getAttribute('href'),address)
      await nav.scrollIntoViewIfNeeded()
      await image(page,'dashboard')
      const opened=context.waitForEvent('page')
      await nav.click()
      target=await opened
      await target.waitForLoadState('domcontentloaded')
      assert.equal(await target.evaluate(()=>window.opener===null),true)
      result.fromDashboard=true
    }else await target.goto(address,{waitUntil:'domcontentloaded'})
    const p=target
    await p.locator('#station-name').filter({hasText:'Receiver Test FM'}).waitFor()
    const tools=p.locator('.station-tools')
    if(capability==='relay'){
      assert.equal(await tools.isVisible(),false)
      assert.equal((await tools.locator('button:visible').count()),0)
    }else{
      const direct=p.locator('#preview-open')
      await direct.waitFor()
      assert.equal(await p.locator('#live-open').isVisible(),capability==='ready')
      await direct.scrollIntoViewIfNeeded()
      await image(p,'station')
      await p.locator('#preview-open-script').click()
      await p.locator('#preview-script').waitFor()
      await p.locator('#preview-host').fill('봄이 오면 무엇부터 듣고 싶으세요?')
      await p.locator('#preview-next').click()
      assert((await p.locator('#preview-line').innerText()).includes('봄이 오면'))
      await image(p,'script')
      await p.keyboard.press('Escape')
      await p.locator('#preview-open-check').click()
      await p.locator('#preview-check').waitFor()
      await p.locator('#preview-audio').click()
      await p.locator('#preview-audio-result[data-state="passed"]').waitFor()
      result.audio=true
      await image(p,'device')
      assert.equal(result.contexts,0)
      await p.locator('#preview-dismiss').click()
      await direct.click()
      await p.locator('#preview-songs').waitFor()
      await p.locator('#preview-query').fill('바다 산책')
      await p.locator('#preview-apply:enabled').waitFor()
      await image(p,'songs')
      await p.locator('#preview-apply').click()
      assert.equal(await p.locator('#req-query').inputValue(),'바다 산책')
      result.drafted=true
      if(capability==='ready'){
        await p.locator('#live-open').click()
        for(const mode of ['listener','studio']){
          await p.locator('#live-'+mode).click()
          const button=p.locator('#live-start')
          await button.scrollIntoViewIfNeeded()
          const fee=p.locator('#live-fee')
          assert(await fee.isVisible())
          assert.equal(await button.getAttribute('aria-describedby'),await fee.getAttribute('id'))
          const cost=await fee.boundingBox(),start=await button.boundingBox()
          const close=await p.locator('#live-dismiss').boundingBox()
          const tab=await p.locator('#live-'+mode).boundingBox()
          assert(close&&close.y>=0&&tab.y>=close.y+close.height&&cost.y>=tab.y+tab.height-1)
          assert(cost.y>=0&&cost.y+cost.height<=start.y+1&&start.y+start.height<=height+1)
          assert(await p.locator('#live-dismiss').evaluate(el=>{
            const r=el.getBoundingClientRect()
            return el.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2))
          }))
          result.controlsVisible=true
          result[mode]={fee:await fee.innerText(),start:await button.innerText()}
          await image(p,mode)
        }
        assert.notEqual(result.listener.fee,result.studio.fee)
        await p.locator('#live-dismiss').click()
        assert.equal(await p.locator('#live-room').isVisible(),false)
      }
    }
    assert.equal(result.calls+result.requests+result.mic,0)
    data.push(result)
    console.log('verified',width,capability,result.fromDashboard,result.audio,result.drafted)
  } catch(e) {
    const info=await target?.locator('body').innerText({timeout:3000}).catch(()=>null)
    console.error(width,capability,String(e),info?.slice(0,650))
    await target?.screenshot({path:dir+'/'+width+'-'+capability+'-failure.png'}).catch(()=>{})
    failures.push({width,capability,error:e.stack,observations:result})
  }finally {await context.close()}
}
try{
  for(const [width,height] of [[1344,900],[390,844],[320,568]]){
    for(const c of ['preview','ready'])await check(width,height,c)
  }
  await check(390,844,'relay')
  await check(390,844,'configuration')
  await writeFile(dir+'/results.json',JSON.stringify({candidate:process.env.CANDIDATE,data,failures},null,2))
  assert.deepEqual(failures,[])
}finally{
  await browser.close()
  await server.close()
  fixtures.close()
}
