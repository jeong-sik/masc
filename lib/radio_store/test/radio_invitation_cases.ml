module Invitation = Radio_store.Invitation
module Notices = Radio_store.Panel_notices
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

let lines outputs : Notices.lines = { outputs; returns = Fun.const None }

let private_prompt = "A quiet conversation"
let private_words = "A private answer"

let queued db =
  Recap.voice db ~thread ~panel:false "question" 95.;
  let asked = write db (fun writer ->
    Panel.ask writer ~question:"question" ~guest ~prompt:private_prompt ~review:false ~at:96.) in
  asked.ask.ak_id

let ask_now ?(current = true) ?(usable = true) db outputs at =
  write db (fun writer ->
      Notices.invite writer (lines outputs) ~channel:"main" ~question:"question" ~prepare:true
        ~on_duty:(Fun.const (Ok current)) ~fits:(Fun.const (Ok usable)) ~at)

let only_preview db =
  match ok (Signals.due db ~busy:[] ~early:true ~most:2 ~now:97.) with
  | [ notice ] -> notice
  | notices -> Alcotest.failf "expected one preview, got %d" (List.length notices)

let no_prompt (notice : Signal.kept) =
  let rec private_content : Yojson.Safe.t -> bool = function
    | `String text -> text = private_prompt || text = private_words
    | `Assoc fields -> List.exists (fun (_, value) -> private_content value) fields
    | `List values -> List.exists private_content values
    | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> false in
  Alcotest.(check bool) "no private prompt or answer" false (private_content (`Assoc notice.payload))

let preview_received db =
  let ask = queued db in
  let check = Alcotest.(check bool) in
  check "no preview on a shared line" false (ask_now db [Signal.cue] 97.);
  check "not this programme" false (ask_now ~current:false db [panel] 97.);
  check "not usable" false (ask_now ~usable:false db [panel] 97.);
  check "the guest can prepare" true (ask_now db [panel] 97.);
  let preview = only_preview db in
  no_prompt preview;
  check "not due without preparation" false (ok (Signals.eligible db preview.id ~early:false ~now:97.));
  let event = ok (Signal.event ~installation ~output:panel preview.id) in
  claim db preview;
  deliver_event db preview event;
  Recap.air db "question" 1 100.;
  check "no second invitation after delivery" false (ask_now db [Signal.cue] 101.);
  check "no outstanding cue" true (due db = []);
  let kept = require "missing receipt" (ok (Signal.find db preview.id)) in
  Alcotest.(check (option string)) "the same receipt" (Some event) kept.receipt;
  Alcotest.(check (option string)) "same question" (Some ask) (Signal.text_in kept.payload "ask_id")

let preview_moved db =
  let ask = queued db in
  let check = Alcotest.(check bool) in
  check "reserve the private line" true (ask_now db [panel] 97.);
  let preview = only_preview db in
  Recap.air db "question" 1 98.;
  check "guest disconnected" true (ask_now db [Signal.cue] 99.);
  let cue = next db in
  Alcotest.(check string) "the shared line" Signal.cue cue.binding;
  Alcotest.(check (option string)) "keeps the question" (Some ask) (Signal.text_in cue.payload "ask_id");
  check "the cue is live" false (Signal.says cue.payload "prepare");
  no_prompt cue;
  check "the reserved copy cannot leave" false (write db (fun writer -> Signals.claim writer preview));
  check "a reconnected guest gets no duplicate" false (ask_now db [panel] 100.);
  Alcotest.(check string) "one pending delivery" cue.id (next db).id

let no_line db =
  let ask = queued db in
  Recap.air db "question" 1 98.;
  Alcotest.(check bool) "record even without a live wire" true (ask_now db [] 99.);
  let notice = next db in
  Alcotest.(check string) "the missing line still belongs to the guest" panel notice.binding;
  Alcotest.(check (option string)) "same invitation" (Some ask) (Signal.text_in notice.payload "ask_id");
  Alcotest.(check bool) "do not also create a shared call" false (ask_now db [Signal.cue] 100.);
  Alcotest.(check string) "keep one pending notice" notice.id (next db).id

let early_decline db =
  let ask = queued db in
  let posted = write db (fun writer ->
      let open Result.Syntax in
      let* recorded = Panel.decide writer ask (Panel.Declines "not_available") ~at:97. in
      if not recorded then Error "an open invitation must take a decision"
      else Notices.answered writer station (lines [Signal.cue]) ~ask ~at:97.) in
  Alcotest.(check bool) "tell the presenter" true posted;
  let cue = next db in
  no_prompt cue;
  Alcotest.(check string) "shared notice" Signal.cue cue.binding;
  Alcotest.(check bool) "decided before airtime" true (Signal.says cue.payload "prepared");
  Alcotest.(check (option string)) "decision" (Some "decline") (Signal.text_in cue.payload "decision");
  Alcotest.(check (option string)) "reason" (Some "not_available") (Signal.text_in cue.payload "reason");
  let mic = ok (Radio_station.Text.port "mic" "host") in
  Alcotest.(check bool) "no second notice on the host line" false
    (write db (fun writer -> Notices.answered writer station (lines [mic]) ~ask ~at:98.));
  Recap.air db "question" 1 99.;
  Alcotest.(check bool) "no invitation follows a decision" false (ask_now db [panel] 100.)

let changed_speaker db =
  let ask = queued db in
  Recap.air db "question" 1 98.;
  Recap.answer db ~thread ask "answer" 99.;
  Radio_script_cases.change db "UPDATE segments SET speaker='other' WHERE id='answer'" [];
  let post = Database.transaction db (fun writer ->
      Notices.answered writer station (lines [Signal.cue]) ~ask ~at:100.) in
  Alcotest.(check bool) "the other guest did not answer" true (Result.is_error post);
  Alcotest.(check bool) "no decision attributed to another speaker" true (due db = [])

let guest_answer db =
  let ask = queued db in
  Recap.air db "question" 1 98.;
  Recap.voice db ~thread ~panel:true "answer" 99.;
  Radio_script_cases.change db "UPDATE segments SET text=? WHERE id='answer'" [Addon_database.text private_words];
  let mic = ok (Radio_station.Text.port "mic" "host") in
  let answer writer =
    let open Result.Syntax in
    let* accepted = Panel.decide writer ask (Panel.Answers { reply = "answer"; callout = None; shared = false }) ~at:100. in
    if not accepted then Error "the answer was already recorded"
    else Notices.answered writer station (lines [mic]) ~ask ~at:100. in
  let interrupted = Database.transaction db (fun writer ->
      Result.bind (answer writer) (fun queued ->
        Alcotest.(check bool) "notification prepared" true queued;
        Error "stop before committing")) in
  Alcotest.(check (result unit string)) "abort after notification" (Error "stop before committing") interrupted;
  Alcotest.(check bool) "no notice escaped" true (due db = []);
  Alcotest.(check bool) "record the answer and notify once" true (write db answer);
  let notice = next db in
  no_prompt notice;
  Alcotest.(check string) "host only" mic notice.binding;
  Alcotest.(check (option string)) "the queued segment" (Some "answer") (Signal.text_in notice.payload "reply_segment_id");
  Alcotest.(check bool) "switching to a cue cannot duplicate the reply" false
    (write db (fun writer -> Notices.answered writer station (lines [Signal.cue]) ~ask ~at:101.));
  Recap.air db "answer" 2 102.;
  Alcotest.(check bool) "no notice for an answer that has left the queue" true
    (Result.is_error (Database.transaction db (fun writer -> Notices.answered writer station (lines [mic]) ~ask ~at:103.)))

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
  Alcotest.(check bool) "awaiting playout" true (confirmed () = `Null);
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
    words = Some words; reflection = None; note = None;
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
