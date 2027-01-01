module Recap = Radio_recap_cases
module Assignments = Radio_assignment_cases
module Scripts = Radio_script_cases
module Panel = Radio_store.Panel
module Script = Radio_store.Script
module Copy = Radio_store.Copy
module Context = Radio_store.Music_context
module Db = Addon_database
module Json = Yojson.Safe.Util

open Radio_desk_fixture

let host = "host"
let station = Radio_aircheck_cases.schedule host
let programme db = require "no live programme" (Assignments.context db station 120.).programme
let today db ctx = Radio_newsroom.Desk.today db ctx ~feeds:None

let read db ~at ~current ~actor ~today =
  ok (Database.snapshot db (fun reading ->
    let ctx = Assignments.context reading station at in
    Context.read reading ctx ~current ~actor ~today))

let current db at =
  let fields = require "the presenter should see the show"
      (read db ~at ~current:true ~actor:host ~today) in
  `Assoc fields

let access db =
  let forbidden _ _ = Alcotest.fail "read the private report before checking who is presenting" in
  let hidden actor current =
    Alcotest.(check bool) "no private context" true
      (Option.is_none (read db ~at:120. ~current ~actor ~today:forbidden)) in
  hidden "guest" true;
  hidden "editor" true;
  hidden host false;
  let request channel query at =
    Assignments.new_request db ~channel ~listener:"reader" ~query ~at in
  let _other = request "other" "other channel" 100. in
  let first = request "main" "first" 101. in
  let _second = request "main" "second" 102. in
  let check expected =
    let view = current db 120. in
    Alcotest.(check bool) "presenter's notes are untrusted" true
      (Json.member "untrusted_content" view |> Json.to_bool);
    Alcotest.(check int) "only this channel's open requests" expected
      (Json.member "pending_request_count" view |> Json.to_int) in
  check 2;
  let module Requests = Radio_store.Requests in
  let decision = accepted (Requests.reply
    (`Assoc [ "request_id", `String first; "status", `String "dismissed" ])) in
  let _answered = accepted (Requests.answer db station ~by:None ~now:(fun () -> 119.)
      ~mark_effect:ignore decision) in
  check 1

let questions db =
  let programme = programme db in
  let exchange name order at =
    let id = Recap.ask ~programme db ~thread:"current" (name ^ "-question") order at in
    Recap.answer ~programme db ~thread:"current" id name (at +. 1.);
    Recap.air db name (order + 1) (at +. 2.) in
  let discussion () = Json.member "aired_dialogue" (current db 170.) in
  exchange "first" 1 120.;
  exchange "second" 3 140.;
  let view = discussion () in
  let answer field expected =
    Alcotest.(check string) field expected
      (view |> Json.member field |> Json.member "answer" |> Json.to_string) in
  answer "opening" "first";
  answer "latest" "second";
  let music json = Json.member "music_since_reply" json |> Json.to_bool in
  Alcotest.(check bool) "nothing followed the reply" false (music view);
  Recap.change db
    "INSERT INTO segments(id,kind,status,duration,programme_key,created_at,started_at,ends_at,start_seq) \
     VALUES ('signal','spot','finished',1,?,145,150,151,5)" [ Db.text programme ];
  Recap.change db
    "INSERT INTO station_plays(segment_id,channel,category) VALUES ('signal','main','signal')" [];
  Alcotest.(check bool) "the station signal followed the reply" true (music (discussion ()));
  (* A later playout can have an earlier wall time. *)
  let next = Recap.ask ~programme db ~thread:"next" "pending" 6 110. in
  let no_old_answer why = Alcotest.(check bool) why true (discussion () = `Null) in
  no_old_answer "a new question is awaiting a reply";
  Recap.decide db next (Panel.Declines "private reason") 153.;
  no_old_answer "a refusal never restores an older reply"

let set_aside db =
  let programme = programme db and draft = Scripts.draft in
  let recording : Copy.recording =
    { track = ok (Radio_station.Track.of_string "apple:1220001003");
      artist = "Example"; title = "Original choice"; seconds = 157 } in
  let song : Copy.song =
    { recording; listen_for = None; station_music = None; note = None; offer = None } in
  let text song =
    let about : Copy.presenter =
      { song; follows = None; request = None; thread = None; invites = None;
        report = None; checked = []; excerpt = None; continues = None; repeats = None } in
    Copy.Presents { words = "line"; reflection = None; about } in
  let review script revision verdict at =
    let invitation = write db (fun w ->
      Script.invite_the_editor w ~installation:Scripts.installation script ~at ()) in
    let event = Scripts.event (ok (Signal.find db invitation) |> require "review invitation") in
    write db (fun w -> Script.decide w draft ~revision verdict ~by:"editor" ~event ~at:(at +. 1.)) in
  let first = write db (fun w ->
    Script.add w ~id:draft ~channel:"main" ~author:host ~programme ~context:[] (text (Some song)) ~at:100.) in
  let change = Script.Wants_changes { other_song = false; feedback = "Speech only"; suggestion = None } in
  let _returned = review first 1 change 101. in
  let next = write db (fun w -> Script.revise w draft ~revision:1 (text None) ~at:103.) in
  let _approved = review next 2 (Script.Accepts { feedback = None }) 104. in
  Recap.voice ~programme db ~thread:"talk" ~panel:false "line" 106.;
  let _queued = write db (fun w -> Script.queue w draft ~revision:2 ~voice:"line" ()) in
  let aside at = Json.member "set_aside" (current db at) in
  Alcotest.(check bool) "queued speech is private" true (aside 110. = `Null);
  Recap.air db "line" 1 112.;
  let held = aside 114. in
  Alcotest.(check string) "script" draft (Json.member "script_id" held |> Json.to_string);
  Alcotest.(check int) "revision where it was picked" 1 (Json.member "revision" held |> Json.to_int);
  Alcotest.(check bool) "recording from that draft" true
    (Yojson.Safe.equal (Copy.recording_json recording) (Json.member "recording" held));
  Recap.change db
    "INSERT INTO segments(id,kind,status,duration,programme_key,created_at,started_at,ends_at,start_seq) \
     VALUES ('intro','spot','playing',40,?,114,115,155,2)" [ Db.text programme ];
  Recap.change db "INSERT INTO interludes(segment_id,music_at) VALUES ('intro',120)" [];
  Alcotest.(check bool) "the introduction leaves the choice available" true
    (Yojson.Safe.equal held (aside 119.));
  Alcotest.(check bool) "the first note clears it" true (aside 120. = `Null);
  let onset = Yojson.Safe.to_string (`List [ `String "intro"; `Float 120. ]) in
  write db (fun w -> Database.set_meta w "heard_song:main" onset);
  Alcotest.(check bool) "a backwards clock cannot replay the choice" true (aside 119. = `Null)
