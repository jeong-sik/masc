// Production live-input decisions with only device/property/send effects replaced.
// No CoreMIDI registration, discovery, audio, hardware sends or TUI snapshots.
import { sourceGroups, sourcePaths } from '../native-programs.mjs'
import assert from 'node:assert/strict'
import {readFile,writeFile,mkdtemp,rm} from 'node:fs/promises'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
import {spawnSync} from 'node:child_process'
const directory=await mkdtemp(join(tmpdir(),'masc-live-midi-decisions-'))
try {
 let output=await readFile(new URL('UmpOutput.swift',import.meta.url),'utf8')
 const replace=(first,last,value)=>{const a=output.indexOf(first),b=output.indexOf(last,a);assert.ok(a>=0&&b>a);output=output.slice(0,a)+value+'\n'+output.slice(b)}
 replace('    func prepare()', '    func checkDestinations()', '    func prepare() throws { for binding in bindings { guard binding.destination != "44" else { throw MidiFailure("instrument is unplugged") }; selected[binding.source]=Destination(endpoint:1,uid:Int32(binding.destination)!,name:"Instrument");nativeProtocols[binding.destination] = .midi2 } }')
 replace('    func checkDestinations()', '    func send(', '    func checkDestinations() throws { if unavailable { throw MidiFailure("endpoint lost") } }')
 replace('    func send(', '    func apply(', '    func send(_ words:[UInt32],source:String)throws { sent.append((source,words));if failNext {failNext=false;throw MidiFailure("uncertain acquisition")} }')
 await writeFile(join(directory,'Output.swift'),output+'\nvar sent:[(String,[UInt32])]=[];var unavailable=false;var failNext=false\n')
 const live=(await readFile(new URL('UmpLiveInput.swift',import.meta.url),'utf8')).replaceAll('MIDIObjectGetIntegerProperty(', 'reviewProperty(').replaceAll('kMIDIPropertyUniqueID', 'reviewIdentityKey').replaceAll('kMIDIPropertyOffline', 'reviewOfflineKey')
  .replaceAll('MIDIObjectFindByUniqueID(', 'reviewFind(').replaceAll('MIDIPortConnectSource(', 'reviewConnect(').replaceAll('MIDIPortDisconnectSource(', 'reviewDisconnect(')
 const tail=live.slice(live.indexOf('        state = .running\n'),live.indexOf('\n    }\n    func fail('))
 assert.ok(tail.length>0)
 await writeFile(join(directory,'Live.swift'),live+'\nextension UmpLiveInput { func reviewStartup() throws {\n'+tail+'\n} }\n')
 const main=`import Foundation
import CoreMIDI
func refuses(_ action:()throws->Void){do{try action();preconditionFailure("invalid live input admitted")}catch{}}
let reviewIdentityKey = "uniqueID" as CFString,reviewOfflineKey = "offline" as CFString
var identity:Int32=10,propertyFailure=false,offline:Int32=0
func reviewProperty(_ object:MIDIObjectRef,_ key:CFString,_ value:UnsafeMutablePointer<Int32>)->OSStatus {
 if propertyFailure{return -1};value.pointee = key == reviewIdentityKey ? (object==9 ? identity : Int32(object)) : offline;return 0
}
func reviewFind(_ uid:Int32,_ object:UnsafeMutablePointer<MIDIObjectRef>,_ type:UnsafeMutablePointer<MIDIObjectType>)->OSStatus{guard uid != 99 else{return kMIDIObjectNotFound};object.pointee=MIDIObjectRef(uid);type.pointee = .source;return 0}
func reviewConnect(_ port:MIDIPortRef,_ source:MIDIEndpointRef,_ context:UnsafeMutableRawPointer?)->OSStatus{0}
func reviewDisconnect(_ port:MIDIPortRef,_ source:MIDIEndpointRef){}
func pump(until condition:()->Bool){let end=Date().addingTimeInterval(3);while !condition(){precondition(Date()<end,"owned lifecycle did not drain");RunLoop.main.run(until:Date().addingTimeInterval(0.001))}}
func scope(_ group:UInt8,_ channel:UInt8)->UmpLiveScope{.channels([UmpLiveChannel(group:group,channel:channel)])}
func plan(_ routes:[UmpLiveRoute],_ reserved:[UmpLiveClaim]=[])->UmpLivePlan{UmpLivePlan(schemaVersion:1,routes:routes.enumerated().map{UmpLiveRoute(key:"k\\($0.offset)",source:$0.element.source,destination:$0.element.destination,scope:$0.element.scope)},reserved:reserved)}
func route(_ source:String="10",_ destination:String="42",_ scope:UmpLiveScope = .endpoint)->UmpLiveRoute{UmpLiveRoute(key:"\\(source):\\(destination)",source:source,destination:destination,scope:scope)}
let on:[UInt32]=[0x43953c03,0x90012345],off:[UInt32]=[0x43853c00,0x12340000],bend:[UInt32]=[0x43e50000,0x87654321]
let pedal:[UInt32]=[0x43b54000,0xffffffff],sx:[UInt32]=[0x33120102,0]
// Admission compares physical destination/group/channel, including reservations.
refuses{try plan([route(),route("11")]).validate()}
refuses{try plan([route()], [UmpLiveClaim(destination:"42",scope:scope(3,5))]).validate()}
refuses{try plan([route("010")]).validate()}
refuses{try plan([route("10","42",.channels([]))]).validate()}
refuses{try plan([route("10","42",scope(16,0))]).validate()}
try plan([route("10","42",scope(3,5)),route("11","42",scope(1,2))], [UmpLiveClaim(destination:"42",scope:scope(0,1))]).validate()
for invalid in [#"{"kind":"endpoint","channels":[]}"#,#"{"kind":"channels","channels":[{"group":0,"channel":0},{"group":0,"channel":0}]}"#,#"{"kind":"unknown"}"#] {refuses{_ = try JSONDecoder().decode(UmpLiveScope.self,from:Data(invalid.utf8))}}
let source=UmpLiveSource(endpoint:9,uid:10);try source.check();identity=11;refuses{try source.check()};identity=10
propertyFailure=true;refuses{try source.check()};propertyFailure=false;offline=1;refuses{try source.check()};offline=0
func owner(_ value:UmpLivePlan=plan([route()]))throws->UmpLiveInput{let o=try UmpLiveInput(plan:value);o.sources=[9:source];o.state = .running;o.accepting=true;o.now={100};return o}
func input(_ owner:UmpLiveInput,_ words:[UInt32],host:UInt64=100,protocolID:MIDIProtocolID = ._2_0,from endpoint:Int=9){
 let size=MemoryLayout<MIDIEventList>.size+words.count*4
 let raw=UnsafeMutableRawPointer.allocate(byteCount:size,alignment:MemoryLayout<MIDIEventList>.alignment);defer{raw.deallocate()}
 let list=raw.assumingMemoryBound(to:MIDIEventList.self),first=MIDIEventListInit(list,protocolID)
 words.withUnsafeBufferPointer{_ = MIDIEventListAdd(list,size,first,host,$0.count,$0.baseAddress!)}
 owner.receive(UnsafePointer(list),context:UnsafeMutableRawPointer(bitPattern:endpoint))
}
func close(_ owner:UmpLiveInput,_ failed:Bool=false){var ended=0;owner.onClosed={error in precondition((error != nil)==failed);ended+=1};owner.stop();pump{owner.state == .closed};precondition(ended==1 && owner.pendingWords==0 && owner.pending.isEmpty && !owner.accepting && owner.outputs.allSatisfy{$0.closed});owner.stop();precondition(ended==1)}
// The active acknowledgement must retain its first callback, while sends stay
// behind that acknowledgement on the main lifecycle. The startup tail is read
// from production source above; OS resource creation remains a separate probe.
let startup=try owner();startup.state = .idle;startup.accepting=false;sent=[]
startup.onEvent={_ in input(startup,on);precondition(sent.isEmpty && startup.pendingWords==2)}
try startup.reviewStartup();pump{startup.pendingWords==0};precondition(sent.map{$0.1}==[on]);close(startup)
// A callback failure latched before a queued handoff runs cannot acquire a voice.
let latched=try owner();sent=[];input(latched,on);input(latched,[0x20903c7f],protocolID:._1_0)
precondition(latched.firstFailure != nil && !latched.accepting);pump{latched.state == .closed}
precondition(sent.isEmpty && latched.pendingWords==0)
// A keyboard whose route is still opening or has just closed can call as well. It
// reaches no route, and the keyboards that play go on.
let joining=try owner();sent=[];input(joining,on,from:11);input(joining,on);pump{joining.pendingWords==0}
precondition(joining.firstFailure == nil && sent.map{$0.1}==[on]);close(joining)
// A large variable-sized event packet preserves complete messages and exact words.
let large=try owner();sent=[];let words=Array(repeating:on+off,count:40).flatMap{$0};input(large,words)
precondition(large.pendingWords==160);pump{large.pendingWords==0};precondition(sent.flatMap{$0.1}==words);close(large)
// Future packets remain queued, sorting by timestamp then callback admission.
let future=try owner();sent=[]
input(future,bend,host:1_000_000_000_000);input(future,on,host:1_000_000_000_000);input(future,off,host:2_000_000_000_000)
pump{future.pending.count==3};precondition(sent.isEmpty)
future.now={999_999_999_999};future.tick();precondition(sent.isEmpty)
future.now={1_000_000_000_000};future.tick();precondition(sent.map{$0.1}==[bend,on] && future.pendingWords==2)
future.now={2_000_000_000_000};future.tick();precondition(sent.map{$0.1}==[bend,on,off]);close(future)
// Channel filters do not forward another group or system/SysEx traffic.
let selected=try owner(plan([route("10","42",scope(3,5)),route("10","42",scope(1,2))]));sent=[]
let other:[UInt32]=[0x41923d00,0x80010000];input(selected,on+other+sx);pump{selected.pendingWords==0}
precondition(sent.map{$0.1}==[on,other] && selected.forwarded==2 && selected.filtered==4);close(selected)
// A set refuses each route it cannot use by itself, with a reason: shared channels,
// the backing's channels, a missing keyboard, a closed instrument. The route that
// plays keeps its output and its held note, also when its own change is refused.
func set(_ owner:UmpLiveInput,_ routes:[UmpLiveRoute],_ reserved:[UmpLiveClaim]=[],live:[String],refused:[String]=[])throws{
 var ack:[String:Any]=[:];owner.onEvent={ack=$0};try owner.set(routes:routes,reserved:reserved)
 let rejected=ack["rejected"] as! [[String:String]]
 precondition((ack["bindings"] as! [[String:Any]]).map{$0["key"] as! String}==live && rejected.map{$0["key"]!}==refused && rejected.allSatisfy{!$0["reason"]!.isEmpty})
}
let playing=route("10","42",scope(3,5)),taken=UmpLiveClaim(destination:"42",scope:scope(0,1))
let changing=try owner(UmpLivePlan(schemaVersion:1,routes:[playing],reserved:[])),kept=changing.outputs[0]
try kept.prepare();sent=[];input(changing,on);pump{changing.pendingWords==0}
try set(changing,[playing,route("11","42")],live:["10:42"],refused:["11:42"])
try set(changing,[playing,route("11","42",scope(0,1))],[taken],live:["10:42"],refused:["11:42"])
try set(changing,[playing,route("99","43"),route("11","44")],live:["10:42"],refused:["99:43","11:44"])
try set(changing,[route("10","42",scope(0,1))],[taken],live:["10:42"],refused:["10:42"])
precondition(changing.state == .running && changing.activeRoutes==[playing] && changing.outputs[0]===kept && changing.sources.count==1 && sent.map{$0.1}==[on])
try set(changing,[playing,route("11","43")],live:["10:42","11:43"]);precondition(changing.outputs[0]===kept && changing.sources.count==2)
try set(changing,[route("11","43")],live:["11:43"]);precondition(kept.closed && sent.map{$0.1}==[on,[0x43853c00,0]])
try set(changing,[route("11","43"),playing],[UmpLiveClaim(destination:"43",scope:scope(0,1))],live:["10:42"],refused:["11:43"]);close(changing)
// Shutdown closes callback admission before queued handoffs. None can send, and
// the stopped acknowledgement follows their reservation release.
let handoff=try owner();sent=[];input(handoff,on);input(handoff,bend,host:1_000_000_000_000)
precondition(handoff.pendingWords==4);close(handoff);precondition(sent.isEmpty)
// Due voice/pedal/partial-exclusive acquisitions are cleaned, not broad resets.
let owned=try owner();sent=[];input(owned,on+pedal+sx);pump{owned.pendingWords==0};close(owned)
precondition(sent.count==6 && owned.outputs[0].held.isEmpty && owned.outputs[0].pedals.isEmpty && owned.outputs[0].exclusive.isEmpty)
// An uncertain send still retains ownership so stop attempts its scoped release.
let uncertain=try owner();sent=[];failNext=true;var failed=false;uncertain.onClosed={error in failed=error != nil}
input(uncertain,on);pump{uncertain.state == .closed};precondition(failed && sent.map{$0.1}==[on,[0x43853c00,0]] && uncertain.pendingWords==0)
// Truncated frames are rejected before any message from that packet is sent.
let truncated=try owner();sent=[];input(truncated,bend+[on[0]]);pump{truncated.state == .closed};precondition(truncated.firstFailure != nil && sent.isEmpty && truncated.pendingWords==0)
// Pending payload capacity includes callback handoffs, not cumulative usage.
let saturated=try owner();sent=[];for _ in 0..<8{input(saturated,Array(repeating:UInt32(0),count:8_192),host:1_000_000_000_000)}
precondition(saturated.pendingWords==UmpLiveInput.maximumPendingWords);input(saturated,on)
pump{saturated.state == .closed};precondition(saturated.firstFailure != nil && saturated.pendingWords==0 && sent.isEmpty)
let reused=try owner();sent=[];for _ in 0..<9{input(reused,Array(repeating:UInt32(0),count:8_192));pump{reused.pendingWords==0}}
precondition(reused.forwarded==73_728);close(reused)
let protocolFailure=try owner();sent=[];input(protocolFailure,[0x20903c7f],protocolID:._1_0);pump{protocolFailure.state == .closed};precondition(protocolFailure.firstFailure != nil && sent.isEmpty)
print("LIVE_MIDI_DECISIONS_PASS: physical leases, UID pinning, routes refused one by one, raw variable packet fidelity, exact ordered future deadlines, filtering, queued callback stop barrier, scoped/uncertain cleanup, truncated framing, explicit bounded in-flight overflow, reusable capacity, protocol refusal")
`
 await writeFile(join(directory,'main.swift'),main)
 const files=sourcePaths(sourceGroups.ump,{without:['UmpOutput']})
 let result=spawnSync('xcrun',['swiftc','-D','MIDI_LIBRARY',...files,join(directory,'Output.swift'),join(directory,'Live.swift'),join(directory,'main.swift'),'-o',join(directory,'probe'),'-framework','CoreMIDI'],{encoding:'utf8'})
 assert.equal(result.status,0,result.stderr)
 result=spawnSync(join(directory,'probe'),[],{encoding:'utf8'});assert.equal(result.status,0,JSON.stringify({error:result.error,signal:result.signal,stdout:result.stdout,stderr:result.stderr}));console.log(result.stdout.trim())
}finally{await rm(directory,{recursive:true,force:true})}
