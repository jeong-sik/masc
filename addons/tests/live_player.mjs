// Exercise live-clock admission with controlled timers and no contacts to YouTube.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { test } from 'node:test'

const source = readFileSync(new URL('../radio-live/site/player.js', import.meta.url), 'utf8')
function scenario(width=400) {
  const handlers={}, elements={}, scripts=[], starts=[]
  let now=0
  function element(id) {
    return elements[id] ??= {
      addEventListener(){}, replaceChildren(){}, remove(){}, clientWidth:width,
      parentElement:{ getBoundingClientRect:()=>({top:0}) },
      classList:{remove(){},toggle(){}}
    }
  }
  const context={
    addEventListener:(name,fn)=>{handlers[name]=fn},
    getElementById:element, createElement:()=>element(Symbol()),
    head:{append:node=>scripts.push(node)}, navigator:{onLine:true},
    location:{origin:'https://radio.test'}, performance:{now:()=>now*1000}, innerHeight:400,
    setInterval(){}, setTimeout(){}, clearInterval(){}, clearTimeout(){},
    IntersectionObserver:class { disconnect(){} observe(){} }
  }
  context.window=context.document=context
  // Evaluate a fresh module for every listener, including the shared API loader.
  const Receiver=runInNewContext(source.replace('export class Receiver', 'class Receiver')+'\nReceiver',context)
  const air={id:'1',started:0,until:180,kind:'song',mode:'live',song:{video:'one'}}
  const receiver=new Receiver(async()=>({...air,now,valid_until:now+10}),()=>{})
  receiver.running=true
  return {
    air,element,scripts,starts,context,handlers,receiver,
    async tick(t) { now=t; await receiver.poll(receiver.generation) },
    async fail() { scripts.at(-1).onerror(); await Promise.resolve() },
    async loaded() {
      context.YT={Player:class {
        constructor(_,opts) { starts.push([opts.videoId,opts.playerVars.start]) }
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
