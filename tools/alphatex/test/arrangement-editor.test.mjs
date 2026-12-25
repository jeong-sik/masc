import { StatusReader } from '../status-reader.mjs'
import { newProject, editProject, PPQ } from '../sequencer-project.mjs'
import { importPhraseDocument } from '../phrase-arrangement.mjs'
import { newEditor, editorCommand } from '../sequencer-editor.mjs'
import { practiceEnabled } from '../arrangement-practice.mjs'
import { liveMidiPlan } from '../live-midi.mjs'
import test from 'node:test'
import assert from 'node:assert/strict'
import { EventEmitter, once } from 'node:events'
import { Worker } from 'node:worker_threads'
import { mkdtemp, readFile, writeFile, rename, rm } from 'node:fs/promises'
import { join, dirname, resolve } from 'node:path'
import { tmpdir } from 'node:os'
import { createHash, randomUUID } from 'node:crypto'
import { pickerFooter } from '../instruments.mjs'
import { emitKeypressEvents } from 'node:readline'
import { newArrangement, editArrangement, arrangementSchedule } from '../arrangement.mjs'
import { arrangementRoute, selectArrangementRoute, arrangementPlaybackRequest } from '../arrangement-playback.mjs'
import * as editorAPI from '../arrangement-editor.mjs'
import { loadArrangement, importArrangementPractice, restorePracticeBacking, inspectPracticePasses, importPracticeMidi } from '../arrangement-files.mjs'
import { practiceSourceFixture } from './helpers/practice-source-fixture.mjs'
import { importMidiSource, exportMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { recordingEpoch, attachRecordedTake } from '../arrangement-recording.mjs'
import { recordingCorrectionContext, recordingCorrectionCapture } from '../recording-correction.mjs'
import { calibrationMilliseconds, calibrationResidual, validateCalibrationCapture } from '../calibration-profile.mjs'
import { loadSubstituted } from './helpers/substituted-module.mjs'

const waveAsset = { id: 'asset-1', name: 'Bass', kind: 'wave', file: `assets/${'a'.repeat(64)}.wav`, sha256: 'a'.repeat(64),
  metadata: { encoding: 'pcm', channels: 1, sampleRate: 48000, bitsPerSample: 16, validBits: 16, blockAlign: 2, frames: 48000 } }
const imported = project => ({ project: editArrangement(project, { kind: 'asset-add', asset: waveAsset }), asset: waveAsset.id })
function midi() {
  const data = [0,255,33,1,7,0,0xb0,1,88,0,0xe0,1,65,0,0x90,60,100,0x87,0x69,0x80,60,77,0,255,47,0]
  const header = Buffer.from('4d546864000000060000000103e94d54726b00000000','hex')
  header.writeUInt32BE(data.length, 18)
  return Buffer.concat([header,Buffer.from(data)])
}
test('region editor arranges typed WAV and expressive MIDI, trims, duplicates and restores immutable revisions', () => {
  let editor = editorAPI.arrangementImported(editorAPI.arrangementEditor(), imported(newArrangement()))
  const command = line => { editor = editorAPI.arrangementCommand(editor,line).editor }
  command('place asset-1 0'); command('trim 1200 4800'); command('repeat 3'); command('duplicate 4')
  const original = editor.project
  command('move 8'); command('undo'); assert.equal(editor.project,original)
  command('redo'); assert.equal(editor.project.clips[1].position,8*960)
  const source = importMidiSource(midi())
  editor = editorAPI.arrangementImported(editor,{project:editArrangement(editor.project,{kind:'asset-add',asset:{id:'asset-2',name:'Keys',kind:'midi',source}}),asset:'asset-2'})
  command('place asset-2 2'); assert.equal(editor.project.lanes.length,2)
  assert.equal(editor.project.clips[2].extent,1001)
  assert.deepEqual(Buffer.from(exportMidiSource(editor.project.assets[1].source)),midi())
  command('mute'); assert.equal(editor.project.lanes[1].muted,true)
  command('lane 1'); command('lane-remove'); assert.equal(editor.project.clips.length,1);assert.equal(editor.project.assets.length,2)
  command('undo'); assert.equal(editor.project.clips.length,3)
  const before=editor
  for(const line of ['trim -1 1','repeat 0','region-lane 99','tempo 0','place missing 0','region asset-1 0 48000 1'])assert.throws(()=>editorAPI.arrangementCommand(editor,line))
  assert.equal(editor,before)
  assert.deepEqual(editorAPI.arrangementCommand(editor,'import-wave /music/My  take.wav').effect,{kind:'import-wave',path:'/music/My  take.wav'})
})

test('actual IO worker preserves sources in redo history when saving to a different asset root',async()=>{
  const directory=await mkdtemp(join(tmpdir(),'masc-arrange-worker-')),worker=new Worker(new URL('../arrangement-worker.mjs',import.meta.url))
  let id=0
  const request=async value=>{const response=once(worker,'message');worker.postMessage({...value,id:++id});const [message]=await response;assert.equal(message.ok,true,message.error);return message.result}
  try{
    const bytes=Buffer.alloc(44+4800*2);bytes.write('RIFF');bytes.writeUInt32LE(bytes.length-8,4);bytes.write('WAVEfmt ',8);bytes.writeUInt32LE(16,16);bytes.writeUInt16LE(1,20);bytes.writeUInt16LE(1,22);bytes.writeUInt32LE(48000,24);bytes.writeUInt32LE(96000,28);bytes.writeUInt16LE(2,32);bytes.writeUInt16LE(16,34);bytes.write('data',36);bytes.writeUInt32LE(bytes.length-44,40)
    const input=join(directory,'take.wav'),path=join(directory,'old','song.json');await writeFile(input,bytes)
    const imported=await request({kind:'import-wave',project:newArrangement(),path:input,projectPath:path})
    const retained=imported.project.assets,empty=newArrangement(),copy=join(directory,'copy','song.json')
    const revision=await request({kind:'save',project:empty,path:copy,revision:null,sourceRoot:dirname(path),retainedAssets:retained})
    await rename(dirname(path),join(directory,'old-removed'))
    const editor=editorAPI.arrangementCommand(editorAPI.arrangementImported(editorAPI.arrangementEditor(empty),imported),'place asset-1 4').editor
    await request({kind:'save',project:editor.project,path:copy,revision,sourceRoot:dirname(copy)})
    assert.deepEqual((await loadArrangement(copy)).project,editor.project)
    assert.deepEqual(await readFile(input),bytes)
    assert.deepEqual(await readFile(join(dirname(copy),retained[0].file)),bytes)
    const midiPath=join(directory,'source.mid');await writeFile(midiPath,midi())
    const m=await request({kind:'import-midi',path:midiPath,project:editor.project})
    assert.deepEqual(Buffer.from(exportMidiSource(m.project.assets[1].source)),midi())
    assert.equal(m.project.assets[1].source.kind,'midi-source')
  }finally{await worker.terminate();await rm(directory,{recursive:true,force:true})}
})

const flush=()=>new Promise(resolve=>setImmediate(resolve))
async function controller(options={}){
  const observed={requests:[],saved:[],recovered:[],terminated:false,players:[],removed:[],takes:[],captures:[],monitors:[],live:[],liveAttempts:[],claims:[],calibrations:[],writes:[],phrases:[],umpEditors:[],soundSelections:[],sounds:[],pickers:[]},process=new EventEmitter()
  const admitLive=options.admitLive, heldPlaybackReady=options.playbackReady
  process.stdin=Object.assign(new EventEmitter(),{isTTY:true,isRaw:false,setRawMode(value){this.isRaw=value},resume(){},pause(){}})
  process.stdout=Object.assign(new EventEmitter(),{isTTY:true,columns:100,rows:24,write(){}});process.stderr={write(){}}
  let owner
  class OwnedWorker extends EventEmitter{
    constructor(){super();owner=this}
    postMessage(job){
      observed.requests.push(job)
      if(job.kind==='save'&&!options.holdSave)queueMicrotask(()=>{
        if(typeof options.failSave==='function'?options.failSave(job):options.failSave)this.emit('message',{id:job.id,ok:false,error:'Publication outcome unavailable'})
        else {observed.saved.push(job);this.emit('message',{id:job.id,ok:true,result:'revision'})}
      })
    }
    async terminate(){observed.terminated=true}
  }
  const substitutes={ StatusReader,Worker:OwnedWorker,arrangementRoute,selectArrangementRoute,arrangementPlaybackRequest,...editorAPI,join,dirname,resolve,tmpdir,randomUUID,
    defaultStateDirectory:()=>'/synthetic-state',pickerFooter,
    startSoundArrangement(){throw new Error('Unexpected sound arrangement')},
    InstrumentPicker:class {
      constructor(callbacks){this.callbacks=callbacks;this.view=null;observed.pickers.push(this)}
      async open(){this.view={kind:'presets',title:'Instrument',cursor:0};this.callbacks.notify()}
      close(){this.view=null;this.callbacks.notify()}
      async settled(){}
      items(){return []}
      isActive(){return false}
      async keypress(text,key){if(key.name==='escape')this.close();else if(key.name==='return'){this.close();this.callbacks.selected(options.selection)}}
    },
    captureVstSound(selection){
      let finish,reject;const promise=new Promise((yes,no)=>{finish=yes;reject=no})
      const entry={selection,finish,reject,cancelled:0};observed.sounds.push(entry)
      return {promise,cancel(){entry.cancelled++}}
    },
    practiceEnabled, emitKeypressEvents(){},safeText:String,recordingEpoch,recordingCorrectionContext,recordingCorrectionCapture,calibrationMilliseconds,calibrationResidual,validateCalibrationCapture,
    liveMidiPlan, midiDestinations:async()=>[],
    captureFluidSound(path){
      let finish,reject; const promise=new Promise((yes,no)=>{finish=yes;reject=no})
      const entry={path,finish,reject,cancels:0};observed.soundSelections.push(entry)
      return {promise,cancel(){entry.cancels++}}
    },
    measureAudioCalibration(options){
      let finish,reject;const completion=new Promise((yes,no)=>{finish=yes;reject=no})
      observed.calibrations.push({options,finish,reject});return completion
    },
    backingMidiClaims:async value=>{observed.claims.push(value);await options.inspect?.(value);return options.backingClaims??[]},
    openLiveMidi:async options=>{
      observed.liveAttempts.push(options);admitLive?.(options)
      let finish,reject;const completion=new Promise((yes,no)=>{finish=yes;reject=no})
      let live=options.routes
      const report=kind=>({kind,bindings:live.map(route=>({source:route.source,device:{id:route.destination,name:"Instrument"},scope:route.scope}))})
      const info=report('monitoring')
      // Like the native owner: a route is refused by itself, and a refused
      // change leaves the route it would have replaced.
      const entry={options,finish,reject,stops:0,set:async(routes,reserved)=>{
        observed.liveAttempts.push({routes,reserved,set:true})
        const rejected=[]
        live=routes.flatMap(route=>{
          try{admitLive?.({routes:[route],reserved});return [route]}
          catch(error){rejected.push({key:route.key,reason:error.message});return live.filter(old=>old.key===route.key)}
        })
        options.onEvent(report('ack'))
        return {routes:live,rejected}
      }};observed.live.push(entry);options.onEvent(info)
      return {ready:Promise.resolve(info),completion,stop(){entry.stops++},set:entry.set}
    },
    mkdir:options.mkdir??(async()=>{}), devices:async()=>({audio:[],midi:[]}),
    monitorInput(options){
      let finish,reject
      const completion=new Promise((yes,no)=>{finish=yes;reject=no})
      const entry={options,stops:0,finish,reject};observed.monitors.push(entry)
      return{completion,stop(){entry.stops++}}
    },
    record(options){
      let finish,reject
      const completion=new Promise((yes,no)=>{finish=yes;reject=no})
      const entry={options,stops:0,finish(value){finish(value?.manifest ? value : {manifest:{input:{id:options.input},channels:2,sampleRate:48000,monitoring:{state:options.monitorOutput ? 'active':'off'}}})},reject}
      observed.captures.push(entry)
      return{completion,stop(){entry.stops++}}
    },
    viewSession(options){
      let finish
      const completion=new Promise(resolve=>{finish=resolve})
      observed.takes.push({options,finish});return completion
    },
    verifyArrangementAssets:async()=>new Map(),
    loadArrangement:async()=>{throw new Error('Unexpected load')},
    mkdtemp:async()=>'/owned-recovery',writeFile:async(path,data,options)=>{observed.writes.push({path,data,options})},rm:async path=>{observed.removed.push(path)},openPlayback(options){
      let resolve,reject
      const completion=new Promise((yes,no)=>{resolve=yes;reject=no})
      const event=(kind,currentTime=0)=>{const value={kind,currentTime,duration:10,device:{id:'output',name:'Output',outputs:2},loop:false,
        clock:{kind:'mach-host-time',anchor:'9007199254740993123',position:0,numer:125,denom:3}};options.onEvent(value);return value}
      const handle={recordingEpoch:async()=>({kind:'playing',duration:10,loop:false,device:{id:'output',outputs:2},clock:{kind:'mach-host-time',anchor:'9007199254740993123',position:0,numer:125,denom:3}}),completion,ready:heldPlaybackReady??Promise.resolve(),stop(){entry.commands.push('stop')},terminate(){entry.commands.push('terminate')},pause(){entry.commands.push('pause');event('paused')},resume(){entry.commands.push('resume');event('playing')},status(){},seek(seconds){entry.commands.push(['seek',seconds])}}
      const entry={options,handle,commands:[],finish(){resolve(event('stopped'))},reject,event}
      observed.players.push(entry);queueMicrotask(()=>event('playing'));return handle
    },
    saveProject:async()=>{throw new Error('Unexpected unverified recovery')},
    saveArrangement:async(path,project,revision,extra)=>{observed.recovered.push({path,project,revision,...extra})},
  }
  // Names the view uses without importing them, or that the rewrites below add.
  const globals={ process,
    observeTransport(value){observed.transport=value},
    openSequencer(options){
      let finish;const result=new Promise(resolve=>{finish=resolve})
      observed.phrases.push({options,finish});return result
    },
    openUmpEditor(options){
      let finish;const result=new Promise(resolve=>{finish=resolve})
      observed.umpEditors.push({options,finish});return result
    },
  }
  const {viewArrangement}=await loadSubstituted(new URL('../arrangement-tui.mjs',import.meta.url),substitutes,{globals,rewrite:source=>source
    .replace('function draw() {','function draw() { observeTransport(transport);')
    .replace("new URL('./arrangement-worker.mjs', import.meta.url)","new URL('file:///worker')")
    .replace("await import('./sequencer-tui.mjs')",'await Promise.resolve({viewSequencer:openSequencer})')
    .replace("await import('./ump-tui.mjs')",'await Promise.resolve({viewUmpEditor:openUmpEditor})')})
  const abort=new AbortController(),done=viewArrangement({root:'/synthetic',initialDocument:options.project,signal:abort.signal})
  await flush()
  const key=(name,text='',extra={})=>process.stdin.emit('keypress',text,{name,...extra})
  return {observed,process,done,abort,key,worker:owner,command(line){key(undefined,':');key(undefined,line);key('return')}}
}

test('controller serializes import with admitted clip edits and saves final decisions on close',async()=>{
  const view=await controller()
  view.command('import-wave /music/My  take.wav');await flush()
  const job=view.observed.requests.find(job=>job.kind==='import-wave')
  assert.equal(job.path,'/music/My  take.wav')
  view.command('place asset-1 2');view.command('trim 1200 4800');view.command('duplicate 8')
  view.worker.emit('message',{id:job.id,ok:true,result:imported(job.project)});await flush()
  view.key('q');view.command('title Too late');await view.done
  const saved=view.observed.saved.at(-1).project
  assert.equal(saved.clips.length,2);assert.equal(saved.clips[1].position,8*960)
  assert.deepEqual(saved.clips.map(clip=>[clip.offset,clip.extent]),[[1200,4800],[1200,4800]])
  assert.notEqual(saved.title,'Too late');assert.equal(view.process.stdin.isRaw,false);assert.equal(view.observed.terminated,true)
})

for (const [command, kind, suffix] of [['wave','export-wave','wav'], ['export','export-midi','mid']]) test(`${kind} snapshots the project and stop retires late completion without document changes`, async () => {
  let editor=editorAPI.arrangementImported(editorAPI.arrangementEditor(),imported(newArrangement()))
  editor=editorAPI.arrangementCommand(editor,'place asset-1 0').editor
  assert.equal(editorAPI.arrangementCommand(editor,`${command} /music/My  mix.${suffix}`).effect.path,`/music/My  mix.${suffix}`)
  assert.throws(()=>editorAPI.arrangementCommand(editor,command))
  const view=await controller({project:editor.project})
  view.command(`${command} /music/My  mix.${suffix}`);await flush()
  const job=view.observed.requests.find(job=>job.kind===kind)
  assert.deepEqual(job.project,editor.project);assert.equal(job.path,`/music/My  mix.${suffix}`)
  assert.equal(view.observed.players.length,0)
  view.command('stop');await flush()
  assert.ok(view.observed.requests.some(request=>request.kind==='cancel'&&request.request===job.id))
  view.worker.emit('message',{kind:'progress',id:job.id,progress:{kind:'vst-render',completed:99,total:99}})
  view.worker.emit('message',{id:job.id,ok:true,result:{path:job.path,frames:44100,sampleRate:44100,channels:1,peak:.5}})
  await flush();view.key('q');await view.done
  assert.deepEqual(view.observed.saved.at(-1).project,editor.project)
})

for (const [command, kind] of [['wave','export-wave'], ['export','export-midi']]) test(`closing during ${kind} waits for the original worker settlement before source removal`, async () => {
  const view=await controller()
  view.command(`${command} /music/mix`);await flush()
  const job=view.observed.requests.find(job=>job.kind===kind)
  view.key('q');await flush()
  assert.equal(view.observed.terminated,false);assert.deepEqual(view.observed.removed,[])
  assert.ok(view.observed.requests.some(request=>request.kind==='cancel'&&request.request===job.id))
  view.worker.emit('message',{id:job.id,ok:false,cancelled:true,error:'cancelled'})
  await view.done
  assert.equal(view.observed.terminated,true);assert.ok(view.observed.removed.includes('/owned-recovery'))
})

test('close cancels an active import, waits for its cleanup, drains admitted edits and rejects late adoption',async()=>{
  const view=await controller()
  view.command('import-wave /music/take.wav');await flush()
  const job=view.observed.requests[0]
  view.command('title Kept before close');view.key('q');await flush()
  let returned=false;view.done.then(()=>{returned=true})
  assert.equal(returned,false);assert.equal(view.observed.requests.at(-1).kind,'cancel')
  view.worker.emit('message',{id:job.id,ok:false,cancelled:true,error:'Cancelled'})
  await view.done
  const saved=view.observed.saved.at(-1).project
  assert.equal(saved.title,'Kept before close');assert.equal(saved.assets.length,0)
  assert.equal(view.process.stdin.isRaw,false);assert.equal(view.observed.terminated,true)
})

test('uncertain save is retained at a different recovery path without retrying the original publication',async()=>{
  const view=await controller({failSave:true})
  view.command('title Keep this');view.key('s');await flush();view.key('q');await view.done
  assert.equal(view.observed.requests.filter(job=>job.kind==='save').length,1)
  assert.equal(view.observed.recovered.length,1)
  assert.equal(view.observed.recovered[0].project.title,'Keep this')
  assert.notEqual(view.observed.recovered[0].path,view.observed.requests[0].path)
  assert.equal(view.process.stdin.isRaw,false);assert.equal(view.observed.terminated,true)
})

test('uncertain publications on two paths remain independently fenced during close',async()=>{
  const view=await controller({failSave:true})
  view.command('title Keep both failure histories');view.key('s');await flush()
  const original=view.observed.requests.find(job=>job.kind==='save').path,alternative='/synthetic/alternative.json'
  view.command(`save-as ${alternative}`);await flush()
  view.key('q');await view.done
  assert.deepEqual(view.observed.requests.filter(job=>job.kind==='save').map(job=>job.path),[original,alternative])
  assert.equal(view.observed.recovered.length,1)
  assert.ok(![original,alternative].includes(view.observed.recovered[0].path))
  assert.equal(view.observed.recovered[0].project.title,'Keep both failure histories')
  assert.equal(view.process.stdin.isRaw,false)
})

test('a successful explicit save clears that path failure before subsequent close autosave',async()=>{
  let attempts=0
  const view=await controller({failSave:()=>++attempts===1})
  view.command('title First');view.key('s');await flush()
  view.key('s');await flush()
  view.command('title After successful retry');view.key('q');await view.done
  const requests=view.observed.requests.filter(job=>job.kind==='save')
  assert.equal(requests.length,3)
  assert.ok(requests.every(job=>job.path===requests[0].path))
  assert.equal(view.observed.saved.at(-1).project.title,'After successful retry')
  assert.equal(view.observed.recovered.length,0)
  assert.equal(view.process.stdin.isRaw,false)
})

test('worker exit during close settles its active job and drains admitted edits before recovery',async()=>{
  const view=await controller()
  view.command('import-wave /music/take.wav');await flush()
  view.command('title Retained after worker exit');view.key('q');await flush()
  assert.equal(view.observed.requests.at(-1).kind,'cancel')
  view.worker.emit('exit',1)
  await view.done
  assert.equal(view.observed.requests.filter(job=>job.kind==='save').length,0)
  assert.equal(view.observed.recovered.length,1)
  assert.equal(view.observed.recovered[0].project.title,'Retained after worker exit')
  assert.equal(view.observed.recovered[0].project.assets.length,0)
  assert.equal(view.process.stdin.isRaw,false)
  assert.equal(view.observed.terminated,true)
})

test('worker exit with no active job rejects an already admitted save after input closes',async()=>{
  const view=await controller()
  view.command('title Accepted before worker exit');view.key('s');view.key('q')
  await Promise.resolve()
  assert.equal(view.process.stdin.listenerCount('keypress'),0)
  assert.equal(view.observed.requests.filter(job=>job.kind==='save').length,0)
  view.worker.emit('exit',1)
  await view.done
  assert.equal(view.observed.requests.filter(job=>job.kind==='save').length,0)
  assert.equal(view.observed.recovered.length,1)
  assert.equal(view.observed.recovered[0].project.title,'Accepted before worker exit')
  assert.equal(view.process.stdin.isRaw,false)
  assert.equal(view.observed.terminated,true)
})


async function primeWave(view) {
  view.command('import-wave /music/take.wav'); await flush()
  const job=view.observed.requests.find(job=>job.kind==='import-wave')
  view.worker.emit('message',{id:job.id,ok:true,result:imported(job.project)}); await flush()
  view.command('place asset-1 0'); await flush()
}

test('WAV preparation stays cancellable and a late result cannot launch playback',async()=>{
  const view=await controller();await primeWave(view)
  view.key('space');await flush()
  const request=view.observed.requests.find(job=>job.kind==='prepare-wave')
  assert.ok(request)
  view.key('space');await flush()
  assert.ok(view.observed.requests.some(job=>job.kind==='cancel'&&job.request===request.id))
  view.worker.emit('message',{id:request.id,ok:true,result:{path:'/owned-recovery/play-1/plan.json',format:'wave-arrangement'}})
  await flush();assert.equal(view.observed.players.length,0)
  view.key('q');await view.done
  assert.ok(view.observed.removed.includes('/owned-recovery/play-1'))
})

test('arrangement owns one player through pause, seek, resume and close cleanup',async()=>{
  const view=await controller();await primeWave(view)
  view.key('space');await flush()
  const request=view.observed.requests.find(job=>job.kind==='prepare-wave')
  view.worker.emit('message',{id:request.id,ok:true,result:{path:'/owned-recovery/play-1/plan.json',format:'wave-arrangement'}})
  await flush();const player=view.observed.players[0]
  assert.equal(player.options.format,'wave-arrangement')
  view.key('space');await flush();view.command('seek 2');await flush();view.key('space');await flush()
  assert.ok(player.commands.includes('pause'));assert.ok(player.commands.includes('resume'))
  assert.ok(player.commands.some(command=>Array.isArray(command)&&command[0]==='seek'&&command[1]===1.2))
  view.key('q');await flush()
  let returned=false;view.done.then(()=>{returned=true});await flush();assert.equal(returned,false)
  assert.ok(player.commands.includes('stop'));assert.ok(player.commands.includes('terminate'))
  assert.ok(!view.observed.removed.includes('/owned-recovery/play-1'))
  player.finish();await view.done
  assert.equal(view.observed.players.length,1);assert.equal(view.process.stdin.isRaw,false)
  assert.ok(view.observed.removed.includes('/owned-recovery/play-1'))
})

test('document mutation stops the admitted playback revision while cursor motion keeps it',async()=>{
  const view=await controller();await primeWave(view);view.key('space');await flush()
  const job=view.observed.requests.find(job=>job.kind==='prepare-wave')
  view.worker.emit('message',{id:job.id,ok:true,result:{path:'/owned-recovery/play-1/plan.json',format:'wave-arrangement'}})
  await flush();const player=view.observed.players[0]
  view.command('cursor 4');await flush();assert.ok(!player.commands.includes('stop'))
  view.command('title New revision');await flush();assert.ok(player.commands.includes('stop'))
  player.finish();view.key('q');await view.done
  assert.equal(view.observed.saved.at(-1).project.title,'New revision')
})

async function closeController(view) {
  view.abort.abort()
  for (const job of view.observed.requests.filter(job=>['prepare-wave','prepare-midi','prepare-vst','prepare-mixed','prepare-take','prepare-phrase','prepare-ump','import-ump','import-wave','import-midi','import-take'].includes(job.kind))) {
    view.worker.emit('message',{id:job.id,ok:false,cancelled:true,error:'Cancelled'})
  }
  for (const player of view.observed.players) player.finish()
  for (const take of view.observed.takes) take.finish()
  for (const phrase of view.observed.phrases) phrase.finish({changed:false})
  for (const ump of view.observed.umpEditors) ump.finish({changed:false})
  await view.done
}

for (const opening of ['shortcut', 'command']) {
  test(`open arrangement status owns edit, save, record and playback keys (${opening})`, async () => {
    const view = await controller()
    try {
      await primeWave(view)
      view.command('title Retained before reading'); await flush()
      const before = {
        requests: view.observed.requests.length,
        captures: view.observed.captures.length,
        players: view.observed.players.length,
      }
      if (opening === 'shortcut') view.key(undefined, '!')
      else view.command('status')

      for (const name of ['s', 'space', 'r', 'up', 'down', 'pageup', 'pagedown', 'home', 'end']) view.key(name)
      view.key(undefined, ':')
      view.key(undefined, 'title Must not be admitted')
      await flush()
      assert.equal(view.observed.requests.length, before.requests)
      assert.equal(view.observed.captures.length, before.captures)
      assert.equal(view.observed.players.length, before.players)

      // Return closes the reader, without dispatching the swallowed command.
      view.key('return'); view.command('save'); await flush()
      assert.equal(view.observed.saved.at(-1).project.title, 'Retained before reading')
      view.key('space'); await flush()
      assert.equal(view.observed.requests.at(-1).kind, 'prepare-wave')
    } finally { await closeController(view) }
  })
}

function instrumentFixture() {
  const bytes=Buffer.from('owned arrangement preset'),selection={plugin_path:'/chosen.vst3',plugin_name:null,preset_path:null,name:'Chosen'}
  const sound={kind:'vst',selection,preset:{data:bytes.toString('base64'),sha256:createHash('sha256').update(bytes).digest('hex')},instrument:{identifier:'chosen',version:'1'}}
  const asset={id:'asset-1',name:'Keys',kind:'midi',source:importMidiSource(midi())}
  let project=editArrangement(newArrangement(),{kind:'asset-add',asset})
  project=editorAPI.arrangementCommand(editorAPI.arrangementEditor(project),'place asset-1 0').editor.project
  return {project,sound,selection}
}
test('VST progress belongs only to the active preparation id and immutable project until its terminal reply',async()=>{
  const fixture=instrumentFixture()
  const project=editorAPI.arrangementSound(editorAPI.arrangementEditor(fixture.project),'asset-1',fixture.sound).project
  const view=await controller({project})
  const progress=(id,value)=>view.worker.emit('message',{kind:'progress',id,progress:value})
  try{
    view.command('output explicit-audio');await flush()
    view.key('space');await flush()
    const first=view.observed.requests.find(job=>job.kind==='prepare-vst')
    progress(first.id+1,{kind:'vst-render',completed:1,total:2})
    assert.equal(view.observed.transport.progress,undefined)
    progress(first.id,{kind:'vst-projection'})
    assert.deepEqual(view.observed.transport.progress,{kind:'vst-projection'})
    progress(first.id,{kind:'vst-render',completed:1,total:2})
    assert.deepEqual(view.observed.transport.progress,{kind:'vst-render',completed:1,total:2})
    assert.equal(view.observed.players.length,0)
    view.key('space');await flush() // Cancel while the worker still owns its cleanup.
    progress(first.id,{kind:'vst-mix',completed:2,total:2})
    assert.equal(view.observed.transport.kind,'stopped')
    assert.equal(view.observed.transport.progress,undefined)
    view.key('space');await flush()
    const second=view.observed.requests.filter(job=>job.kind==='prepare-vst').at(-1)
    progress(first.id,{kind:'vst-render',completed:2,total:2})
    assert.equal(view.observed.transport.progress,undefined)
    progress(second.id,{kind:'vst-render',completed:0,total:3})
    assert.equal(view.observed.transport.progress.total,3)
    view.command('title Different project');await flush()
    progress(second.id,{kind:'vst-mix',completed:3,total:3})
    assert.equal(view.observed.transport.kind,'stopped')
    view.key('space');await flush()
    const third=view.observed.requests.filter(job=>job.kind==='prepare-vst').at(-1)
    view.worker.emit('message',{id:third.id,ok:true,result:{path:'/owned-recovery/progress/plan.json',format:'wave-arrangement'}})
    await flush();await flush()
    assert.equal(view.observed.players.length,1)
    progress(third.id,{kind:'vst-mix',completed:99,total:99})
    assert.equal(view.observed.transport.kind,'playing')
    assert.equal(view.observed.transport.progress,undefined)
    view.command('stop');view.key('space');await flush()
    const fourth=view.observed.requests.filter(job=>job.kind==='prepare-vst').at(-1)
    assert.ok(fourth.id>third.id)
    progress(fourth.id,{kind:'vst-mix',completed:2,total:2})
    view.worker.emit('message',{id:fourth.id,ok:true,result:{path:'/owned-recovery/held-progress/plan.json',format:'wave-arrangement'}})
    await flush()
    // The preceding player still owns its close. A completed render cannot
    // remain current progress while that independent owner is draining.
    assert.equal(view.observed.players.length,1)
    assert.equal(view.observed.transport.kind,'preparing')
    assert.equal(view.observed.transport.progress,undefined)
    progress(fourth.id,{kind:'vst-render',completed:0,total:99})
    assert.equal(view.observed.transport.progress,undefined)
  }finally{await closeController(view)}
})
test('arrangement picker captures the selected asset sound and sends it to audio preparation; undo restores MIDI unchanged',async()=>{
  const fixture=instrumentFixture(),before=exportMidiSource(fixture.project.assets[0].source),view=await controller(fixture)
  try {
    view.command('output explicit-audio');await flush()
    view.key('i');await flush();view.key('return');await flush()
    assert.deepEqual(view.observed.sounds[0].selection,fixture.selection)
    view.observed.sounds[0].finish(fixture.sound);await flush();await flush()
    const prepared=view.observed.requests.find(job=>job.kind==='prepare-vst');assert.ok(prepared)
    assert.deepEqual(prepared.project.assets[0].source.sound,fixture.sound)
    assert.deepEqual(exportMidiSource(prepared.project.assets[0].source),before)
    view.worker.emit('message',{id:prepared.id,ok:false,error:'Fixture end'});await flush()
    view.command('undo');view.command('save');await flush()
    assert.equal(view.observed.saved.at(-1).project.assets[0].source.sound,undefined)
  } finally {await closeController(view)}
})
test('document edits and close retire a pending instrument capture without adopting a late sound',async()=>{
  for(const action of ['edit','close']){
    const fixture=instrumentFixture(),view=await controller(fixture)
    try{
      view.key('i');await flush();view.key('return');await flush()
      const capture=view.observed.sounds[0];assert.ok(capture)
      if(action==='edit'){view.command('title Retained edit');await flush()}
      else{view.key('q');await flush()}
      assert.ok(capture.cancelled>0)
      capture.finish(fixture.sound);await flush();await flush()
      assert.equal(view.observed.requests.filter(job=>job.kind==='prepare-vst').length,0)
      if(action==='edit'){view.command('save');await flush()}
      assert.equal(view.observed.saved.at(-1).project.assets[0].source.sound,undefined)
      if(action==='edit')assert.equal(view.observed.saved.at(-1).project.title,'Retained edit')
    }finally{await closeController(view)}
  }
})
test('explicit MIDI selection cannot route a WAV arrangement to default audio; choosing audio clears MIDI bindings',async()=>{
  const view=await controller()
  try {
    view.command('import-wave /music/take.wav');await flush();const importedJob=view.observed.requests.find(job=>job.kind==='import-wave')
    view.worker.emit('message',{id:importedJob.id,ok:true,result:imported(importedJob.project)});await flush()
    view.command('place asset-1 0');view.command('midi-output 42');view.key('space');await flush()
    assert.equal(view.observed.requests.filter(job=>job.kind==='prepare-wave'||job.kind==='prepare-midi').length,0)
    view.command('output explicit-audio');view.key('space');await flush()
    const job=view.observed.requests.find(job=>job.kind==='prepare-wave');assert.ok(job)
    view.worker.emit('message',{id:job.id,ok:true,result:{path:'/owned-recovery/play-1/plan.json',format:'wave-arrangement'}});await flush()
    assert.equal(view.observed.players[0].options.output,'explicit-audio')
    assert.equal(view.observed.players[0].options.midiOutput,undefined)
  } finally { await closeController(view) }
})
test('MIDI asset bindings survive prepare and own pause/seek/resume; route changes stop the admitted owner',async()=>{
  const view=await controller()
  try {
    view.command('import-midi /music/take.mid');await flush();const job=view.observed.requests.find(job=>job.kind==='import-midi')
    const asset={id:'asset-1',name:'Keys',kind:'midi',source:importMidiSource(midi())}
    view.worker.emit('message',{id:job.id,ok:true,result:{project:editArrangement(job.project,{kind:'asset-add',asset}),asset:asset.id}});await flush()
    view.command('place asset-1 0');view.command('output explicit-audio');view.key('space');await flush()
    assert.equal(view.observed.requests.filter(job=>job.kind==='prepare-midi').length,0)
    const vst=view.observed.requests.find(job=>job.kind==='prepare-vst');assert.ok(vst)
    view.worker.emit('message',{id:vst.id,ok:false,error:'Choose a VST sound'});await flush()
    view.command('midi-port asset-1 7 42');view.key('space');await flush()
    const prepared=view.observed.requests.find(job=>job.kind==='prepare-midi');assert.ok(prepared)
    assert.deepEqual(prepared.portBindings,[{asset:'asset-1',port:7,destination:'42'}])
    view.worker.emit('message',{id:prepared.id,ok:true,result:{path:'/owned-recovery/play-2/plan.json',format:'midi-arrangement',midiOutput:'42',bindings:[{port:0,destination:'42'}]}});await flush()
    const player=view.observed.players[0];assert.equal(player.options.midiOutput,'42');assert.equal(player.options.output,undefined)
    assert.deepEqual(player.options.midiBindings,[{port:0,destination:'42'}])
    view.key('space');await flush();view.command('seek .5');await flush();view.key('space');await flush()
    assert.deepEqual(player.commands,['pause',['seek',.3],'resume'])
    view.command('midi-output 43');await flush();assert.ok(player.commands.includes('stop'))
  } finally { await closeController(view) }
})

async function primeMixed(view) {
  await primeWave(view)
  view.command('import-midi /music/keys.mid'); await flush()
  const job=view.observed.requests.find(job=>job.kind==='import-midi')
  const asset={id:'asset-2',name:'Keys',kind:'midi',source:importMidiSource(midi())}
  view.worker.emit('message',{id:job.id,ok:true,result:{project:editArrangement(job.project,{kind:'asset-add',asset}),asset:asset.id}}); await flush()
  view.command('place asset-2 0'); await flush()
  view.command('mixed-output explicit-audio');view.command('midi-port asset-2 7 42'); await flush()
}
test('mixed controller pins paired outputs and owns one player through pause, seek, resume and output replacement',async()=>{
  const view=await controller()
  try {
    await primeMixed(view);view.key('space');await flush()
    const job=view.observed.requests.find(job=>job.kind==='prepare-mixed');assert.ok(job)
    assert.equal(job.output,'explicit-audio');assert.deepEqual(job.portBindings,[{asset:'asset-2',port:7,destination:'42'}])
    const result={path:'/owned-recovery/play-mixed/plan.json',format:'mixed-arrangement',midiOutput:'42',bindings:[{port:0,destination:'42'}]}
    view.worker.emit('message',{id:job.id,ok:true,result});await flush()
    const player=view.observed.players[0]
    assert.equal(player.options.output,'explicit-audio');assert.equal(player.options.midiOutput,'42');assert.equal(player.options.format,'mixed-arrangement')
    view.key('space');await flush();view.command('seek .5');await flush();view.key('space');await flush()
    assert.deepEqual(player.commands,['pause',['seek',.3],'resume'])
    view.command('midi-output 43');await flush();assert.ok(player.commands.includes('stop'))
    player.finish();view.key('space');await flush()
    const next=view.observed.requests.filter(job=>job.kind==='prepare-mixed').at(-1)
    assert.equal(next.output,'explicit-audio');assert.equal(next.midiOutput,'43');assert.deepEqual(next.portBindings,[])
  } finally { await closeController(view) }
})
test('mixed preparation cancellation refuses a late combined plan and cleans its complete source root',async()=>{
  const view=await controller()
  try {
    await primeMixed(view);view.key('space');await flush()
    const job=view.observed.requests.find(job=>job.kind==='prepare-mixed');assert.ok(job)
    view.command('stop');await flush()
    assert.ok(view.observed.requests.some(value=>value.kind==='cancel'&&value.request===job.id))
    view.worker.emit('message',{id:job.id,ok:true,result:{path:'/owned-recovery/mixed-late/plan.json',format:'mixed-arrangement',midiOutput:'42',bindings:[{port:0,destination:'42'}]}})
    await flush();assert.equal(view.observed.players.length,0)
    assert.ok(view.observed.removed.includes('/owned-recovery/mixed-late'))
  } finally { await closeController(view) }
})

async function primeCapture(view, assemble = (project, asset) => ({ project, asset: asset.id })) {
  view.command('import-take /music/My  capture');await flush()
  const job=view.observed.requests.find(job=>job.kind==='import-take')
  assert.equal(job.path,'/music/My  capture')
  const asset={id:'capture-1',name:'Take',kind:'capture',parts:Object.fromEntries(['manifest','audio','audioBlocks','midi'].map((role,index)=>{
    const sha256=String(index+1).repeat(64);return [role,{file:`assets/${sha256}.${role==='audio'?'wav':'capture'}`,sha256}]
  })),midiTime:{first:'200',last:'200'},manifest:{schemaVersion:1,state:'recorded',failure:null,audio:'audio.wav',audioBlocks:'audio-blocks.jsonl',midi:'midi.ump.jsonl',
    sampleRate:48000,channels:1,audioFrames:'4800',midiPacketCount:'1',input:{id:'audio',name:'Interface'},midiSources:[{id:'keys',name:'Keys'}],
    clock:{kind:'mach-host-time',numer:1,denom:1,requestedStart:'100',firstAudioHostTime:'200'}}}
  view.worker.emit('message',{id:job.id,ok:true,result:assemble(editArrangement(job.project,{kind:'asset-add',asset}),asset)});await flush()
  return asset
}
test('Stop retires an issued capture derivation before a late successful result can enter the document', async () => {
  const view = await controller()
  try {
    await primeWave(view); await primeCapture(view)
    view.command('capture-midi capture-1'); await flush()
    const job = view.observed.requests.find(job => job.kind === 'capture-midi')
    assert.ok(job)
    view.command('stop'); await flush()
    assert.ok(view.observed.requests.some(value => value.kind === 'cancel' && value.request === job.id))
    view.worker.emit('message', { id: job.id, ok: true, result: importPhraseDocument(job.project, importMidiSource(midi())) })
    await flush()
    view.command('save'); await flush()
    assert.deepEqual(view.observed.saved.at(-1).project, job.project)
  } finally { await closeController(view) }
})

test('Stop in the same admitted input batch prevents a queued capture derivation from opening', async () => {
  const view = await controller()
  try {
    await primeWave(view); await primeCapture(view)
    view.command('capture-midi capture-1'); view.command('stop'); await flush()
    assert.equal(view.observed.requests.some(job => job.kind === 'capture-midi'), false)
    view.command('save'); await flush()
    assert.equal(view.observed.saved.at(-1).project.assets.some(asset => asset.kind === 'midi'), false)
  } finally { await closeController(view) }
})

test('selected capture cut remains bound to its region and cursor through derivation and independent placement', async () => {
  const view = await controller()
  try {
    await primeWave(view); await primeCapture(view)
    view.command('region capture-1 4 100 1000 3'); view.command('cursor 7'); await flush()
    view.command('capture-midi-region'); await flush()
    const job = view.observed.requests.find(job => job.kind === 'capture-midi-region')
    assert.deepEqual(job.cut, { offset: '100', extent: '1000' }); assert.equal(job.asset, 'capture-1')
    assert.equal(job.tick, 6720)
    const result = importPhraseDocument(job.project, importMidiSource(midi()))
    view.worker.emit('message', { id: job.id, ok: true, result }); await flush()
    view.key('return'); view.command('save'); await flush()
    const saved = view.observed.saved.at(-1).project
    assert.deepEqual(saved.clips[0], job.project.clips[0])
    assert.equal(saved.clips.at(-1).position, 6720)
    assert.equal(saved.clips.at(-1).asset, result.asset)
  } finally { await closeController(view) }
})

const nativeUmpPackets = () => [{ kind: 'midi', protocol: 2, timestampOrigin: 'packet', hostTime: '200', source: 'keys', words: [0x40903c00, 0x90000000] }]
test('native UMP child returns only its overlay and creates an independently selected capture asset', async () => {
  const view = await controller()
  try {
    const asset = await primeCapture(view)
    view.command('tempo 137.1'); await flush()
    view.command('edit-ump'); await flush()
    const job = view.observed.requests.find(job => job.kind === 'prepare-ump')
    view.worker.emit('message', { id: job.id, ok: true, result: { asset, packets: nativeUmpPackets() } }); await flush()
    const child = view.observed.umpEditors[0]
    assert.equal(child.options.tempo, 137.1)
    const ump = { schemaVersion: 1, midiSha256: asset.parts.midi.sha256, notes: [{ packet: 0, word: 0, pitch: 30976, velocity: 0 }] }
    child.finish({ changed: true, asset: { ...asset, ump } }); await flush()
    const imported = view.observed.requests.find(job => job.kind === 'import-ump')
    assert.deepEqual(imported.ump, ump); assert.equal(imported.asset, asset.id)
    const variant = { ...asset, id: 'capture-2', name: 'Native variant', ump }
    view.worker.emit('message', { id: imported.id, ok: true, result: { project: editArrangement(imported.project, { kind: 'asset-add', asset: variant }), asset: variant.id } }); await flush()
    view.command('place capture-2 4'); view.command('save'); await flush()
    const saved = view.observed.saved.at(-1).project
    assert.deepEqual(saved.assets[0], asset); assert.deepEqual(saved.assets[1].ump, ump)
    assert.equal(saved.clips.at(-1).position, 3840); assert.equal(saved.clips.at(-1).asset, 'capture-2')
  } finally { await closeController(view) }
})

for (const boundary of ['worker-before-return', 'worker-during-import', 'worker-after-import-reply', 'import-refused']) test(`native UMP draft survives ${boundary} without claiming source verification`, async () => {
  const view = await controller()
  try {
    const asset = await primeCapture(view), packets = nativeUmpPackets()
    view.command('edit-ump'); await flush()
    const prepared = view.observed.requests.find(job => job.kind === 'prepare-ump')
    view.worker.emit('message', { id: prepared.id, ok: true, result: { asset, packets } }); await flush()
    const ump = { schemaVersion: 1, midiSha256: asset.parts.midi.sha256, notes: [{ packet: 0, word: 0, pitch: 30976, velocity: 0 }] }
    if (boundary === 'worker-before-return') view.worker.emit('error', new Error('Worker closed with edited child'))
    view.observed.umpEditors[0].finish({ changed: true, asset: { ...asset, ump } }); await flush()
    if (boundary !== 'worker-before-return') {
      const imported = view.observed.requests.find(job => job.kind === 'import-ump'); assert.ok(imported)
      if (boundary === 'worker-during-import') view.worker.emit('error', new Error('Worker closed during verification'))
      else if (boundary === 'import-refused') view.worker.emit('message', { id: imported.id, ok: false, error: 'Source verification unavailable' })
      else {
        const draft = editorAPI.arrangementUmpDraft(editorAPI.arrangementEditor(imported.project), { asset, packets }, ump)
        view.worker.emit('message', { id: imported.id, ok: true, result: { project: draft.project, asset: draft.asset } })
        view.worker.emit('error', new Error('Worker closed after reply'))
      }
      await flush()
    }
    view.key('q'); await view.done
    const retained = (view.observed.recovered.at(-1) ?? view.observed.saved.at(-1)).project
    assert.deepEqual(retained.assets[0], asset)
    assert.deepEqual(retained.assets.at(-1).ump, ump)
    assert.notEqual(retained.assets.at(-1).id, asset.id)
    assert.equal(retained.assets.length, 2)
    assert.equal(view.process.stdin.listenerCount('keypress'), 0)
  } finally { await closeController(view) }
})

test('implicit native UMP editing retains its admitted source through recording attachment', async () => {
  const view = await controller()
  try {
    await primeWave(view)
    const original = await primeCapture(view)
    view.command('input audio'); view.command('play'); await flush()
    const prep = view.observed.requests.find(job => job.kind === 'prepare-wave')
    view.worker.emit('message', { id: prep.id, ok: true, result: { path: '/owned/backing/plan.json', format: 'wave-arrangement' } }); await flush()
    view.observed.players[0].handle.recordingEpoch = async () => ({ kind: 'playing', loop: false, duration: 10,
      device: { id: 'audio', outputs: 2 }, clock: { kind: 'mach-host-time', anchor: '100', position: 0, numer: 1, denom: 1 } })
    view.command('record'); await flush()
    const capture = view.observed.captures[0]; assert.ok(capture)
    view.command('edit-ump'); await flush(); assert.ok(capture.stops > 0)
    capture.finish({ manifest: original.manifest }); await flush()
    const job = view.observed.requests.find(job => job.kind === 'attach-recording')
    const asset = { ...original, id: 'capture-2', name: 'New recording' }
    const attached = attachRecordedTake(job.project, { project: editArrangement(job.project, { kind: 'asset-add', asset }), asset: asset.id }, job.epoch)
    view.worker.emit('message', { id: job.id, ok: true, result: attached }); await flush()
    const prepared = view.observed.requests.find(job => job.kind === 'prepare-ump')
    assert.equal(prepared.asset, original.id)
    assert.deepEqual(prepared.project, attached.project)
    view.observed.players[0].finish()
    view.worker.emit('message', { id: prepared.id, ok: true, result: { asset: original, packets: [] } }); await flush()
    assert.equal(view.observed.umpEditors[0].options.asset.id, original.id)
    view.observed.umpEditors[0].finish({ changed: false }); await flush()
  } finally {
    for (const capture of view.observed.captures) capture.finish()
    for (const job of view.observed.requests.filter(job => job.kind === 'attach-recording')) view.worker.emit('message', { id: job.id, ok: false, error: 'Fixture closed' })
    await closeController(view)
  }
})

test('Worker failure during native UMP monitor retirement keeps one parent input owner', async () => {
  const view = await controller()
  try {
    const asset = await primeCapture(view)
    view.command('input input'); view.command('monitor output'); await flush()
    const monitor = view.observed.monitors.at(-1)
    view.command('edit-ump'); await flush()
    const job = view.observed.requests.find(job => job.kind === 'prepare-ump')
    view.worker.emit('message', { id: job.id, ok: true, result: { asset, packets: [] } }); await flush()
    view.worker.emit('error', new Error('Worker closed during monitor retirement'))
    monitor.finish({ state: 'monitored' }); await flush()
    assert.equal(view.observed.umpEditors.length, 0)
    assert.equal(view.process.stdin.listenerCount('keypress'), 1)
    view.command('title Retained after Worker failure'); await flush()
    view.key('q')
    for (const monitor of view.observed.monitors) monitor.finish({ state: 'monitored' })
    await view.done
    assert.equal(view.observed.recovered.length, 1)
    assert.equal(view.observed.recovered[0].project.title, 'Retained after Worker failure')
  } finally {
    for (const monitor of view.observed.monitors) monitor.finish({ state: 'monitored' })
    await closeController(view)
  }
})

test('closing during monitor retirement prevents a late native UMP child from opening', async () => {
  const view = await controller()
  try {
    const asset = await primeCapture(view)
    view.command('input input'); view.command('monitor output'); await flush()
    const monitor = view.observed.monitors.at(-1)
    view.command('edit-ump'); await flush()
    const job = view.observed.requests.find(job => job.kind === 'prepare-ump')
    view.worker.emit('message', { id: job.id, ok: true, result: { asset, packets: [] } }); await flush()
    view.key('q'); monitor.finish({ state: 'monitored' }); await view.done
    assert.equal(view.observed.umpEditors.length, 0)
    assert.equal(view.observed.requests.filter(job => job.kind === 'import-ump').length, 0)
  } finally { await closeController(view) }
})

test('captured-region commands persist typed bounds and select paired preparation with complete project ownership',async()=>{
  const view=await controller()
  try {
    await primeWave(view);await primeCapture(view)
    view.command('place capture-1 0');await flush()
    assert.equal(view.observed.takes.length,0)
    view.command('trim-time .0000001 .05');view.command('repeat 2000000');view.command('duplicate 8');view.command('undo');view.command('redo')
    view.command('save');await flush()
    const project=view.observed.saved.at(-1).project,captured=project.clips.filter(clip=>clip.asset==='capture-1')
    assert.equal(captured.length,2);assert.deepEqual(captured.map(clip=>[clip.offset,clip.extent,clip.repeat]),[['100','50000000',2000000],['100','50000000',2000000]])
    assert.equal(project.lanes.find(lane=>lane.id===captured[0].lane).kind,'capture')
    const before=view.observed.requests.length;view.key('space');await flush()
    assert.equal(view.observed.requests.length,before,'no preparation or player can omit audible capture data')
    assert.equal(view.observed.players.length,0)
    view.command('mixed-output audio');view.command('midi-source capture-1 keys 42');view.key('space');await flush()
    const paired=view.observed.requests.at(-1);assert.equal(paired.kind,'prepare-capture')
    assert.deepEqual(paired.sourceBindings,[{asset:'capture-1',source:'keys',destination:'42'}]);assert.deepEqual(paired.project,project)
    view.command('stop');await flush()
    view.worker.emit('message',{id:paired.id,ok:true,result:{path:'/owned-recovery/paired-late/plan.json',format:'capture-arrangement',midiOutput:'42',bindings:[{port:0,destination:'42'}]}});await flush()
    assert.equal(view.observed.players.length,0);assert.ok(view.observed.removed.includes('/owned-recovery/paired-late'))
    view.command('mute');view.key('space');await flush()
    const prepare=view.observed.requests.at(-1);assert.equal(prepare.kind,'prepare-wave')
    assert.equal(prepare.project.lanes.find(lane=>lane.kind==='capture').muted,true)
    view.worker.emit('message',{id:prepare.id,ok:false,cancelled:true,error:'Cancelled'});await flush()
  } finally {await closeController(view)}
})
test('terminal Enter bytes open the selected captured source viewer',async()=>{
  const view=await controller()
  try {
    // The harness stubs the TUI's decoder; the real one turns raw terminal bytes into its keypress events.
    emitKeypressEvents(view.process.stdin)
    await primeCapture(view)
    view.process.stdin.emit('data',Buffer.from('\r'));await flush()
    const job=view.observed.requests.find(job=>job.kind==='prepare-take')
    assert.equal(job.asset,'capture-1')
    view.worker.emit('message',{id:job.id,ok:true,result:{directory:'/owned-recovery/take-1'}});await flush()
    assert.equal(view.observed.takes.length,1)
  } finally {await closeController(view)}
})
test('the key hint names what Enter does for the selected asset kind',async()=>{
  const view=await controller()
  try {
    let frame=''
    view.process.stdout.write=text=>{frame=text}
    await primeWave(view);await primeCapture(view)
    view.command('asset capture-1');await flush();await flush()
    assert.match(frame,/Enter:open source/);assert.doesNotMatch(frame,/Enter:place/)
    view.command('asset asset-1');await flush();await flush()
    assert.match(frame,/Enter:place/);assert.doesNotMatch(frame,/Enter:open source/)
  } finally {await closeController(view)}
})
test('captured source viewer waits for playback, borrows input and returns ownership before removing its snapshot',async()=>{
  const view=await controller()
  try {
    await primeWave(view);view.key('space');await flush()
    const play=view.observed.requests.find(job=>job.kind==='prepare-wave')
    view.worker.emit('message',{id:play.id,ok:true,result:{path:'/owned-recovery/play/plan.json',format:'wave-arrangement'}});await flush()
    const player=view.observed.players[0];await primeCapture(view)
    view.key('return');await flush()
    const job=view.observed.requests.find(job=>job.kind==='prepare-take')
    assert.equal(job.asset,'capture-1');assert.ok(player.commands.includes('stop'))
    view.worker.emit('message',{id:job.id,ok:true,result:{directory:'/owned-recovery/take-1'}});await flush()
    assert.equal(view.observed.takes.length,0)
    player.finish();await flush()
    const take=view.observed.takes[0]
    assert.equal(take.options.directory,'/owned-recovery/take-1');assert.equal(take.options.embedded,true)
    assert.equal(take.options.exportRoot,'/synthetic/exports');assert.equal(take.options.root,'/synthetic/recordings')
    assert.equal(view.process.stdin.listenerCount('keypress'),0)
    view.command('title Not admitted by parent');await flush()
    assert.ok(!view.observed.removed.includes(take.options.directory))
    take.finish();await flush()
    assert.equal(view.process.stdin.listenerCount('keypress'),1)
    assert.ok(view.observed.removed.includes(take.options.directory))
    view.command('title Returned');await flush();view.key('q');await view.done
    assert.equal(view.observed.saved.at(-1).project.title,'Returned')
  } finally {await closeController(view)}
})
test('root cancellation aborts the take owner and drains it before deleting sources or restoring raw input',async()=>{
  const view=await controller()
  try {
    await primeCapture(view);view.command('open-take');await flush()
    const job=view.observed.requests.find(job=>job.kind==='prepare-take')
    view.worker.emit('message',{id:job.id,ok:true,result:{directory:'/owned-recovery/take-2'}});await flush()
    const take=view.observed.takes[0];let done=false;view.done.then(()=>{done=true})
    view.abort.abort();await flush()
    assert.equal(take.options.signal.aborted,true);assert.equal(done,false)
    assert.ok(!view.observed.removed.includes(take.options.directory));assert.equal(view.process.stdin.isRaw,true)
    take.finish();await view.done
    assert.ok(view.observed.removed.includes(take.options.directory));assert.equal(view.process.stdin.isRaw,false)
    assert.equal(view.process.stdin.listenerCount('keypress'),0)
  } finally {await closeController(view)}
})
test('cancelled take preparation cannot open a late snapshot and removes its owned copy',async()=>{
  const view=await controller()
  try {
    await primeCapture(view);view.command('open-take');await flush()
    const job=view.observed.requests.find(job=>job.kind==='prepare-take')
    view.command('stop');await flush()
    assert.ok(view.observed.requests.some(value=>value.kind==='cancel'&&value.request===job.id))
    view.worker.emit('message',{id:job.id,ok:true,result:{directory:'/owned-recovery/take-late'}});await flush()
    assert.equal(view.observed.takes.length,0);assert.ok(view.observed.removed.includes('/owned-recovery/take-late'))
  } finally {await closeController(view)}
})
test('Save As retains all captured parts in redo history before moving the project source root',async()=>{
  const view=await controller()
  try {
    const asset=await primeCapture(view);view.command('undo');await flush()
    view.command('save-as /moved/song.json');await flush()
    const save=view.observed.saved.at(-1)
    assert.equal(save.project.assets.length,0);assert.equal(save.retainedAssets.length,1)
    assert.deepEqual(save.retainedAssets[0].parts,asset.parts)
    view.command('redo');view.command('open-take');await flush()
    const job=view.observed.requests.find(job=>job.kind==='prepare-take')
    assert.equal(job.sourceRoot,'/moved');assert.deepEqual(job.project.assets[0],asset)
    view.worker.emit('message',{id:job.id,ok:false,cancelled:true,error:'Cancelled'});await flush()
  } finally {await closeController(view)}
})

test('already admitted take requests wait for the current leaf lifetime, including a delayed save between them',async()=>{
  const view=await controller({holdSave:true})
  try {
    await primeCapture(view)
    view.command('open-take');view.command('save');view.command('open-take');await flush()
    const first=view.observed.requests.find(job=>job.kind==='prepare-take'),save=view.observed.requests.find(job=>job.kind==='save')
    assert.ok(first&&save)
    view.worker.emit('message',{id:first.id,ok:true,result:{directory:'/owned-recovery/take-first'}});await flush()
    assert.equal(view.observed.takes.length,1)
    view.worker.emit('message',{id:save.id,ok:true,result:'revision'});await flush()
    assert.equal(view.observed.requests.filter(job=>job.kind==='prepare-take').length,1)
    const prior=view.observed.takes[0]
    assert.equal(prior.options.signal.aborted,false);assert.equal(view.observed.takes.length,1)
    assert.ok(!view.observed.removed.includes(prior.options.directory))
    prior.finish();await flush()
    const second=view.observed.requests.filter(job=>job.kind==='prepare-take')[1];assert.ok(second)
    view.worker.emit('message',{id:second.id,ok:true,result:{directory:'/owned-recovery/take-second'}});await flush()
    assert.equal(view.observed.takes.length,2)
    const current=view.observed.takes[1]
    assert.equal(current.options.signal.aborted,false);assert.equal(view.process.stdin.listenerCount('keypress'),0)
    assert.ok(view.observed.removed.includes(prior.options.directory))
    view.abort.abort();await flush();assert.equal(current.options.signal.aborted,true)
    current.finish();await view.done
    assert.equal(view.process.stdin.listenerCount('keypress'),0)
  } finally {
    for(const job of view.observed.requests.filter(job=>job.kind==='save'))view.worker.emit('message',{id:job.id,ok:true,result:'revision'})
    await closeController(view)
  }
})


test('ordinary paired capture play passes source bindings and drains native playback before removing its private snapshots',async()=>{
  const view=await controller()
  try {
    await primeCapture(view);view.command('place capture-1 0');view.command('mixed-output selected-audio');view.command('midi-source capture-1 keys -42');view.key('space');await flush()
    const prepare=view.observed.requests.find(job=>job.kind==='prepare-capture');assert.ok(prepare)
    assert.deepEqual(prepare.sourceBindings,[{asset:'capture-1',source:'keys',destination:'-42'}])
    view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned-recovery/paired/plan.json',format:'capture-arrangement',midiOutput:'-42',bindings:[{port:0,destination:'-42'}]}});await flush()
    const player=view.observed.players[0];assert.equal(player.options.format,'capture-arrangement');assert.equal(player.options.output,'selected-audio')
    assert.deepEqual(player.options.midiBindings,[{port:0,destination:'-42'}])
    view.command('stop');await flush();assert.ok(player.commands.includes('stop'));assert.ok(!view.observed.removed.includes('/owned-recovery/paired'))
    player.finish();await flush();assert.ok(view.observed.removed.includes('/owned-recovery/paired'))
  } finally {await closeController(view)}
})


test('ordinary hybrid TUI playback retains every audible lane and both selected stream protocols',async()=>{
  const view=await controller()
  try {
    await primeMixed(view);await primeCapture(view);view.command('place capture-1 0')
    view.command('midi-output 42');view.command('mixed-output audio');view.command('midi-port asset-2 7 43');view.command('midi-source capture-1 keys 44');view.key('space');await flush()
    const prepare=view.observed.requests.find(job=>job.kind==='prepare-capture');assert.ok(prepare)
    assert.equal(prepare.project.clips.length,3);assert.equal(prepare.midiOutput,'42')
    assert.deepEqual(prepare.portBindings,[{asset:'asset-2',port:7,destination:'43'}])
    const bindings=[{port:0,destination:'43',protocol:1},{port:1,destination:'44',protocol:2}]
    view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned-recovery/hybrid/plan.json',format:'hybrid-arrangement',midiOutput:'43',bindings}});await flush()
    const player=view.observed.players[0];assert.equal(player.options.format,'hybrid-arrangement');assert.deepEqual(player.options.midiBindings,bindings)
    view.command('stop');await flush();assert.ok(player.commands.includes('stop'));assert.ok(!view.observed.removed.includes('/owned-recovery/hybrid'))
    player.finish();await flush();assert.ok(view.observed.removed.includes('/owned-recovery/hybrid'))
  }finally{await closeController(view)}
})

test('recording finalization owns transport mutation, imports once, and preserves failed takes',async()=>{
 const view=await controller();await primeWave(view)
 view.command('input interface');view.command('midi-input keys');view.key('space');await flush()
 const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/play/plan.json',format:'wave-arrangement'}});await flush()
 view.command('record');await flush()
 const capture=view.observed.captures[0],player=view.observed.players[0]
 assert.equal(capture.options.input,'interface');assert.equal(capture.options.midi,'keys')
 view.key('space');await flush()
 assert.ok(capture.stops>0);assert.ok(!player.commands.includes('pause'))
 capture.finish({});await flush()
 const attach=view.observed.requests.find(job=>job.kind==='attach-recording')
 assert.ok(attach);assert.equal(attach.epoch.clock.anchor,'9007199254740993123')
 view.worker.emit('message',{id:attach.id,ok:false,error:'Disk write failed'});await flush()
 assert.ok(player.commands.includes('pause'))
 assert.ok(!view.observed.removed.includes(capture.options.directory))
 view.key('q');await flush();player.finish();await view.done
 assert.equal(view.process.stdin.isRaw,false)
})

test('closing an opening recording cannot open late inputs or lose admitted edits',async()=>{
 let release
 const pending=new Promise(resolve=>{release=resolve})
 const view=await controller({mkdir:()=>pending});await primeWave(view)
 view.command('input interface');view.key('space');await flush()
 const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/play/plan.json',format:'wave-arrangement'}});await flush()
 view.command('record');await flush();view.key('q');await flush()
 assert.equal(view.observed.captures.length,0);assert.equal(view.observed.terminated,false)
 release();await flush();view.observed.players[0].finish();await view.done
 assert.equal(view.observed.captures.length,0);assert.equal(view.process.stdin.isRaw,false)
})


test('explicit audio monitoring transfers one input owner into recording and back, then drains on exit', async () => {
 const view=await controller(); await primeWave(view)
 view.command('input interface'); view.command('monitor headphones'); await flush()
 const monitor=view.observed.monitors[0]; assert.ok(monitor)
 assert.equal(monitor.options.input,'interface'); assert.equal(monitor.options.monitorOutput,'headphones')
 view.key('space'); await flush()
 const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/play/plan.json',format:'wave-arrangement'}}); await flush()
 view.command('record'); await flush()
 assert.ok(monitor.stops>0); assert.equal(view.observed.captures.length,0)
 monitor.finish({state:'monitored'}); await flush()
 const captured=view.observed.captures[0]; assert.equal(captured.options.monitorOutput,'headphones')
 assert.equal(view.observed.monitors.length,1)
 view.command('record-stop'); await flush(); assert.ok(captured.stops>0)
 captured.finish({}); await flush()
 const attach=view.observed.requests.find(job=>job.kind==='attach-recording'); assert.ok(attach)
 view.worker.emit('message',{id:attach.id,ok:false,error:'Retained failure'}); await flush()
 const restored=view.observed.monitors[1]; assert.ok(restored)
 let ended=false;view.done.then(()=>{ended=true});view.key('q');await flush()
 assert.ok(restored.stops>0);assert.equal(ended,false)
 restored.finish({state:'monitored'});view.observed.players[0].finish();await view.done
 assert.equal(view.process.stdin.isRaw,false);assert.equal(view.process.stdin.listenerCount('keypress'),0)
})

test('monitor output replacement waits for old close, cancellation opens no later input, and failed routes stay off', async () => {
 const view=await controller()
 view.command('input first');view.command('monitor first-output');await flush()
 const first=view.observed.monitors[0]
 view.command('monitor second-output');await flush();assert.ok(first.stops>0);assert.equal(view.observed.monitors.length,1)
 first.finish({state:'monitored'});await flush()
 const second=view.observed.monitors[1];assert.equal(second.options.monitorOutput,'second-output')
 second.reject(new Error('selected output removed'));await flush()
 view.command('title keep edit');await flush();assert.equal(view.observed.monitors.length,2)
 view.command('monitor third-output');await flush();const third=view.observed.monitors[2];assert.ok(third)
 view.command('input later');await flush();assert.ok(third.stops>0)
 view.key('q');await flush();third.finish({state:'monitored'});await view.done
 assert.equal(view.observed.monitors.length,3);assert.equal(view.process.stdin.isRaw,false)
})


test('live route replacement reconfigures one owner while preserving independent route selections',async()=>{
 const view=await controller()
 view.command('midi-monitor 10 42 4 6');await flush()
 const first=view.observed.live[0];assert.deepEqual(first.options.routes,[{key:'10:42',source:'10',destination:'42',scope:{kind:'channels',channels:[{group:3,channel:5}]}}])
 view.command('midi-monitor 11 43');await flush()
 // (A): the running owner is reconfigured in place; it is never settled and reopened.
 assert.equal(first.stops,0);assert.equal(view.observed.live.length,1)
 const change=view.observed.liveAttempts.at(-1)
 assert.deepEqual(change.routes.map(route=>route.key),['10:42','11:43'])
 let ended=false;view.done.then(()=>{ended=true});view.key('q');await flush();assert.ok(first.stops>0);assert.equal(ended,false)
 first.finish({});await view.done;assert.equal(view.process.stdin.isRaw,false)
})
test('new backing waits for live close and claims admission; live monitor changes do not finalize recording',async()=>{
 const claims=[{destination:'42',scope:{kind:'channels',channels:[{group:0,channel:0}]}}]
 const view=await controller({backingClaims:claims});await primeWave(view)
 view.command('midi-monitor 10 42 1 2');await flush();const first=view.observed.live[0]
 view.command('input interface');view.key('space');await flush()
 const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/play/plan.json',format:'wave-arrangement'}});await flush()
 assert.ok(first.stops>0);assert.equal(view.observed.players.length,0)
 first.finish({});await flush();const active=view.observed.live[1]
 assert.deepEqual(active.options.reserved,claims);assert.equal(view.observed.players.length,1)
 view.command('record');await flush();const capture=view.observed.captures[0];assert.ok(capture)
 view.command('midi-monitor off');await flush();assert.equal(capture.stops,0);assert.ok(active.stops>0)
 active.finish({});await flush();view.command('record-stop');await flush();capture.finish({});await flush()
 const attach=view.observed.requests.find(job=>job.kind==='attach-recording');view.worker.emit('message',{id:attach.id,ok:false,error:'retained take'})
 view.key('q');await flush();view.observed.players[0].finish();await view.done
})


test('backing plan survives process closure while its native ownership inspection is admitted',async()=>{
 let release;const inspected=new Promise(resolve=>{release=resolve})
 const view=await controller({inspect:()=>inspected});await primeWave(view);view.key('space');await flush()
 const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/retained/plan.json',format:'wave-arrangement'}});await flush()
 const player=view.observed.players[0];view.command('midi-monitor 10 42');await flush();assert.equal(view.observed.claims.length,1)
 player.finish();await flush();assert.ok(!view.observed.removed.includes('/owned/retained'));assert.equal(view.observed.live.length,0)
 release();await flush();assert.equal(view.observed.live.length,1);assert.ok(view.observed.removed.includes('/owned/retained'))
 view.key('q');await flush();view.observed.live[0].finish({});await view.done
})

for(const conflict of [false,true])test(`live owner ${conflict?'refuses an overlapping route while keeping the rest':'admits a disjoint route in place'}`,async()=>{
 const claims=[{destination:'42',scope:{kind:'channels',channels:[{group:0,channel:0}]}}]
 const view=await controller({backingClaims:claims,admitLive({routes,reserved}){
  // The native admission seam refuses exactly the physical overlap supplied to it.
  if(reserved.length&&routes.some(route=>route.scope.channels.some(address=>address.channel===0)))throw new Error('Physical channel already reserved')
 }})
 await primeWave(view);view.key('space');await flush()
 const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/live/plan.json',format:'wave-arrangement'}});await flush()
 // The backing owns group 0 / channel 0 on destination 42; the live owner opens
 // with that reservation re-derived from the current backing plan.
 view.command('midi-monitor 10 42 1 2');await flush()
 const owner=view.observed.live[0];assert.ok(owner)
 // (A): a route change reconfigures the running owner in place — it is never
 // settled and reopened, so the routes already open are not blinked.
 view.command(`midi-monitor 10 42 1 ${conflict?1:3}`);await flush()
 assert.equal(owner.stops,0);assert.equal(view.observed.live.length,1)
 const change=view.observed.liveAttempts.at(-1)
 assert.deepEqual(change.reserved,claims)
 assert.equal(change.routes[0].scope.channels[0].channel,conflict?0:2)
 // The next change starts from the routes that are live: the refused scope left
 // the one that was playing, the disjoint scope replaced it.
 view.command('midi-monitor 11 43 1 5');await flush()
 assert.deepEqual(view.observed.liveAttempts.at(-1).routes.map(route=>[route.key,route.scope.channels[0].channel]),[['10:42',conflict?1:2],['11:43',4]])
 view.key('q');await flush()
 for(const entry of view.observed.live)entry.finish({})
 view.observed.players[0]?.finish()
 await view.done;assert.equal(view.process.stdin.isRaw,false)
})

test('exit cancels a queued live replacement and prepared backing without reopening a late owner',async()=>{
 const view=await controller();await primeWave(view)
 view.command('midi-monitor 10 42');await flush();const first=view.observed.live[0]
 view.key('space');await flush();const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
 view.command('midi-monitor 10 43');await flush()
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/cancelled/plan.json',format:'wave-arrangement'}});await flush()
 view.key('q');await flush();assert.ok(first.stops>0)
 first.finish({});await view.done
 assert.equal(view.observed.live.length,1);assert.equal(view.observed.players.length,0)
 assert.ok(view.observed.removed.includes('/owned/cancelled'));assert.equal(view.process.stdin.isRaw,false)
})

test('calibration cancellation retains the arrangement and admits queued edits only after owned cleanup',async()=>{
 for(const key of ['q','escape']){
 const view=await controller();view.command('input selected-interface');view.command('calibrate selected-output 2 1 250');await flush()
 const pending=view.observed.calibrations[0];assert.ok(pending);const job=pending.options
 assert.equal(job.input,'selected-interface');assert.equal(job.output,'selected-output');assert.equal(job.inputChannel,2);assert.equal(job.outputChannel,1);assert.equal(job.maxLagMs,250)
 let ended=false;view.done.then(()=>{ended=true});view.key(key);view.key(key);await flush()
 assert.equal(ended,false);assert.equal(job.signal.aborted,true)
 assert.equal(view.process.stdin.listenerCount('keypress'),1);assert.equal(view.observed.terminated,false)
 view.key(undefined,':');for(const char of 'title A quiet take')view.key(char,char);view.key('return')
 view.command('save');await flush();assert.equal(view.observed.saved.length,0)
 pending.reject(new Error('Evidence retained after cancellation'))
 await flush();assert.equal(ended,false);assert.equal(view.observed.saved.at(-1).project.title,'A quiet take')
 view.key('q')
 await view.done;assert.equal(view.observed.live.length,0);assert.equal(view.observed.players.length,0);assert.equal(view.process.stdin.isRaw,false)
 }
})
test('cancelled calibration drains audio and MIDI owners before restoring each route once',async()=>{
 const view=await controller();view.command('input interface');view.command('monitor headphones');view.command('midi-monitor 10 42');await flush()
 const monitor=view.observed.monitors[0],live=view.observed.live[0]
 view.command('calibrate output 1 1 50');await flush();assert.ok(monitor.stops>0)
 view.key('escape');view.key('q');monitor.finish({});await flush();assert.ok(live.stops>0)
 assert.equal(view.observed.monitors.length,1);assert.equal(view.observed.live.length,1)
 live.finish({});await flush()
 assert.equal(view.observed.calibrations.length,0);assert.equal(view.observed.monitors.length,2);assert.equal(view.observed.live.length,2)
 view.command('title Still editing');view.command('save');await flush();assert.equal(view.observed.saved.at(-1).project.title,'Still editing')
 view.key('q');await flush();view.observed.monitors[1].finish({});view.observed.live[1].finish({});await view.done
})
test('calibration cancel targets its analysis request and waits for worker settlement before restoring monitoring',async()=>{
 const view=await controller();view.command('input interface');view.command('monitor headphones');await flush()
 view.command('calibrate output 1 1 50');await flush();view.observed.monitors[0].finish({});await flush()
 const pending=view.observed.calibrations[0]
 const analysis=pending.options.analyze({signal:pending.options.signal,directory:pending.options.directory})
 const settled=analysis.then(pending.finish,pending.reject)
 const request=view.observed.requests.find(job=>job.kind==='analyze-calibration')
 view.key('q');view.key('escape');await flush()
 assert.deepEqual(view.observed.requests.filter(job=>job.kind==='cancel'),[{kind:'cancel',request:request.id}])
 assert.equal(view.observed.monitors.length,1);assert.equal(view.observed.terminated,false)
 view.worker.emit('message',{id:request.id,ok:false,cancelled:true,error:'Analysis cancelled'})
 await settled;await flush();assert.equal(view.observed.monitors.length,2)
 view.key('q');await flush();view.observed.monitors[1].finish({});await view.done
})
test('Ctrl-C exits during calibration and never opens a monitoring successor',async()=>{
 const view=await controller();view.command('input interface');view.command('monitor headphones');await flush()
 view.command('calibrate output 1 1 50');await flush();view.observed.monitors[0].finish({});await flush()
 const pending=view.observed.calibrations[0];view.key('c','',{ctrl:true});await flush()
 assert.equal(pending.options.signal.aborted,true)
 pending.reject(new Error('Native children drained'));await view.done
 assert.equal(view.observed.monitors.length,1);assert.equal(view.observed.terminated,true)
})
test('calibration refuses active backing, drains a live owner and keeps the project unchanged',async()=>{
 const view=await controller();await primeWave(view);view.command('input interface');view.key('space');await flush()
 view.command('calibrate output 1 1 50');await flush();assert.equal(view.observed.calibrations.length,0)
 const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave');view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/calibration/plan.json',format:'wave-arrangement'}});await flush()
 view.observed.players[0].finish();await flush()
 view.command('midi-monitor 10 42');await flush();const live=view.observed.live[0]
 view.command('calibrate output 1 1 50');await flush();assert.ok(live.stops>0)
 live.finish({});await flush();const pending=view.observed.calibrations[0];assert.ok(pending)
 pending.finish({directory:pending.options.directory,matches:[{residualMs:1,correlation:.9},{residualMs:1.01,correlation:.89}]});await flush()
 assert.equal(view.observed.live.length,2);assert.equal(view.observed.players.length,1)
 view.key('q');await flush();view.observed.live[1].finish({});await view.done
 assert.equal(view.observed.saved.at(-1).project.assets.length,1);assert.equal(view.observed.saved.at(-1).project.clips.length,1)
})

test('worker failure aborts the parent-owned calibration before any monitoring successor can open',async()=>{
 const view=await controller();view.command('input interface');view.command('monitor headphones');await flush()
 const first=view.observed.monitors[0];view.command('calibrate output 1 1 50');await flush();assert.ok(first.stops>0)
 first.finish({});await flush();const pending=view.observed.calibrations[0];assert.ok(pending)
 view.worker.emit('error',new Error('Analysis worker failed'));await flush()
 assert.equal(pending.options.signal.aborted,true);assert.equal(view.observed.monitors.length,1)
 pending.reject(new Error('Native children drained'));await flush();assert.equal(view.observed.monitors.length,2)
 view.key('q');await flush();view.observed.monitors[1].finish({});await view.done
})

test('a failed analysis worker cannot admit calibration before or after draining an old live owner',async()=>{
 for(const duringDrain of [false,true]){
  const view=await controller();view.command('input interface');await flush()
  if(duringDrain){
   view.command('midi-monitor 10 42');await flush();view.command('calibrate output 1 1 50');await flush()
   assert.ok(view.observed.live[0].stops>0)
  }
  view.worker.emit('exit',1);await flush()
  if(duringDrain)view.observed.live[0].finish({})
  else view.command('calibrate output 1 1 50')
  await flush();assert.equal(view.observed.calibrations.length,0)
  view.key('q');await flush();for(const live of view.observed.live)live.finish({})
  await view.done;assert.equal(view.process.stdin.isRaw,false)
 }
})

test('selected next-take correction is frozen before opening input, retained for failed attachment and restored with undo',async()=>{
 const view=await controller();await primeWave(view)
 view.command('input interface');view.command('mixed-output output');view.command('record-correction manual 12.5 1 2');await flush()
 view.command('play');await flush();const prepare=view.observed.requests.find(j=>j.kind==='prepare-wave')
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/play/plan.json',format:'wave-arrangement'}});await flush()
 view.command('record');await flush();const capture=view.observed.captures[0];assert.ok(capture)
 const intent=view.observed.writes.find(w=>w.path===capture.options.directory+'.request.json')
 assert.ok(intent);assert.equal(JSON.parse(intent.data).correction.placement.advanceNanoseconds.numerator,'12500000')
 view.command('record-correction none');await flush();assert.ok(capture.stops>0)
 capture.finish({});await flush();const job=view.observed.requests.find(j=>j.kind==='attach-recording')
 assert.equal(job.correction.kind,'audio');assert.equal(job.correction.input,'interface');assert.deepEqual(job.correction.audioChannel,{input:1,output:2})
 view.worker.emit('message',{id:job.id,ok:false,error:'Preserved failed attachment'});await flush()
 view.command('undo');await flush();view.key('q');await flush();view.observed.players[0].finish();await view.done
 const saved=view.observed.saved.at(-1).project;assert.equal(saved.recordingCorrection.kind,'audio')
 assert.deepEqual(JSON.parse(intent.data).correction,saved.recordingCorrection)
 assert.ok(!view.observed.removed.includes(capture.options.directory));assert.equal(view.process.stdin.isRaw,false)
})
test('stale recording input selection refuses correction before opening a recorder',async()=>{
 const view=await controller();await primeWave(view)
 view.command('input interface');view.command('mixed-output output');view.command('record-correction manual 3 1 1');view.command('input changed');await flush()
 view.command('play');await flush();const prepare=view.observed.requests.find(j=>j.kind==='prepare-wave')
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/play/plan.json',format:'wave-arrangement'}});await flush()
 view.command('record');await flush();assert.equal(view.observed.captures.length,0)
 view.key('q');await flush();view.observed.players[0].finish();await view.done;assert.equal(view.process.stdin.isRaw,false)
})


test('record from stopped practice waits for admitted backing and captures against its fresh epoch',async()=>{
 const view=await controller();await primeWave(view)
 try {
  view.command('practice 1 on');view.command('input interface');view.command('record');await flush()
  const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
  assert.ok(prepare);assert.deepEqual(prepare.project.practice,{countInBars:1,metronome:true});assert.equal(view.observed.captures.length,0)
  view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/practice/plan.json',format:'wave-arrangement'}});await flush();await flush()
  assert.equal(view.observed.players.length,1);assert.equal(view.observed.captures.length,1)
  const capture=view.observed.captures[0]
  assert.equal(capture.options.input,'interface')
  const intent=JSON.parse(view.observed.writes.find(item=>item.path.endsWith('.request.json')).data)
  assert.equal(intent.epoch.clock.anchor,'9007199254740993123')
  view.command('record-stop');await flush();capture.finish({});await flush()
  const attach=view.observed.requests.find(job=>job.kind==='attach-recording');assert.deepEqual(attach.epoch,intent.epoch)
  view.worker.emit('message',{id:attach.id,ok:false,error:'retain complete take'});await flush()
 }finally{await closeController(view)}
})

test('closing a record-triggered preparation rejects late playback and late input admission',async()=>{
 const view=await controller();await primeWave(view)
 view.command('practice 1 off');view.command('input interface');view.command('record');await flush()
 const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave');assert.ok(prepare)
 view.key('q');await flush()
 view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/practice/late/plan.json',format:'wave-arrangement'}})
 await view.done
 assert.equal(view.observed.players.length,0);assert.equal(view.observed.captures.length,0)
 assert.ok(view.observed.removed.includes('/owned/practice/late'));assert.equal(view.process.stdin.isRaw,false)
})


test('stop cancels a record-triggered preparation without waiting for the worker and cannot open late inputs',async()=>{
 const view=await controller();await primeWave(view)
 try {
  view.command('practice 1 on');view.command('input interface');view.command('record');await flush()
  const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave');assert.ok(prepare)
  view.command('stop');await flush()
  assert.ok(view.observed.requests.some(job=>job.kind==='cancel'&&job.request===prepare.id))
  view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/practice/stopped/plan.json',format:'wave-arrangement'}});await flush()
  assert.equal(view.observed.players.length,0);assert.equal(view.observed.captures.length,0)
  assert.ok(view.observed.removed.includes('/owned/practice/stopped'))
 }finally{await closeController(view)}
})

test('a rejected playing acknowledgement stops its child and retains private sources until child closure',async()=>{
 let rejectReady;const playbackReady=new Promise((yes,no)=>{rejectReady=no})
 playbackReady.catch(()=>{})
 const view=await controller({playbackReady});await primeWave(view)
 try {
  view.key('space');await flush();const prepare=view.observed.requests.find(job=>job.kind==='prepare-wave')
  view.worker.emit('message',{id:prepare.id,ok:true,result:{path:'/owned/practice/rejected/plan.json',format:'wave-arrangement'}});await flush()
  rejectReady(new Error('native acknowledgement failed'));await flush()
  assert.ok(view.observed.players[0].commands.includes('stop'))
  assert.ok(!view.observed.removed.includes('/owned/practice/rejected'))
  view.observed.players[0].finish();await flush()
  assert.ok(view.observed.removed.includes('/owned/practice/rejected'))
 }finally{await closeController(view)}
})


test('arrangement phrase edit imports one immutable variant after child closure and undo restores the previous document',async()=>{
 const view=await controller();await primeWave(view)
 try {
  view.command('phrase');await flush();const prep=view.observed.requests.find(job=>job.kind==='prepare-phrase')
  assert.equal(prep.asset,undefined);assert.equal(view.observed.phrases.length,0)
  const phrase=newProject();view.worker.emit('message',{id:prep.id,ok:true,result:phrase});await flush()
  const child=view.observed.phrases[0];assert.ok(child.options.embedded);assert.equal(view.process.stdin.listenerCount('keypress'),0)
  const edited=editProject(phrase,'track-1',{kind:'chord',symbol:'Cmaj7',start:0,duration:PPQ,mode:'drop2',octave:4,velocity:96})
  child.finish({project:edited,changed:true});await flush()
  const job=view.observed.requests.find(job=>job.kind==='import-phrase');assert.ok(job)
  assert.deepEqual(job.document,edited)
  view.worker.emit('message',{id:job.id,ok:true,result:importPhraseDocument(job.project,job.document)});await flush()
  view.command('save');await flush();const changed=view.observed.saved.at(-1).project
  assert.equal(changed.assets.length,2);assert.deepEqual(changed.clips,prep.project.clips)
  assert.deepEqual(changed.assets[1].phrase,edited);assert.equal(view.process.stdin.listenerCount('keypress'),1)
  view.command('undo');view.command('save');await flush()
  assert.deepEqual(view.observed.saved.at(-1).project,prep.project)
 }finally{await closeController(view)}
})

test('closing an active MIDI edit waits for child cancellation and refuses its late variant import',async()=>{
 const view=await controller();await primeWave(view)
 view.command('phrase');await flush();const prep=view.observed.requests.find(job=>job.kind==='prepare-phrase')
 view.worker.emit('message',{id:prep.id,ok:true,result:newProject()});await flush()
 const child=view.observed.phrases[0];view.abort.abort();await flush()
 assert.equal(child.options.signal.aborted,true);assert.equal(view.observed.terminated,false)
 child.finish({project:newProject(),changed:true});await view.done
 assert.equal(view.observed.requests.some(job=>job.kind==='import-phrase'),false)
 assert.equal(view.process.stdin.isRaw,false)
})

test('returning from SMF2 editing carries the edited pattern into Enter placement without changing other patterns',async()=>{
 const track=pitch=>Buffer.from([0,0xb0,1,77,0,0x90,pitch,100,0x83,0x60,0x80,pitch,45,0,0xff,0x2f,0])
 const chunk=bytes=>{const header=Buffer.alloc(8);header.write('MTrk');header.writeUInt32BE(bytes.length,4);return Buffer.concat([header,bytes])}
 const bytes=Buffer.concat([Buffer.from('4d546864000000060002000201e0','hex'),chunk(track(60)),chunk(track(67))])
 const source=importMidiSource(bytes),view=await controller()
 try {
  view.command('import-midi /music/patterns.mid');await flush()
  const job=view.observed.requests.find(job=>job.kind==='import-midi')
  const asset={id:'asset-1',kind:'midi',name:'Patterns',source}
  view.worker.emit('message',{id:job.id,ok:true,result:{project:editArrangement(job.project,{kind:'asset-add',asset}),asset:asset.id}});await flush()
  view.command('place asset-1 0 2');view.command('edit-midi');await flush()
  const prep=view.observed.requests.find(job=>job.kind==='prepare-phrase')
  view.worker.emit('message',{id:prep.id,ok:true,result:source});await flush()
  const child=view.observed.phrases[0];assert.equal(child.options.pattern,1)
  const edited=editorCommand(newEditor(source,{pattern:child.options.pattern}),'transpose 2').editor
  child.finish({project:edited.project,pattern:edited.pattern,changed:true});await flush()
  const imported=view.observed.requests.find(job=>job.kind==='import-phrase')
  view.worker.emit('message',{id:imported.id,ok:true,result:importPhraseDocument(imported.project,imported.document)});await flush()
  view.command('cursor 2');view.key('return');view.command('save');await flush()
  const saved=view.observed.saved.at(-1).project
  assert.equal(saved.clips.length,2);assert.equal(saved.clips[1].asset,'asset-2');assert.equal(saved.clips[1].pattern,1)
  assert.equal(saved.clips[1].position,2*PPQ)
  assert.deepEqual(Buffer.from(exportMidiSource(saved.assets[0].source)),bytes)
  assert.deepEqual(midiSourcePattern(saved.assets[1].source,{pattern:0}),midiSourcePattern(source,{pattern:0}))
  assert.equal(midiSourcePattern(saved.assets[1].source,{pattern:1}).notes[0].pitch,69)
  // Selecting another source clears the child selection instead of inventing an SMF2 default.
  let state=editorAPI.arrangementImported(editorAPI.arrangementEditor(),{project:saved,asset:'asset-2',pattern:1})
  state=editorAPI.arrangementCommand(state,'asset asset-1').editor
  assert.throws(()=>editorAPI.arrangementAction(state,{kind:'place'}),/format-2 MIDI pattern/)
  state=editorAPI.arrangementCommand(state,'select '+saved.clips[0].id).editor
  assert.equal(editorAPI.arrangementAction(state,{kind:'place'}).project.clips.at(-1).pattern,1)
 }finally{await closeController(view)}
})

test('stop fences a late phrase preparation before child keyboard or input ownership transfers',async()=>{
 const view=await controller();await primeWave(view)
 try {
  view.command('phrase');await flush();const prep=view.observed.requests.find(job=>job.kind==='prepare-phrase')
  view.command('stop');await flush();assert.ok(view.observed.requests.some(job=>job.kind==='cancel'&&job.request===prep.id))
  view.worker.emit('message',{id:prep.id,ok:true,result:newProject()});await flush()
  assert.equal(view.observed.phrases.length,0);assert.equal(view.process.stdin.listenerCount('keypress'),1)
 }finally{await closeController(view)}
})

test('loop decisions preserve project range and source ticks, map global seek to prepared phase and stop the old owner when edited',async()=>{
 const view=await controller()
 try{
  view.command('import-midi /music/loop.mid');await flush();const job=view.observed.requests.find(job=>job.kind==='import-midi')
  const asset={id:'asset-1',name:'Keys',kind:'midi',source:importMidiSource(midi())}
  view.worker.emit('message',{id:job.id,ok:true,result:{project:editArrangement(job.project,{kind:'asset-add',asset}),asset:asset.id}});await flush()
  view.command('place asset-1 0');view.command('repeat 8');view.command('loop 1 3');view.command('midi-output 123');view.key('space');await flush()
  const prepared=view.observed.requests.find(job=>job.kind==='prepare-midi');assert.deepEqual(prepared.project.playbackLoop,{start:960,end:2880})
  view.worker.emit('message',{id:prepared.id,ok:true,result:{path:'/owned-recovery/loop/plan.json',format:'midi-arrangement',loop:true,originSeconds:.6,midiOutput:'123',bindings:[{port:0,destination:'123'}]}});await flush()
  const player=view.observed.players[0];assert.equal(player.options.loop,true)
  view.key('space');await flush();view.command('seek 2');await flush();view.key('space');await flush()
  assert.deepEqual(player.commands.slice(0,3),['pause',['seek',.6],'resume'])
  view.command('seek 3');await flush();assert.deepEqual(player.commands.findLast(command=>Array.isArray(command)&&command[0]==='seek'),['seek',0])
  view.command('input audio-in');view.command('record');await flush();assert.equal(view.observed.captures.length,0)
  view.command('loop off');await flush();assert.ok(player.commands.includes('stop'))
  view.command('undo');view.key('q');player.finish();await view.done
  const saved=view.observed.saved.at(-1).project;assert.deepEqual(saved.playbackLoop,{start:960,end:2880});assert.deepEqual(saved.assets[0].source,asset.source)
 }finally{await closeController(view)}
 assert.equal(view.process.stdin.isRaw,false)
})

test('captured audio loop audition retains its plan owner through controls and drains it before removing the snapshot',async()=>{
 const view=await controller()
 try{
  const asset=await primeCapture(view)
  view.command('place capture-1 0');view.command('repeat 8');view.command('loop 1 3')
  view.command('output selected-audio');view.command('play-audio');await flush()
  const prepared=view.observed.requests.find(job=>job.kind==='prepare-audio');assert.ok(prepared)
  assert.deepEqual(prepared.project.playbackLoop,{start:960,end:2880})
  assert.deepEqual(prepared.project.assets[0],asset)
  view.worker.emit('message',{id:prepared.id,ok:true,result:{path:'/owned-recovery/capture-loop/plan.json',format:'capture-audio-arrangement',loop:true,originSeconds:.6}});await flush()
  const player=view.observed.players[0];assert.equal(player.options.loop,true);assert.equal(player.options.output,'selected-audio')
  view.key('space');view.command('seek 2');view.key('space');await flush()
  assert.deepEqual(player.commands.slice(0,3),['pause',['seek',.6],'resume'])
  view.command('seek 3');await flush();assert.deepEqual(player.commands.at(-1),['seek',0])
  view.command('input audio-in');view.command('record');await flush();assert.equal(view.observed.captures.length,0)
  view.key('q');await flush();assert.ok(player.commands.includes('stop'))
  assert.ok(!view.observed.removed.includes('/owned-recovery/capture-loop'))
  player.finish();await view.done
  assert.ok(view.observed.removed.includes('/owned-recovery/capture-loop'))
  const saved=view.observed.saved.at(-1).project
  assert.deepEqual(saved.assets[0],asset);assert.deepEqual(saved.playbackLoop,{start:960,end:2880});assert.equal(saved.clips[0].repeat,8)
 }finally{await closeController(view)}
 assert.equal(view.process.stdin.isRaw,false)
})

test('ordinary paired captured loop retains its plan owner through controls and drains it before removing the snapshot',async()=>{
 const view=await controller()
 try{
  const asset=await primeCapture(view)
  view.command('place capture-1 0');view.command('repeat 8');view.command('loop 1 3')
  view.command('mixed-output selected-audio');view.command('midi-source capture-1 keys -42');view.key('space');await flush()
  const prepared=view.observed.requests.find(job=>job.kind==='prepare-capture');assert.ok(prepared)
  assert.deepEqual(prepared.project.playbackLoop,{start:960,end:2880})
  assert.deepEqual(prepared.project.assets[0],asset)
  view.worker.emit('message',{id:prepared.id,ok:true,result:{path:'/owned-recovery/paired-loop/plan.json',format:'capture-arrangement',midiOutput:'-42',bindings:[{port:0,destination:'-42'}],loop:true,originSeconds:.6}});await flush()
  const player=view.observed.players[0];assert.equal(player.options.loop,true);assert.equal(player.options.output,'selected-audio');assert.deepEqual(player.options.midiBindings,[{port:0,destination:'-42'}])
  view.key('space');view.command('seek 2');view.key('space');await flush()
  assert.deepEqual(player.commands.slice(0,3),['pause',['seek',.6],'resume'])
  view.command('seek 3');await flush();assert.deepEqual(player.commands.at(-1),['seek',0])
  view.command('input audio-in');view.command('record');await flush();assert.equal(view.observed.captures.length,0)
  view.key('q');await flush();assert.ok(player.commands.includes('stop'))
  assert.ok(!view.observed.removed.includes('/owned-recovery/paired-loop'))
  player.finish();await view.done
  assert.ok(view.observed.removed.includes('/owned-recovery/paired-loop'))
  const saved=view.observed.saved.at(-1).project
  assert.deepEqual(saved.assets[0],asset);assert.deepEqual(saved.playbackLoop,{start:960,end:2880});assert.equal(saved.clips[0].repeat,8)
 }finally{await closeController(view)}
 assert.equal(view.process.stdin.isRaw,false)
})

test('successful native loop stop retains the cycle period and passes its absolute capture end fence',async()=>{
 for(const ending of ['9007199254746993123',undefined]){
  const view=await controller()
  try{
   await primeWave(view);view.command('tempo 120');view.command('loop 0 .5');view.command('input input');await flush()
   view.key('space');await flush()
   const prepared=view.observed.requests.find(job=>job.kind==='prepare-wave')
   view.worker.emit('message',{id:prepared.id,ok:true,result:{path:'/owned/loop/plan.json',format:'wave-arrangement',loop:true}});await flush()
   const player=view.observed.players[0],clock={kind:'mach-host-time',anchor:'9007199254740993123',position:0,numer:125,denom:3,
    cycle:{kind:'project',start:0,end:480,ppq:960,tempo:120}}
   player.handle.recordingEpoch=async()=>({kind:'playing',loop:true,duration:.25,device:{id:'output',outputs:2},clock})
   view.command('record');await flush();const capture=view.observed.captures[0];assert.ok(capture)
   player.options.onEvent({kind:'stopped',loop:true,currentTime:.125,duration:.25,reason:'signal',success:true,device:{id:'output',name:'Output',outputs:2},clock:{...clock,...(ending===undefined?{}:{end:ending})}})
   assert.ok(capture.stops>0);capture.finish({manifest:{}});await flush()
   const attach=view.observed.requests.find(job=>job.kind==='attach-recording')
   if(ending===undefined)assert.equal(attach,undefined)
   else{
    assert.equal(attach.epoch.duration,.25);assert.equal(attach.epoch.end,ending);assert.deepEqual(attach.epoch.clock.cycle,clock.cycle)
    view.worker.emit('message',{id:attach.id,ok:false,error:'retained fixture source'});await flush()
   }
  }finally{await closeController(view)}
 }
})


test('take browsing preserves the active owner and selection stops it before a new immutable playback plan',async()=>{
 const view=await controller()
 try{
  view.command('tempo 120');view.command('loop 0 .05');await flush()
  await primeCapture(view,(project,asset)=>attachRecordedTake(project,{project,asset:asset.id},recordingEpoch({kind:'playing',loop:true,duration:.025,
   clock:{kind:'mach-host-time',anchor:'100',position:0,numer:1,denom:1,cycle:{kind:'project',start:0,end:48,ppq:960,tempo:120}}})))
  view.command('mixed-output audio');view.command('midi-source capture-1 keys 42');view.command('play');await flush()
  const initial=view.observed.requests.find(job=>job.kind==='prepare-capture');assert.ok(initial)
  view.worker.emit('message',{id:initial.id,ok:true,result:{path:'/owned/takes/first/plan.json',format:'capture-arrangement',loop:true,midiOutput:'42',bindings:[{port:0,destination:'42'}]}});await flush()
  const old=view.observed.players[0];assert.ok(old)
  const snapshot=structuredClone(initial.project),selection=snapshot.assets[0].selectedTake
  view.command('takes');await flush();assert.ok(!old.commands.includes('stop'))
  view.command('take 2');await flush();assert.ok(old.commands.includes('stop'))
  assert.deepEqual(initial.project,snapshot)
  view.command('save');await flush()
  const chosen=view.observed.saved.at(-1).project
  assert.equal(chosen.assets[0].selectedTake,'1');assert.notEqual(selection,'1')
  assert.ok(arrangementSchedule(chosen).every(clip=>clip.takeCycle==='1'))
  old.finish();await flush()
  view.command('play');await flush()
  const next=view.observed.requests.findLast(job=>job.kind==='prepare-capture');assert.notEqual(next.id,initial.id)
  assert.equal(next.project.assets[0].selectedTake,'1');assert.deepEqual(initial.project,snapshot)
  view.worker.emit('message',{id:next.id,ok:false,error:'Fixture end'});await flush()
  view.command('undo');view.command('save');await flush()
  assert.equal(view.observed.saved.at(-1).project.assets[0].selectedTake,selection)
  // Remove the whole imported recording while its take view is open. Draw must
  // follow adoption authority rather than retain a dangling asset identity.
  view.command('undo');await flush()
 }finally{await closeController(view)}
 assert.equal(view.process.stdin.isRaw,false);assert.equal(view.observed.terminated,true)
})


test('implicit take admission retains its asset and resolved cycle across successful new recording attachment',async()=>{
 for(const [selection,cycle] of [['2','1'],['next','0'],['previous','3']]){
  const e={kind:'playing',loop:true,duration:.025,clock:{kind:'mach-host-time',anchor:'100',position:0,numer:1,denom:1,cycle:{kind:'project',start:0,end:48,ppq:960,tempo:120}}}
  const view=await controller()
  try{
   view.command('tempo 120');view.command('loop 0 .05');await flush()
   const original=await primeCapture(view,(project,asset)=>attachRecordedTake(project,{project,asset:asset.id},recordingEpoch(e)))
   view.command('mixed-output audio');view.command('midi-source capture-1 keys 42');view.command('input audio');view.command('play');await flush()
   const prep=view.observed.requests.find(job=>job.kind==='prepare-capture')
   view.worker.emit('message',{id:prep.id,ok:true,result:{path:'/owned/current/plan.json',format:'capture-arrangement',loop:true,midiOutput:'42',bindings:[{port:0,destination:'42'}]}});await flush()
   const player=view.observed.players[0];player.handle.recordingEpoch=async()=>({...e,device:{id:'audio',outputs:2}})
   view.command('record');await flush();const capture=view.observed.captures[0];assert.ok(capture)
   view.command('take '+selection);await flush();assert.ok(capture.stops>0)
   capture.finish({manifest:original.manifest});await flush()
   const job=view.observed.requests.find(job=>job.kind==='attach-recording');assert.ok(job)
   const asset={...original,id:'capture-2',name:'New recording'}
   const attached=attachRecordedTake(job.project,{project:editArrangement(job.project,{kind:'asset-add',asset}),asset:asset.id},job.epoch)
   view.worker.emit('message',{id:job.id,ok:true,result:attached});await flush()
   view.command('save');await flush();const saved=view.observed.saved.at(-1).project
   assert.equal(saved.assets.find(asset=>asset.id==='capture-1').selectedTake,cycle)
   assert.equal(saved.assets.find(asset=>asset.id==='capture-2').selectedTake,'4')
   assert.ok(player.commands.includes('stop'))
   view.command('undo');view.command('save');await flush()
   assert.deepEqual(view.observed.saved.at(-1).project,attached.project)
  }finally{
   for(const capture of view.observed.captures)capture.finish()
   for(const job of view.observed.requests.filter(job=>job.kind==='attach-recording'))view.worker.emit('message',{id:job.id,ok:false,error:'Fixture closed'})
   await closeController(view)
  }
 }
})

for(const command of ['practice-backing','practice-midi','practice-midi-region']) test(`implicit ${command} retains its admitted source across recording attachment and undo`,()=>practiceSourceFixture(async({root,input,rows,publish})=>{
 const region=command==='practice-midi-region'
 if(command!=='practice-backing'){
  rows[0].packet.words=[0x43953c00,0x90000000];await publish()
 }
 const view=await controller()
 try{
  await primeWave(view);const captured=await primeCapture(view)
  view.command('import-practice /private/take');await flush()
  const importedJob=view.observed.requests.find(job=>job.kind==='import-practice')
  const imported=await importArrangementPractice(importedJob.project,input,{projectPath:join(root,'song.json')})
  view.worker.emit('message',{id:importedJob.id,ok:true,result:imported});await flush()
  const selected=imported.asset,source=structuredClone(imported.project.assets.find(asset=>asset.id===selected))
  if(region){
   view.command(`practice-region ${selected} 6 1 4000000 2 3`);view.command('cursor 7')
   view.command('mixed-output audio');view.command(`midi-source ${selected} 10 42`);await flush()
  }
  view.command('input audio');view.command('play');await flush()
  const prep=view.observed.requests.find(job=>job.kind===(region?'prepare-capture':'prepare-wave'))
  view.worker.emit('message',{id:prep.id,ok:true,result:{path:'/owned/backing/plan.json',format:region?'capture-arrangement':'wave-arrangement',...(region?{midiOutput:'42',bindings:[{port:0,destination:'42'}]}:{})}});await flush()
  view.observed.players[0].handle.recordingEpoch=async()=>({kind:'playing',loop:false,duration:10,device:{id:'audio',outputs:2},
   clock:{kind:'mach-host-time',anchor:'100',position:0,numer:1,denom:1}})
  view.command('record');await flush();const capture=view.observed.captures[0];assert.ok(capture)
  view.command(command);await flush();assert.ok(capture.stops>0)
  capture.finish({manifest:captured.manifest});await flush()
  const attach=view.observed.requests.find(job=>job.kind==='attach-recording');assert.ok(attach)
  const asset={...captured,id:'capture-2',name:'New recording'}
  const attached=attachRecordedTake(attach.project,{project:editArrangement(attach.project,{kind:'asset-add',asset}),asset:asset.id},attach.epoch)
  view.worker.emit('message',{id:attach.id,ok:true,result:attached});await flush()
  const backing=view.observed.requests.find(job=>job.kind===command)
  assert.ok(backing,'the admitted restoration must reach its worker after attachment')
  assert.equal(backing.asset,selected);assert.deepEqual(backing.project,attached.project)
  if(region){assert.equal(backing.tick,6720);assert.deepEqual(backing.cut,{offset:'1',extent:'4000000',sourceDivisor:'2'})}
  // This controller fixture supplies a valid imported source; the native cut is
  // exercised by the actual Worker in practice-region-midi.test.mjs.
  const restored=await (command!=='practice-backing'?importPracticeMidi:restorePracticeBacking)(backing.project,backing.asset,{sourceRoot:root,directory:root})
  view.worker.emit('message',{id:backing.id,ok:true,result:restored});await flush()
  view.command('save');await flush()
  const saved=view.observed.saved.at(-1).project
  assert.deepEqual(saved,restored.project)
  assert.deepEqual(saved.assets.find(asset=>asset.id===selected),source)
  assert.ok(saved.assets.some(asset=>asset.id==='capture-2'))
  assert.equal(saved.assets.find(asset=>asset.id===restored.asset).kind,'midi')
  if(region){
   view.key('return');view.command('save');await flush()
   const placed=view.observed.saved.at(-1).project.clips.at(-1)
   assert.equal(placed.position,6720);assert.equal(placed.asset,restored.asset)
   view.command('undo');await flush()
  }
  view.command('undo');view.command('save');await flush()
  assert.deepEqual(view.observed.saved.at(-1).project,attached.project)
 }finally{
  for(const capture of view.observed.captures)capture.finish()
  for(const job of view.observed.requests.filter(job=>['attach-recording',command,'import-practice'].includes(job.kind)))view.worker.emit('message',{id:job.id,ok:false,error:'Fixture closed'})
  await closeController(view)
 }
}))

for(const command of ['practice-passes','practice-pass 1']) test(`admitted ${command} retains source and cursor through recording attachment`,()=>practiceSourceFixture(async({root,input})=>{
 const view=await controller()
 try{
  await primeWave(view);const captured=await primeCapture(view)
  view.command('import-practice /private/take');await flush()
  const importedJob=view.observed.requests.find(job=>job.kind==='import-practice')
  const imported=await importArrangementPractice(importedJob.project,input,{projectPath:join(root,'song.json')})
  view.worker.emit('message',{id:importedJob.id,ok:true,result:imported});await flush()
  view.command('cursor 6');view.command('input audio');view.command('play');await flush()
  const prep=view.observed.requests.find(job=>job.kind==='prepare-wave')
  view.worker.emit('message',{id:prep.id,ok:true,result:{path:'/owned/backing/plan.json',format:'wave-arrangement'}});await flush()
  view.observed.players[0].handle.recordingEpoch=async()=>({kind:'playing',loop:false,duration:10,device:{id:'audio',outputs:2},
   clock:{kind:'mach-host-time',anchor:'100',position:0,numer:1,denom:1}})
  view.command('record');await flush();const capture=view.observed.captures[0];assert.ok(capture)
  view.command(command);await flush();assert.ok(capture.stops>0)
  capture.finish({manifest:captured.manifest});await flush()
  const attach=view.observed.requests.find(job=>job.kind==='attach-recording')
  const asset={...captured,id:'capture-2',name:'New recording'}
  const attached=attachRecordedTake(attach.project,{project:editArrangement(attach.project,{kind:'asset-add',asset}),asset:asset.id},attach.epoch)
  view.worker.emit('message',{id:attach.id,ok:true,result:attached});await flush()
  const selected=view.observed.requests.find(job=>job.kind===command.split(' ')[0]);assert.ok(selected)
  assert.equal(selected.asset,imported.asset);assert.deepEqual(selected.project,attached.project)
  if(selected.kind==='practice-pass'){assert.equal(selected.tick,5760);assert.equal(selected.region,null)}
  const result=await inspectPracticePasses(selected.project,selected.asset,selected.pass,{sourceRoot:root,directory:root})
  view.worker.emit('message',{id:selected.id,ok:true,result});await flush()
  view.command('save');await flush();const saved=view.observed.saved.at(-1).project
  if(selected.kind==='practice-passes'){
   assert.deepEqual(saved,attached.project)
   view.command('practice-pass 1');await flush()
   const follow=view.observed.requests.findLast(job=>job.kind==='practice-pass')
   assert.ok(follow,'listing completion must select the admitted practice source after recording attachment')
   assert.equal(follow.asset,imported.asset);assert.deepEqual(follow.project,attached.project)
   const pass=await inspectPracticePasses(follow.project,follow.asset,follow.pass,{sourceRoot:root,directory:root})
   view.worker.emit('message',{id:follow.id,ok:true,result:pass});await flush()
   view.command('undo');view.command('save');await flush();assert.deepEqual(view.observed.saved.at(-1).project,attached.project)
  }else{
   const clip=saved.clips.at(-1);assert.equal(clip.asset,imported.asset);assert.equal(clip.position,5760)
   assert.deepEqual([clip.offset,clip.extent,clip.sourceDivisor],[result.cut.offset,result.cut.extent,result.cut.sourceDivisor])
   view.command('undo');view.command('save');await flush();assert.deepEqual(view.observed.saved.at(-1).project,attached.project)
  }
 }finally{
  for(const capture of view.observed.captures)capture.finish()
  for(const job of view.observed.requests.filter(job=>['attach-recording','practice-passes','practice-pass','import-practice'].includes(job.kind)))view.worker.emit('message',{id:job.id,ok:false,error:'Fixture closed'})
  await closeController(view)
 }
}))

test('listing practice A selects it for an implicit pass while preserving document and undo history',()=>practiceSourceFixture(async({root,input})=>{
 const view=await controller()
 try{
  const imported=[]
  for(const name of ['Practice A','Practice B']){
   view.command('import-practice /private/take');await flush()
   const job=view.observed.requests.findLast(job=>job.kind==='import-practice')
   const result=await importArrangementPractice(job.project,input,{projectPath:join(root,'song.json'),name})
   imported.push(result);view.worker.emit('message',{id:job.id,ok:true,result});await flush()
  }
  const [a,b]=imported
  view.command(`practice-passes ${a.asset}`);await flush()
  const listing=view.observed.requests.find(job=>job.kind==='practice-passes')
  assert.equal(listing.asset,a.asset)
  const summary=await inspectPracticePasses(listing.project,listing.asset,undefined,{sourceRoot:root,directory:root})
  view.worker.emit('message',{id:listing.id,ok:true,result:summary});await flush()
  view.command('save');await flush();assert.deepEqual(view.observed.saved.at(-1).project,b.project)
  view.command('practice-pass 1');await flush()
  const target=view.observed.requests.find(job=>job.kind==='practice-pass')
  assert.equal(target.asset,a.asset,'implicit pass must use the source whose list just completed')
  const selected=await inspectPracticePasses(target.project,target.asset,target.pass,{sourceRoot:root,directory:root})
  view.worker.emit('message',{id:target.id,ok:true,result:selected});await flush()
  view.command('save');await flush()
  const saved=view.observed.saved.at(-1).project
  assert.deepEqual(saved.clips.map(clip=>clip.asset),[a.asset])
  view.command('undo');view.command('save');await flush();assert.deepEqual(view.observed.saved.at(-1).project,b.project)
  view.command('undo');view.command('save');await flush();assert.deepEqual(view.observed.saved.at(-1).project,a.project)
 }finally{
  for(const job of view.observed.requests.filter(job=>['import-practice','practice-passes','practice-pass'].includes(job.kind)))view.worker.emit('message',{id:job.id,ok:false,error:'Fixture closed'})
  await closeController(view)
 }
}))

test('replacing a practice pass clears a child SMF2 pattern before the next Enter placement',()=>practiceSourceFixture(async({root,input})=>{
 const track=pitch=>Buffer.from([0,0x90,pitch,100,0x83,0x60,0x80,pitch,45,0,0xff,0x2f,0])
 const chunk=bytes=>{const header=Buffer.alloc(8);header.write('MTrk');header.writeUInt32BE(bytes.length,4);return Buffer.concat([header,bytes])}
 const source=importMidiSource(Buffer.concat([Buffer.from('4d546864000000060002000201e0','hex'),chunk(track(60)),chunk(track(67))]))
 const view=await controller()
 try{
  view.command('import-practice /private/take');await flush()
  const importedJob=view.observed.requests.find(job=>job.kind==='import-practice')
  const imported=await importArrangementPractice(importedJob.project,input,{projectPath:join(root,'song.json')})
  view.worker.emit('message',{id:importedJob.id,ok:true,result:imported});await flush()
  view.command(`place ${imported.asset} 0`);view.command('import-midi /music/patterns.mid');await flush()
  const midiJob=view.observed.requests.find(job=>job.kind==='import-midi'),asset={id:'patterns',name:'Patterns',kind:'midi',source}
  view.worker.emit('message',{id:midiJob.id,ok:true,result:{project:editArrangement(midiJob.project,{kind:'asset-add',asset}),asset:asset.id}});await flush()
  view.command('edit-midi patterns 2');await flush()
  const prep=view.observed.requests.find(job=>job.kind==='prepare-phrase')
  view.worker.emit('message',{id:prep.id,ok:true,result:source});await flush()
  const child=view.observed.phrases[0];assert.equal(child.options.pattern,1)
  child.finish({project:source,pattern:1,changed:true});await flush()
  const variant=view.observed.requests.find(job=>job.kind==='import-phrase'),result=importPhraseDocument(variant.project,variant.document)
  view.worker.emit('message',{id:variant.id,ok:true,result});await flush()
  view.command(`practice-pass 1 ${imported.asset}`);await flush()
  const target=view.observed.requests.find(job=>job.kind==='practice-pass')
  assert.equal(target.asset,imported.asset);assert.equal(target.region,target.project.clips[0].id)
  const selected=await inspectPracticePasses(target.project,target.asset,target.pass,{sourceRoot:root,directory:root})
  view.worker.emit('message',{id:target.id,ok:true,result:selected});await flush()
  view.command('save');await flush();const replaced=view.observed.saved.at(-1).project
  assert.equal(replaced.clips.length,1)
  assert.deepEqual([replaced.clips[0].offset,replaced.clips[0].extent,replaced.clips[0].sourceDivisor],[selected.cut.offset,selected.cut.extent,selected.cut.sourceDivisor])
  view.command('cursor 4');view.key('return');view.command('save');await flush()
  const saved=view.observed.saved.at(-1).project
  assert.equal(saved.clips.length,2,'Enter must place the selected raw practice source after SMF2 child return')
  assert.deepEqual(saved.clips.map(clip=>[clip.asset,clip.pattern]),[[imported.asset,undefined],[imported.asset,undefined]])
  assert.equal(saved.clips[1].position,4*PPQ)
  assert.deepEqual(saved.assets.find(asset=>asset.id===result.asset),result.project.assets.find(asset=>asset.id===result.asset))
  view.command('undo');view.command('save');await flush();assert.deepEqual(view.observed.saved.at(-1).project,replaced)
 }finally{
  for(const job of view.observed.requests.filter(job=>['import-practice','practice-pass'].includes(job.kind)))view.worker.emit('message',{id:job.id,ok:false,error:'Fixture closed'})
  await closeController(view)
 }
}))

const boundFixtureFont = () => {
  const bytes = Buffer.from('RIFF0000sfbk')
  return { kind: 'soundfont', engine: { kind: 'fluidsynth', version: 'fixture', controlFrames: 64 }, bankStyle: 'mma',
    font: { name: 'fixture.sf2', data: bytes.toString('base64'), sha256: createHash('sha256').update(bytes).digest('hex') } }
}
async function practiceSoundController(run) {
  await practiceSourceFixture(async ({ root, input }) => {
    const imported = await importArrangementPractice(newArrangement(), input, { projectPath: join(root, 'song.json') })
    const project = editArrangement(imported.project, { kind: 'asset-add', asset: { ...imported.project.assets[0], id: 'asset-2' } })
    await run(await controller({ project }), project)
  })
}

test('actual arrangement controller binds the explicit practice asset after selection moves; failed reselection retains it', () => practiceSoundController(async c => {
  const sound = boundFixtureFont()
  c.command('practice-soundfont asset-1 /a font.sf2'); await flush()
  assert.equal(c.observed.soundSelections.length, 1)
  assert.equal(c.observed.soundSelections[0].path, '/a font.sf2')
  c.command('asset asset-2'); await flush()
  c.observed.soundSelections[0].finish(sound); await flush()
  c.command('practice-soundfont asset-1 /unavailable.sf2'); await flush()
  c.observed.soundSelections[1].reject(new Error('FluidSynth library unavailable')); await flush()
  c.key('q'); await c.done
  const saved = c.observed.saved.at(-1).project
  assert.deepEqual(saved.assets[0].sound, sound)
  assert.equal(saved.assets[1].sound, undefined)
}))

test('editing invalidates an unfinished practice sound selection without restoring the stale project', () => practiceSoundController(async c => {
  c.command('practice-soundfont asset-1'); await flush()
  c.command('title Latest decision'); await flush()
  assert.ok(c.observed.soundSelections[0].cancels > 0)
  c.observed.soundSelections[0].finish(boundFixtureFont()); await flush()
  c.key('q'); await c.done
  const saved = c.observed.saved.at(-1).project
  assert.equal(saved.title, 'Latest decision')
  assert.equal(saved.assets[0].sound, undefined)
}))

test('close cancels and joins practice sound selection through native completion before saving original state', () => practiceSoundController(async (c, original) => {
  c.command('practice-soundfont asset-1'); await flush()
  c.key('q')
  let settled = false; c.done.then(() => { settled = true })
  await flush()
  assert.ok(c.observed.soundSelections[0].cancels > 0)
  assert.equal(settled, false)
  c.observed.soundSelections[0].finish(boundFixtureFont()); await c.done
  assert.deepEqual(c.observed.saved.at(-1).project, original)
  assert.equal(c.observed.terminated, true)
}))

test('a queued practice sound command cannot open a child after abort has already closed the view', () => practiceSoundController(async c => {
  c.command('practice-soundfont asset-1')
  c.abort.abort()
  await c.done
  assert.equal(c.observed.soundSelections.length, 0)
  assert.equal(c.observed.terminated, true)
}))
