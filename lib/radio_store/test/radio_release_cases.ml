(* The editor's delivery and the recorder's transaction use the station
   database. The input stands for a measured file. No audio is played. *)
open Radio_desk_fixture

module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Release = Radio_store.Script_release
module Requests = Radio_store.Requests
module Retake = Radio_retake_cases
module Retakes = Radio_store.Retakes
module Script = Radio_store.Script

let origin _ (song : Copy.song) = Ok song.offer
let config = { Radio_aircheck_cases.station with review_prepared_replies = false }
let context db = Radio_assignment_cases.context db config now
let latest db = require "missing script" (ok (Script.find db Draft.draft))

let approve ?feedback db ~author copy =
  let programme = require "no programme" (context db).programme in
  let notice = Draft.submit db ~author ~programme copy in
  Radio_author_cases.received db notice;
  let station = Retakes.create db in
  let _ = accepted (Retake.decide ?feedback ~origin station notice 110.) in
  station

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

let presenter ?song ?request ?thread () =
  match Draft.presenter () with
  | Copy.Presents p ->
    let invites : Copy.invitation option = Some { guest = "guest"; question = None } in
    Copy.Presents { p with about = { p.about with song; request; thread; invites } }
  | _ -> Alcotest.fail "expected a presenter"

let requested db =
  let track = "apple:1220001003" in
  let row = Radio_curation_cases.register db track 30 in
  let recording : Copy.recording = {
    track = row.id; artist = row.about.de_artist; title = row.about.de_title; seconds = row.about.de_seconds;
  } in
  let song : Copy.song = { recording; listen_for = None; station_music = None; note = None; offer = None } in
  let request = match write db (fun w ->
      Requests.add w ~channel:"main" ~listener:"listener" ~query:"Catalogue entry"
        ~note:"" ~song:track ~accepting:true ~at:100. ()) with
    | Requests.Added item -> item.id
    | _ -> Alcotest.fail "the first request was not received" in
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
    match ok (Release.material desk approved) with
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
    words = Some "Good evening"; reflection = None;
    about = { ask = "question"; in_thread = "discussion"; callout = None; aside = None;
              shared = false; sources = [] } } in
  conversation db ~author:"guest" ~panel:true reply
