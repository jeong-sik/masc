const pw=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path"),readline=require("node:readline")
const [origin,out]=process.argv.slice(2)
const lines=readline.createInterface({input:process.stdin}),next=lines[Symbol.asyncIterator]()
async function post(message){console.log(message);if(message!=="done")assert.equal((await next.next()).value,message)}
const data=[]
const save=()=>fs.writeFileSync(path.join(out,"edges.json"),JSON.stringify(data,null,2)+"\n")
const status=origin+"/studio/status?ch=main",signal=origin+"/studio/signal?ch=main"
async function run(name){
 const browser=await pw[name].launch()
 const log={name,errors:[],signals:0,reads:0,external:[]}
 data.push(log)
 const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:390,height:840},serviceWorkers:"block"})
 let resume,hold=false
 const block=()=>{hold=new Promise(ok=>{resume=()=>{hold=false;ok()}})}
 await ctx.route("**/*",async route=>{
   const r=route.request(),url=new URL(r.url())
   if(url.origin!==origin||!["GET","HEAD"].includes(r.method())){log.external.push(url.pathname);return route.abort()}
   if(url.href===signal)log.signals++
   if(url.href===status){
     log.reads++
     if(hold)await hold
   }
   await route.continue().catch(()=>{})
 })
 const page=await ctx.newPage()
 page.setDefaultTimeout(11000)
 page.on("pageerror",err=>log.errors.push(String(err)))
 const button=page.locator("#sample")
 async function look(){
    return page.evaluate(()=>{
       const b=document.getElementById("sample"),d=document.getElementById("sample-result")
       return {focus:document.activeElement.id,disabled:b.disabled,aria:b.getAttribute("aria-disabled"),
          visible:!!d.getClientRects().length,valid:d.hasAttribute("data-signal"),role:d.dataset.reason||null,text:d.textContent,
          item:document.getElementById("now").textContent}
    })
 }
 const shot=async key=>page.locator("#hls-choice").screenshot({path:path.join(out,name+"-"+key+".png")})
 const settle=async()=>page.evaluate(()=>new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(()=>ok(true)))))
 async function check(){
    const done=page.waitForResponse(signal)
    await button.press("Enter")
    const response=await done
    const d=await response.json()
    await page.waitForFunction(()=>document.getElementById("sample").getAttribute("aria-disabled")!=="true")
    return {answer:d,screen:await look()}
 }
 try{
   await post("next")
   await page.goto(origin+"/studio?ch=main")
   await button.waitFor({state:"visible"})
   await button.focus()
   log.start=await check()
   assert(log.start.screen.valid)
   block()
   await post("revoke")
   log.changed=await check()
   assert.equal(log.changed.answer.segment,log.start.answer.segment)
   assert.notEqual(log.changed.answer.input_revision,log.start.answer.input_revision)
   assert(!log.changed.screen.valid)
   await shot("changed")
   let fresh=page.waitForResponse(status)
   resume()
   await fresh
   await settle()
   log.refreshed=await look()
   await post("restore")
   await page.waitForResponse(status)
   await settle()
   await button.focus()
   log.restored=await check()
   assert(log.restored.screen.valid)
   await post("cut")
   const late=await (await page.waitForResponse(status)).json()
   const item=late.programme
   assert(item.until-item.now>0&&item.until-item.now<1)
   block()
   await post("another")
   await page.waitForFunction(()=>!document.getElementById("now").textContent)
   log.boundary=await look()
   await shot("cut")
   const count=log.signals
   await page.keyboard.press("Enter")
   await settle()
   log.sentWhileExpired=log.signals-count
   assert(!log.boundary.valid&&!log.boundary.visible&&log.sentWhileExpired===0)
   fresh=page.waitForResponse(status)
   resume()
   const changed=await (await fresh).json()
   assert.notEqual(changed.programme.segment,item.segment)
   await page.waitForFunction(()=>document.getElementById("now").textContent)
   log.back=await look()
   if(log.back.focus!=="sample")await button.focus()
   log.checkedAgain=await check()
   assert(log.checkedAgain.screen.valid&&log.checkedAgain.answer.segment===changed.programme.segment)
   assert(!log.external.length&&!log.errors.length)
   log.ok=true
 }catch(e){
   console.error(name,e)
   log.failure=String(e)
   log.when=await look().catch(()=>null)
 }finally{
   resume?.()
   save()
   await ctx.close()
   await browser.close()
 }
}
async function all(){
 for(const name of ["chromium","firefox","webkit"])await run(name)
 await post("done")
 assert(data.length===3&&data.every(q=>q.ok))
 if(process.env.CHECK_UI==="1")assert(data.every(q=>q.boundary.focus==="sample"&&q.back.focus==="sample"&&
    q.boundary.aria==="true"&&!q.boundary.disabled&&q.changed.screen.role==="approval"))
}
all().catch(e=>{console.error(e);process.exitCode=1}).finally(()=>lines.close())
