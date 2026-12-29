const {createRequire}=require("node:module")
const engines=createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict")
const path=require("node:path")
const fs=require("node:fs")
const [base,out]=process.argv.slice(2)
const all=[]
const save=()=>fs.writeFileSync(path.join(out,"switches.json"),JSON.stringify(all,null,2)+"\n")
async function run(browser,id,mode){
  const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:1440,height:960},serviceWorkers:"block"})
  const r={name:id,mode,version:browser.version(),attempts:[],errors:[],other:[],aborted:[]}
  all.push(r)
  ctx.setDefaultTimeout(10000)
  let pending=null,allow,hold,step="load"
  if(mode==="station")await ctx.addInitScript(()=>localStorage.setItem("masc.radio.player.v1","station"))
  await ctx.route("**/*",async route=>{
    const req=route.request(),url=new URL(req.url())
    if(url.origin!==base || !["GET","HEAD"].includes(req.method()) || url.pathname.startsWith("/studio/")){
      r.other.push([req.method(),url.origin,url.pathname,step])
      return route.abort()
    }
    if(hold && url.pathname==="/on-air") await hold
    if(pending?.includes(url.pathname)){
      const t=pending.at(-1)
      await new Promise(resolve=>setTimeout(resolve,t))
    }
    await route.continue().catch(e=>{if(!e.message.includes("closed"))r.aborted.push([url.pathname,String(e)])})
  })
  await ctx.addInitScript(()=>{
    const id=k=>document.getElementById(k)
    window.events=[]
    window.check=()=>{
      const air=id("air-screen"), screen=id("studio-screen"), origin=air?.getBoundingClientRect()
      return {at:performance.now(),channel:new URLSearchParams(location.search).get("ch"),
        button:[origin?.x,origin?.y,origin?.width,origin?.height],pressed:air?.getAttribute("aria-pressed"),
        shown:!!screen?.getBoundingClientRect().width,canvas:screen?.getAttribute("aria-label"),
        tell:id("studio-message")?.textContent,scrollY,tools:id("studio-tools")?.hidden,
        active:document.activeElement?.id,online:id("live-state")?.textContent}
    }
    function changed(label,extra){
      if(window.events.length<1200)window.events.push({label,...extra,...window.check()})
    }
    for(const name of ["pointerdown","pointerup","click","pagehide","visibilitychange"]){
      window.addEventListener(name,ev=>changed(name,{point:[ev.clientX,ev.clientY],target:ev.target?.id,
        closest:ev.target?.closest?.("button")?.outerHTML.slice(0,160)}),true)
    }
    const prior=window.fetch
    window.fetch=async function(...args){
      const url=new URL(args[0]?.url||args[0],location.href)
      if(!["/on-air","/station"].includes(url.pathname))return prior.apply(this,args)
      changed("request "+url.pathname,{query:url.search})
      const answer=await prior.apply(this,args)
      changed("response "+url.pathname,{query:url.search,code:answer.status})
      return answer
    }
    document.addEventListener("DOMContentLoaded",()=>{
      for(const name of ["studio-screen","air-screen","studio-tools","channels"]){
        const elem=id(name)
        if(elem)new MutationObserver(ms=>{
          if(ms.some(m=>m.attributeName&&m.oldValue!==elem.getAttribute(m.attributeName)))changed("mutation "+name)
        }).observe(elem,{attributes:true,attributeOldValue:true,attributeFilter:["aria-pressed","hidden","aria-label"]})
      }
    })
  })
  const page=await ctx.newPage()
  page.on("pageerror",error=>r.errors.push(String(error)))
  try{
    await page.goto(base+"/?ch=main")
    await page.waitForSelector("#air-screen:visible")
    step="after-navigation"
    r.selection=await page.evaluate(()=>window.RadioListening?.prefersStation)
    if(mode==="station")await page.click("#tune")
    await page.click("#air-screen")
    await page.waitForSelector("#studio-screen[aria-label]:visible")
    if(mode==="roundtrip"){
      await page.setViewportSize({width:320,height:640})
      await page.waitForFunction(()=>document.getElementById("studio-screen").width===960)
      await page.setViewportSize({width:1440,height:960})
      await page.waitForFunction(()=>document.getElementById("studio-screen").width===1920)
    }
    for(let i=0;i<10;i++){
      const dst=i%2===0?"cinema":"main",delay=mode==="roundtrip"?0:[0,20,50,80,115,150][Math.floor(i/2)%6]
      const order=(Math.floor(i/12)===0?"/on-air":"/station")
      step="switching"
      hold=new Promise(resolve=>{allow=resolve})
      pending=null
      const a={i,dst,hold:order,ok:false}
      r.attempts.push(a)
      await page.evaluate(()=>{window.events.length=0})
      try {
        await page.click("#channels button[aria-pressed=false]")
        await page.waitForURL(url=>url.searchParams.get("ch")===dst)
        await page.waitForSelector("#studio-screen",{state:"hidden"})
        await page.waitForSelector("#air-screen[aria-pressed=false]:visible")
        a.before=await page.evaluate(()=>window.check())
        if(a.before.canvas)throw Error("old channel remains")
        const btn=page.locator("#air-screen")
        await btn.scrollIntoViewIfNeeded()
        const xy=await btn.boundingBox()
        await page.mouse.move(xy.x+xy.width*.53,xy.y+xy.height*.52)
        await page.mouse.down()
        const down=await page.evaluate(()=>{
          const b=document.getElementById("air-screen")
          window.oldChild=b.firstChild
          return {at:performance.now(),pressed:b.getAttribute("aria-pressed"),pt:window.events.findLast(e=>e.label==="pointerdown")}
        })
        a.down=down
        assert.equal(down.pt.target,"air-screen")
        allow()
        hold=null
        await page.waitForFunction(ch=>window.events.some(e=>e.label==="response /on-air"&&e.channel===ch),dst)
        a.up=await page.evaluate(async()=>{
           await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))
           const b=document.getElementById("air-screen"), s=window.check()
           const [x,y]=window.events.findLast(e=>e.label==="pointerdown").point
           return {...s,sameTextNode:window.oldChild===b.firstChild,sameButton:b===document.elementFromPoint(x,y)}
        })
        await page.mouse.up()
        a.after=await page.evaluate(()=>window.check())
        if(a.after.pressed!=="true")throw Error("Visual button remained inactive")
        await page.waitForSelector("#studio-screen[aria-label]:visible",{timeout:3500})
        a.shown=await page.evaluate(()=>window.check())
        a.elapsed=a.shown.at-a.before.at
        assert.equal(a.shown.channel,dst)
        assert.equal(a.shown.pressed,"true")
        assert.equal(a.shown.canvas.includes("Cinema Wave"),dst==="cinema")
        a.ok=true
      }catch(e){
        allow?.()
        hold=null
        await page.mouse.up().catch(()=>{})
        a.issue=String(e)
        a.failed=await page.evaluate(()=>window.check())
      }
      a.events=await page.evaluate(()=>window.events.slice())
      a.clicks=a.events.filter(v=>v.label==="click"&&v.target==="air-screen").length
      if(!a.ok||i===0){
        await page.screenshot({path:path.join(out,id+"-"+mode+"-"+i+".png")})
      }
      console.log(id,mode,i,a.ok,a.clicks,a.elapsed??a.issue?.slice(0,78))
      if(!a.ok)save()
      if(r.attempts.filter(k=>!k.ok).length>=6)break
      pending=null
    }
  }catch(e){r.errors.push(String(e));console.error(e)}
  finally{
    await ctx.close()
    save()
  }
}
async function exercise(){
  for(const id of ["webkit","chromium","firefox"]){
    const browser=await engines[id].launch()
    try{
      for(const mode of ["station","auto"])await run(browser,id,mode)
    }finally{await browser.close()}
  }
  assert(all.length===6 && all.every(r=>r.attempts.length===10&&!r.errors.length&&r.other.every(([m,u,p,at])=>r.mode==="auto"&&m==="GET"&&u==="https://www.youtube.com"&&p==="/iframe_api"&&at==="load")&&r.attempts.every(v=>v.ok&&v.clicks===1&&v.up.sameButton)))
}
exercise().catch(e=>{console.error(e);process.exitCode=1})
