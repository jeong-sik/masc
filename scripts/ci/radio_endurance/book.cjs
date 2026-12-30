"use strict"
const engines=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const {pathToFileURL,fileURLToPath}=require("node:url")
const fs=require("node:fs")
const path=require("node:path")
const assert=require("node:assert/strict")
const [root,out]=process.argv.slice(2)
const url=pathToFileURL(path.join(root,"index.html")).href
const results=[]
const save=()=>fs.writeFileSync(path.join(out,"browser.json"),JSON.stringify(results,null,2)+"\n")
const getJson=k=>JSON.parse(fs.readFileSync(path.join(root,k)))
const rows=getJson("data/minutes.json"), clips=getJson("data/clip-info.json")
const cues=getJson("first/programme/cues.json").chapters
async function exercise(browser,name,width,height) {
  const context=await browser.newContext({viewport:{width,height},locale:"ko-KR",reducedMotion:"reduce"})
  const log={name,version:browser.version(),width,height,errors:[],requests:[],sizes:[],minutes:[],clips:[],cases:[],chapters:[]}
  results.push(log)
  const pg=await context.newPage()
  pg.setDefaultTimeout(9000)
  pg.on("pageerror",e=>log.errors.push(String(e)))
  await context.route(/^https?:\/\//, r=>{log.requests.push(r.request().url());return r.abort()})
  const shot=async (key,selector)=>{
    if(name!=="chromium")return
    const dest={path:path.join(out,name+"-"+width+"-"+key+".png")}
    if (selector)await pg.locator(selector).screenshot(dest)
    else await pg.screenshot(dest)
  }
  async function bounds(){
    const val=await pg.evaluate(()=>({
      view:innerWidth,doc:document.documentElement.scrollWidth,
      out:[...document.querySelectorAll('button,a,summary,audio,video,select,input,table,img')].filter(e=>{
        const r=e.getBoundingClientRect()
        return r.width && (r.left<-.5 || r.right>innerWidth+.5)
      }).map(e=>[e.tagName,e.id,e.href,e.getBoundingClientRect().x])
    }))
    log.sizes.push(val)
    assert.equal(val.doc,val.view)
    assert.deepEqual(val.out,[])
  }
  const valid=async()=> {
    const links=await pg.evaluate(()=>[...document.querySelectorAll('a[href], img[src], video[src], audio[src]')].map(e=>e.href||e.src))
    for(const v of links.filter(v=>v.startsWith("file:"))){
      const file=fileURLToPath(v)
      assert(file.startsWith(root+"/")&&fs.statSync(file).size,file)
    }
    return links.length
  }
  try {
    await pg.addInitScript(()=>{window.playbackFaults=[];document.addEventListener("error",e=>{
      if(e.target instanceof HTMLMediaElement)window.playbackFaults.push([e.target.id,e.target.error?.message])},true)})
    await pg.goto(url)
    await pg.waitForFunction(()=>document.getElementById("feature").videoWidth && document.getElementById("listen").duration>46 && document.getElementById("test").videoWidth)
    await pg.evaluate(()=>document.fonts.ready.then(()=>null))
    const ids=await pg.locator("[id]").evaluateAll(v=>v.map(i=>i.id))
    assert.equal(new Set(ids).size,ids.length,"ambiguous page targets")
    const hasStory=fs.existsSync(path.join(root,"feature","streams.json"))
    assert.equal(await pg.locator("#interview").isVisible(),hasStory)
    if(hasStory){
      await pg.locator("#second-poster").evaluate(pic=>pic.decode())
      await shot("episode","#interview")
    }
    const hasEdition=fs.existsSync(path.join(root,"data/edition.json"))
    assert.equal(await pg.locator("#pause").isVisible(),hasEdition)
    if(hasEdition){
      const q=getJson("data/edition.json")
      await pg.locator("#pause-poster").evaluate(pic=>pic.decode())
      log.heard=[]
      log.stalls=[]
      for(const name of ["hls","device","short","listener"]){
        await pg.click('[data-heard="'+name+'"]')
        const target=await pg.evaluate(()=>{
          return {name:document.querySelector("[data-heard][aria-pressed=true]").dataset.heard,
             path:document.getElementById("recognition-file").getAttribute("href"),label:document.querySelector("#transcript").textContent}
        })
        assert.equal(target.name,name)
        assert.equal(target.path,"data/speech-"+name+".json")
        const file=getJson(target.path)
        for(const k of Object.keys(q.asr[name])){
          assert.equal(file.models[k].edits,q.asr[name][k])
          assert(target.label.includes(" "+file.models[k].edits+"회"))
        }
        log.heard.push(target)
        await bounds()
      }
      await shot("silence","#pause")
      const paired=q.checks.stalls
      const sets=["late","fixed"].map(k=>paired[k].find(x=>x.rate===30).frames_at)
      for(let pos=0;pos<sets[0].length;pos++){
        await pg.locator("#seek-both button").nth(pos).click()
        const x=await pg.evaluate(async ()=>{
          const out=[]
          for(const key of ["late","fixed"]){
            const pic=document.getElementById(key+"-image")
            await pic.decode()
            out.push([pic.getAttribute("src"),pic.naturalWidth,pic.naturalHeight])
          }
          return {images:out,at:document.querySelector("#seek-both button[aria-pressed=true]").textContent,
            report:document.querySelector("#frame-at").textContent}
        })
        assert.equal(+x.at,sets[0][pos].frame)
        x.images.forEach(([src,w,h],i)=>assert(src===sets[i][pos].path && w===1920 && h===1080))
        log.stalls.push(x)
        if(pos===1) await shot("stalls","#cuts-demo")
        await bounds()
      }
      log.lab=await pg.locator("#audience-measures .measure").allTextContents()
      assert.equal(log.lab.length,9)
      if(q.checks.listening){
        await pg.locator("#channel-nav").click()
        await pg.locator("#channels").waitFor()
        assert.equal(await pg.locator("#startup-results .measure").count(),6)
        log.firstHear=await pg.locator("#startup-results .measure").allTextContents()
        assert(log.firstHear[0].includes("Chromium"))
        assert.equal(await pg.locator("#hearing").getAttribute("href"),"listening/index.html")
        await bounds()
        await shot("channels","#channels")
      }
      const thresholds=getJson("data/faults-frames.json")
      for(const [type,label] of [["black","검은 화면"],["freeze","정지 화면"]]){
        const bounds=new Set(thresholds.filter(o=>o.kind===type).map(o=>o.actual.maximum))
        assert.equal(bounds.size,1)
        assert(log.lab[2].includes(label+" "+Array.from(bounds)[0]+"초"))
      }
      for(const k of ["late","fixed"]){
        const file=await pg.locator("#"+k+"-movie").getAttribute("href")
        assert.equal(file,paired[k].find(x=>x.rate===30).file)
      }
      await pg.evaluate(()=>scrollTo({left:0,top:0,behavior:"instant"}))
    }
    log.links=await valid()
    await bounds()
    await shot("top")
    assert.equal(await pg.locator("video,audio").evaluateAll(v=>v.every(e=>e.paused)),true)
    const act=async (i,id)=>{
      await pg.locator("#chapters button").nth(i).click()
      const t=cues[i].from_s
      await pg.waitForFunction(([t,id])=>{
        const m=document.getElementById(id)
        return !m.paused && !m.seeking && m.currentTime>t+.1 && m.readyState>=2
      },[t,id])
      const got=await pg.evaluate(([id,i])=>{
        const m=document.getElementById(id)
        return {position:m.currentTime,id,active:[...document.querySelectorAll('audio, video')].filter(e=>!e.paused).map(e=>e.id),
          pressed:[...document.querySelectorAll('#chapters button')].findIndex(e=>e.getAttribute("aria-pressed")==="true"),
          caption:document.getElementById("words").textContent,visible:m.getBoundingClientRect().width>0}
      },[id,i])
      log.chapters.push(got)
      assert(got.position<t+2 && got.pressed===i && got.visible && got.caption.includes(cues[i].text))
      assert.deepEqual(got.active,[id])
    }
    await act(0,"feature")
    await act(1,"feature")
    await pg.click("#without-video")
    await pg.waitForFunction(()=>!document.getElementById("listen").paused && document.getElementById("listen").currentTime>10.9 && document.getElementById("feature").paused)
    log.audioPosition=await pg.locator("#listen").evaluate(r=>r.currentTime)
    assert(log.audioPosition<14)
    await bounds()
    await act(2,"listen")
    await act(3,"listen")
    await pg.click("#with-video")
    await pg.waitForFunction(()=>!document.getElementById("feature").paused && document.getElementById("feature").currentTime>29.3 && document.getElementById("listen").paused)
    log.videoPosition=await pg.locator("#feature").evaluate(r=>r.currentTime)
    assert(log.videoPosition<32)
    await act(4,"feature")
    await pg.locator("#feature").evaluate(v=>v.pause())
    await pg.click("#without-video")
    assert.equal(await pg.locator("video,audio").evaluateAll(v=>v.every(e=>e.paused)),true)
    await pg.click("#with-video")
    await pg.click('a[href="#timeline"]')
    await shot("air","#timeline")
    const seek=pg.locator("#seek")
    assert.equal(await pg.locator("#plot rect").count(),rows.length)
    await pg.click("#next")
    assert.equal(await seek.inputValue(),"2")
    await pg.click("#previous")
    assert.equal(await seek.inputValue(),"1")
    await seek.press("End")
    assert.equal(+await seek.inputValue(),rows.length)
    assert(await pg.isDisabled("#next"))
    await seek.press("Home")
    assert(await pg.isDisabled("#previous"))
    await pg.locator("#plot").click()
    assert(Math.abs(+await seek.inputValue()-Math.ceil(rows.length/2))<=1)
    for(const key of ["ack","observed_hz","adjacent","repeated"]){
      await pg.click('[data-field="'+key+'"]')
      const heights=await pg.locator("#plot rect").evaluateAll(v=>v.map(r=>+r.getAttribute("height")))
      const peak=Math.max(.001,...rows.map(r=>r[key]))
      heights.forEach((v,i)=>assert(Math.abs(v-Math.max(2,126*rows[i][key]/peak))<.001))
    }
    log.minutes=await pg.evaluate(async ()=>{
      const {segments}=JSON.parse(document.getElementById("receipt").textContent)
      const bar=document.getElementById("seek"), pic=document.getElementById("screen"), result=[]
      for(const r of segments) {
        bar.value=r.i+1
        bar.dispatchEvent(new Event("input",{bubbles:true}))
        const until=performance.now()+5000
        do {
          await new Promise(resolve=>requestAnimationFrame(resolve))
          if(performance.now()>until)throw Error(JSON.stringify({expected:r.screen,source:pic.currentSrc,complete:pic.complete}))
        } while (!pic.complete || pic.currentSrc!==pic.src || !pic.naturalWidth)
        await pic.decode()
        result.push([bar.valueAsNumber,pic.getAttribute("src"),pic.naturalWidth,pic.naturalHeight,
          document.getElementById("next").disabled,document.getElementById("previous").disabled,
          document.getElementById("scene").textContent.includes(r.caption)])
      }
      return result
    })
    assert.equal(log.minutes.length,rows.length)
    log.minutes.forEach(([n,file,w,h,end,start,c],i)=>assert(n===i+1 && file===rows[i].screen && w>0 && h>0 && end===(i===rows.length-1) && start===(i===0) && c))
    await bounds()
    if(rows.some(r=>r.location)){
      const lookup=getJson("data/title-frames.json")
      log.located=await pg.evaluate(async ()=>{
        const {segments}=JSON.parse(document.getElementById("receipt").textContent)
        const bar=document.getElementById("seek")
        const result=[]
        for(const [i,r] of segments.entries()){
          bar.value=i+1;bar.dispatchEvent(new Event("input",{bubbles:true}))
          const pair=document.getElementById("received-title")
          const sample=document.getElementById("title-example")
          if(!r.location?.clear){
            if(!sample.hidden||pair.hasAttribute("src"))throw Error("Old picture at unclassified cut")
            continue
          }
          const until=performance.now()+5000
          do{
            await new Promise(resolve=>requestAnimationFrame(resolve))
            if(performance.now()>until)throw Error("No title "+r.i)
          }while(!pair.complete||pair.currentSrc!==pair.src||!pair.naturalWidth)
          await pair.decode()
          result.push([i+1,pair.getAttribute("src"),pair.naturalWidth,pair.naturalHeight,!sample.hidden,
            document.getElementById("cut-timing").textContent.includes(r.location.number.toLocaleString("ko-KR"))])
        }
        return result
      })
      assert.equal(log.located.length,lookup.summary.clear)
      for(const [i,file,w,h,shown,matched] of log.located){
        assert(file===rows[i-1].location.show&&w===1056&&h===288&&shown&&matched)
      }
      await pg.click("#first-cut")
      assert.equal(await seek.inputValue(),"2")
      if(fs.existsSync(path.join(root,"data","tone-fit.json"))){
        const measured=getJson("data/tone-fit.json"),original=measured.positions[0]
        assert.equal(measured.summary.cuts,log.located.length)
        log.markers=[]
        for(const tag of ["ms2","ms4","fit"]){
          const visible=pg.locator('[data-edge="'+tag+'"]')
          await visible.click()
          const location=await pg.locator("#first-sound").evaluate(node=>node.getPointAtLength(0).x)
          const expected=240+12*original.title_to_audio_ms[tag]
          assert(Math.abs(location-expected)<.001)
          assert.equal(await visible.getAttribute("aria-pressed"),"true")
          const raster=await pg.locator("#tone-curve").evaluate(node=>node.getAttribute("d"))
          const heights=[...raster.matchAll(/M[0-9.]+ ([0-9.]+)V([0-9.]+)/g)]
          const gain=61/Math.max(1,...original.envelope.flat().map(x=>Math.abs(x)))
          assert.equal(heights.length,original.envelope.length)
          heights.forEach(([_,a,b],i)=>{
            const [min,max]=original.envelope[i]
            assert(Math.abs(a-(73-min*gain))<.006&&Math.abs(b-(73-max*gain))<.006)
          })
          log.markers.push({tag,location,expected,observations:heights.length})
        }
        const slowest=measured.positions.filter(r=>r.clear&&r.channel===0).reduce((a,b)=>a.title_to_audio_ms.fit>=b.title_to_audio_ms.fit?a:b)
        await pg.click("#late-cut")
        log.slowest={frame:slowest.frame,position:+(await seek.inputValue()),points:[]}
        assert.equal(log.slowest.position,1+slowest.second/60)
        for(const tag of ["ms4","ms2","fit"]){
          await pg.click('[data-edge="'+tag+'"]')
          const x=await pg.locator("#first-sound").evaluate(n=>n.getPointAtLength(0).x)
          assert(x>0&&x<1200&&Math.abs(x-(240+12*slowest.title_to_audio_ms[tag]))<.001)
          log.slowest.points.push({tag,x})
        }
        await pg.waitForFunction(()=>document.querySelector("#received-title").complete)
        await pg.locator("#received-title").evaluate(el=>el.decode())
        await shot("largest-gap","#title-proof")
        const snippet=pg.locator("#sound-cut")
        assert.equal(await snippet.getAttribute("src"),rows[slowest.second/60].location.audio)
        await snippet.evaluate(m=>m.play())
        await pg.waitForFunction(()=>document.getElementById("sound-cut").currentTime>.22)
        log.slowest.excerpt=await snippet.evaluate(m=>({time:m.currentTime,duration:m.duration,
          active:[...document.querySelectorAll("audio,video")].filter(x=>!x.paused).map(x=>x.id)}))
        assert.equal(log.slowest.excerpt.duration,2)
        assert.deepEqual(log.slowest.excerpt.active,["sound-cut"])
        await pg.click("#first-cut")
        if(slowest.second===60)await snippet.evaluate(m=>m.pause())
        assert.equal(await snippet.evaluate(m=>m.paused),true)
      }
      await shot("titles","#title-proof")
      await bounds()
    }
    const native=fs.existsSync(path.join(root,"data","native-pair.json"))
    assert.equal(await pg.locator("#native").isVisible(),native)
    log.original=[]
    if(native){
      for(const mode of ["rtmp","srt"]){
        await pg.click('[data-original="'+mode+'"]')
        const block=await pg.locator("#native").evaluate(el=>({
          chosen:el.querySelector('[aria-pressed=true]').dataset.original,
          counts:el.querySelector("#native-count").textContent.match(/[0-9][0-9,]*/g).map(x=>Number(x.replaceAll(",",""))),
          timing:el.querySelector("#native-time").textContent.match(/[0-9][0-9,]*/g).map(x=>Number(x.replaceAll(",",""))),
          links:[...el.querySelectorAll("a")].map(a=>a.getAttribute("href"))
        }))
        assert.equal(block.chosen,mode)
        assert.deepEqual(block.links,["data/"+mode+"-check.json","data/"+mode+"-sent.json","data/native-pair.json"])
        const result=getJson(block.links[0]), row=result.receivers[0]
        assert(row.verified&&result.verified&&result.reference.sha256===getJson(block.links[1]).sent.sha256)
        assert.deepEqual(block.counts,[row.width,row.height,row.video.matched_in_order,row.audio.matched_in_order])
        assert.deepEqual(block.timing,[row.video.max_time_error_us,row.audio.max_time_error_us])
        log.original.push(block)
        await bounds()
      }
    }
    const video=pg.locator("#test")
    for(const lane of ["SRT","RTMP","HLS"]){
      await pg.click('[data-lane="'+lane+'"]')
      const opts=clips.map((m,i)=>[m,i]).filter(([m,i])=>m.group===lane)
      assert.equal(await pg.locator("#sample option").count(),opts.length)
      for(const [m,i] of opts){
        if(i!==opts[0][1])await pg.selectOption("#sample",String(i))
        await pg.waitForFunction(file=>{
          const v=document.getElementById("test")
          return v.readyState>=1 && v.videoWidth>0 && v.currentSrc.endsWith("/"+file)
        },m.file)
        assert(await video.evaluate(v=>v.muted&&v.paused))
        await video.evaluate(v=>v.play())
        await pg.waitForFunction(()=>document.getElementById("test").currentTime>.15)
        const c=await video.evaluate(v=>{
          v.pause()
          return {src:v.getAttribute("src"),duration:v.duration,width:v.videoWidth,time:v.currentTime,muted:v.muted,
            link:document.getElementById("get-clip").getAttribute("href"),compare:document.getElementById("compare").getAttribute("href"),
            only:[...document.querySelectorAll("video,audio")].every(e=>e.paused)}
        })
        log.clips.push(c)
        assert(c.only && c.src===m.file && c.link===m.file && c.compare===(m.index||null) && c.width===1920 && c.muted && c.duration>0)
        if(m.index)assert(fs.statSync(path.join(root,m.index)).size)
        await video.evaluate(v=>{v.muted=false})
      }
    }
    await shot("relay","#outputs")
    log.quality={points:[],profiles:[]}
    const pair=await pg.locator("#reveal img").evaluateAll(images=>Promise.all(images.map(async v=>{
      await v.decode()
      return [v.getAttribute("src"),v.naturalWidth,v.naturalHeight]
    })))
    assert.deepEqual(pair,[["frames/direct.png",1920,1080],["frames/damaged.png",1920,1080]])
    const share=pg.locator("#share")
    for (const motion of ["Home","End","Home","ArrowRight"]){
      await share.press(motion)
      const point=await pg.locator("#reveal").evaluate(block=>({
        at:document.getElementById("share").valueAsNumber,
        visible:100*parseFloat(getComputedStyle(block,"::after").left)/block.getBoundingClientRect().width
      }))
      assert(Math.abs(point.at-point.visible)<.4)
      log.quality.points.push(point)
    }
    assert.deepEqual(log.quality.points.map(p=>p.at),[0,100,0,1])
    await share.evaluate(slider=>{slider.value="50";slider.dispatchEvent(new Event("input",{bubbles:true}))})
    for(const ms of [1000,600,200]){
      await pg.click('[data-delay="'+ms+'"]')
      for(const [method,file] of [["samples","srt-receptions"],["updated","ordered-receptions"]]){
        const reports=getJson("data/"+file+".json")
        const observed=await pg.locator('.path-stat[data-method="'+method+'"]').evaluateAll(nodes=>nodes.map(el=>({
          name:el.parentNode.dataset.condition,pass:[...el.querySelectorAll("i")].map(b=>!b.dataset.lost),
          dropped:parseInt(el.querySelector("small").textContent.replaceAll(",",""))
        })))
        assert.equal(observed.length,6)
        for (const g of observed){
          const orig=reports.runs.filter(r=>r.condition===g.name&&r.receiver_latency_ms===ms).sort((a,b)=>a.batch-b.batch)
          assert.deepEqual(g.pass,orig.map(r=>r.complete))
          assert.equal(g.dropped,orig.reduce((a,b)=>a+b.sent.dropped,0))
        }
        log.quality.profiles.push([ms,method,observed.flatMap(t=>t.pass).filter(Boolean).length])
      }
      await bounds()
    }
    await shot("loss","#impairment")
    for(const k of ["late","conflict","timeout","recovered","changed-grant"]){
      await pg.click('[data-case="'+k+'"]')
      await pg.waitForFunction(()=>[...document.querySelectorAll("#checks img")].every(img=>img.complete&&img.naturalWidth&&img.currentSrc===img.src))
      const files=await pg.locator("#checks img").evaluateAll(nodes=>Promise.all(nodes.map(async v=>{
        await v.decode()
        return [v.getAttribute("src"),v.naturalWidth,v.naturalHeight]
      })))
      assert.equal(files.length,2)
      files.forEach(([s,w,h],i)=>assert(s==="frames/"+(i?"updated":"input")+"-"+k+".png" && w && h))
      log.cases.push(files)
    }
    await shot("changed","#checks")
    await pg.click("summary")
    await bounds()
    log.openedLinks=await valid()
    log.mediaErrors=await pg.evaluate(()=>[...document.querySelectorAll("video,audio")].filter(v=>v.error).map(v=>[v.id,v.error.message]))
    assert.deepEqual(log.mediaErrors,[])
    log.playbackFaults=await pg.evaluate(()=>window.playbackFaults)
    assert.deepEqual(log.playbackFaults,[])
    await pg.click("#compare")
    await pg.waitForFunction(()=>document.querySelector("video")?.videoWidth>0 && document.querySelector("audio")?.duration>0)
    log.nested=await pg.evaluate(()=>[location.href,document.querySelector("video").videoWidth,document.querySelector("audio").duration])
    assert(log.nested[0].endsWith("/"+clips.at(-1).index)&&log.nested[1]===1920)
    if(hasStory){
      const info=getJson("feature/cues.json"), last=info.chapters.at(-1)
      await pg.goto(url)
      await pg.click("#second-open")
      await pg.waitForFunction(()=>document.querySelector("#rtmp")?.readyState>0)
      await pg.click("#show-rtmp")
      await pg.locator(".step").last().click()
      await pg.waitForFunction(pos=>{
        const m=document.getElementById("rtmp")
        return !m.paused&&!m.seeking&&m.currentTime>=pos+.12&&m.readyState>=2
      },last.from_s)
      log.story=await pg.evaluate(()=>{
        const m=document.getElementById("rtmp")
        const r={url:location.href,width:m.videoWidth,at:m.currentTime,text:document.getElementById("words").textContent,
          playing:[...document.querySelectorAll("video,audio")].filter(o=>!o.paused).length,errors:window.playbackFaults}
        m.pause()
        return r
      })
      assert(log.story.url.endsWith("/feature/index.html")&&log.story.width===1920&&log.story.at<last.to_s)
      assert.equal(log.story.text,last.text)
      assert.equal(log.story.playing,1)
      assert.deepEqual(log.story.errors,[])
      await bounds()
    }
    if(hasEdition){
      const info=getJson("episode/cues.json"), captions=getJson("captions/captions.json")
      const launch=async (entry,control,button,i,target,from,to,words,expected)=>{
        if(entry){
          await pg.goto(url)
          await pg.click(entry)
          await pg.waitForFunction(id=>document.getElementById(id)?.readyState>0,target)
        }
        if(control)await pg.click(control)
        await pg.locator(button).nth(i).click()
        await pg.waitForFunction(([id,start,text,cue])=>{
          const m=document.getElementById(id)
          return !m.paused&&!m.seeking&&m.currentTime>=start+.12&&m.readyState>=2&&document.getElementById(text).textContent===cue
        },[target,from,words,expected])
        const r=await pg.evaluate(id=>{
          const m=document.getElementById(id)
          const r={url:location.href,at:m.currentTime,source:m.currentSrc,width:m.videoWidth,
            playing:[...document.querySelectorAll("video,audio")].filter(p=>!p.paused).map(p=>p.id),
            errors:window.playbackFaults}
          m.pause()
          return r
        },target)
        assert.deepEqual(r.playing,[target])
        assert(r.at<to && r.at>=from)
        assert.deepEqual(r.errors,[])
        await bounds()
        return r
      }
      const cut=captions.cues[5],end=captions.cues.at(-1),reply=info.chapters[5]
      log.captioned=await launch("#captions-open",null,"li button",5,"tv",cut.begin/1000,cut.end/1000,"reading",cut.text)
      assert(log.captioned.url.endsWith("/captions/index.html") && log.captioned.source.endsWith("/captions/tv.mp4") && log.captioned.width===1920)
      log.voice=await launch(null,"#sound","li button",-1,"radio",end.begin/1000,end.end/1000,"reading",end.text)
      assert(log.voice.source.endsWith("/captions/radio.m4a"))
      log.air=await launch("#episode-open","#show-srt",".step",5,"srt",reply.from_s,reply.to_s,"words",reply.text)
      assert(log.air.url.endsWith("/episode/index.html") && log.air.source.endsWith("/episode/recording/srt.mp4") && log.air.width===1920)
      if(log.firstHear){
        await pg.goto(url)
        await pg.click("#hearing")
        await pg.waitForFunction(()=>document.querySelectorAll("audio").length===4&&[...document.querySelectorAll("audio")].every(e=>Math.abs(e.duration-24)<1e-4))
        assert(pg.url().endsWith("/listening/index.html"))
        await bounds()
        await pg.click('[data-jump="mono"]')
        await pg.waitForFunction(()=>{const p=document.querySelector("audio:not([hidden])");return !p.seeking&&p.paused&&Math.abs(p.currentTime-12)<.02})
        await pg.click('[data-audio="left"]')
        await pg.waitForFunction(()=>{const p=document.querySelector("audio:not([hidden])");return p.currentSrc.endsWith("/left.wav")&&!p.seeking&&p.paused&&Math.abs(p.currentTime-12)<.02})
        await pg.evaluate(async()=>{const p=document.querySelector("audio:not([hidden])");p.volume=.02;await p.play()})
        await pg.waitForFunction(()=>document.querySelector("audio:not([hidden])").currentTime>12.1)
        const before=await pg.evaluate(()=>document.querySelector("audio:not([hidden])").currentTime)
        await pg.click('[data-audio="mono"]')
        await pg.waitForFunction(at=>{
          const p=document.querySelector("audio:not([hidden])")
          return p.currentSrc.endsWith("/mono.wav")&&!p.paused&&!p.seeking&&p.currentTime>at+.12
        },before)
        log.hearing=await pg.evaluate(before=>{
          const active=[...document.querySelectorAll("audio")].filter(x=>!x.paused).map(x=>x.currentSrc)
          const current=document.querySelector("audio:not([hidden])")
          const result={before,active,pos:current.currentTime,errors:window.playbackFaults}
          current.pause()
          return result
        },before)
        assert.equal(log.hearing.active.length,1)
        assert(log.hearing.active[0].endsWith("/mono.wav")&&log.hearing.pos<16&&log.hearing.before>=12)
        assert.deepEqual(log.hearing.errors,[])
        await bounds()
        await shot("mono")
      }
    }
    assert.deepEqual(log.errors,[])
    assert.deepEqual(log.requests,[])
    log.ok=true
  } catch(e) {
    log.diagnostic=await pg.evaluate(()=>[location.href,[...document.querySelectorAll("video,audio")].map(v=>[v.id,v.currentSrc,v.currentTime,v.duration,v.readyState,v.paused,v.error?.message])]).catch(()=>null)
    log.failure=String(e)
    await pg.screenshot({path:path.join(out,"failure-"+name+"-"+width+".png")}).catch(()=>null)
    console.error(e,log.diagnostic,log.errors)
  } finally {
    save()
    await context.close()
    console.log(name,width,log.ok,log.minutes.length,log.clips.length,log.cases.length)
  }
}
async function main(){
  for (const name of ["chromium","firefox","webkit"]){
    const browser=await engines[name].launch()
    try {
      for(const [w,h] of [[1360,1000],[390,844],[320,640]]){
        await exercise(browser,name,w,h)
        if(!results.at(-1).ok)break
      }
    } finally {await browser.close()}
  }
  assert(results.length===9 && results.every(l=>l.ok))
}
main().catch(e=>{console.error(e);process.exitCode=1})
