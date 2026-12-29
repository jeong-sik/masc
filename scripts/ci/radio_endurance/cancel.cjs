const pw=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const [base,out]=process.argv.slice(2)
const fs=require("node:fs"),path=require("node:path"),assert=require("node:assert/strict")
const history=[]
const save=()=>fs.writeFileSync(path.join(out,"gestures.json"),JSON.stringify(history,null,2)+"\n")
async function context(browser,log,w){
 const ctx=await browser.newContext({viewport:{width:w,height:w===1440?960:844},locale:"ko-KR",serviceWorkers:"block"})
 ctx.setDefaultTimeout(8500)
 await ctx.addInitScript(()=>{
    if(window!==window.top || location.protocol!=="http:" || location.pathname!=="/")return
    localStorage.setItem("masc.radio.player.v1","station")
    window.eventLog=[]
    window.pos=()=>{
      const el=document.getElementById("studio-watch"),b=el.getBoundingClientRect()
      return {x:b.x,y:b.y,w:b.width,h:b.height,label:el.textContent,pressed:el.getAttribute("aria-pressed"),
         canvas:!document.getElementById("studio-screen").hidden,
         tuned:document.getElementById("tune")?.classList.contains("is-tuned"),at:performance.now()}
    }
    for(const ev of ["pointerdown","pointerup","click","pointercancel"]){
      window.addEventListener(ev,e=>window.eventLog.push({type:ev,id:e.target?.id??"",x:e.clientX,y:e.clientY,state:window.pos()}),true)
    }
 })
 await ctx.route("**/*",r=>{
    const url=new URL(r.request().url())
    if(url.origin===base&&r.request().method()==="GET")return r.continue()
    log.blocked.push([url.pathname,r.request().method()]);return r.abort()
 })
 ctx.on("page",p=>p.on("pageerror",e=>log.errors.push(String(e))))
 return ctx
}
async function measured(browser,log,width){
 const ctx=await context(browser,log,width)
 try{
    const p=await ctx.newPage()
    let firstFrame,accept
    await p.routeWebSocket("**/studio/watch?*",socket=>{
      const server=socket.connectToServer()
      let first=true
      server.onMessage(msg=>{
        if(first&&typeof msg!=="string"){
          first=false
          accept(()=>socket.send(msg))
        }else socket.send(msg)
      })
    })
    await p.goto(base+"/?ch=main")
    await p.waitForSelector("#studio-watch:visible")
    const b=p.locator("#studio-watch")
    for(let n=0;n<4;n++){
      const test={width,n}
      log.cases.push(test)
      firstFrame=new Promise(ok=>{accept=ok})
      await b.click()
      let expire
      const release=await Promise.race([firstFrame,new Promise((_,bad)=>{expire=setTimeout(()=>bad(Error("No first frame")),7000)})]).finally(()=>clearTimeout(expire))
      const xy=await b.boundingBox()
      assert(xy)
      const x=xy.x+xy.width*.55,y=xy.y+xy.height/2
      await p.mouse.move(x,y)
      test.before=await p.evaluate(()=>{window.eventLog.length=0;window.original=document.getElementById("studio-watch").firstChild;return window.pos()})
      await p.mouse.down()
      release()
      await p.waitForFunction(()=>!document.getElementById("studio-screen").hidden)
      test.during=await p.evaluate(([x,y])=>({...window.pos(),target:document.elementFromPoint(x,y)?.id,sameText:window.original===document.getElementById("studio-watch").firstChild}),[x,y])
      if(n===0)await p.screenshot({path:path.join(out,log.engine+"-"+width+"-received.png")})
      await p.mouse.up()
      await p.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r))))
      test.after=await p.evaluate(()=>window.pos())
      test.events=await p.evaluate(()=>window.eventLog)
      test.closed=!test.after.canvas&&test.after.pressed==="false"
      test.received=!!test.before&&!test.before.canvas&&test.during.canvas
      test.toggled=test.before.tuned!==test.after.tuned
      test.clicked=test.events.filter(e=>e.id==="studio-watch"&&e.type==="click").length
      test.ok=test.received&&test.closed&&!test.toggled&&test.clicked===1
      console.log(log.engine,width,n,test.received,test.closed,test.during.target,test.during.sameText,test.clicked)
      if(n===0)await p.screenshot({path:path.join(out,log.engine+"-"+width+"-released.png")})
      if(!test.closed)await b.click()
      await p.waitForSelector("#studio-screen",{state:"hidden"})
    }
 }finally{save();await ctx.close()}
}
async function run(id){
 const browser=await pw[id].launch()
 const log={engine:id,version:browser.version(),cases:[],errors:[],blocked:[]}
 history.push(log)
 const tx=await context(browser,log,1440)
 try{
    const p=await tx.newPage()
    await p.goto(base+"/studio?ch=main")
    await p.click("#toggle")
    await p.waitForSelector("body[data-sending]")
    for(const w of [1440,390,320])await measured(browser,log,w)
    const running=await (await p.request.get(base+"/studio/status?ch=main")).json()
    log.sender={occupied:running.occupied,accepted:running.transmission?.accepted,painted:running.transmission?.painted}
    await p.click("#toggle")
 }catch(e){log.failure=String(e);console.error(e)}
 finally{save();await tx.close();await browser.close()}
}
async function all(){
 for(const id of ["webkit","chromium","firefox"])await run(id)
 assert(history.every(log=>!log.failure&&!log.errors.length&&!log.blocked.length&&log.sender?.occupied&&log.cases.length===12&&log.cases.every(q=>q.ok)))
}
all().catch(e=>{console.error(e);process.exitCode=1})
