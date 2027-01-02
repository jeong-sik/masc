(* The editor's delivery and the recorder's transaction use the station
   database. The input stands for a measured file. No audio is played. *)
open Radio_desk_fixture

module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Instant = Radio_store.Instant
module Json = Yojson.Safe.Util
module Newsroom = Radio_newsroom_cases
module Release = Radio_store.Script_release
module Requests = Radio_store.Requests
module Retake = Radio_retake_cases
module Retakes = Radio_store.Retakes
module Script = Radio_store.Script
module Story = Radio_store.Story

let origin _ (song : Copy.song) = Ok song.offer
let config = { Radio_aircheck_cases.station with review_prepared_replies = false }
let context db = Radio_assignment_cases.context db config now
let latest db = require "missing script" (ok (Script.find db Draft.draft))

let approve ?actor ?feedback db ~author copy =
  let programme = require "no programme" (context db).programme in
  let notice = Draft.submit db ~author ~programme copy in
  Radio_author_cases.received db notice;
  let station = Retakes.create db in
  let _ = accepted (Retake.decide ?actor ?feedback ~origin station notice 110.) in
  station

(* The whole way of a presenter's script: a patch says yes, and the booth
   records it. Nobody was invited to review it. *)
let judge db id =
  let programme = require "no programme" (context db).programme in
  let kept = write db (fun w ->
    Script.add w ~id ~channel:"main" ~author:"rin" ~programme ~context:[] (Draft.presenter ()) ~at:100.) in
  let asked = write db (fun w ->
    Radio_store.Script_verdict.ask w kept { text = "Judge this"; sources = [] } ~at:101.) in
  let _, approved = Radio_verdict_cases.settle db asked (Radio_verdict_cases.answer "approve") in
  approved

let judged db =
  let _ = judge db Draft.draft in
  Retakes.create db

let record station =
  let open Result.Syntax in
  let script = Retake.only station now in
  let audio : Release.recording = {
    speaker = script.script.sc_author;
    words = require "missing speech" (Copy.words script.version.copy);
    file = String.make 64 'a' ^ ".mp3"; seconds = 2.;
  } in
  let clock () = now in
  Retakes.run station ~now:clock ~retry_seconds:Retake.retry_seconds script (fun attempt ->
    let* queued = Release.with_approval attempt ~now:clock (fun approval ->
      let ctx = context (Database.reading approval.writer) in
      Release.enqueue approval ctx ~feeds:None ~desk:(Retake.desk ~origin station) audio) in
    match queued with
    | Some (Some _) -> Ok Retakes.Settled
    | Some None -> Alcotest.fail "an unchanged independent approval was withheld"
    | None -> Alcotest.fail "the editor's approval went missing")

let from_a_patch db =
  Alcotest.(check bool) "the approval of a patch is recorded" true (ok (record (judged db)));
  Alcotest.(check bool) "and waits in the queue" true (Option.is_some (latest db).voice)

let from_an_invitation db =
  let actor = Some Radio_store.Script_verdict.output in
  let station = approve ~actor db ~author:"rin" (Draft.presenter ()) in
  Alcotest.(check bool) "the invitation identifies the review" true (ok (record station));
  Alcotest.(check bool) "the invited review releases the voice" true (Option.is_some (latest db).voice)

let summary db =
  let page = ok (Database.snapshot db (fun db ->
    Radio_store.Script_pages.summary db ~refusal:(Fun.const None) (latest db))) in
  Alcotest.(check bool) "not advertised to the author as ready for audio" true
    (Json.member "awaiting_recording" page = `Null);
  page

let withdrawn db =
  let page = summary db in
  Alcotest.(check string) "the author sees the withdrawal" "cancelled" Json.(member "state" page |> to_string);
  Alcotest.(check string) "the author sees why" "invalid_recording_approval"
    Json.(member "cancellation_reason" page |> to_string);
  Alcotest.(check bool) "no invalid voice reached the queue" true (Option.is_none (latest db).voice)

(* Keep the already selected copy, then change only the evidence that
   authorized the decision. Test both the waiting reader and a new scan. *)
let withheld db station change =
  let selected = Retake.only station now in
  Draft.change db change [];
  let _ = summary db in
  let started = Retakes.run station ~now:(fun () -> now) ~retry_seconds:Retake.retry_seconds selected
      (fun _ -> Alcotest.fail "the stale candidate started recording") in
  Alcotest.(check bool) "the claim was refused" false (ok started);
  let allowed = ok (Database.snapshot db (fun db ->
    Release.material db (Retake.desk station) (latest db))) in
  Alcotest.(check bool) "no material cleared for release" true (allowed = Release.Withheld);
  Retake.empty "no other reader may start" station now;
  withdrawn db

let no_evidence db =
  withheld db (judged db) "DELETE FROM radio_script_verdicts"

let wrong_request db =
  withheld db (judged db) "UPDATE radio_script_verdicts SET request_id = 'another-script-1-1'"

let wrong_revision db =
  withheld db (judged db) "UPDATE radio_script_verdicts SET revision = revision + 1"

let different_decision db =
  withheld db (judged db) "UPDATE radio_script_verdicts SET outcome = 'revise'"

let unsettled db =
  withheld db (judged db) "UPDATE radio_script_verdicts SET settled_at = NULL"

let different_review db =
  withheld db (judged db) "UPDATE radio_script_verdicts SET settled_at = settled_at + 1"

let conflicting_reviews db =
  withheld db (approve db ~author:"rin" (Draft.presenter ()))
    "INSERT INTO radio_script_patch_requests(script_id, revision, round, requested_at) \
     SELECT script_id, revision, 1, submitted_at FROM radio_script_versions"

let second = String.make 64 'e'

let lose_consent db id =
  Draft.change db "DELETE FROM radio_script_verdicts WHERE script_id = ?" [Addon_database.text id]

let handoff db =
  Draft.change db
    "INSERT INTO radio_script_patch_requests(script_id, revision, round, requested_at) \
     SELECT script_id, revision, round + 1, settled_at FROM radio_script_verdicts WHERE script_id = ?"
    [Addon_database.text Draft.draft]

let next_question db =
  Draft.change db
    "UPDATE radio_script_versions SET reviewer = NULL, decision = NULL, feedback = NULL, reviewed_at = NULL \
     WHERE script_id = ?" [Addon_database.text Draft.draft];
  Radio_verdict_cases.ask db (latest db)

let waiting_for_sources db =
  let station = judged db in
  let _ = judge db second in
  let original = latest db in
  let review = require "missing first approval" original.version.review in
  let waiting asked_at =
    Retake.empty "the pending round keeps the first turn" station now;
    let page = summary db in
    Alcotest.(check bool) "no withdrawal while waiting" true (Json.member "cancellation_reason" page = `Null);
    let judgment = Json.member "judgment" page in
    Alcotest.(check int) "the new round is visible" 2 Json.(member "round" judgment |> to_int);
    Alcotest.(check string) "still waiting" "waiting" Json.(member "status" judgment |> to_string);
    Alcotest.(check bool) "the author can distinguish source preparation from a sent question" true
      (Json.member "asked_at" judgment = asked_at) in
  let clock () = now in
  let result = Retakes.run station ~now:clock ~retry_seconds:Retake.retry_seconds original (fun attempt ->
    handoff db;
    let released = ok (Release.with_approval attempt ~now:clock
        (fun _ -> Alcotest.fail "the previous recording outlived its approval")) in
    Alcotest.(check bool) "the new handoff stops this recording" true (Option.is_none released);
    Ok Retakes.Settled) in
  Alcotest.(check bool) "reconsider the recording" true (ok result);
  waiting `Null;
  let question = next_question db in
  (* Keep the old decision while the new request awaits its answer. *)
  let kept = latest db in
  let _ = write db (fun w ->
    Script.ruled w kept (Script.Accepts { feedback = review.feedback }) ~by:review.by ~at:review.decided_at) in
  waiting (`Float question.asked_at)

let next_after_invalid db =
  let station = judged db in
  let _ = judge db second in
  lose_consent db Draft.draft;
  let mode value = write db (fun w -> Database.set_meta w "mode" value) in
  let retained () = Alcotest.(check bool) "the approval is untouched" true
      ((latest db).script.sc_state = Radio_scripts_laws.In_review) in
  mode "rehearsal";
  Retake.empty "nothing records in rehearsal" station now;
  retained ();
  mode "live";
  ignore (Retake.candidates ~channels:["other"] station now);
  retained ();
  let chosen = Retake.only station now in
  Alcotest.(check string) "the next script is available on this same scan" second chosen.script.sc_id;
  withdrawn db;
  Alcotest.(check bool) "the next recording is queued" true (ok (record station))

let invalid_during_recording db =
  let station = judged db in
  let _ = judge db second in
  let clock () = now in
  let result = Retakes.run station ~now:clock ~retry_seconds:Retake.retry_seconds (Retake.only station now)
      (fun attempt ->
        lose_consent db Draft.draft;
        let result = ok (Release.with_approval attempt ~now:clock
            (fun _ -> Alcotest.fail "an invalid recording reached the writer")) in
        Alcotest.(check bool) "the recording was rejected" true (Option.is_none result);
        withdrawn db;
        Ok Retakes.Settled) in
  Alcotest.(check bool) "the clock can reconsider" true (ok result);
  Alcotest.(check string) "the following script gets its turn" second (Retake.only station now).script.sc_id

let repaired_before_withdrawal db other =
  let station = judged db in
  let _ = judge db second in
  let move db by =
    Draft.change db "UPDATE radio_script_verdicts SET settled_at = settled_at + ? WHERE script_id = ?"
      [Addon_database.real by; Addon_database.text Draft.draft] in
  move db 1.;
  let repaired = ref false in
  let clock () =
    (* Another connection can commit while the clock holds its read
       snapshot. Only the subsequent writer sees the repair. *)
    if not !repaired then (move other (-1.); repaired := true);
    now in
  let selected = ok (Retakes.candidates station ~channels:["main"] ~now:clock) in
  Alcotest.(check bool) "a second writer repaired the evidence" true !repaired;
  Alcotest.(check (list string)) "the repaired approval still owns the first turn"
    [Draft.draft] (List.map (fun (row : Script.kept) -> row.script.sc_id) selected);
  Alcotest.(check bool) "the writer did not cancel the repaired approval" true
    (Option.is_none (latest db).reason)

let withdrawal_rollback db =
  let station = judged db in
  let _ = judge db second in
  lose_consent db Draft.draft;
  lose_consent db second;
  let _ = write db (fun w -> Database.change w
      "CREATE TEMP TRIGGER refuse_second AFTER UPDATE OF cancellation_reason ON main.radio_scripts \
       WHEN (SELECT count(*) FROM radio_scripts WHERE state = 'cancelled') = 2 \
       BEGIN SELECT RAISE(ABORT, 'cannot withdraw the next script'); END" []) in
  let selected = Retakes.candidates station ~channels:["main"] ~now:(fun () -> now) in
  Alcotest.(check bool) "no candidate escapes a failed withdrawal" true (Result.is_error selected);
  let waiting = ok (Script.outstanding db ~channel:"main" ()) in
  Alcotest.(check (list string)) "both approvals remain after rollback"
    [Draft.draft; second] (List.map (fun (row : Script.kept) -> row.script.sc_id) waiting)

let new_round_during_recording db =
  let station = judged db in
  let selected = Retake.only station now in
  let clock () = now in
  let result = Retakes.run station ~now:clock ~retry_seconds:Retake.retry_seconds selected (fun attempt ->
    (* A second approval even has the same timestamp and note. Only its
       request identifies which recording owns this turn. *)
    let another = next_question db in
    let _, current = Radio_verdict_cases.settle db another (Radio_verdict_cases.answer "approve") in
    Alcotest.(check int) "the second round was settled" 2 another.round;
    Alcotest.(check bool) "the script and decision are identical" true (selected.version = current.version);
    let inspected = ok (Retakes.inspect attempt (fun _ _ -> Alcotest.fail "another voice was asked")) in
    Alcotest.(check bool) "the first reader was retired" true (Option.is_none inspected);
    let queued = ok (Release.with_approval attempt ~now:clock
        (fun _ -> Alcotest.fail "the first recording reached the queue writer")) in
    Alcotest.(check bool) "the first recording cannot publish" true (Option.is_none queued);
    Ok Retakes.Settled) in
  Alcotest.(check bool) "reconsider the next approval" true (ok result);
  Alcotest.(check bool) "still no voice" true (Option.is_none (latest db).voice);
  Alcotest.(check bool) "the new approval owns its own recording" true (ok (record station));
  Retake.empty "nothing left to record" station now

let presenter ?song ?request ?thread () =
  match Draft.presenter () with
  | Copy.Presents p ->
    let invites : Copy.invitation option = Some { guest = "guest"; question = None } in
    Copy.Presents { p with about = { p.about with song; request; thread; invites } }
  | Copy.Answers _ | Copy.Reads _ -> Alcotest.fail "expected a presenter"

let requested db =
  let track = "apple:1220001003" in
  let row = Radio_curation_cases.register db track 30 in
  let recording : Copy.recording = {
    track = row.id; artist = row.about.de_artist; title = row.about.de_title; seconds = row.about.de_seconds;
  } in
  let song : Copy.song = { recording; listen_for = None; station_music = None; offer = None } in
  let request = match write db (fun w ->
      Requests.add w ~channel:"main" ~listener:"listener" ~query:"Catalogue entry"
        ~note:"" ~song:track ~accepting:true ~at:100. ()) with
    | Requests.Added item -> item.id
    | Requests.Repeated _ | Requests.Submission_mismatch | Requests.Closed | Requests.Full ->
      Alcotest.fail "the first request was not received" in
  let _ = approve db ~author:"rin" (presenter ~song ~request ()) in
  request

(* Fire only after the pair, introduction, script and request can all be
   read in the writer. An earlier failure cannot satisfy this assertion. *)
let refuse_notice =
  "CREATE TEMP TRIGGER refuse_queued_notice BEFORE INSERT ON main.signals \
   WHEN NEW.kind = 'radio_script_queued' AND EXISTS ( \
     SELECT 1 FROM radio_scripts s JOIN track_intros i \
       ON i.intro_segment_id = s.voice_segment_id AND i.track_segment_id = s.track_segment_id \
     JOIN listener_requests r ON r.reply_segment_id = s.track_segment_id \
     WHERE s.state = 'queued') \
   BEGIN SELECT RAISE(ABORT, 'cannot notify author'); END"

let failed db =
  let request = requested db in
  (* Closing this connection drops the trigger without altering the station schema. *)
  let _ = write db (fun writer -> Database.change writer refuse_notice []) in
  Alcotest.(check (result bool string)) "only the final notice was refused"
    (Error "cannot notify author") (record (Retakes.create db));
  request

let ids db sql = ok (Database.rows db sql [] (fun row -> Addon_database.text_at row 0))

let failed_withdrawal db =
  let station = approve db ~author:"rin" (Draft.presenter ()) in
  let script = Retake.only station now in
  let _ = write db (fun writer ->
    Database.change writer
      "CREATE TEMP TRIGGER refuse_withdrawal AFTER UPDATE OF cancellation_reason ON main.radio_scripts \
       WHEN NEW.cancellation_reason = 'no_airtime' \
       BEGIN SELECT RAISE(FAIL, 'cannot finish withdrawal'); END" []) in
  let audio : Release.recording = {
    speaker = script.script.sc_author;
    words = require "missing speech" (Copy.words script.version.copy);
    file = String.make 64 'a' ^ ".mp3"; seconds = 3600.;
  } in
  let booth : Radio_store.Studio.booth = {
    prepare = false; lines = { outputs = []; returns = (fun _ -> None) };
    on_duty = (fun _ -> Ok true); ready = (fun _ -> true); tick = 1.;
    order = (fun voice -> Ok (now, [voice]));
  } in
  let clock () = now in
  let result = Retakes.run station ~now:clock ~retry_seconds:Retake.retry_seconds script (fun attempt ->
    Result.map (fun _ -> Retakes.Settled)
      (Release.with_approval attempt ~now:clock (fun approval ->
        let ctx = context (Database.reading approval.writer) in
        (match Radio_store.Studio.publish approval ctx ~desk:(Retake.desk ~origin station)
                 ~feeds:None booth audio with
         | Error why -> Alcotest.(check string) "the withdrawal reached its final write"
                          "cannot finish withdrawal" why
         | Ok _ -> Alcotest.fail "expected the withdrawal write to fail");
        (* The caller handles the error inside the same writer. *)
        Ok ()))) in
  Alcotest.(check bool) "the writer still rolls back" true (Result.is_error result);
  Alcotest.(check bool) "the approval is unchanged" true ((latest db).script = script.script);
  Alcotest.(check (list string)) "no tentative recording survives" []
    (ids db "SELECT id FROM segments")

let retry request db =
  let check = Alcotest.(check (list string)) in
  check "neither piece committed" [] (ids db "SELECT id FROM segments");
  check "no orphan introduction" [] (ids db "SELECT intro_segment_id FROM track_intros");
  check "no queued notice" [] (ids db "SELECT id FROM signals WHERE kind = 'radio_script_queued'");
  check "the listener is still waiting" [request]
    (List.map (fun (item : Requests.kept) -> item.id) (ok (Requests.unanswered db ())));
  Alcotest.(check bool) "no queued answer survived" true (Option.is_none (Script.promised (latest db)));
  Alcotest.(check bool) "the original approval can be retried" true (ok (record (Retakes.create db)))

let reopened request db =
  let kept = latest db in
  let voice = require "missing introduction" kept.voice and song = require "missing recording" kept.song in
  let thread = require "the first question needs a conversation" voice.piece.pc_thread in
  Alcotest.(check (option string)) "song belongs to the same conversation" (Some thread) song.piece.pc_thread;
  Alcotest.(check (list string)) "only this pair is queued" [voice.piece.pc_id; song.piece.pc_id]
    (ids db "SELECT id FROM segments WHERE status = 'queued' ORDER BY rowid");
  let id, owner = require "missing promise" (Script.promised kept) in
  Alcotest.(check (pair string string)) "the script names the listener's song"
    (request, song.piece.pc_id) (id, owner.piece.pc_id);
  let carries piece = ok (Requests.carried db ~channel:"main" ~piece ~songs_only:false) in
  Alcotest.(check bool) "the listener's answer is the song" true (carries song.piece.pc_id);
  Alcotest.(check bool) "the introduction cannot settle the request" false (carries voice.piece.pc_id);
  Alcotest.(check (list string)) "only the author is notified"
    [ok (Radio_station.Text.port "script" "rin")]
    (ids db "SELECT binding FROM signals WHERE kind = 'radio_script_queued'")

let review db =
  let _ = requested db in
  let station = Retakes.create db in
  let approved = Retake.only station now in
  let allowed ?(prepared = false) ?(curator = "another") () =
    let offer : Copy.offer = { proposals = [{ edition = "morning"; curator }]; deadline = 500 } in
    let desk = Retake.desk ~prepared ~origin:(fun _ _ -> Ok (Some offer)) station in
    match ok (Database.snapshot db (fun db -> Release.material db desk approved)) with
    | Withheld -> false
    | Ready song -> Alcotest.(check bool) "the current offer is used" true
        ((require "missing selection" song).offer = Some offer); true in
  Alcotest.(check bool) "another curator may recommend the same song" true (allowed ());
  Alcotest.(check bool) "the editor joined the curators" false (allowed ~curator:"editor" ());
  Alcotest.(check bool) "the question now requires feedback" false (allowed ~prepared:true ())

let conversation db ~author ~panel copy =
  let station = approve ~feedback:"The answer adds a perspective" db ~author copy in
  Alcotest.(check bool) "the recording was queued" true (ok (record station));
  let voice = require "missing voice" (latest db).voice in
  Alcotest.(check (option string)) "keep the existing thread" (Some "discussion") voice.piece.pc_thread;
  Alcotest.(check bool) "only the guest speaks on the panel" panel voice.piece.pc_panel

let follow_up db =
  conversation db ~author:"rin" ~panel:false (presenter ~thread:"discussion" ())

let guest db =
  let reply = Copy.Answers {
    words = Some "Good evening"; reflection = None; note = None;
    about = { ask = "question"; in_thread = "discussion"; callout = None; aside = None;
              shared = false; sources = [] } } in
  conversation db ~author:"guest" ~panel:true reply

let publication ?(feeds = Newsroom.feeds) db story at =
  let ctx = Radio_assignment_cases.context db Newsroom.press_station at in
  ok (Release.publication db ctx ~feeds story)

let wire db =
  let id = Newsroom.report db ~feed:"seoul" ~published_at:100. ~expires_at:150. "morning" in
  let item = require "no desk copy" (ok (Story.find db id)) in
  let edition = ok (Story.edition item) in
  let story : Copy.story = {
    origin = Of_the_desk { id; edition }; channel = item.channel; kind = item.kind;
    title = item.title; author = item.author; priority = item.priority;
  } in
  let same ?feeds at expected =
    let actual = publication ?feeds db story at in
    Alcotest.(check bool) "edition, publication time and feed must all agree" true
      (actual.permission = expected) in
  let open Story.Laws in
  same (Instant.instant (Instant.parts 100. - 1)) Not_yet_published;
  same 100. May_read;
  same ~feeds:(Some []) now Retired_copy;
  same 150. Retired_copy;
  let programme = require "no programme" (context db).programme in
  let copy = Copy.Reads { words = "Morning bulletin"; note = None; story } in
  let notice = Draft.submit db ~programme ~author:"rin" copy in
  Radio_author_cases.received db notice;
  let station = Retakes.create db in
  let feedback = "Checked this morning's publication" in
  refused "source_check" (Retake.decide ~feedback station notice 108.);
  refused "source_check" (Retake.decide ~verified_source:true station notice 109.);
  Retake.empty "no recording before both checks" station 109.;
  let _ = accepted (Retake.decide ~verified_source:true ~feedback station notice 110.) in
  (* A headline alone cannot identify the edition. First move just the
     source date. Then restore it and change just the title after approval. *)
  let change sql = Draft.change db sql [Addon_database.text id] in
  change "UPDATE news_sources SET published_at = 99 WHERE item_id = ?";
  same now Retired_copy;
  change "UPDATE news_sources SET published_at = 100 WHERE item_id = ?";
  same now May_read;
  change "UPDATE newsroom_items SET title = 'Revised' WHERE id = ?";
  same now Retired_copy;
  Alcotest.(check bool) "cannot air a different edition" true (Result.is_error (record station));
  Alcotest.(check (list string)) "no stale bulletin was admitted" [] (ids db "SELECT id FROM segments")

let private_copy db =
  let created_at = 100. in
  let story : Copy.story = {
    origin = Private { created_at }; channel = "main"; kind = Bulletin;
    author = "reporter"; priority = 1; title = "Morning";
  } in
  let first = Instant.parts created_at in
  let last = first + Story.lasts in
  let check label when_ expected =
    let copy = publication db story (Instant.instant when_) in
    Alcotest.(check (option int)) "the original date fixes the deadline" (Some last) copy.deadline;
    Alcotest.(check bool) label true (copy.permission = expected) in
  let open Story.Laws in
  check "before submission" (first - 1) Not_yet_published;
  check "at submission" first May_read;
  check "last valid instant" (last - 1) May_read;
  check "at the deadline" last Retired_copy
