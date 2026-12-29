// Production live-input decisions on the scripted MIDI driver: no client,
// discovery, audio or hardware sends.
import { deviceFree, runSwift } from '../test/helpers/swift-harness.mjs'
import {writeFile,mkdtemp,rm} from 'node:fs/promises'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
import {fileURLToPath} from 'node:url'
const directory=await mkdtemp(join(tmpdir(),'masc-live-midi-decisions-'))
try {
 const main=`import Foundation
func refuses(_ action:()throws->Void){do{try action();preconditionFailure("invalid live input admitted")}catch{}}
FakeMidi.endpoints=[9:FakeEndpoint(uid:10,kind:.source),11:FakeEndpoint(uid:11,kind:.source),42:FakeEndpoint(uid:42),43:FakeEndpoint(uid:43)]
var sent:[(endpoint:MidiEndpoint,words:[UInt32])]{get{FakeMidi.words}set{FakeMidi.words=newValue}}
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
let source=try MidiSource.selected("10");precondition(source.endpoint==9);try source.check()
FakeMidi.endpoints[9]=FakeEndpoint(uid:11,kind:.source);refuses{try source.check()}
FakeMidi.endpoints[9]=nil;refuses{try source.check()}
FakeMidi.endpoints[9]=FakeEndpoint(uid:10,kind:.source,offline:true);refuses{try source.check()}
FakeMidi.endpoints[9]=FakeEndpoint(uid:10,kind:.source)
func owner(_ value:UmpLivePlan=plan([route()]))throws->UmpLiveInput{let o=try UmpLiveInput(plan:value);o.now={100};try o.start();return o}
func input(_ owner:UmpLiveInput,_ words:[UInt32],host:UInt64=100,wire:UmpNativeProtocol = .midi2,from endpoint:MidiEndpoint=9){
 owner.receive(MidiDelivery(source:endpoint,wire:wire,packets:[MidiPacket(host:host,words:words)]))
}
func close(_ owner:UmpLiveInput,_ failed:Bool=false){var ended=0;owner.onClosed={error in precondition((error != nil)==failed);ended+=1};owner.stop();pump{owner.state == .closed};precondition(ended==1 && owner.pendingWords==0 && owner.pending.isEmpty && !owner.accepting && owner.outputs.allSatisfy{$0.closed});owner.stop();precondition(ended==1)}
// The active acknowledgement must retain its first callback, while sends stay
// behind that acknowledgement on the main lifecycle.
let startup=try UmpLiveInput(plan:plan([route()]));startup.now={100};sent=[]
startup.onEvent={_ in input(startup,on);precondition(sent.isEmpty && startup.pendingWords==2)}
try startup.start();pump{startup.pendingWords==0};precondition(sent.map{$0.1}==[on]);close(startup)
// A callback failure latched before a queued handoff runs cannot acquire a voice.
let latched=try owner();sent=[];input(latched,on);input(latched,[0x20903c7f],wire:.midi1)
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
sent=[];input(changing,on);pump{changing.pendingWords==0}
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
let uncertain=try owner();sent=[];FakeMidi.failsNextSend=true;var failed=false;uncertain.onClosed={error in failed=error != nil}
input(uncertain,on);pump{uncertain.state == .closed};precondition(failed && sent.map{$0.1}==[on,[0x43853c00,0]] && uncertain.pendingWords==0)
// Truncated frames are rejected before any message from that packet is sent.
let truncated=try owner();sent=[];input(truncated,bend+[on[0]]);pump{truncated.state == .closed};precondition(truncated.firstFailure != nil && sent.isEmpty && truncated.pendingWords==0)
// Pending payload capacity includes callback handoffs, not cumulative usage.
let saturated=try owner();sent=[];for _ in 0..<8{input(saturated,Array(repeating:UInt32(0),count:8_192),host:1_000_000_000_000)}
precondition(saturated.pendingWords==UmpLiveInput.maximumPendingWords);input(saturated,on)
pump{saturated.state == .closed};precondition(saturated.firstFailure != nil && saturated.pendingWords==0 && sent.isEmpty)
let reused=try owner();sent=[];for _ in 0..<9{input(reused,Array(repeating:UInt32(0),count:8_192));pump{reused.pendingWords==0}}
precondition(reused.forwarded==73_728);close(reused)
let protocolFailure=try owner();sent=[];input(protocolFailure,[0x20903c7f],wire:.midi1);pump{protocolFailure.state == .closed};precondition(protocolFailure.firstFailure != nil && sent.isEmpty)
print("LIVE_MIDI_DECISIONS_PASS: physical leases, UID pinning, routes refused one by one, raw variable packet fidelity, exact ordered future deadlines, filtering, queued callback stop barrier, scoped/uncertain cleanup, truncated framing, explicit bounded in-flight overflow, reusable capacity, protocol refusal")
`
 await writeFile(join(directory,'main.swift'),main)
 console.log(runSwift([...deviceFree('ump'),fileURLToPath(new URL('UmpLiveInput.swift',import.meta.url)),join(directory,'main.swift')],join(directory,'probe')))
}finally{await rm(directory,{recursive:true,force:true})}
