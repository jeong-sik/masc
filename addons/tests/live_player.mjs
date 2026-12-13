// Exercise live-clock admission with controlled timers and no contacts to YouTube.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { test } from 'node:test'

const source = readFileSync(new URL('../radio-live/site/player.js', import.meta.url), 'utf8')
function scenario(width=400) {
  const handlers={}, elements={}, scripts=[], starts=[], plays=[], seeks=[]
  const timers=new Set()
  let now=0, observe
  function element(id) {
    return elements[id] ??= {
      addEventListener(name,fn){this[name]=fn}, replaceChildren(){}, remove(){}, clientWidth:width,
      parentElement:{ getBoundingClientRect:()=>({top:0}) },
      classList:{remove(){},toggle(){},contains:()=>false}
    }
  }
  const context={
    addEventListener:(name,fn)=>{handlers[name]=fn},
    getElementById:element, createElement:()=>element(Symbol()),
    head:{append:node=>scripts.push(node)}, navigator:{onLine:true},
    URL,location:{origin:'https://radio.test'}, performance:{now:()=>now*1000}, innerHeight:400,
    setInterval(){}, clearInterval(){},
    setTimeout(fn,delay){
      const timer={fn,at:now+delay/1000}
      timers.add(timer)
      return timer
    },
    clearTimeout(timer){ if (timer) timer.cleared=true; timers.delete(timer) },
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
    advance(t) { now=t },
    fire(timer) { assert.ok(!timer.cleared); timers.delete(timer); now=timer.at; timer.fn() },
    async through(t) {
      while (timers.size) {
        const next=[...timers].sort((a,b)=>a.at-b.at)[0]
        if (next.at>t) break
        this.fire(next)
        await new Promise(setImmediate)
      }
      now=t
    },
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
        destroy() { this.destroyed=true }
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

async function failedPlayer(code=5,state=-1) {
  const s=scenario(), reports=[]
  s.receiver.report=(_,outcome)=>reports.push(outcome)
  s.air.song.url='https://www.youtube.com/watch?v=one'
  await s.tick(45)
  await s.loaded()
  s.ready()
  s.intersect(1)
  const player=s.receiver.player
  player.state=state
  player.events.onError({target:player,data:code})
  return {s,player,reports}
}

test('HTML5 failure replaces one visible frame on a new clock and keeps an exact-position link',async()=>{
  const {s,player,reports}=await failedPlayer()
  await s.tick(46)
  assert.equal(s.receiver.player,player)
  await s.tick(48)
  assert.deepEqual(s.starts,[['one',45],['one',48]])
  assert.deepEqual(reports,[])
  s.ready()
  s.intersect(1)
  const next=s.receiver.player
  assert.notEqual(next,player)
  next.state=-1
  next.events.onError({target:next,data:5})
  await s.tick(51)
  await s.tick(54)
  assert.equal(s.starts.length,2)
  assert.deepEqual(reports,['unavailable'])
  const anchor=s.element('direct')
  assert.equal(anchor.hidden,false)
  assert.equal(s.element('hear').hidden,true)
  anchor.click({preventDefault(){assert.fail('a live track should have a direct link')}})
  assert.equal(new URL(anchor.href).searchParams.get('t'),'54s')
  const click=anchor.click
  s.receiver.stop()
  let stopped=false
  click({preventDefault(){stopped=true}})
  assert.ok(stopped)
})

test('a mid-song HTML5 error may precede the stopped state by one callback',async()=>{
  for (const state of [1,3]) {
    const {s,player,reports}=await failedPlayer(5,state)
    await s.tick(46)
    assert.equal(s.receiver.player,player)
    player.state=-1
    player.events.onStateChange({target:player,data:-1})
    await s.tick(48)
    assert.deepEqual(s.starts,[['one',45],['one',48]])
    assert.ok(player.destroyed)
    assert.deepEqual(reports,[])
    s.ready()
    s.intersect(1)
    const next=s.receiver.player
    next.events.onError({target:next,data:5})
    next.state=-1
    await s.tick(51)
    assert.equal(s.receiver.player,next)
    assert.deepEqual(reports,['unavailable'])
  }
})

test('an error callback cannot replace a still-playing or buffering frame',async()=>{
  for (const state of [1,3]) {
    const {s,player}=await failedPlayer(5,state)
    await s.tick(49)
    assert.equal(s.receiver.player,player)
    assert.deepEqual(s.starts,[['one',45]])
    assert.equal(player.destroyed,undefined)
  }
})

test('only a request sent after the failure can authorize a new frame',async()=>{
  const {s,player}=await playingSong()
  const access=s.receiver.access
  let finish
  s.receiver.access=()=>new Promise(resolve=>{ finish=resolve })
  const pending=s.tick(45.1)
  s.advance(45.2)
  player.events.onError({target:player,data:5})
  player.state=-1
  s.advance(48)
  finish({...s.air,now:45.1,valid_until:55.1})
  await pending
  assert.equal(s.receiver.player,player)
  s.receiver.access=access
  await s.tick(49)
  assert.deepEqual(s.starts,[['one',45],['one',49]])
})

test('a delayed stop is confirmed on a later clock, without replacing an unrelated video',async()=>{
  for (const state of [1,3]) {
    const {s,player}=await failedPlayer(5,state)
    await s.tick(48)
    player.state=-1
    await s.tick(50)
    assert.deepEqual(s.starts,[['one',45],['one',50]])
  }
  const {s,player}=await failedPlayer()
  player.video='other'
  await s.tick(49)
  assert.equal(s.receiver.player,player)
  assert.equal(s.plays.length,1)
})

test('a restriction before or during a transient failure prevents automatic resume',async()=>{
  for (const hidden of [false,true]) {
    const {s,player}=await failedPlayer(hidden ? 5 : 101,1)
    if (hidden) s.visibility(true,46)
    player.events.onError({target:player,data:hidden ? 101 : 5})
    player.state=-1
    if (hidden) s.visibility(false,49)
    await s.tick(50)
    assert.equal(s.receiver.player,player)
    assert.equal(s.plays.length,1)
    assert.deepEqual(s.seeks,[])
  }
})

test('a recovered second frame never sends a premature failure receipt',async()=>{
  const {s,reports}=await failedPlayer()
  await s.tick(48)
  s.ready()
  s.intersect(1)
  const frame=s.receiver.player
  frame.events.onStateChange({target:frame,data:1})
  frame.events.onError({target:frame,data:5})
  frame.events.onStateChange({target:frame,data:1})
  await s.tick(52)
  assert.equal(s.receiver.player,frame)
  assert.equal(reports.includes('unavailable'),false)
})

test('a failed embedded player cannot replace a new song, a pause or a hidden tab',async()=>{
  const {s,player}=await failedPlayer()
  s.visibility(true,46)
  await s.tick(49)
  assert.equal(s.receiver.player,player)
  s.air.id='2'
  s.air.song={video:'two'}
  s.visibility(false,51)
  await new Promise(setImmediate)
  player.events.onError({target:player,data:5})
  assert.deepEqual(s.starts,[['one',45],['two',51]])
  assert.equal(s.element('direct').hidden,true)
  const {s:paused,player:old}=await failedPlayer()
  old.userPause()
  old.state=-1
  old.events.onError({target:old,data:5})
  await paused.tick(49)
  assert.equal(paused.receiver.player,old)
  assert.equal(paused.plays.length,1)
})

test('embedding restrictions and autoplay blocks never cause an automatic frame retry',async()=>{
  for (const code of [100,101,150,153]) {
    const {s,player,reports}=await failedPlayer(code)
    await s.tick(50)
    assert.equal(s.receiver.player,player)
    assert.deepEqual(reports,['unavailable'])
    assert.equal(s.element('direct').hidden,false)
  }
  const {s,player}=await failedPlayer()
  player.cueVideoById=()=>{}
  player.events.onAutoplayBlocked()
  player.events.onError({target:player,data:5})
  await s.tick(50)
  assert.equal(s.receiver.player,player)
  assert.equal(s.plays.length,1)
})

test('an offline or already recovered listener does not restart after a player failure',async()=>{
  const {s,player}=await failedPlayer()
  s.context.navigator.onLine=false
  await s.tick(49)
  assert.equal(s.receiver.player,player)
  player.state=1
  player.events.onStateChange({target:player,data:1})
  s.context.navigator.onLine=true
  await s.tick(51)
  assert.equal(s.receiver.player,player)
  assert.equal(s.element('direct').hidden,true)
})

test('an autoplay block received while hidden survives clock expiry for the same song',async()=>{
  const {s,player}=await failedPlayer(5)
  s.visibility(true,46)
  player.events.onAutoplayBlocked()
  s.visibility(false,57)
  await new Promise(setImmediate)
  const restored=s.receiver.player
  restored.cueVideoById=()=>{ restored.state=5 }
  s.ready()
  s.intersect(1)
  assert.deepEqual(s.plays,[[45,false]])
  await s.tick(58)
  assert.deepEqual(s.plays,[[45,false]])
})

for (const state of [2,5]) {
  test(`a failed player returning in state ${state} offers manual playback immediately`,async()=>{
    const {s,player}=await failedPlayer(5)
    player.cueVideoById=()=>{ player.state=5 }
    const connecting=s.element('sound').textContent
    s.visibility(true,46)
    assert.equal(player.getPlayerState(),2)
    if (state===5) player.state=5
    s.visibility(false,49)
    await new Promise(setImmediate)
    function manualControl() {
      assert.notEqual(s.element('sound').textContent,connecting)
      const button=['resume','hear'].map(s.element).find(el=>el.hidden===false && !el.disabled)
      assert.ok(button,'the listener can start playback from the current position')
      return button
    }
    manualControl()
    for (const t of [55,61,67,73]) await s.tick(t)
    assert.deepEqual(s.plays,[[45,false]])
    manualControl().click()
    assert.deepEqual(s.plays,[[45,false],[73,false]])
  })
}


async function playingSong() {
  const s=scenario(), reports=[]
  s.receiver.report=(_,outcome)=>reports.push(outcome)
  await s.tick(45)
  await s.loaded()
  s.ready()
  s.intersect(1)
  const player=s.receiver.player
  player.events.onStateChange({target:player,data:1})
  assert.deepEqual(reports,['started'])
  return {s,player,reports}
}

// Run network arrivals and the actual player timers on the same simulated clock.
// The first 100 ms read renews the original song until about 56.1 seconds.
async function slowReads(first,second) {
  const {s,player,reports}=await playingSong()
  const responses=[[100],first,second], arrivals=[]
  let calls=0
  s.receiver.access=()=>{
    const timeout=9000
    const index=calls++
    const [delay,result]=responses[index] ?? [Infinity]
    return new Promise((resolve,reject)=>s.context.setTimeout(()=>{
      if (delay>timeout) return reject(Object.assign(new Error('timeout'),{name:'TimeoutError'}))
      arrivals.push(index)
      if (result==='error') return reject(new Error('offline'))
      if (result==='off') return resolve({mode:'off'})
      const now=s.context.performance.now()/1000
      resolve({...s.air,now,valid_until:now+10})
    },Math.min(delay,timeout)))
  }
  await s.through(56.8)
  assert.deepEqual(s.starts,[['one',45]])
  assert.deepEqual(s.plays,[[45,false]])
  assert.deepEqual(reports,['started'])
  return {player,arrivals}
}

test('a 3.2 second clock reply still carries the song while the next read takes six seconds',async()=>{
  const {player,arrivals}=await slowReads([3200],[6000])
  assert.equal(player.getPlayerState(),1)
  assert.ok(!player.destroyed)
  assert.deepEqual(arrivals.slice(0,2),[0,1])
})

for (const late of ['off','error']) {
  test('a newer clock wins when the earlier read eventually returns '+late,async()=>{
    const {player,arrivals}=await slowReads([7000,late],[100])
    assert.deepEqual(arrivals,[0,2,1])
    assert.equal(player.getPlayerState(),1)
    assert.ok(!player.destroyed)
  })
}

test('two slow reads without a timely reply cannot extend playback',async()=>{
  const {player,arrivals}=await slowReads([10000],[10000])
  assert.deepEqual(arrivals,[0])
  assert.equal(player.getPlayerState(),2)
})

for (const failed of [0,1]) test('expired playback stops when pending read '+failed+' fails first',async()=>{
  const {s,player}=await playingSong()
  const pending=[]
  s.receiver.access=()=>new Promise((resolve,reject)=>pending.push(reject))
  await s.through(54.9)
  assert.equal(pending.length,2)
  assert.equal(player.getPlayerState(),1)
  // A suspended tab handles the network failure before its delayed 55 s timer.
  s.advance(55.1)
  pending[failed](new Error('offline'))
  await new Promise(setImmediate)
  assert.equal(player.getPlayerState(),2)
  assert.equal(s.element('video').hidden,true)
})

test('an expired clock immediately silences the confirmed frame until the latest foreground check',async()=>{
  const {s,player,reports}=await playingSong()
  const access=s.receiver.access
  let finish
  s.receiver.access=()=>new Promise(resolve=>{ finish=resolve })
  s.visibility(true,46)
  s.visibility(false,57)
  assert.equal(s.receiver.player,player)
  assert.equal(s.receiver.valid(),false)
  assert.equal(s.element('video').hidden,true)
  player.state=1
  player.events.onStateChange({target:player,data:1})
  assert.equal(player.state,2)
  player.events.onError({target:player,data:101})
  s.element('hear').click()
  s.element('resume').click()
  assert.deepEqual(reports,['started'])
  assert.deepEqual(s.plays,[[45,false]])
  s.intersect(.49)
  s.receiver.access=access
  await s.tick(59)
  finish({mode:'off'})
  await new Promise(setImmediate)
  assert.equal(s.receiver.player,player)
  assert.deepEqual(s.plays,[[45,false]])
  s.intersect(.5)
  await s.tick(60)
  assert.equal(s.element('video').hidden,false)
  assert.deepEqual(s.starts,[['one',45]])
  assert.deepEqual(s.seeks,[[59,false]])
  assert.deepEqual(s.plays,[[45,false],[59,false]])
})

test('a confirmed frame stays silent through stale clocks, hidden renewals and failed polls',async()=>{
  const {s,player}=await playingSong()
  const access=s.receiver.access
  s.receiver.access=async()=>{ throw new Error('offline') }
  s.fire(s.receiver.expiry)
  assert.equal(player.state,2)
  await new Promise(setImmediate)
  const stop=s.receiver.expiry
  s.receiver.access=async()=>({...s.air,now:54,valid_until:64})
  await s.tick(57)
  s.receiver.access=access
  s.visibility(true,58)
  await s.tick(59)
  assert.deepEqual(s.plays,[[45,false]])
  s.visibility(false,62)
  await new Promise(setImmediate)
  assert.equal(s.receiver.player,player)
  assert.ok(stop.cleared)
  assert.deepEqual(s.seeks,[])
  s.intersect(1)
  assert.deepEqual(s.seeks,[[62,false]])
  assert.deepEqual(s.plays,[[45,false],[62,false]])
})

test('a poll sent before expiry cannot resume the frame when the browser delays timers',async()=>{
  const {s,player}=await playingSong()
  const access=s.receiver.access
  let finish
  s.receiver.access=()=>new Promise(resolve=>{ finish=resolve })
  const pending=s.tick(54)
  s.advance(57)
  finish({...s.air,now:56,valid_until:66})
  await pending
  assert.equal(s.receiver.valid(),false)
  assert.equal(player.state,2)
  assert.deepEqual(s.plays,[[45,false]])
  s.receiver.access=access
  await s.tick(58)
  assert.equal(s.receiver.player,player)
  assert.deepEqual(s.plays,[[45,false]])
  s.intersect(1)
  assert.deepEqual(s.plays,[[45,false],[58,false]])
  assert.deepEqual(s.seeks,[[58,false]])
})

test('a stale clock fetched near the end cannot revive a parked song or move its end',async()=>{
  const {s,player}=await playingSong()
  s.receiver.access=async()=>{ throw new Error('offline') }
  assert.equal(s.receiver.expiry.at,55)
  s.fire(s.receiver.expiry)
  await new Promise(setImmediate)
  assert.equal(player.getPlayerState(),2)
  s.receiver.access=async()=>({...s.air,now:56,valid_until:66})
  await s.tick(179)
  s.intersect(1)
  assert.deepEqual(s.plays,[[45,false]])
  assert.deepEqual(s.seeks,[])
  assert.equal(s.receiver.valid(),false)
  assert.equal(s.receiver.expiry.at,180)
  s.receiver.access=()=>new Promise(()=>{})
  s.fire(s.receiver.expiry)
  assert.ok(player.destroyed)
})

test('a failed poll silences the song when its deadline passed before the timer ran',async()=>{
  const {s,player}=await playingSong()
  let fail
  s.receiver.access=()=>new Promise((_,reject)=>{ fail=reject })
  const pending=s.tick(54)
  assert.equal(player.getPlayerState(),1)
  s.advance(57)
  fail(new Error('offline'))
  await pending
  assert.equal(s.receiver.valid(),false)
  assert.ok(player.destroyed || player.getPlayerState()!==1)
})

test('a direct pause after expiry but before the timer runs survives same-song renewal',async()=>{
  const {s,player}=await playingSong()
  s.advance(55.5)
  player.userPause()
  await s.tick(56)
  assert.equal(s.receiver.valid(),true)
  s.ready()
  s.intersect(1)
  assert.deepEqual(s.plays,[[45,false]])
  assert.deepEqual(s.seeks,[])
})

test('the original end destroys a parked frame even if the next clock hangs',async()=>{
  const {s,player}=await playingSong()
  const pending=[]
  s.receiver.access=()=>new Promise(resolve=>pending.push(resolve))
  s.fire(s.receiver.expiry)
  const stop=s.receiver.expiry
  assert.equal(stop.at,180)
  s.fire(stop)
  assert.ok(player.destroyed)
  pending[0]({...s.air,now:56,valid_until:66})
  await new Promise(setImmediate)
  assert.equal(s.receiver.player,null)
  assert.deepEqual(s.plays,[[45,false]])
})

test('a parked iframe only carries over to the identical live video and time range',async()=>{
  for (const patch of [{id:'2'},{song:{video:'two'}},{host:'second'},{mode:'rehearsal'},{start:9},{started:1},{until:181},{kind:'voice'},null]) {
    const {s,player,reports}=await playingSong()
    s.visibility(true,46)
    s.visibility(false,57)
    if (patch) Object.assign(s.air,patch)
    else player.video='other'
    s.receiver.speech=()=>{}
    await s.tick(58)
    assert.ok(player.destroyed)
    assert.notEqual(s.receiver.player,player)
    player.events.onStateChange({target:player,data:1})
    player.events.onError({target:player,data:101})
    assert.deepEqual(reports,['started'])
    assert.deepEqual(s.seeks,[])
    assert.deepEqual(s.plays,[[45,false]])
  }
})

test('unconfirmed, paused and blocked frames expire normally and stopping cancels a pending return',async()=>{
  for (const action of ['unconfirmed','pause','block','stop']) {
    let s,player
    if (action==='unconfirmed') {
      s=await retried()
      s.ready()
      s.intersect(1)
      player=s.receiver.player
    } else ({s,player}=await playingSong())
    if (action==='pause') player.userPause()
    s.visibility(true,46)
    s.visibility(false,57)
    if (action==='block') player.events.onAutoplayBlocked()
    if (action==='stop') s.receiver.stop()
    await new Promise(setImmediate)
    assert.ok(player.destroyed)
    if (action==='stop') assert.equal(s.receiver.player,null)
    if (action==='pause' || action==='block') {
      s.ready()
      s.intersect(1)
      assert.deepEqual(s.plays,[[45,false]])
    }
    assert.deepEqual(s.seeks,[])
  }
})

test('a late retry timer silences expired playback before the pending network reply',async()=>{
  const {s,player}=await playingSong()
  let retry, reads=0
  s.receiver.access=()=>{ reads++; return new Promise(()=>{}) }
  s.context.setTimeout=fn=>{ retry=fn; return {} }
  const reading=s.tick(46)
  s.advance(55.1)
  retry()
  await new Promise(setImmediate)
  assert.equal(reads,1)
  assert.equal(player.getPlayerState(),2)
  await reading
})

// Hold back the tail of a station-owned MP3. No third-party player participates.
async function stationAudio({interval='music',offset=0,decode}={}) {
  const s=scenario(), starts=[], requests=[], decoded=[]
  let stream, done
  Object.assign(s.air,{kind:'voice',interval:interval || undefined,title:'방송국 연주',host:'DJ'})
  Object.assign(s.context,{
    AbortController,Blob,
    async fetch(path,options) {
      requests.push({path,signal:options.signal})
      const body=new ReadableStream({start(controller){stream=controller}})
      return new Response(body,{headers:{'Content-Type':'audio/mpeg'}})
    }
  })
  s.receiver.context={
    state:'running',
    get currentTime(){return s.context.performance.now()/1000},
    decodeAudioData:async data=>{
      decoded.push(data.byteLength)
      return decode ? decode(data) : {duration:data.byteLength/16000}
    },
    createBufferSource:()=>({
      connect(){},disconnect(){this.disconnected=true},
      start(at,position){this.position=position;starts.push(this)},
      stop(at){this.until=at??s.context.performance.now()/1000}
    })
  }
  const speech=s.receiver.speech.bind(s.receiver)
  s.receiver.speech=(n,air)=>{done=speech(n,air)}
  await s.tick(offset)
  await new Promise(setImmediate)
  return {
    s,starts,requests,decoded,
    async send(bytes) {
      stream.enqueue(new Uint8Array(bytes))
      for (let i=0;i<3;i++) await new Promise(setImmediate)
    },
    async finish(){stream.close();await done}
  }
}

test('the station original starts on the first part, then continues on the same live clock',async()=>{
  const audio=await stationAudio()
  const {s,starts,requests}=audio
  s.advance(1)
  await audio.send(192*1024)
  assert.equal(starts.length,1)
  assert.equal(starts[0].position,1)
  assert.equal(starts[0].until,10)
  await s.tick(7)
  assert.equal(starts[0].until,17)
  s.advance(8)
  await audio.send(480*1024)
  await audio.finish()
  assert.equal(requests.length,1)
  assert.equal(starts.length,2)
  assert.equal(starts[0].until,8)
  assert.ok(starts[0].disconnected)
  assert.equal(starts[1].position,8)
  assert.equal(starts[1].until,17)
})

test('the station cuts a partially received track when the DJ returns',async()=>{
  const audio=await stationAudio()
  await audio.send(192*1024)
  assert.equal(audio.starts.length,1)
  audio.s.advance(5)
  audio.s.receiver.clear()
  assert.ok(audio.requests[0].signal.aborted)
  assert.equal(audio.starts[0].until,5)
  await audio.finish()
  assert.equal(audio.starts.length,1)
})

test('a late partial decode cannot start after clock expiry',async()=>{
  let finish
  const audio=await stationAudio({decode:()=>new Promise(resolve=>{finish=resolve})})
  await audio.send(192*1024)
  assert.equal(typeof finish,'function')
  audio.s.advance(11)
  finish({duration:12})
  await audio.finish()
  assert.equal(audio.starts.length,0)
})

test('a decoder requiring a complete file can still join at the current time',async()=>{
  const audio=await stationAudio({decode:data=>{
    if (data.byteLength<256*1024) throw new Error('incomplete MP3')
    return {duration:data.byteLength/16000}
  }})
  await audio.send(192*1024)
  assert.equal(audio.starts.length,0)
  audio.s.advance(3)
  await audio.send(192*1024)
  await audio.finish()
  assert.equal(audio.starts.length,1)
  assert.equal(audio.starts[0].position,3)
  assert.equal(audio.requests.length,1)
})

test('a late join never plays the beginning of a station original',async()=>{
  const audio=await stationAudio({offset:48})
  await audio.send(192*1024)
  assert.equal(audio.starts.length,0)
  audio.s.advance(50)
  await audio.send(960*1024)
  await audio.finish()
  assert.ok(audio.starts.length)
  assert.ok(audio.starts.every(source=>source.position>=50))
})

for (const interval of ['notice',null]) {
  test('station announcements and live words wait for their complete file '+interval,async()=>{
    const audio=await stationAudio({interval})
    await audio.send(220*1024)
    assert.deepEqual(audio.decoded,[])
    audio.s.advance(1)
    await audio.finish()
    assert.deepEqual(audio.decoded,[220*1024])
    assert.equal(audio.starts[0].position,1)
  })
}

for (const interval of ['notice',null]) {
  test((interval || 'DJ')+' can finish decoding a complete body after the network timeout',async()=>{
    const audio=await stationAudio({interval,decode:async data=>{
      await audio.s.through(7.6)
      return {duration:data.byteLength/16000}
    }})
    await audio.s.through(7.4)
    await audio.send(200*1024)
    await audio.finish()
    assert.deepEqual(audio.starts.map(source=>source.position),[7.6])
    assert.equal(audio.requests.length,1)
  })
}

test('a 128 kbit/s original continues without gaps at 24000 bytes per second',async()=>{
  const audio=await stationAudio()
  for (let t=1;t<=72;t++) {
    await audio.s.through(t)
    await audio.send(24000)
  }
  await audio.finish()
  assert.equal(audio.requests.length,1)
  assert.ok(audio.starts.length>1)
  // This cue and the audio clock both started at zero. Each decoded prefix
  // has to last until its replacement starts, or until the end of the run.
  for (const source of audio.starts) {
    const end=Math.min(source.until,72)
    assert.ok(source.buffer.duration>=end,`audio runs out at ${source.buffer.duration}s before ${end}s`)
  }
})

test('an already received prefix keeps playing while the next network read is pending',async()=>{
  const audio=await stationAudio()
  await audio.s.through(1)
  await audio.send(192*1024)
  await audio.s.through(8)
  await audio.send(192*1024)
  // The first prefix ends at 12.288s. The second contains audio through 24.576s
  // but there will be no more network data until 15s.
  await audio.s.through(15)
  const [first,current]=audio.starts
  assert.ok(current && current.buffer.duration>15)
  assert.ok(first.until<=first.buffer.duration)
  await audio.send(192*1024)
  await audio.finish()
  assert.equal(audio.starts.at(-1).buffer.duration,3*192*1024/16000)
  assert.equal(audio.requests.length,1)
})

test('switching cues cancels a pending extension of an instrumental',async()=>{
  const audio=await stationAudio()
  await audio.s.through(1)
  await audio.send(192*1024)
  await audio.s.through(6)
  await audio.send(192*1024)
  audio.s.receiver.clear()
  const before=audio.starts.length
  await audio.s.through(12)
  await audio.finish()
  assert.ok(audio.requests[0].signal.aborted)
  assert.equal(audio.starts.length,before)
  assert.equal(audio.starts.at(-1).until,6)
})

test('a read timeout during a prefix decode retries only on a fresh clock',async()=>{
  let release
  const audio=await stationAudio({decode:data=>{
    if (data.byteLength===384*1024) return new Promise(resolve=>{release=resolve})
    return {duration:data.byteLength/16000}
  }})
  await audio.s.through(1)
  await audio.send(192*1024)
  await audio.s.through(2)
  await audio.send(192*1024)
  await audio.s.through(10)
  assert.ok(audio.requests[0].signal.aborted)
  release({duration:384*1024/16000})
  await new Promise(setImmediate)
  assert.equal(audio.starts.length,1)
  assert.equal(audio.requests.length,1)
  await audio.s.through(11.1)
  assert.equal(audio.requests.length,2)
  await audio.send(392*1024)
  await audio.finish()
  assert.equal(audio.starts.at(-1).position,11.1)
})
