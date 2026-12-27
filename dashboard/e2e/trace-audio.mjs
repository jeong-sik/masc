import { webkit } from 'playwright'
import { pathToFileURL } from 'node:url'
const browser=await webkit.launch()
const file=pathToFileURL('artifacts/dashboard/looks/radio-preview.html').href

function observe(){
  const start=performance.now()
  const logs=window.logs=[],contexts=window.contexts=[]
  window.record=(...parts)=>logs.push([Math.round(performance.now()-start),...parts])
  const A=window.AudioContext
  if(navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices,'getUserMedia',{value:()=>{throw Error('no microphone')}})
  window.AudioContext=class extends A {
    constructor(...args){
      super(...args)
      this.index=contexts.length
      contexts.push(this)
      record('created',this.index,this.state)
      this.addEventListener('statechange',()=>record('state',this.index,this.state))
    }
    resume(){
      record('resume',this.index,this.state)
      const p=super.resume()
      p.then(()=>record('resume resolved',this.index,this.state),e=>record('resume failed',this.index,this.state,e.name))
      return p
    }
    close(){
      record('close',this.index,this.state)
      const p=super.close()
      p.then(()=>record('close resolved',this.index,this.state),e=>record('close failed',this.index,this.state,e.name))
      return p
    }
  }
}

try {
  console.log('Engine',browser.version())
  for(const kind of ['same-task','real-buttons','resume-then-close','native-same-task','native-ordered','native-device','after-ice']){
    const ctx=await browser.newContext()
    try {
      const p=await ctx.newPage()
      p.on('pageerror',e=>console.log('pageerror',kind,e.name,e.message))
      await p.addInitScript(observe)
      await p.goto(file)
      await p.locator('#diagnose').click()
      if(kind==='after-ice'){
        await p.locator('#preview-audio').click()
        await p.waitForFunction(()=>document.querySelector('#preview-audio-result').dataset.state==='passed')
        await p.locator('#preview-run').click()
        await p.waitForFunction(()=>document.querySelector('#preview-result').dataset.state!=='busy')
      }
      if(kind.startsWith('native')){
        await p.evaluate(k=>{
          document.querySelector('#preview-run').onclick=async()=>{
            const ctx=new AudioContext()
            try{
              if(k==='native-ordered'){await ctx.resume(); await ctx.close()}
              else if(k==='native-device'){await ctx.close()}
              else{const r=ctx.resume(); await ctx.close(); await r}
            }catch(e){record('exception',e.name)}
          }
        },kind)
        await p.locator('#preview-run').click()
      }else if(kind==='same-task'||kind==='after-ice'){
        await p.evaluate(()=>{
          document.getElementById('preview-run').click()
          record('clicked',document.getElementById('preview-result').dataset.state)
          document.getElementById('preview-studio').click()
        })
      }else{
        await p.locator('#preview-run').click()
        if(kind==='resume-then-close')await p.waitForFunction(()=>contexts[0].state==='running')
        await p.locator('#preview-studio').click()
      }
      const result = await p.evaluate(async()=>{
        const state=()=>[document.getElementById('preview-result').dataset.state,contexts.map(c=>c.state)]
        for(const step of [0,50,100,500,1000]){
          await new Promise(done=>setTimeout(done,step))
          record('snapshot',...state())
        }
        return logs
      })
      console.log('StateProbe',kind,JSON.stringify(result))
    }catch(e){console.error('diagnostic',kind,e.message)}
    finally{await ctx.close()}
  }
}finally{await browser.close()}
