const api=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path")
const out=process.argv[2],origin=process.argv[3],closures=[],pages=[],outcome={source:process.env.SOURCE,versions:{},errors:[],observations:[]}
const lines=require("node:readline").createInterface({input:process.stdin})
const save=()=>fs.writeFile(path.join(out,"cast.json"),JSON.stringify(outcome,null,2)+"\n")
async function open(){
 for(const name of ["chromium","webkit","firefox"]){
  const b=await api[name].launch()
  closures.push(b)
  outcome.versions[name]=b.version()
  for(const width of [320,390,1360]){
    const ctx=await b.newContext({viewport:{width,height:850},locale:"ko-KR",serviceWorkers:"block",reducedMotion:"reduce"})
    const label=name+"-"+width
    await ctx.route("**/*",route=>{
      const r=route.request(),url=new URL(r.url())
      if(url.origin!==origin||!["GET","HEAD"].includes(r.method())){
        outcome.errors.push([label,"remote",url.origin,r.method()])
        return route.abort()
      }
      return route.continue()
    })
    await ctx.addInitScript(()=>localStorage.setItem("masc.radio.player.v1","station"))
    const p=await ctx.newPage()
    p.setDefaultTimeout(20000)
    const data={p,label,name,width,events:[]}
    pages.push(data)
    p.on("pageerror",error=>outcome.errors.push([label,error.message]))
    p.on("response",async r=>{
      if(new URL(r.url()).pathname==="/on-air"){
        const d=await r.json().catch(()=>null)
        data.events.push([Date.now(),d?.channel?.id,d?.show?.title,d?.state,d?.playing?.speaker])
      }
    })
    await p.goto(origin+"/?ch=main",{waitUntil:"domcontentloaded"})
    await p.waitForSelector(".cab-door:visible")
    await p.evaluate(()=>document.fonts.ready.then(()=>true))
    data.updated=await p.locator("ul.cab-people").count()===1
  }
 }
}
async function observe(data,q){
 const {p,label,width,updated}=data
 try{
  if(q.cmd==="open"||q.cmd==="voice"){
    await p.waitForFunction(q=>{
      const credits=document.querySelectorAll(".cab-people > *")
      const current=document.querySelector(".cab-people [aria-current=true] bdi")
      return credits.length===q.size && (q.updated?current?.textContent===q.name:[...credits].some(t=>t.textContent===q.name))
    },{...q,updated})
  }
  if(q.cmd==="switch"){
    await p.locator(".cab-drawer:not(.is-live):enabled").first().click()
    await p.waitForSelector("#cabinet-note:visible")
    const earlier=await p.locator(".cab-people [aria-current=true]").count()
    const before=await p.locator(".cab-people > *").count()
    await p.locator(".cab-door").click()
    await p.waitForSelector("#cabinet-note",{state:"hidden"})
    const back=await p.locator(".cab-people [aria-current=true] bdi").allTextContents()
    await p.locator("#channels button[aria-pressed=false]").click()
    await p.waitForFunction(()=>document.querySelector(".cab-door")?.getAttribute("aria-label")?.includes("Cinema Scores"))
    const switched=await p.locator(".cab-people [aria-current=true]").count()
    const speech=await p.locator(".cab-people").textContent()
    outcome.observations.push({label,updated,change:true,earlier,before,back,switched,speech})
    assert.equal(earlier,0);assert.equal(before,1);assert.equal(switched,0)
    assert(!speech.includes("기술팀"));if(updated)assert.deepEqual(back,["DJ Alpha"])
    return
  }
  await p.waitForFunction(expected=>document.querySelector(".cab-door")?.getAttribute("aria-label")?.includes(expected),q.name)
  const view=await p.evaluate(()=>{
    const r=e=>{const a=e.getBoundingClientRect();return [a.left,a.top,a.right,a.bottom]}
    const rects=[...document.querySelectorAll(".cab-people > *")]
    const cabinet=r(document.querySelector("#cabinet"))
    const list=r(document.querySelector(".cab-people"))
    const overlaps=(a,b)=>Math.min(a[2],b[2])-Math.max(a[0],b[0])>.25 && Math.min(a[3],b[3])-Math.max(a[1],b[1])>.25
    const credits=rects.map((tag,i)=>{
       const name=tag.querySelector("bdi")||tag
       const range=new Range();range.selectNodeContents(name)
       const lines=[...new Set([...range.getClientRects()].filter(t=>t.width>.01).map(t=>Math.round(t.top)))]
       const box=r(tag),ink=r(name)
       return {name:name.textContent,box,ink,lines:lines.length,current:tag.hasAttribute("aria-current"),
         waiting:tag.classList.contains("is-away"),role:tag.querySelector("span")?.textContent,
         overPicture:overlaps(box,cabinet),overNeighbor:rects.some((s,j)=>i!==j&&overlaps(r(s),box)),
         clipped:box[0]<-.5||box[2]>innerWidth+.5||ink[0]<box[0]-.5||ink[2]>box[2]+.5||ink[1]<box[1]-.5||ink[3]>box[3]+.5||tag.scrollWidth>tag.clientWidth+1}
    })
    return {list,cabinet,credits,docWidth:document.documentElement.scrollWidth,viewWidth:innerWidth}
  })
  const reasons=[]
  for(const c of view.credits){
    if(c.lines===0||c.name.length<=14&&c.lines!==1)reasons.push([c.name,"lines",c.lines])
    if(c.overPicture||c.overNeighbor||c.clipped)reasons.push([c.name,"overlap or clipping"])
  }
  if(view.docWidth>view.viewWidth+1)reasons.push(["overflow"])
  outcome.observations.push({label,updated,name:q.name,step:q.step??0,ms:Date.now()-q.at,...view,reasons})
  if(!q.step||q.step===4){
    await p.locator("#cabinet").scrollIntoViewIfNeeded()
    await p.screenshot({path:path.join(out,label+"-"+(q.step??0)+".png"),fullPage:true,animations:"disabled"})
  }
  if(updated){
    assert.deepEqual(view.credits.filter(x=>x.current).map(x=>x.name),[q.name])
    assert(view.credits.find(x=>x.name==="Guest Charlie")?.waiting)
    assert(!view.credits.find(x=>x.name===q.name)?.waiting)
    if(reasons.length)outcome.errors.push([label,q.name,reasons])
  }
 }catch(e){
    await p.screenshot({path:path.join(out,label+"-error.png"),fullPage:true}).catch(()=>{})
    const status=await p.locator(".cab-people").allTextContents().catch(()=>[])
    outcome.errors.push([label,q.name,e.message.slice(0,460),status,data.events.slice(-5)])
    throw e
 }
}
async function go(){
 try{
   for await(const line of lines){
     const q=JSON.parse(line)
     if(q.cmd==="open")await open()
     const r=await Promise.allSettled(pages.map(data=>observe(data,q)))
     await save()
     if(r.some(x=>x.status==="rejected"))throw new Error(JSON.stringify(outcome.errors).slice(0,930))
     process.stdout.write("ok\n")
   }
   assert.equal(pages.length,9)
   assert.equal(outcome.observations.length,54)
   assert.equal(outcome.errors.length,0,JSON.stringify(outcome.errors.slice(0,3)))
 }finally{
   outcome.events=Object.fromEntries(pages.map(d=>[d.label,d.events]))
   await save()
   await Promise.allSettled(closures.map(x=>x.close()))
 }
}
go().catch(e=>{console.error(e);process.exit(1)})
