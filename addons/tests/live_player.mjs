// Exercise live-clock admission with controlled timers and no contacts to YouTube.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { test } from 'node:test'

const source = readFileSync(new URL('../radio-live/site/player.js', import.meta.url), 'utf8')
function scenario(width=400) {
  const handlers={}, elements={}, scripts=[], starts=[], plays=[], seeks=[]
  let now=0, observe
  function element(id) {
    return elements[id] ??= {
      addEventListener(){}, replaceChildren(){}, remove(){}, clientWidth:width,
      parentElement:{ getBoundingClientRect:()=>({top:0}) },
      classList:{remove(){},toggle(){},contains:()=>false}
    }
  }
  const context={
    addEventListener:(name,fn)=>{handlers[name]=fn},
    getElementById:element, createElement:()=>element(Symbol()),
    head:{append:node=>scripts.push(node)}, navigator:{onLine:true},
    location:{origin:'https://radio.test'}, performance:{now:()=>now*1000}, innerHeight:400,
    setInterval(){}, setTimeout(){}, clearInterval(){}, clearTimeout(){},
    IntersectionObserver:class {
      constructor(callback) { observe=callback }
      disconnect(){}
      observe(){}
    }
  }
  context.window=context.document=context
  // Evaluate a fresh module for every listener, including the shared API loader.
  const Receiver=runInNewContext(source.replace('export class Receiver', 'class Receiver')+'\nReceiver',context)
  const air={id:'1',started:0,until:180,kind:'song',mode:'live',song:{video:'one'}}
  const receiver=new Receiver(async()=>({...air,now,valid_until:now+10}),()=>{})
  receiver.running=true
  return {
    air,element,scripts,starts,plays,seeks,context,handlers,receiver,
    visibility(hidden,t) { now=t; context.hidden=hidden; handlers.visibilitychange() },
    ready() { receiver.player.events.onReady({target:receiver.player}) },
    intersect(ratio) { observe([{target:receiver.player.getIframe(),intersectionRatio:ratio}]) },
    async tick(t) { now=t; await receiver.poll(receiver.generation) },
    async fail() { scripts.at(-1).onerror(); await Promise.resolve() },
    async loaded() {
      context.YT={PlayerState:{PLAYING:1,PAUSED:2,ENDED:0},Player:class {
        constructor(_,opts) {
          starts.push([opts.videoId,opts.playerVars.start])
          this.frame={}
          this.events=opts.events
          this.video=opts.videoId
          this.state=-1
        }
        getIframe() { return this.frame }
        getVideoData() { return {video_id:this.video} }
        getCurrentTime() { return now }
        getPlayerState() { return this.state }
        playVideo() { plays.push([now,!!context.hidden]); this.state=1 }
        loadVideoById({videoId,startSeconds}) {
          starts.push([videoId,startSeconds])
          this.video=videoId
          this.playVideo()
        }
        pauseVideo() { this.state=2 }
        seekTo(t) { seeks.push([t,!!context.hidden]) }
        userPause() { this.pauseVideo(); this.events.onStateChange({target:this,data:2}) }
      }}
      context.onYouTubeIframeAPIReady()
      await Promise.resolve()
    }
  }
}

test('a larger viewport opens only the current song at its live offset',async()=>{
  const s=scenario(170)
  await s.tick(20)
  await s.tick(22)
  assert.equal(s.scripts.length,0)
  s.element('dock').clientWidth=s.element('video').clientWidth=350
  s.handlers.resize()
  await s.tick(24)
  await s.loaded()
  assert.deepEqual(s.starts,[['one',24]])
})
test('failure retries once, then reconnects after an online event on a fresh clock',async()=>{
  const s=scenario()
  await s.tick(10)
  await s.fail()
  await s.tick(12)
  assert.equal(s.scripts.length,1)
  await s.tick(16)
  assert.equal(s.scripts.length,2)
  await s.fail()
  for (const t of [22,28,34]) await s.tick(t)
  assert.equal(s.scripts.length,2)
  s.handlers.online()
  await s.tick(37)
  await s.loaded()
  assert.deepEqual(s.starts,[['one',37]])
})
test('no expired, hidden or superseded cue can start after loading the API',async()=>{
  const s=scenario()
  await s.tick(8)
  s.air.id='2'
  s.air.song={video:'two'}
  await s.tick(9)
  s.context.hidden=true
  await s.loaded()
  assert.deepEqual(s.starts,[])
  s.context.hidden=false
  await s.tick(24)
  assert.deepEqual(s.starts,[['two',24]])
  const other=scenario()
  await other.tick(2)
  other.receiver.stop()
  await other.loaded()
  assert.deepEqual(other.starts,[])
})

async function retried() {
  const s=scenario()
  await s.tick(0)
  await s.fail()
  await s.tick(5)
  await s.loaded()
  return s
}

test('a retry ready in the hidden tab gets one foreground offer after the live clock returns',async()=>{
  const s=await retried()
  s.visibility(true,6)
  s.ready()
  s.intersect(1)
  await s.tick(8)
  assert.deepEqual(s.plays,[])
  s.visibility(false,9)
  await new Promise(setImmediate)
  const player=s.receiver.player
  player.getCurrentTime=()=>5
  player.events.onStateChange({target:player,data:1})
  assert.deepEqual(s.seeks,[[9,false]])
  await s.tick(10)
  s.intersect(1)
  assert.deepEqual(s.starts,[['one',5]])
  assert.deepEqual(s.plays,[[9,false]])
})

test('foreground intersection alone cannot start a retry while the clock check is pending',async()=>{
  const s=await retried()
  s.visibility(true,6)
  s.ready()
  const access=s.receiver.access
  let finish
  s.receiver.access=()=>new Promise(resolve=>{ finish=resolve })
  s.visibility(false,7)
  s.intersect(1)
  assert.deepEqual(s.plays,[])
  s.receiver.access=access
  await s.tick(8)
  finish({mode:'off'})
  await new Promise(setImmediate)
  assert.equal(s.receiver.running,true)
  assert.deepEqual(s.plays,[[8,false]])
})

test('hidden observations can precede visibilitychange and repeat without losing a playing cue',async()=>{
  const s=await retried()
  s.ready()
  s.intersect(1)
  s.context.hidden=true
  s.intersect(0)
  s.visibility(true,6)
  s.visibility(true,7)
  s.visibility(false,8)
  await new Promise(setImmediate)
  assert.equal(s.plays.length,1)
  s.intersect(1)
  await s.tick(9)
  assert.deepEqual(s.seeks,[[8,false]])
  assert.deepEqual(s.plays,[[5,false],[8,false]])
  assert.equal(s.starts.length,1)
})

test('manual pause survives a hidden observer and a renewed foreground clock',async()=>{
  const s=await retried()
  s.ready()
  s.intersect(1)
  s.receiver.player.userPause()
  s.visibility(true,6)
  s.intersect(0)
  s.intersect(1)
  s.visibility(false,8)
  await new Promise(setImmediate)
  await s.tick(9)
  assert.deepEqual(s.plays,[[5,false]])
  assert.deepEqual(s.seeks,[])
})

test('a manual pause survives clock expiry and a new iframe until the listener resumes',async()=>{
  const s=await retried()
  s.ready()
  s.intersect(1)
  s.receiver.player.userPause()
  s.visibility(true,6)
  s.visibility(false,16)
  await new Promise(setImmediate)
  s.ready()
  s.intersect(1)
  await s.tick(17)
  assert.deepEqual(s.starts,[['one',5],['one',16]])
  assert.deepEqual(s.plays,[[5,false]])
  assert.deepEqual(s.seeks,[])
  s.receiver.manual()
  assert.deepEqual(s.starts.at(-1),['one',17])
  assert.deepEqual(s.plays,[[5,false],[17,false]])
  await s.tick(28)
  s.ready()
  s.intersect(1)
  assert.deepEqual(s.plays,[[5,false],[17,false],[28,false]])
})

test('a paused cue does not silence a later broadcast of the same video',async()=>{
  const s=await retried()
  s.ready()
  s.intersect(1)
  s.receiver.player.userPause()
  s.visibility(true,6)
  s.air.id='2'
  s.air.started=14
  s.visibility(false,16)
  await new Promise(setImmediate)
  s.ready()
  s.intersect(1)
  await s.tick(17)
  assert.deepEqual(s.starts,[['one',5],['one',2]])
  assert.deepEqual(s.plays,[[5,false],[16,false]])
})

test('a delayed playing event is paused even before onReady and hidden controls do not start video',async()=>{
  const s=await retried()
  const p=s.receiver.player
  s.visibility(true,6)
  p.state=1
  p.events.onStateChange({target:p,data:1})
  assert.equal(p.state,2)
  s.ready()
  s.intersect(1)
  s.receiver.manual()
  assert.deepEqual(s.plays,[])
  assert.deepEqual(s.seeks,[])
})

test('a new song wins over stale readiness and a pending foreground offer',async()=>{
  const s=await retried()
  const old=s.receiver.player
  s.visibility(true,6)
  s.ready()
  s.intersect(1)
  s.air.id='2'
  s.air.song={video:'two'}
  s.visibility(false,8)
  await new Promise(setImmediate)
  old.events.onReady({target:old})
  assert.deepEqual(s.plays,[])
  s.ready()
  s.intersect(1)
  s.intersect(1)
  await s.tick(9)
  assert.deepEqual(s.starts,[['one',5],['two',8]])
  assert.deepEqual(s.plays,[[8,false]])
})
