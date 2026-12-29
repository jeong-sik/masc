import assert from 'node:assert/strict'
import { buffer } from 'node:stream/consumers'
import { designBoardPath, designDraftLink, designStoryLink, keeperPath } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { keeperChats } from '../src/test-support/keeper-chats.ts'
import { measuredIn, placeAt } from '../../tools/design/src/serve/place.ts'
import { tar } from '../../tools/design/src/carry/tar.ts'
import { readDesignArea } from './theme-design-near.mjs'
import { focusTransfers, observeGesture } from './studio-gesture.mjs'

// As long as a note of three directions gets.
const NOTE = '세 방향을 두고 첫째를 그렸습니다. 첫째는 시각표입니다. 시작하는 시각을 맨 위에 가장 크게 두고, 대진과 장소를 그 아래 한 줄씩 놓습니다. '
  + '모습은 체육관 벽에 붙는 경기 시간표에서 왔습니다. 둘째는 대진표입니다. 두 모임의 이름을 양쪽에 크게 세우고, 시각은 그 사이에 작은 글로 적습니다. '
  + '모습은 결승전 포스터에서 왔습니다. 셋째는 약도입니다. 체육관으로 오는 길을 먼저 그리고, 시각과 대진은 길이 끝나는 곳에 적습니다. '
  + '모습은 동네 가게 문에 붙은 찾아오는 길에서 왔습니다. 처음 오는 사람이 가장 먼저 찾는 것이 시각이라서 첫째부터 그렸습니다. '
  + '중계할 주소는 아직 정해지지 않아서 방송의 이름만 적었습니다. 경기장 사진은 받지 못해 넣지 않았습니다. 받으면 시각 옆의 빈 자리에 놓겠습니다. '
  + '점수를 적을 자리는 경기가 끝난 뒤에 장소와 바꿉니다. 둘째와 셋째는 아직 그리지 않았습니다. '
  + '이 시안이 마음에 걸리면 그 가운데 하나에서 다시 시작하겠습니다.'

// Produce real PNG files locally in the same browser. No project data leaves the fixture.
async function card(page, colour, title) {
  await page.setContent(`<html lang="ko"><style>
    * { box-sizing:border-box } body { margin:0; font:16px/1.5 sans-serif }
    article { width:360px; padding:24px; color:white; background:${colour} }
    h1 { margin:28px 0 0; font-size:34px } p { margin:8px 0 }
    footer { border-top:1px solid #ffffff60; margin-top:28px; padding-top:16px }
  </style><article>동네 리그 · 예시<h1>${title}</h1>
    <p>새벽 vs 노을</p><footer>장소　우리 체육관<br>중계　동네 방송</footer></article></html>`)
  const box = page.locator('article')
  const bytes = await box.screenshot()
  const { width, height } = await box.boundingBox()
  const picture = await sha256(bytes)
  // Measure the same heading that is in the PNG. Only this fixture knows the
  // sample markup. The application receives the public projection of its boxes.
  const heading = await box.locator('h1').evaluate(element => {
    const style = getComputedStyle(element)
    const { x, y, width, height } = element.getBoundingClientRect()
    return {
      mark: 'e2', within: 'e1', tag: 'h1', words: element.textContent, reads: element.textContent,
      x, y, w: width, h: height, size: parseFloat(style.fontSize), weight: Number(style.fontWeight),
      family: style.fontFamily, ink: '#ffffff',
    }
  })
  const facts = {
    nodes: [{ mark: 'e1', tag: 'article', words: '', x: 0, y: 0, w: width, h: height, fill: colour }, heading],
    built: { places: {} }, worn: { looks: {} },
  }
  return { bytes, shot: { width, height, picture, glance: picture, frame: String(width) }, facts, heading }
}

async function scrollHistory({ page, board, installation, designs, cards, capture, origin, mode, n }) {
  // Keep the assets identical across revisions to isolate the cost of
  // scrolling the board from the cost of downloading and decoding images.
  const design = 'season', count = n%16<8?160:11
  const drafts = Array.from({ length: count }, (_, i) => {
    const n = count - i
    return aDraft(n, [cards[i % cards.length].shot], { from: n === 1 ? null : 1, note: i%17===12 ? NOTE : "" })
  })
  const pins = drafts.map(({ n, shots: [shot] }) => ({
    id: n, draft: n, frame: shot.frame, picture: shot.picture, x: 12, y: 40, say: String(n), at: 1798000000,
  }))
  designs.push({ design, owner: 'dawn', brief: design, frames: [pins[0].frame], drafts, pins, rounds: [] })
  try {
    await page.goto(new URL('/dashboard/#' + designStoryLink(installation, design), origin).href)
    const table = board.locator('.db-table')
    await table.locator('.db-drawn .db-leaf img').first().waitFor({state:'attached'})
    const result=await table.evaluate(async el=>{
      const height=el.clientHeight,end=el.scrollHeight-height, count=el.querySelectorAll('.db-drawn').length
      if(!height||end<=0)throw new Error('History needs to scroll')
      const active=()=>el.querySelectorAll('.db-drawn .db-leaf img').length
      const initial=active(),ready=performance.now()
      const imgs=[...el.querySelectorAll('.db-drawn .db-leaf img')].filter(img=>img.complete).length
      const runs=[]
      for(const step of [height,36,height]){
        el.scrollTop=0
        const gaps=[],elapsed=[],added=[]
        let prev=await new Promise(requestAnimationFrame),epoch=performance.now()
        const steps=step===height?Math.ceil(end/height):24
        let i=0
        const images=new MutationObserver(records=>{for(const r of records)
          for(const node of r.addedNodes)if(node.nodeName==='IMG')added.push(i)})
        images.observe(el,{childList:true,subtree:true})
        for(i=1;i<=steps;i++){
          el.scrollTop=i*step
          const t=await new Promise(requestAnimationFrame),now=performance.now()
          gaps.push(+(t-prev).toFixed(1));elapsed.push(+(now-epoch).toFixed(1))
          prev=t;epoch=now
        }
        images.disconnect()
        const last=[...el.querySelectorAll('.db-drawn')].at(-1)?.getBoundingClientRect()
        runs.push({step,gaps,elapsed,y:el.scrollTop,seen:!!last&&last.top<innerHeight&&last.bottom>0,added})
      }
      return{height,end,count,initial,imgs,ready,finish:active(),runs,mount:window.__historyView,counts:window.__counts}
    })
    console.info('FRAME_BOARD '+JSON.stringify({mode,n,...result}))
    const screens = []
    for(let j=0;j<3;j++){
      const last=table.locator('.db-drawn>a').last()
      await last.evaluate(node=>{
        window.__move=null
        const table=node.closest('.db-table')
        const describe=n=>n?.nodeName+'.'+n?.className
        const observe=(e)=>{
          const bb=node.getBoundingClientRect()
          const card=node.closest('li')
          return [e?.type,Math.round(performance.now()),e?.clientX,e?.clientY,describe(e?.target),describe(document.activeElement),table.scrollTop,table.scrollHeight,bb.x,bb.y,bb.width,bb.height,getComputedStyle(card).contentVisibility,describe(document.elementFromPoint(bb.left+bb.width/2,bb.top+bb.height/2))]
        }
        window.__hits=[observe()]
        if(!window.__hooked) {
          window.__hooked=true
          for(const kind of ['pointerdown','mousedown','pointerup','mouseup','click','auxclick','pointercancel'])window.addEventListener(kind,e=>window.__hits.push(observe(e)),true)
        }
        node.addEventListener('click',()=>{
          const d=window.__move={at:performance.now()}
          const obs=new MutationObserver(()=>{
            const img=document.querySelector('img.db-page[src]')
            if(!img)return
            d.show=+(performance.now()-d.at).toFixed(1)
            obs.disconnect()
            img.decode().then(()=>{d.decoded=+(performance.now()-d.at).toFixed(1)})
          })
          obs.observe(document.body,{childList:true,subtree:true,attributes:true,attributeFilter:['src']})
          requestAnimationFrame(()=>requestAnimationFrame(()=>{d.show2=+(performance.now()-d.at).toFixed(1)}))
        },{once:true})
      })
      const original=await last.evaluateHandle(node=>node)
      if(mode==='tap'&&n>=24)await last.tap({timeout:4000})
      else await last.click({timeout:4000})
      try {await page.waitForFunction(()=>window.__move?.decoded!==undefined&&window.__move?.show2!==undefined,null,{timeout:3000})}
      finally{console.info('HIT_TRACE '+JSON.stringify({mode,n,j,events:await page.evaluate(()=>window.__hits),m:await page.evaluate(()=>window.__move)}))}
      const moved=await table.evaluate(el=>{
        const card=el.querySelector('.db-drawn a')
        card.focus({preventScroll:true})
        const style=getComputedStyle(el)
        const active=el.contains(document.activeElement)
        return {...window.__move,active,hidden:el.hidden,inert:el.inert||el.getAttribute("aria-hidden")==="true",
          opacity:style.opacity,visibility:style.visibility,display:style.display}
      })
      assert(!moved.active&&(moved.hidden||moved.inert))
      await page.evaluate(async()=>{
        await new Promise(requestAnimationFrame)
        await new Promise(requestAnimationFrame)
        window.__counts={story:0,drawn:0,leaf:0,checks:0,updated:0}
        const d=window.__back={at:performance.now(),times:[],counts:[]}
        const obs=new MutationObserver(()=>{
          if(!document.querySelector('.db-drawn .db-leaf img')||document.querySelector('.db-table')?.hidden||document.querySelector('.db-table')?.inert||document.querySelector('.db-table')?.getAttribute('aria-hidden')==='true')return
          d.show=+(performance.now()-d.at).toFixed(1)
          obs.disconnect()
          requestAnimationFrame(()=>requestAnimationFrame(()=>{d.after=+(performance.now()-d.at).toFixed(1)}))
        })
        obs.observe(document.body,{childList:true,subtree:true,attributes:true,attributeFilter:['hidden','inert','aria-hidden']})
        const tick=()=>{
          d.times.push(+(performance.now()-d.at).toFixed(1))
          d.counts.push([window.__counts.story,window.__counts.drawn,window.__counts.leaf])
          if(!d.ready||d.times.length<15)requestAnimationFrame(tick)
        }
        requestAnimationFrame(tick)
        history.back()
      })
      await last.waitFor({state:'visible'})
      await table.locator('.db-drawn .db-leaf img').first().waitFor({state:'attached'})
      await page.waitForFunction(()=>window.__back?.after!==undefined && window.__back.times.length>=15)
      const returned=await table.evaluate(el=>{
        window.__back.ready=true
        const rect=[...el.querySelectorAll('.db-drawn')].at(-1).getBoundingClientRect()
        const card=el.querySelector('.db-drawn:last-child a')
        const clipped=card.closest('.db-drawn').getBoundingClientRect()
        const ink=card.querySelector('img').getBoundingClientRect()
        if(!ink.width||!ink.height||ink.top<clipped.top-1||ink.bottom>clipped.bottom+1)throw new Error('last thumbnail misplaced')

        const images=[...el.querySelectorAll('.db-drawn > a img')]
        const skipped=images[0]?.checkVisibility?images.filter(img=>!img.checkVisibility({contentVisibilityAuto:true})).length:null
        const measured=el.querySelectorAll('.db-drawn[data-measured]').length
        if(window.__mode!=='natural'&&window.__mode!=='tap')card.focus({preventScroll:true})
        const style=getComputedStyle(el)
        return{...window.__back,skipped,measured,totals:window.__counts,visible:rect.top<innerHeight&&rect.bottom>0&&style.visibility==='visible'&&style.opacity==='1',focused:document.activeElement===card,y:el.scrollTop,height:el.clientHeight,extent:el.scrollHeight-el.clientHeight}
      })
      returned.reused=await last.evaluate((node,original)=>node===original,original)
      await original.dispose()
      screens.push({moved,returned})
    }
    const sweep=await table.evaluate(async root=>{
 const frame=()=>new Promise(requestAnimationFrame)
 document.activeElement?.blur()
 const cards=[...root.querySelectorAll('.db-drawn')]
 const height=root.clientHeight,bottom=root.scrollHeight-height
 const gaps=[],elapsed=[]
 let previous=await frame(),now=performance.now()
 for(let i=1;i<=Math.min(48,Math.floor(bottom/36));i++){
   root.scrollTop=bottom-36*i
   const t=await frame(),at=performance.now()
   gaps.push(+(t-previous).toFixed(1));elapsed.push(+(at-now).toFixed(1))
   now=at;previous=t
 }
 const jumps=[]
 for(const index of [0,Math.floor(cards.length*.7),Math.floor(cards.length*.3),cards.length-1]){
   const card=cards[index],link=card.querySelector('a')
   const top=root.getBoundingClientRect().top
   root.scrollTop+=card.getBoundingClientRect().top-top-height/5
   await frame()
   await frame()
   const image=link.querySelector('img')
   const box=image?.getBoundingClientRect()
   const x=box?box.left+box.width/2:0,y=box?box.top+box.height/2:0
   const target=document.elementFromPoint(x,y)
   const hit=!!(image?.complete&&image.naturalWidth>0&&box?.width>0&&box?.height>0&&link.contains(target))
   jumps.push({index,hit,tag:target?.localName,x:Math.round(x),y:Math.round(y),max:root.scrollHeight-height})
 }
 return {height,bottom,gaps,elapsed,jumps}
})
    console.info('FRAME_BACK '+JSON.stringify({mode,n,count,screens,sweep}))
    assert(sweep.jumps.every(x=>x.hit),'All visited thumbnails must be clickable')
    assert(screens.every(x=>x.returned.visible&&x.returned.reused&&(['natural','tap'].includes(mode)||x.returned.focused)&&Math.abs(x.returned.y-result.end)<=1&&x.returned.height===result.height))
    assert(result.count===count&&result.runs[0].seen&&result.runs[2].seen)
    const pressed=[]
    for(const {index} of sweep.jumps){
       const link=table.locator('.db-drawn > a').nth(index)
       // Select with a real pointer only after the measured returns. The
       // four probes above record geometry and hit-testing separately.
       await link.evaluate(el=>el.scrollIntoView({block:'center',behavior:'instant'}))
       if(n>=24)await link.tap({timeout:3000})
       else await link.click({timeout:3000})
       const draft=count-index
       const image=board.locator('figure[data-draft="'+draft+'"] img.db-page[src]').first()
       await image.waitFor({timeout:3000})
       assert(await image.evaluate(async img=>{await img.decode();return img.naturalWidth>0}))
       await page.goBack()
       await table.waitFor()
       assert(await link.evaluate(el=>{
         const r=el.getBoundingClientRect()
         return r.bottom>0&&r.top<innerHeight&&r.width>0
       }),'Back should leave the selected draft in view')
       pressed.push(draft)
    }
    console.info('FRAME_OPEN '+JSON.stringify({mode,n,count,pressed}))
  } finally {
    designs.pop()
  }
}

let images
export async function checkDesignBoard({ page, origin, size, capture, mode, n }) {
  const installation = 'studio', design = 'neighbourhood', owner = 'dawn'
  const cards = images ??= [await card(page, '#152942', '오후 2시'), await card(page, '#155445', '토요일 경기')]
  const files = new Map(cards.map(({ shot, bytes }) => [shot.picture, { type: 'image/png', bytes }]))
  const pinTarget = (shot, x, y) => {
    const { facts } = cards.find(card => card.shot.picture === shot.picture)
    const hit = placeAt(facts, x, y)
    return { mark: hit.mark, on: hit.say }
  }
  const kept = {
    design, owner, brief: '동네 리그 일정', rounds: [], frames: [cards[0].shot.frame],
    drafts: cards.map(({ shot }, index) => aDraft(index + 1, [shot], { who: owner, note: index === 0 ? NOTE : '' })).reverse(),
  }
  const designs = [kept]
  const studio = designStudio({ installation, files, pinTarget, designs })
  const messages = [], readings = []
  const chats = keeperChats()
  // A word on a picture is a message of its own, and has the number of the word. The other messages are requests.
  const isWord = id => id.startsWith('design-word.')
  const words = () => [...chats.kept].filter(([id]) => isWord(id)).map(([, message]) => message)
  const goalId = 'weekend-league'
  // A draft already names its author. Only the roster can say whether a
  // message may be addressed to them. Exercise both response orders.
  const roster = Promise.withResolvers()
  if (size !== 'phone') roster.resolve()
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    const op = graphqlOperation(request.url(), { body: request.postData() })
    if (op === 'KeeperRosterRelayQuery') return roster.promise.then(() => route.fallback())
    if (op === 'LaneAddonsRelayQuery') return route.fulfill({ json: studio.addons() })
    if (op === 'PulseGoalsQuery') return route.fulfill({ json: { data: { goals: {
      __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [{
        id: btoa('Goal:' + goalId), goalId, title: '동네 리그 일정 공유', phase: { kind: 'EXECUTING', resumePhase: null },
        linkedKeeperNames: ['mist', owner], linkedTaskSummary: { total: 2, done: 0, awaitingVerification: 0 },
        pendingApprovalCount: 0, updatedAt: '2026-12-27T09:00:00Z',
      }],
    } } } })
    return route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', async route => {
    const request = route.request()
    const { action } = request.postDataJSON().arguments
    // Only the two neighbourhood drafts have measured headings. Other
    // histories reuse draft numbers and pictures in a different order.
    // The fixture worker checks their draft, frame and picture together.
    if (action.kind === 'elements' && action.design === design) {
      readings.push(action.picture)
      const card = cards[action.draft - 1]
      assert.equal(action.picture, card.shot.picture)
      assert.equal(action.frame, card.shot.frame)
      return route.fulfill({ json: { status: 'confirmed', result: measuredIn(card.facts) } })
    }
    const result = await studio.fetch(request.url(), { body: request.postData() })
    await route.fulfill({ status: result.status, json: await result.json() })
  })
  await page.route(url => url.origin === origin && url.pathname.startsWith('/api/v1/keepers/'), async route => {
    const request = route.request()
    const answer = chats.fetch(request.url(), { body: request.postData() })
    if (answer === undefined) return route.fallback()
    if (new URL(request.url()).pathname === '/api/v1/keepers/chat/stream') {
      const body = request.postDataJSON()
      if (!isWord(body.request_id)) messages.push(body)
    }
    await route.fulfill({
      status: answer.status, contentType: answer.headers.get('content-type'), body: Buffer.from(await answer.arrayBuffer()),
    })
  })
  const styles={
     steady:'.db-drawn[data-measured]{content-visibility:auto!important;overflow-clip-margin:8px!important}',
     ends:'.db-drawn:nth-child(-n+6),.db-drawn:nth-last-child(-n+6){content-visibility:visible!important}',
     plain:'.db-drawn[data-measured]{content-visibility:visible!important}',
     noClip:'.db-drawn[data-measured]{overflow-clip-margin:0!important}',
  }
  await page.addInitScript(({mode,style})=>{
    window.__mode=mode
    const scroll=Element.prototype.scrollTo
    Element.prototype.scrollTo=function(...args){
      if(!window.__back||!this.classList?.contains('db-table')) return scroll.call(this,...args)
      const t=performance.now(),result=scroll.call(this,...args)
      window.__back.restore=+(performance.now()-t).toFixed(1)
      return result
    }
    window.__counts={story:0,drawn:0,leaf:0,checks:0,updated:0}
    const d=window.__historyView={}
    const obs=new MutationObserver(()=>{
      const now=()=>+(performance.now()).toFixed(1)
      if(!d.story&&document.querySelector('.db-story .db-drawn'))d.story=now()
      if(d.story&&!d.picture&&document.querySelector('.db-story .db-leaf img')){
        d.picture=now()
        requestAnimationFrame(()=>requestAnimationFrame(()=>{d.next=now()}))
        obs.disconnect()
      }
    })
    obs.observe(document,{childList:true,subtree:true})
    if(style)document.addEventListener('DOMContentLoaded',()=>{
      const tag=document.createElement('style');tag.textContent=style;document.head.append(tag)
    },{once:true})
  },{mode,style:styles[mode]})
  const board=page.locator('.db-room')
  await scrollHistory({page,board,installation,designs,cards,capture,origin,mode,n})
}
