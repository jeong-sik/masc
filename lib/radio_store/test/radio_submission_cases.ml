(* Check the receipt returned by the submission entry point against
   the committed draft, editor invitation and presenter's waiting call. *)
open Radio_desk_fixture

module Author = Radio_author_cases
module Clock = Radio_store.Clock
module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Json = Yojson.Safe.Util
module Programme = Radio_store.Script_programme
module Script = Radio_store.Script
module Submission = Radio_store.Script_submission

let author = "sangsu"
let config = Radio_aircheck_cases.schedule author
let words = "Back to the studio"
let blank = match Draft.presenter () with
  | Copy.Presents { about; _ } -> about
  | Answers _ | Reads _ -> Alcotest.fail "expected the presenter's copy"

let entry page = Json.to_string (Json.member "script_id" page)

let submit ?(station = config) ?(by = author) ?(outputs = []) ?(fits = Fun.const true)
    ?(curator = "first") ?reflection ?(about = blank) ?(consent = true) ?(at = now) db =
  let effects = ref 0 and retired = ref 0 in
  let invoke writer ~now =
    let open Result.Syntax in
    let db = Database.reading writer in
    let* ctx = Command.failed (Clock.inspect db station (Radio_recipient_cases.main station) ~at:now) in
    let* programme = Command.failed (Programme.of_context ctx) in
    let current (kept : Script.kept) = Ok (String.equal kept.script.sc_programme programme.id) in
    let retire writer (front : Script.kept) pending =
      incr retired;
      let ids = List.map (fun (item : Script.kept) -> item.script.sc_id) pending in
      Alcotest.(check (list string)) "the first presenter is in this programme" [front.script.sc_id] ids;
      Author.retire_presenter writer in
    let origin (song : Copy.song) =
      Alcotest.(check bool) "look up the current credit without the previous pick" true (song.offer = None);
      Ok (Some { Copy.proposals = [{ edition = "today"; curator }]; deadline = 500 }) in
    let desk : Submission.desk = {
      actions = { current_settings = true;
                  inputs = { current; usable = current; refusal = Fun.const None }; retire };
      outputs; limits = false; origin;
      follow = (fun _ ~reply:_ -> Alcotest.fail "not a panel continuation");
      music = (fun _ ~reserve:_ ~planned:_ -> Ok ());
    } in
    Submission.present writer ctx ~desk ~installation:Draft.installation ~author:by
      ~delivery:Radio_station.Config.Scripted ~consent ~mark_effect:(fun () -> incr effects)
      ~fits ~words ~reflection about in
  let result = Command.in_one_piece db ~now:(fun () -> at) invoke in
  let count = match result with
    | Ok (Submission.Filed _) | Error (Command.Failed _) -> 1
    | Ok (Repeated _ | No_review) | Error (Command.Refused _) -> 0 in
  Alcotest.(check int) "write only on a new submission" count !effects;
  Alcotest.(check int) "retire the call only on that write" count !retired;
  result

let submitted result =
  match accepted result with
  | Submission.Filed page -> entry page
  | Repeated _ | No_review -> Alcotest.fail "the first submission needs editorial review"

let repeated expected result =
  match accepted result with
  | Submission.Repeated page -> Alcotest.(check string) "same script" expected (entry page)
  | Filed _ | No_review -> Alcotest.fail "this submission already has a receipt"

let scripts db = Radio_release_cases.ids db "SELECT script_id FROM radio_scripts"
let invitations db =
  Radio_release_cases.ids db "SELECT id FROM signals WHERE kind = 'radio_script_review'"

let first db =
  let waiting = Author.waiting_presenter db in
  let too_large page =
    let id = entry page in
    let notice = Draft.latest_for db id in
    let found = ok (Script.for_delivery db ~installation:Draft.installation notice) in
    let draft = require "the staged invitation is not deliverable" found in
    Alcotest.(check string) "invitation belongs to this draft" id draft.script.sc_id;
    Alcotest.(check bool) "the call is withdrawn inside the transaction" false (waiting ());
    false in
  Radio_author_cases.failed "The script summary exceeds the reply limit" (submit ~fits:too_large db);
  Alcotest.(check (list string)) "no orphan draft" [] (scripts db);
  Alcotest.(check (list string)) "no invitation after rollback" [] (invitations db);
  Alcotest.(check bool) "call still waiting" true (waiting ());
  let id = submitted (submit db) in
  let notice = Draft.latest_for db id in
  Draft.check_delivery db "editor receives revision one" notice (Some (id, 1));
  Alcotest.(check bool) "the committed draft retires the call" false (waiting ());
  id, notice.id

let reconnect (id, message) db =
  refused "invalid_input" (submit ~consent:false db);
  refused "refused" (submit ~by:"editor" db);
  refused "not_authorized" (submit ~outputs:["script_review"] db);
  repeated id (submit db);
  Alcotest.(check (list string)) "one draft after reconnect" [id] (scripts db);
  Alcotest.(check (list string)) "one editor invitation" [message] (invitations db);
  let saved = require "missing draft" (ok (Script.find db id)) in
  let different = { config with language = if config.language = "en" then "ko" else "en" } in
  let other = submitted (submit ~station:different db) in
  Alcotest.(check bool) "new editorial identity" true (other <> id);
  let next = require "missing second draft" (ok (Script.find db other)) in
  Alcotest.(check bool) "do not cross programme identities" true
    (next.script.sc_programme <> saved.script.sc_programme);
  repeated id (submit db)

let introduction db =
  let row = Radio_curation_cases.register db "fixture0001" 30 in
  let recording : Copy.recording = {
    track = row.id; artist = row.about.de_artist; title = row.about.de_title; seconds = row.about.de_seconds;
  } in
  let song : Copy.song = { recording; listen_for = None; station_music = Some false;
                           note = None; offer = None } in
  { blank with song = Some song }

let recredited db =
  let about = introduction db in
  let id = submitted (submit ~about db) in
  let original = require "missing first copy" (ok (Script.find db id)) in
  let reflection : Copy.reflection = {
    heard = String.make 64 'e'; observation = "private observation"; change = "a different pause"
  } in
  repeated id (submit ~about ~reflection ~curator:"second" db);
  let next = require "lost first copy" (ok (Script.find db id)) in
  Alcotest.(check bool) "neither the credit nor the private observation was overwritten" true
    (next.version.copy = original.version.copy);
  Alcotest.(check (list string)) "no duplicate recording" [id] (scripts db);
  Alcotest.(check int) "no duplicate review" 1 (List.length (invitations db))

let returned db =
  let id = submitted (submit ~about:(introduction db) db) in
  let notice = Draft.latest_for db id in
  Alcotest.(check bool) "the sender claims the review" true
    (write db (fun writer -> Signals.claim writer notice));
  Alcotest.(check bool) "the editor receives the invitation" true
    (write db (fun writer -> Signals.delivered writer notice.id ~receipt:(Draft.event notice) ~at:122.));
  let change = Script.Wants_changes { other_song = false; feedback = "Revise the link"; suggestion = None } in
  let _ = write db (fun writer ->
    Script.decide writer id ~revision:1 change ~by:"editor" ~event:(Draft.event notice) ~at:130.) in
  refused "pending_script" (submit ~at:135. db);
  Alcotest.(check (list string)) "removing a song requires a revision" [id] (scripts db);
  Alcotest.(check (list string)) "the editor kept the original invitation" [notice.id] (invitations db)
