// One browser. The production station never gets the probe, camera input, or extra grants.
const api=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const {examinePicture}=require(process.cwd()+"/addons/tests/radio_compositor.cjs")
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path")
const [origin,out]=process.argv.slice(2)
const observations=[]
async function trial(browser,name){
 const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:name==="timeout"?390:1360,height:950},serviceWorkers:"block"})
 const errors=[]
 let workers=0
 try{
   await ctx.route("**/*",route=>{
     const req=route.request(),url=new URL(req.url())
     if(req.method()!=="GET"||url.origin!==origin){errors.push([req.method(),url.origin]);return route.abort()}
     if(url.pathname==="/studio/jpeg.js"){
       workers++
       if(name==="offline")return route.fulfill({status:503,body:""})
       if(name==="timeout")return route.fulfill({contentType:"application/javascript",body:"self.onmessage=e=>e.data.frame.close()"})
       if(name==="format")return route.fulfill({contentType:"application/javascript",body:"self.onmessage=e=>{e.data.frame.close();self.postMessage(new Blob(['bad'],{type:'image/png'}))}"})
     }
     return route.continue()
   })
   await ctx.addInitScript(examinePicture)
   await ctx.addInitScript(name=>{
     const stats=window.run={started:0,ended:0,sent:0,normal:0,after:null,rejected:false,ever:false,fail:null}
     const launch=Worker,send=WebSocket.prototype.send,canvas=HTMLCanvasElement.prototype.toBlob
     let discarded
     if(name==="missing"){Object.defineProperty(window,"Worker",{value:undefined})}
     else window.Worker=class extends launch{
       constructor(url,opts){
         if(name==="denied")throw new DOMException("Unavailable","SecurityError")
         super(url,opts)
         if(opts?.name!=="studio-jpeg")return
         stats.started++;stats.created=performance.now()
         this.addEventListener("message",e=>{
           if(!window.action)return
           const what=window.action
           window.action=null
           discarded=e.data
           window.discarded=discarded
           stats.after=stats.sent
           if(what==="take")document.querySelector("#take").click()
           else if(what==="retune"){
             const menu=document.querySelector("#channel")
             menu.value="cinema";menu.dispatchEvent(new Event("change",{bubbles:true}))
           }else document.querySelector("#toggle").click()
           stats.handled=what
         })
       }
       terminate(){stats.ended++;stats.closed=performance.now();super.terminate()}
     }
     HTMLCanvasElement.prototype.toBlob=function(...args){
       if(this.id==="output"){stats.normal++;if(!stats.firstNormal)stats.firstNormal=performance.now()}
       return canvas.apply(this,args)
     }
     WebSocket.prototype.send=function(file){
       if(file instanceof Blob&&new URL(this.url).pathname==="/studio/publish"){
         if(stats.after!==null&&!window.nextImage)window.nextImage=file
         if(file===discarded)stats.rejected=true
         stats.sent++
         if(file.type!=="image/jpeg"||!file.size)stats.fail="invalid payload"
       }
       return send.call(this,file)
     }
   },name)
   const p=await ctx.newPage()
   p.setDefaultTimeout(12000)
   p.on("pageerror",e=>errors.push(e.message))
   await p.goto(origin+"/studio?ch=main")
   await p.check("#hls-enable")
   const separate=!["default","missing"].includes(name)
   if(separate)await p.check("#separate-jpeg")
   else{
     assert.equal(await p.isChecked("#separate-jpeg"),false)
     if(name==="missing")assert(await p.isHidden("#encoder-choice"))
   }
   if(name==="take"){
     for(const layer of ["background","logo","wave"])await p.click("[data-layer="+layer+"]")
     await p.waitForFunction(()=>window.examinePicture(document.getElementById("preview"))==="captions")
   }
   if(name==="cancel")await p.evaluate(()=>{window.action="cancel"})
   await p.click("#toggle")
   let live,mode,frames
   const expectsFallback=["format","denied","timeout","offline"].includes(name)
   if(name!=="cancel"){
     await p.waitForSelector("#hls-tv[href]")
     live=(await (await p.request.get(origin+"/studio/status?ch=main")).json()).transmission
     assert(live.output.state==="live"&&live.output.width===1920&&live.output.height===1080&&live.accepted>20)
     mode=await p.getAttribute("#encoder-state","data-mode")
     assert.equal(mode,expectsFallback?"fallback":separate?"separate":null)
     await p.locator("#delivery").screenshot({path:path.join(out,name+".png")})
     for(const key of ["tv","radio"]){
       const link=new URL(live.output.playlists[key],origin)
       const list=await p.request.get(link.href)
       assert.equal(list.status(),200)
       const m=await list.text()
       const init=m.match(/#EXT-X-MAP:URI="([^"]+)"/)[1],segment=m.split("\n").find(t=>t&&!t.startsWith("#"))
       const buf=[]
       for(const file of [init,segment]){
         assert(!file.includes("/")&&!file.includes(":"))
         const res=await p.request.get(new URL(file,link).href)
         assert.equal(res.status(),200)
         buf.push(await res.body())
       }
       await fs.writeFile(path.join(out,name+"-"+key+".mp4"),Buffer.concat(buf))
     }
     if(name==="take"){
       for(const layer of ["wave","captions"])await p.click("[data-layer="+layer+"]")
       await p.waitForFunction(()=>window.examinePicture(document.getElementById("preview"))==="wave")
       await p.waitForSelector("#take:visible")
       await p.evaluate(()=>{window.action="take"})
       await p.waitForFunction(()=>!!window.nextImage)
       frames=await p.evaluate(async()=>{
         const list=[]
         for(const jpeg of [window.discarded,window.nextImage]){
           const b=await createImageBitmap(jpeg)
           list.push(window.examinePicture(b))
           b.close()
         }
         return list
       })
       assert.deepEqual(frames,["captions","wave"])
     }
     if(name==="retune")await p.evaluate(()=>{window.action="retune"})
     else await p.click("#toggle")
   }
   await p.waitForFunction(()=>!document.body.hasAttribute("data-engaged")&&window.run.ended===window.run.started)
   await p.waitForFunction(async origin=>{
     const a=await (await fetch(origin+"/studio/status?ch=main")).json()
     return !a.occupied&&!a.transmission
   },origin,{polling:200})
   const finish=await p.evaluate(()=>({...window.run,channel:document.querySelector("#channel").value,
     hidden:document.querySelector("#encoder-state").hidden,checked:document.querySelector("#separate-jpeg").checked}))
   if(live)assert.equal((await p.request.get(origin+live.output.playlists.tv)).status(),404)
   const created=separate&&name!=="denied"?1:0
   assert.equal(finish.started,created)
   assert.equal(finish.ended,created)
   assert(!finish.checked&&finish.hidden&&!finish.fail&&!finish.rejected)
   if(name==="retune"||name==="cancel")assert.equal(finish.sent,finish.after)
   if(name==="retune")assert.equal(finish.channel,"cinema")
   if(name==="cancel")assert.equal(finish.sent,0)
   else assert.equal(finish.normal>0,!separate||expectsFallback)
   if(name==="timeout")assert(finish.firstNormal-finish.created>450)
   assert.deepEqual(errors,[])
   const receipt={name,mode,finish,workers,frames,accepted:live?.accepted,errors}
   observations.push(receipt)
   console.log("check",JSON.stringify(receipt))
   await fs.writeFile(path.join(out,"browser.json"),JSON.stringify(observations,null,2))
 }finally{await ctx.close()}
}
async function main(){
 const browser=await api.chromium.launch()
 try{
   console.log("browser",browser.version())
   for(const k of ["default","missing","denied","format","offline","timeout","cancel","take","retune"])
     await trial(browser,k)
 }finally{await browser.close()}
}
main().catch(e=>{console.error(e);process.exitCode=1})
