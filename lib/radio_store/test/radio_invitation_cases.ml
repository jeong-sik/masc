module Invitation = Radio_store.Invitation
module Panel = Radio_store.Panel
module Script = Radio_store.Script
module Copy = Radio_store.Copy
module Recap = Radio_recap_cases
module Json = Yojson.Safe.Util

open Radio_desk_fixture

let installation = "station"
let thread = "discussion"
let guest = "guest"
let panel = ok (Radio_station.Text.port "panel" guest)
let back = ok (Radio_station.Text.port "return" guest)

let station = ok (Radio_station.Config.of_toml {|
station = { timezone = "UTC" }
participants = { hosts = ["host"], panelists = ["guest", "other"] }
[[channels]]
id = "main"
name = "Main"
default_host = "host"
|})

let invite db ~review ~route =
  Recap.voice db ~thread ~panel:false "question" 95.;
  let item = write db (fun writer ->
    Panel.ask writer ~question:"question" ~guest ~prompt:"Private question" ~review ~at:96.) in
  let ask = item.ask.ak_id in
  let posted = write db (fun writer ->
    Signals.post writer ~binding:panel Signal.Laws.Panel_ask
      [ "ask_id", `String ask; "channel", `String "main"; "thread_id", `String thread;
        "host", `String "host"; "guest", `String guest ]
      ~key:("ask:" ^ ask) ~returns:(fun _ -> route) ~at:97. ()) in
  Recap.air db "question" 1 98.;
  let notice = require "no invitation" (ok (Signal.find db posted.id)) in
  let event = ok (Signal.event ~installation ~output:(Signal.line notice) posted.id) in
  item, notice, event

let claim db notice =
  Alcotest.(check bool) "claimed" true (write db (fun writer -> Signals.claim writer notice))

let deliver_event db (notice : Signal.kept) event =
  Alcotest.(check bool) "delivered" true
    (write db (fun writer -> Signals.delivered writer notice.id ~receipt:event ~at:99.))

let read ?(actor = Some guest) ?(site = installation) ?(outputs = [panel]) db event =
  let delivery = accepted (Command.delivery ~requested:(Some event) ~grant:(Some event))
      |> require "verified event missing" in
  Command.read db (fun db -> Invitation.read db station ~installation:site ~actor ~outputs ~now delivery)

let final result =
  match accepted result with
  | Invitation.Final view -> view
  | Pending _ -> Alcotest.fail "an old invitation is not a new question"

let string_field view field expected =
  Alcotest.(check string) field expected (Json.member field view |> Json.to_string)

let delivery db =
  let item, notice, event = invite db ~review:false ~route:(Some back) in
  let grant = Some event in
  let verify grant requested = Command.delivery ~grant ~requested in
  Alcotest.(check bool) "an ordinary call" true (accepted (verify None None) = None);
  refused "unverified_delivery" (verify None grant);
  refused "unverified_delivery" (verify (Some "") (Some ""));
  refused "unverified_delivery" (verify grant (Some "elsewhere"));
  refused "unexpected_delivery" (verify grant None);
  refused "invalid_caller" (read ~actor:None db event);
  refused "unauthorized_participant" (read ~actor:(Some "absent") db event);
  (* Knowing the event before the sender has claimed the invitation is insufficient. *)
  refused "unknown_invitation" (read ~outputs:[back] db event);
  claim db notice;
  refused "unknown_invitation" (read ~actor:(Some "other") db event);
  refused "unknown_invitation" (read ~site:"another" db event);
  refused "unknown_invitation" (read db (ok (Signal.event ~installation ~output:panel notice.id)));
  let pending () =
    match accepted (read ~outputs:[back] db event) with
    | Invitation.Final _ -> Alcotest.fail "the connected guest should be checked for airtime"
    | Pending question ->
      Alcotest.(check string) "invitation" item.ask.ak_id question.item.ask.ak_id;
      string_field (`Assoc question.summary) "output" back in
  pending ();
  deliver_event db notice event;
  pending ();
  let disconnected = final (read ~outputs:[] db event) in
  string_field disconnected "state" "open";
  Recap.decide db item.ask.ak_id (Panel.Declines "private reason") 100.;
  let declined = final (read ~outputs:[back] db event) in
  string_field declined "state" "declined";
  Alcotest.(check bool) "no private reason" false (List.mem_assoc "reason" (Json.to_assoc declined))

let answer db =
  let item, notice, event = invite db ~review:false ~route:None in
  claim db notice;
  deliver_event db notice event;
  Recap.answer db ~thread item.ask.ak_id "answer" 101.;
  let confirmed () =
    let view = final (read ~outputs:[] db event) in
    string_field view "state" "answered";
    string_field view "ask_id" item.ask.ak_id;
    string_field view "reply_segment_id" "answer";
    Json.member "started_at" view in
  Alcotest.(check bool) "queued, not heard" true (confirmed () = `Null);
  Recap.air db "answer" 2 103.;
  Alcotest.(check (float 0.)) "actual start" 103. (Json.to_float (confirmed ()));
  refused "unknown_invitation" (read ~actor:(Some "other") db event);
  Radio_script_cases.change db "UPDATE segments SET speaker='other' WHERE id='answer'" [];
  refused "unconfirmed_reply" (read db event)

let reviewed db =
  let item, notice, event = invite db ~review:true ~route:None in
  claim db notice;
  deliver_event db notice event;
  let ask = item.ask.ak_id and id = require "review id" item.review in
  let copy words = Copy.Answers {
    words = Some words; reflection = None;
    about = { ask; in_thread = thread; callout = None; aside = None; shared = false; sources = [] } } in
  let pointer revision state =
    let script = Json.member "reply_script" (final (read ~outputs:[] db event)) in
    Alcotest.(check (list string)) "only the pointer" ["revision"; "script_id"; "state"]
      (List.sort String.compare (Json.keys script));
    string_field script "script_id" id;
    string_field script "state" state;
    Alcotest.(check int) "revision" revision (Json.member "revision" script |> Json.to_int) in
  let decide draft revision verdict at =
    let message = write db (fun writer -> Script.invite_the_editor writer ~installation draft ~at ()) in
    let review = require "no review invitation" (ok (Signal.find db message)) in
    let event = Radio_script_cases.event review in
    write db (fun writer -> Script.decide writer id ~revision verdict ~by:"editor" ~event ~at) in
  let draft = write db (fun writer ->
    Script.add writer ~id ~channel:"main" ~author:guest ~programme:"show" ~context:[]
      (copy "private draft") ~at:100.) in
  pointer 1 "in_review";
  let changes = Script.Wants_changes { other_song = false; feedback = "Shorter"; suggestion = None } in
  let _returned = decide draft 1 changes 101. in
  pointer 1 "changes_requested";
  let revised = write db (fun writer -> Script.revise writer id ~revision:1 (copy "answer") ~at:102.) in
  pointer 2 "in_review";
  let _approved = decide revised 2 (Script.Accepts { feedback = None }) 103. in
  Recap.voice db ~thread ~panel:true "answer" 104.;
  let _queued = write db (fun writer -> Script.queue writer id ~revision:2 ~voice:"answer" ()) in
  Recap.decide db ask (Panel.Answers { reply = "answer"; callout = None; shared = false }) 105.;
  string_field (final (read ~outputs:[] db event)) "reply_segment_id" "answer";
  Radio_script_cases.change db "UPDATE segments SET text='private draft' WHERE id='answer'" [];
  refused "unconfirmed_reply" (read db event)
