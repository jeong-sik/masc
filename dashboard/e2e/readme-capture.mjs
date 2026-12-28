import assert from 'node:assert/strict'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { chromium } from 'playwright'
import { preview } from 'vite'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkDesignBoard } from './theme-design-board.mjs'
import { withFlowReadings } from './theme-flow-orders.mjs'
import { checkStudy } from './theme-study.mjs'
import { waitForColours } from './theme-inspection.mjs'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope } from '../src/test-support/keepers-graphql.ts'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { ROUTE, keeperPath, patchbayPracticePath } from '../src/routes/paths.ts'
import { makeAccount, makeService, makeOrder, makeStep, makeCall, makeOffer, makeSettings, makeKeeper } from '../src/test-support/model-settings.ts'
import { shippedPatchTemplates } from '../src/workspaces/lanes/patchbay-server-presets.test-fixture.ts'
import { IT_STUDIO_TEMPLATE_ID } from '../src/workspaces/lanes/patchbay-practice.ts'

const serverTemplate=shippedPatchTemplates.find(t=>t.templateId===IT_STUDIO_TEMPLATE_ID)
assert(serverTemplate)
const preset=serverTemplate.patch
const template={...serverTemplate,
 card:{...serverTemplate.card,category:serverTemplate.card.category.toUpperCase()},
 patch:{...preset,revision:'sample-it',archetype:preset.archetype.toUpperCase(),mounted:[],layout:null,bays:[],outsideText:[],judges:[],selfRunningLoop:null,
 authority:{__typename:'PatchbaySharedPatch',editable:false,deletable:false},
 utilities:preset.utilities.map(u=>({...u,modelSeat:null,fusionPreset:null,fusionMember:null,
   branches:u.branches.map(raw=>{const [branch,whenFilter]=raw.split('=');return {branch,whenFilter}})})),
 cables:preset.cables.map(c=>({...c,judge:null,lastFiredAt:null,fromJackProduced:true,lastSubjectKey:null,passage:null}))}}
function exampleModels(){
 const now=Date.now()
 const rest={state:'DEFERRED',cause:'WINDOW',until:{at:Math.floor(now/1000)+7200,by:'PROVIDER'}}
 const yes={state:'VERIFIED',cause:null,until:null}
 const claude=makeAccount('claude-team',0,{label:'Claude Code',standing:rest})
 const codex=makeAccount('studio',0,{label:'Studio',standing:yes})
 const second=makeAccount('review',1,{label:'Review',standing:yes})
 const glm=makeAccount('glm',0,{label:'GLM',billing:'SUBSCRIPTION',standing:yes})
 const accounts=[makeService('claude-code',[claude],{label:'Claude Code',offers:[makeOffer('claude-opus-5-6')]}),
  makeService('codex',[codex,second],{label:'Codex',offers:[makeOffer('gpt-6.2-sol')]}),
  makeService('glm-coding',[glm],{label:'GLM Coding Plan',kind:'API',offers:[makeOffer('glm-5.4')]})]
 const opus=makeStep('claude-code','claude-opus-5-6',{effort:'high',calls:[makeCall(claude.name,rest)]})
 const sol=makeStep('codex','gpt-6.2-sol',{effort:'high',calls:[makeCall(codex.name,yes),makeCall(second.name,yes)]})
 const flash=makeStep('glm-coding','glm-5.4',{calls:[makeCall(glm.name,yes)]})
 const main=makeOrder('main',[opus,sol,flash],{answersNow:{account:codex.name,step:1}})
 const review=makeOrder('review',[flash,sol],{answersNow:{account:glm.name,step:0}})
 const keepers=['dawn','mist','moon','rain','tide','noon','star','sunset'].map(name=>{
   const route=['moon','star'].includes(name)?review:main
   const skip=route===main?[{order:main.name,step:0,account:claude.name,standing:rest}]:[]
   return makeKeeper(name,route.name,{followsDefault:route===main,next:{order:route.name,...route.answersNow},skipped:skip})
 })
 return makeSettings({generatedAt:new Date(now).toISOString(),orders:[main,review],keepers,services:accounts})
}
const service=(service,label,by,billing='SUBSCRIPTION')=>({service,label,by,billing,command:null,connected:0,takesAnother:true,installed:true,misdirectedAccounts:[],suggested:null,page:null,offers:[]})
const offered={found:[],services:[
 service('claude-code','Claude Code','LOGIN'),service('codex','Codex','LOGIN'),service('glm-coding','GLM Coding Plan','KEY'),
 service('openrouter','OpenRouter','KEY','API_KEY'),service('ollama','Ollama','OPEN','LOCAL'),service(null,'OpenAI-compatible','ADDRESS','LOCAL')]}
const thread=lang=>{
 const text=lang==='ko'?
   ['어제 맡긴 관측 일지, 어디까지 했어?', '2월 1일 기록을 검토받았어요. 사진이 빠졌다는 의견이 있어서 원본을 다시 확인했습니다.',
   '사진은 어디 있었어?', '일지 뒷장에 있었어요. 본문에 사진 위치와 촬영 시각을 적어 다시 제출했습니다. 지금은 검증을 기다리고 있어요.',
   '다음 관측에서 확인할 내용을 정리해 줘.']:
   ['Where did we leave the observing log yesterday?', 'The reviewer could not find the photo for February 1, so I went back to the original log.',
   'Where was the photo?', 'On the back of the page. I added its location and capture time to the entry and resubmitted it. The task is waiting for verification.',
   'What should we check at the next observation?']
 const start=Math.floor(Date.now()/1000)-550
 const msg=(id,role,offset,content)=>({id,role,ts:start+offset,content,...(role==='user'?{speaker_authority:'owner'}:{})})
 return {draft:text[4],page:{has_more:false,next_cursor:null,messages:[
  msg('first','user',0,text[0]),msg('explain','assistant',25,text[1]),msg('where','user',70,text[2]),
  {...msg('history','tool',88,'{"task_id":"task-31"}'),tool_call_name:'masc_task_history'},msg('report','assistant',103,text[3])
 ]}}
}
const directory='../artifacts/dashboard/looks/showcase'
await mkdir(directory,{recursive:true})
const fixtures=await themeFixtures()
process.env.MASC_DASHBOARD_PROXY_TARGET=fixtures.origin
const vite=await preview({preview:{host:'127.0.0.1',port:0},logLevel:'error'})
const origin='http://127.0.0.1:'+vite.httpServer.address().port
const browser=await chromium.launch()
const errors=[], measurements=[]
console.info('Product',process.env.SOURCE_ID,browser.version())
async function snapshot(page,name,area){
 const view=area??page.locator('html')
 await page.mouse.move(1,1)
 await page.evaluate(async()=>{
   await document.fonts.ready
   await Promise.all([...document.images].filter(i=>i.complete&&i.naturalWidth).map(i=>i.decode()))
   await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))
 })
 const m=await view.evaluate(el=>{
  const {width,height}=el.getBoundingClientRect()
  const client=el.clientWidth
  return {w:width,h:height,viewport:innerWidth,language:document.documentElement.lang,theme:document.documentElement.dataset.themePreset,
    scrollWidth:el.scrollWidth,overflow:el.scrollWidth-client,alerts:[...document.querySelectorAll('[role=alert]')].filter(n=>n.getClientRects().length).map(n=>n.innerText.slice(0,135))}
 })
 if(area) await area.screenshot({path:join(directory,name+'.png'),animations:'disabled'})
 else await page.screenshot({path:join(directory,name+'.png'),animations:'disabled'})
 console.log('Screen',name,JSON.stringify(m));measurements.push({name,...m})
}
async function example({scenario,lang='ko',w=1380,h=870,scale=1,theme='dark'},fn){
 const viewport={width:w,height:h}
 const ctx=await browser.newContext({viewport,screen:viewport,deviceScaleFactor:scale,reducedMotion:'reduce',locale:lang==='ko'?'ko-KR':'en-US',timezoneId:'Asia/Seoul',isMobile:w<500,hasTouch:w<500})
 const slug=scenario+'-'+lang+'-'+w
 const choose=async id=>{
  await page.locator('.dl-trigger').click()
  const dialog=page.locator('[role=dialog].dl-gallery')
  await dialog.locator('[data-theme-option="'+id+'"]').click()
  await dialog.waitFor({state:'detached'})
  assert(await page.locator('.dl-trigger').evaluate(button=>document.activeElement===button),'Restore focus')
  const displayed=id==='system'?await page.evaluate(()=>matchMedia('(prefers-color-scheme: light)').matches?'light':'dark'):id
  await page.locator('html[data-theme-preset="'+displayed+'"]').waitFor()
  await waitForColours(page.locator('.ap-shell'))
 }
 const go=async path=>{
  const res=await page.goto(origin+'/dashboard/?lang='+lang+'&theme='+theme+'#'+path)
  assert(res.ok())
  await page.locator('html[lang="'+lang+'"] .ap-shell').waitFor()
 }
 await ctx.route('**/*',r=>{
   const u=new URL(r.request().url())
   if(u.origin!==origin||u.pathname===DASHBOARD_WORKER_URL){
    errors.push(['external',slug,u.pathname]);return r.abort()
   }
   return r.continue()
 })
 const page=await ctx.newPage()
 page.setDefaultTimeout(18000)
 page.on('pageerror',e=>{console.error('Page error',slug,e.message);errors.push([slug,e.message])})
 try{
  await fn({page,go,choose,slug,shot:(suffix='',area)=>snapshot(page,slug+suffix,area)})
 }catch(e){
   console.error('Failed screen',slug,e.stack);errors.push([slug,e.message])
   await page.screenshot({path:join(directory,'issue-'+slug+'.png')}).catch(()=>{})
 }finally{await ctx.close()}
}
async function intercept(page,field,transform){
 await page.route(u=>u.origin===origin&&u.pathname==='/graphql',async route=>{
  const r=route.request(), op=graphqlOperation(r.url(),{body:r.postData()})
  if(op!==field)return route.fallback()
  return route.fulfill({json:{data:await transform(route)}})
 })
}

async function practice({page,go,shot}){
 await intercept(page,'PatchbayRelayQuery',async route=>{
   const response=await route.fetch()
   const payload=await response.json()
   return {patchbay:{...payload.data.patchbay,templates:[template]}}
 })
 await go(patchbayPracticePath('example'))
 for(const lesson of ['example','it-studio']){
   if(lesson==='it-studio')await page.getByTestId('pb-practice-it-studio').click()
   await page.getByTestId('pb-practice-'+lesson).and(page.locator('[aria-current=page]')).waitFor()
   const root=page.getByTestId('patchbay-rack-root')
   await root.locator('.pb-chassis[data-loading=false]').first().waitFor()
   const wires=root.locator('[data-cable-id] path.pb-cable-shadow')
   await wires.first().waitFor({state:'attached'})
   if(lesson==='it-studio')await wires.nth(preset.cables.length-1).waitFor({state:'attached'})
   await page.evaluate(()=>document.fonts.ready.then(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))))
   const tracks=await root.evaluate(el=>Array.from(el.querySelectorAll('[data-cable-id]'),node=>[node.dataset.cableId,node.querySelector('path.pb-cable-shadow').getTotalLength()]))
   assert(tracks.every(([,length])=>length>0))
   console.log('Practice',lesson,JSON.stringify(tracks))
   if(lesson==='it-studio')assert.deepEqual(tracks.map(t=>t[0]).sort(),preset.cables.map(t=>t.id).sort())
   await shot('-'+lesson,root)
   await shot('-'+lesson+'-full')
 }
}
async function conversation({page,go,shot,choose},lang,more){
 const data=thread(lang)
 const observer_instance_id=observerHeaders['x-masc-sse-instance-id']
 const keepers=exampleModels().keepers.map(({name},i)=>({
  name,status:'active',phase:'running',health:'healthy',attention:{state:'clear'},ownership:'operator',
  operator_disposition:'pass',operator_disposition_reason:'healthy',keepalive_running:true,activation_mode:'manual',
  runtime_id:'studio',context_ratio:(i+3)/20,context_tokens:(i+3)*10000,context_max:200000,
  candle_balance_milli:(i+1)*1000,candle_account_revision:1
 }))
 for(const op of ['KeeperRosterRelayQuery','KeeperRosterNamesQuery','PulseDataKeepersQuery'])
   await intercept(page,op,async()=>makeKeepersRosterGqlEnvelope({keepers,observer_instance_id}).data)
 await intercept(page,'KeeperTurnsRelayQuery',async()=>makeKeepersTurnsGqlEnvelope({
  observer_instance_id,keepers:keepers.map(({name})=>({keeper_name:name,status:'ok',turn:name==='mist'?
    {lane:'chat_operation',owner_key:name,started_at_unix:Date.now()/1000-90,preview:null}:null}))
 }).data)
 await page.route(u=>u.origin===origin&&u.pathname==='/api/v1/keepers/dawn/chat/history/page',r=>r.fulfill({json:data.page}))
 await go(keeperPath('dawn','chat'))
 const chat=page.locator('.kp-chat-main')
 await chat.locator('.kp-msg[data-role=assistant]').last().waitFor()
 const input=chat.locator('.kp-composer textarea.kp-textarea')
 await input.fill(data.draft)
 await input.blur()
 const answer=chat.locator('.kp-msg[data-role=assistant]').last()
 const orig=await answer.elementHandle()
 const inspect=async title=>{
  await chat.locator('.kp-chat-picture').first().waitFor()
  await waitForColours(answer)
  assert.equal(await input.inputValue(),data.draft)
  assert(await answer.evaluate((el,prev)=>el===prev,orig))
  await shot(title)
 }
 await inspect('')
 if(more){
  for(const id of ['ink','quiet','lodge','city']){
    await choose(id)
    await page.locator('.kp-chat-main[data-illustration="'+id+'"]').waitFor()
    await inspect('-'+id)
  }
  await choose('quiet')
  const jump=chat.locator('.kp-chat-jump')
  await jump.click()
  assert(await orig.evaluate(el=>el===document.activeElement))
  assert.equal(await input.inputValue(),data.draft)
  await shot('-bookmark')
 }
}
async function models({page,go,shot,choose}){
 const settings=exampleModels()
 await intercept(page,'modelsScreenQuery',async()=>({modelSettings:settings}))
 await go(ROUTE.models)
 await page.locator('[data-testid=models-order][data-order=main]').waitFor()
 await page.getByTestId('models-service').last().waitFor()
 await shot()
 await shot('-panel',page.locator('.ap-main'))
 const search=page.locator('.mdl-seek input')
 await search.fill('moon')
 await page.locator('[data-testid=models-order][data-order=main]').waitFor({state:'hidden'})
 await page.locator('[data-testid=models-order][data-order=review]').waitFor()
 await search.fill('')
 await page.locator('[data-testid=models-order][data-order=main]').waitFor()
 await search.blur()
 await choose('quiet')
 await shot('-quiet')
}
async function welcome({page,go,shot}){
 await page.route(u=>u.origin===origin&&u.pathname==='/api/v1/setup/host-accounts/unused',r=>r.fulfill({json:{accounts:[]}}))
 await page.route(u=>u.origin===origin&&u.pathname==='/api/v1/runtime/models/listed',r=>r.fulfill({json:{models:[]}}))
 await intercept(page,'modelsScreenQuery',async()=>({modelSettings:makeSettings({running:false,defaultOrder:null})}))
 await intercept(page,'connectionsReadQuery',async()=>({modelConnections:offered}))
 await go(ROUTE.models)
 const pane=page.getByTestId('models-first-connection')
 await pane.getByTestId('connect-service').last().waitFor()
 await shot()
 await shot('-panel',pane)
}
async function lanes({page,go,shot}){
 await withFlowReadings(page,origin)
 await go(ROUTE.lanes)
 await page.getByTestId('lanes-spotlight-card-dawn').waitFor()
 await shot('-list')
 for(const id of ['city','quiet','cult','glass','ink','lodge']){
  const picker=page.getByRole('group',{name:'모습',exact:true})
  if(!await picker.isVisible())await page.getByRole('button',{name:'그림 선택'}).click()
  await picker.getByTestId('lanes-look-'+id).click()
  const frame=page.getByTestId('lanes-look')
  const canvas=frame.locator('.lk-stage canvas').first()
  await canvas.waitFor()
  const list=frame.getByRole('listbox')
  await list.getByRole('group',{name:'흐름'}).getByRole('option').waitFor({state:'attached'})
  await list.focus()
  await page.keyboard.type('album')
  await page.keyboard.press('Enter')
  const card=frame.getByRole('dialog',{name:'album'})
  await card.and(page.locator(':focus')).waitFor()
  await card.locator('.lk-line-words > strong').first().waitFor()
  await shot('-'+id+'-details')
  await page.keyboard.press('Escape')
  await card.waitFor({state:'detached'})
  await shot('-'+id)
  await page.getByTestId('lanes-view-flows').click()
  await frame.waitFor({state:'detached'})
 }
}
async function study({page,go,choose}){
 const listed=Promise.all(['/api/v1/auth/events','/api/v1/lane-addons/asks'].map(path=>page.waitForResponse(r=>new URL(r.url()).pathname===path&&r.ok())))
 await Promise.all([page.goto(origin+'/dashboard/#'+ROUTE.lanes),listed])
 await page.getByTestId('lanes-spotlight-card-dawn').waitFor()
 await checkStudy({page,mobile:false,size:'desktop',choose,capture:snapshot,notify:fixtures.notifyDataset})
}
try{
 for(const lang of ['en','ko']){
  await example({scenario:'conversation',lang,w:1280,h:810,theme:'dusk',scale:1.5},v=>conversation(v,lang,true))
  await example({scenario:'conversation',lang,w:390,h:844,theme:'quiet',scale:2},v=>conversation(v,lang,false))
  await example({scenario:'models',lang,w:1480,h:920,scale:1.5},models)
  await example({scenario:'connect',lang,w:1280,h:820,theme:'quiet',scale:1.5},welcome)
 }
 await example({scenario:'practice',w:1260,h:1100,scale:1.5},practice)
 await example({scenario:'practice',w:1420,h:1060,scale:1.5,theme:'dusk'},practice)
 await example({scenario:'lanes',lang:'ko',w:1380,h:820,theme:'dusk',scale:1.4},lanes)
 await example({scenario:'design',w:1440,h:900},({page})=>checkDesignBoard({page,origin,size:'desktop',capture:snapshot}))
 await example({scenario:'study',w:1440,h:900},study)
}finally{
 await browser.close()
 fixtures.close()
 await vite.close()
 const report={source:process.env.SOURCE_ID,measurements,errors,missing:[...fixtures.missing]}
 await writeFile(join(directory,'observations.json'),JSON.stringify(report,null,2))
 console.log('Photo totals',measurements.length,'errors',JSON.stringify(errors),'missing',JSON.stringify(report.missing))
}
assert.deepEqual(errors,[])
assert.equal(fixtures.missing.size,0)
for(const m of measurements.filter(m=>m.name.startsWith('connect-')||m.name.startsWith('conversation-'))){assert.equal(m.overflow,0);assert.deepEqual(m.alerts,[])}
