(* Put a guest reply next to the question it answers. Reopen the
   station between attempts so only committed state can carry over. *)
open Radio_desk_fixture

module Ask = Radio_store.Ask
module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Panel = Radio_store.Panel
module Piece = Radio_store.Piece
module Release = Radio_store.Script_release
module Retake = Radio_retake_cases
module Retakes = Radio_store.Retakes
module Script = Radio_store.Script
module Studio = Radio_store.Studio

let question = "opening"
let thread = "discussion"
let author = "guest"
let config = { (Radio_aircheck_cases.schedule "host") with review_prepared_replies = true }
let context db at = Radio_assignment_cases.context db config at

let approve db =
  let programme = require "no programme" (context db now).programme in
  Radio_recap_cases.voice db ~programme ~thread ~panel:false question 90.;
  let asked = write db (fun writer ->
    Panel.ask writer ~question ~guest:author ~prompt:"What did you hear?" ~review:true ~at:95.) in
  let ask = asked.ask.ak_id and id = require "missing review" asked.review in
  let reply = Copy.Answers {
    words = Some "Good evening"; reflection = None; note = None;
    about = { ask; in_thread = thread; callout = None; aside = None; shared = false; sources = [] }
  } in
  let notice = Draft.submit db ~id ~programme ~author reply in
  Radio_author_cases.received db notice;
  let decision = Script.Accepts { feedback = Some "An independent account" } in
  let approved = write db (fun writer ->
    Script.decide writer id ~revision:1 decision ~by:"editor" ~event:(Draft.event notice) ~at:110.) in
  ask, approved

let invitation db ask = require "missing invitation" (ok (Ask.find db ask))

let script db (approved : Script.kept) =
  require "missing answer" (ok (Script.find db approved.script.sc_id))

let answers db =
  Radio_release_cases.ids db
    "SELECT json_extract(payload_json, '$.reply_segment_id') FROM signals WHERE kind = 'radio_panel_reply'"

let still_open (ask, approved) db =
  let item = invitation db ask in
  let kept = script db approved in
  Alcotest.(check bool) "still open" true (item.ask.ak_state = Open);
  Alcotest.(check (option string)) "no provisional reply" None item.ask.ak_reply;
  Alcotest.(check bool) "unchanged approval" true
    (approved.script = kept.script && approved.version = kept.version);
  Alcotest.(check (list string)) "only the question" [question]
    (Radio_release_cases.ids db "SELECT id FROM segments");
  Alcotest.(check (list string)) "no tentative notice" [] (answers db)

let attempt db ~at ~handoff ~seconds observe =
  let open Result.Syntax in
  let station = Retakes.create db in
  let selected = Retake.only station at in
  let audio : Release.recording = {
    speaker = author; words = require "missing words" (Copy.words selected.version.copy);
    file = String.make 64 'b' ^ ".mp3"; seconds
  } in
  let desk = Retake.desk ~prepared:true station in
  let clock () = at in
  Retakes.run station ~now:clock ~retry_seconds:Retake.retry_seconds selected (fun recording ->
    let* answer = Release.with_approval recording ~now:clock (fun approval ->
      let file = Database.reading approval.writer in
      let ctx = context file at in
      let order voice =
        let* first = Piece.find file question in
        let* first = Option.to_result first ~none:"the question is gone" in
        Ok (handoff, [first; voice]) in
      let booth : Studio.booth = {
        prepare = true; lines = { outputs = [Signal.cue]; returns = Fun.const None };
        on_duty = Fun.const (Ok true); ready = Fun.const true; tick = 1.; order
      } in
      let* () = Database.set_meta approval.writer "known_before_placement" "present" in
      observe (Studio.publish approval ctx ~desk ~feeds:None booth audio)) in
    Option.to_result answer ~none:"the decision changed during recording")

let handover db = require "no handover" (Radio_store.Clock.programme_end (context db now))

let selection_deadline db =
  let open Result.Syntax in
  let module Line = Radio_speech_cases in
  let module Scripts = Radio_release_cases in
  let request = Scripts.requested db in
  Line.insert_extra db (Scripts.context db);
  let station = Retakes.create db in
  let offer : Copy.offer = { proposals = [{ edition = "morning"; curator = "another" }]; deadline = 500 } in
  let desk = Retake.desk ~origin:(fun _ _ -> Ok (Some offer)) station in
  let attempt at order =
    let selected = Retake.only station at in
    let song = require "missing approved song" (Copy.song selected.version.copy) in
    let track = Radio_station.Track.to_string song.recording.track in
    let audio : Release.recording = {
      speaker = selected.script.sc_author;
      words = require "missing approved words" (Copy.words selected.version.copy);
      file = String.make 64 'b' ^ ".mp3"; seconds = 2.;
    } in
    let clock () = at in
    Retakes.run station ~now:clock ~retry_seconds:Retake.retry_seconds selected (fun recording ->
      let* result = Release.with_approval recording ~now:clock (fun approval ->
        let file = Database.reading approval.writer in
        let ctx = Radio_assignment_cases.context file Scripts.config at in
        (* Only the selection expires. The show still has room for both orders. *)
        let ending = float_of_int offer.deadline -. 1. in
        let booth, observed = Line.requested_order file ~ending ~track order in
        let* outcome = Studio.publish approval ctx ~desk ~feeds:None booth audio in
        observed ();
        match outcome with
        | Postponed why -> Ok (Retakes.Retry why)
        | Published _ -> Ok Retakes.Settled
        | Withdrawn -> Alcotest.fail "the same approved pair can run earlier") in
      Option.to_result result ~none:"approval changed unexpectedly") in
  let original = Scripts.latest db in
  Alcotest.(check bool) "the song would miss its selection deadline" false (ok (attempt now Displaced));
  let kept = Scripts.latest db in
  Alcotest.(check bool) "the same script and credits remain approved" true
    (original.script = kept.script && original.version = kept.version);
  Alcotest.(check (list string)) "no provisional pieces" [Line.extra] (Line.queued db);
  Alcotest.(check (list string)) "no introduction left behind" [] (Line.intros db);
  Alcotest.(check (list string)) "no publication notice" []
    (Scripts.ids db "SELECT id FROM signals WHERE kind='radio_script_queued'");
  let waiting = ok (Radio_store.Requests.unanswered db ()) in
  Alcotest.(check (list string)) "the listener can still be answered" [request]
    (List.map (fun (item : Radio_store.Requests.kept) -> item.id) waiting);
  Alcotest.(check bool) "the offer still fits in the original order" true (ok (attempt (now +. 5.) On_time));
  let queued = Scripts.latest db in
  let song = require "missing selected song" queued.song in
  let voice = require "missing introduction" queued.voice in
  let listener, answer = require "missing reply" (Script.promised queued) in
  Alcotest.(check (pair string string)) "the recording answers the original listener"
    (request, song.piece.pc_id) (listener, answer.piece.pc_id);
  Alcotest.(check (list string)) "no duplicate pair after retry"
    [Line.extra; voice.piece.pc_id; song.piece.pc_id]
    (Scripts.ids db "SELECT id FROM segments WHERE status='queued' ORDER BY rowid");
  Alcotest.(check (list string)) "one notice after retry"
    [ok (Radio_station.Text.port "script" "rin")]
    (Scripts.ids db "SELECT binding FROM signals WHERE kind='radio_script_queued'")

let postpone db =
  let answer = approve db in
  let inspect result =
    match ok result with
    | Studio.Postponed why -> Ok (Retakes.Retry why)
    | Published _ | Withdrawn -> Alcotest.fail "a full queue should only delay the reply" in
  let queued = attempt db ~at:now ~handoff:(handover db -. 2.) ~seconds:2. inspect in
  Alcotest.(check bool) "not yet published" false (ok queued);
  answer

let publish ((ask, approved) as answer) db =
  still_open answer db;
  Alcotest.(check (option string)) "the outer write committed" (Some "present")
    (ok (Database.meta db "known_before_placement"));
  let inspect result =
    match ok result with
    | Studio.Published _ -> Ok Retakes.Settled
    | Withdrawn | Postponed _ -> Alcotest.fail "the queue has room" in
  let at = now +. 5. in
  Alcotest.(check bool) "retry admitted" true (ok (attempt db ~at ~handoff:at ~seconds:2. inspect));
  let voice = require "reply was not queued" (script db approved).voice in
  let id = voice.piece.pc_id in
  Alcotest.(check (option string)) "answered by this take" (Some id) (invitation db ask).ask.ak_reply;
  Alcotest.(check (list string)) "one notice for this take" [id] (answers db)

let refuse_withdrawal db =
  let answer = approve db in
  (* This cannot fire until the tentative reply has been discarded and
     the withdrawal has actually changed the invitation. *)
  let _ = write db (fun writer ->
    Database.change writer
      "CREATE TEMP TRIGGER after_guest_withdrawal BEFORE UPDATE OF cancellation_reason ON main.radio_scripts \
       WHEN NEW.cancellation_reason = 'no_airtime' AND EXISTS \
       (SELECT 1 FROM panel_asks WHERE reply_review_id = NEW.script_id AND state = 'withdrawn') \
       BEGIN SELECT RAISE(FAIL, 'after the guest was withdrawn'); END" []) in
  let inspect = function
    | Ok _ -> Alcotest.fail "the withdrawal had to fail"
    | Error why ->
      Alcotest.(check string) "the invitation changed first" "after the guest was withdrawn" why;
      Ok Retakes.Settled in
  let result = attempt db ~at:now ~handoff:now ~seconds:(handover db -. now) inspect in
  Alcotest.(check bool) "catching that error cannot commit" true (Result.is_error result);
  answer

let withdraw ((ask, approved) as answer) db =
  still_open answer db;
  Alcotest.(check (option string)) "the outer write rolled back" None
    (ok (Database.meta db "known_before_placement"));
  let inspect result =
    match ok result with
    | Studio.Withdrawn -> Ok Retakes.Settled
    | Published _ | Postponed _ -> Alcotest.fail "no time for this reply even at the front" in
  let at = now +. 5. in
  let retried = attempt db ~at ~handoff:at ~seconds:(handover db -. now) inspect in
  Alcotest.(check bool) "withdrawal committed" true (ok retried);
  let item = invitation db ask in
  Alcotest.(check bool) "the guest was withdrawn" true (item.ask.ak_state = Withdrawn);
  Alcotest.(check (option string)) "guest reason" (Some "no_airtime") item.reason;
  Alcotest.(check (option string)) "script reason" (Some "no_airtime") (script db approved).reason;
  Alcotest.(check (list string)) "no answer was announced" [] (answers db);
  Alcotest.(check (list string)) "only the original question remains" [question]
    (Radio_release_cases.ids db "SELECT id FROM segments")
