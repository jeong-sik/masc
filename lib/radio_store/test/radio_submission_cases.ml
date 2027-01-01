(* Check the receipt returned by the submission entry point against
   the committed draft, its question to the patch and the presenter's waiting
   call. *)
open Radio_desk_fixture

module Author = Radio_author_cases
module Clock = Radio_store.Clock
module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Json = Yojson.Safe.Util
module Programme = Radio_store.Script_programme
module Script = Radio_store.Script
module Submission = Radio_store.Script_submission
module Verdict = Radio_store.Script_verdict

let author = "sangsu"
let config = Radio_aircheck_cases.schedule author
let words = "Back to the studio"
let blank = match Draft.presenter () with
  | Copy.Presents { about; _ } -> about
  | Answers _ | Reads _ -> Alcotest.fail "expected the presenter's copy"

let entry page = Json.to_string (Json.member "script_id" page)

let submit ?(station = config) ?(by = author) ?(outputs = []) ?(fits = Fun.const true) ?request_choice_id
    ?(curator = "first") ?(offered = true) ?(delivery = Radio_station.Config.Scripted)
    ?reflection ?(about = blank) ?(consent = true) ?(at = now) db =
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
      Ok (if offered then Some { Copy.proposals = [{ edition = "today"; curator }]; deadline = 500 }
          else None) in
    let desk : Submission.desk = {
      actions = { current_settings = true;
                  inputs = { current; usable = current; refusal = Fun.const None }; retire };
      outputs; limits = false; origin;
      question = (fun kept -> Ok (Radio_verdict_cases.question kept));
      follow = (fun _ ~reply:_ -> Alcotest.fail "not a panel continuation");
      music = (fun _ ~reserve:_ ~planned:_ ~for_request:_ -> Ok ());
    } in
    Submission.present writer ctx ~desk ~author:by
      ~delivery ~consent ~request_choice_id ~mark_effect:(fun () -> incr effects)
      ~fits ~words ~reflection about in
  let result = Command.in_one_piece db ~now:(fun () -> at) invoke in
  let count = match result with
    | Ok (Submission.Filed _) | Error (Command.Failed _) -> 1
    | Ok (Repeated _ | No_review) | Error (Command.Refused _) -> 0 in
  Alcotest.(check int) "write only on a new submission" count !effects;
  Alcotest.(check int) "retire the call only on that write" count !retired;
  result

let settle db result ~at =
  match ok (Verdict.open_ db) with
  | [ asked ] ->
    let settled = write db (fun writer -> Verdict.settle writer ~request_id:asked.request_id result ~at) in
    Alcotest.(check bool) "the station asked this" true (Option.is_some settled)
  | others -> Alcotest.failf "expected one open question, got %d" (List.length others)

let submitted result =
  match accepted result with
  | Submission.Filed page -> entry page
  | Repeated _ | No_review -> Alcotest.fail "the first submission needs editorial review"

let repeated expected result =
  match accepted result with
  | Submission.Repeated page -> Alcotest.(check string) "same script" expected (entry page)
  | Filed _ | No_review -> Alcotest.fail "this submission already has a receipt"

let scripts db = Radio_release_cases.ids db "SELECT script_id FROM radio_scripts"
let questions db = Radio_release_cases.ids db "SELECT request_id FROM radio_script_verdicts ORDER BY rowid"
let open_ db = List.map (fun (asked : Verdict.asked) -> asked.request_id) (ok (Verdict.open_ db))
let no_editor db =
  Alcotest.(check (list string)) "nobody is invited to review it" []
    (Radio_release_cases.ids db "SELECT id FROM signals WHERE kind = 'radio_script_review'")

let first db =
  let waiting = Author.waiting_presenter db in
  let too_large page =
    let id = entry page in
    let asked = ok (Verdict.of_script db id ~revision:1) in
    Alcotest.(check (list string)) "the staged question is about this draft" (open_ db)
      (List.map (fun (one : Verdict.asked) -> one.request_id) asked);
    Alcotest.(check bool) "the call is withdrawn inside the transaction" false (waiting ());
    false in
  Radio_author_cases.failed "The script summary exceeds the reply limit" (submit ~fits:too_large db);
  Alcotest.(check (list string)) "no orphan draft" [] (scripts db);
  Alcotest.(check (list string)) "no question after rollback" [] (questions db);
  Alcotest.(check bool) "call still waiting" true (waiting ());
  let id = submitted (submit db) in
  no_editor db;
  Alcotest.(check bool) "the committed draft retires the call" false (waiting ());
  id, questions db

let reconnect (id, asked) db =
  refused "invalid_input" (submit ~consent:false db);
  refused "refused" (submit ~by:"editor" db);
  refused "not_authorized" (submit ~outputs:["script_review"] db);
  repeated id (submit db);
  Alcotest.(check (list string)) "one draft after reconnect" [id] (scripts db);
  Alcotest.(check (list string)) "one question" asked (open_ db);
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
  Alcotest.(check int) "no duplicate question" 1 (List.length (questions db))

let returned db =
  let id = submitted (submit ~about:(introduction db) db) in
  settle db (Radio_verdict_cases.answer "revise" ~note:"Revise the link") ~at:130.;
  refused "pending_script" (submit ~at:135. db);
  Alcotest.(check (list string)) "removing a song requires a revision" [id] (scripts db);
  Alcotest.(check int) "nothing more was asked" 1 (List.length (questions db))

let retry_needs_the_slot db =
  let station = { config with one_song_ahead = true } in
  let about = introduction db in
  let request = Radio_assignment_cases.new_request db ~channel:"main" ~listener:"listener"
    ~query:"The first song" ~at:99. in
  let song = Option.map (fun (song : Copy.song) -> { song with station_music = None }) about.song in
  let resubmit at = submit ~station ~about:{ about with song; request = Some request } ~at db in
  let id = submitted (resubmit now) in
  settle db (`Assoc [ "status", `String "outcome_unknown" ]) ~at:125.;
  let later = Radio_assignment_cases.new_request db ~channel:"main" ~listener:"other"
    ~query:"Another song" ~at:126. in
  Draft.change db "INSERT INTO segments(id, channel, kind, status, duration, created_at) \
                   VALUES ('later', 'main', 'track', 'queued', 30, 127)" [];
  Draft.change db "UPDATE listener_requests SET reply_segment_id='later' WHERE id=?"
    [ Addon_database.text later ];
  refused "next_song_reserved" (resubmit 128.);
  Alcotest.(check int) "still the first round" 1 (List.length (questions db));
  Alcotest.(check (list string)) "no question leaked" [] (open_ db);
  Draft.change db "UPDATE segments SET status='cancelled' WHERE id='later'" [];
  Alcotest.(check string) "the same script can come back" id (submitted (resubmit 129.));
  Alcotest.(check int) "the retry opens exactly one more round" 2 (List.length (questions db))

(* The author hears of each time that nobody could judge the words, and the
   same words are a new question instead of an old receipt. *)
let unjudged db about =
  let submit ?at () = submit ?at ~about db in
  let nobody at = settle db (`Assoc [ "status", `String "outcome_unknown" ]) ~at in
  let id = submitted (submit ()) in
  nobody 125.;
  let told = Draft.latest_for db id in
  Draft.check_delivery db "the author hears of it" told (Some (id, 1));
  let summary = ok (Radio_store.Script_pages.summary db ~refusal:(Fun.const None)
    (require "missing script" (ok (Script.find db id)))) in
  Alcotest.(check string) "with the reason" "outcome_unknown"
    Json.(member "judgment" summary |> member "reason" |> to_string);
  Alcotest.(check string) "the same script" id (submitted (submit ~at:130. ()));
  Alcotest.(check (list string)) "and no other" [id] (scripts db);
  Draft.check_delivery db "that news is old now" told None;
  Alcotest.(check int) "asked twice" 2 (List.length (questions db));
  Alcotest.(check int) "one answer is awaited" 1 (List.length (open_ db));
  nobody 135.;
  let again = Draft.latest_for db id in
  Alcotest.(check bool) "another letter" false (String.equal told.id again.id);
  Draft.check_delivery db "the author hears of it again" again (Some (id, 1))

let unjudged_words db = unjudged db blank

(* The draft holds the song and the listener's request until its author gives
   it up, so the same words cannot become a second draft. *)
let unjudged_song db =
  let request = Radio_assignment_cases.new_request db ~channel:"main" ~listener:"listener"
    ~query:"A quiet song" ~at:99. in
  let about = introduction db in
  let song = Option.map (fun (song : Copy.song) -> { song with station_music = None }) about.song in
  unjudged db { about with song; request = Some request }

let reviews_music = ok (Radio_station.Config.of_toml (Printf.sprintf {|
station = { timezone = "UTC" }
participants = { newsroom = ["editor"] }
[[channels]]
id = "main"
name = "Main"
shows = [ { start_hour = 0, end_hour = 1, title = "Morning", host = %S, review_music_breaks = true } ]
|} author))

let requested_in_a_planned_show db =
  let module Requests = Radio_store.Requests in
  let about = introduction db in
  let selected = require "missing selection" about.song in
  let recording = Radio_station.Track.to_string selected.recording.track in
  let about = { about with song = Some { selected with station_music = None } } in
  let send ?(offered = false) ?(delivery = Radio_station.Config.Ad_lib) ?request_choice_id about =
    submit ~station:reviews_music ~offered ~delivery ~about ?request_choice_id db in
  let request ?(channel = "main") ?song () =
    match write db (fun w ->
      Requests.add w ~channel ~listener:"listener" ~query:"Catalogue entry"
        ~note:"" ?song ~accepting:true ~at:99. ()) with
    | Requests.Added kept -> { about with request = Some kept.id }
    | Requests.Full | Requests.Closed | Requests.Repeated _ | Requests.Submission_mismatch ->
      Alcotest.fail "expected a new request" in
  refused "invalid_input" (send about);
  refused "invalid_input" (send (request ~channel:"night" ()));
  let written = request () in
  let chosen = request ~song:recording () in
  let guest : Copy.invitation = { guest = "editor"; question = None } in
  refused "invalid_input" (send { chosen with invites = Some guest });
  refused "review_required" (send ~offered:true chosen);
  let module Results = Radio_search.Results in
  let module Catalog = Radio_catalog_cases in
  let module Speech = Radio_store.Speech in
  let id = require "request" written.request in
  let other = Radio_curation_cases.register db "fixture0002" 60 in
  let other_id = Radio_station.Track.to_string other.id in
  let lookup = [ "request_id", `String id; "channel", `String "main"; "source", `String "catalog" ] in
  refused "invalid_input" (Results.request (`Assoc (("query", `String "a different song") :: lookup)));
  refused "invalid_input" (Results.request (`Assoc (("compare_with", `String "another") :: lookup)));
  let ask () = Eio_mock.Backend.run_full (fun _ ->
    let by = Some author in
    let context db = ok (Clock.inspect db reviews_music (Radio_recipient_cases.main reviews_music) ~at:now) in
    let form = accepted (Results.request (`Assoc lookup)) in
    let batch = ok (Results.collect ~context:(context db) db (Catalog.services ()) ~by Catalog.station form) in
    let authorize _ ~by:_ ~at:_ = Ok Catalog.station in
    let pages = accepted (Results.publish batch ~now:(fun () -> now) ~authorize) in
    let airplay _ = Ok (fun _ -> Ok `Null) in
    accepted (Command.read db (fun reading ->
      Results.read ~context:(context reading) reading ~by Catalog.station pages ~airplay))) in
  let choice (page : Results.reply) track =
    let rows = Json.(member "tracks" (`Assoc page.fields) |> to_list) in
    let row = List.find_opt (fun row -> Json.(member "id" row |> to_string) = track) rows
      |> require "the requested edition was not offered" in
    Json.(member "request_choice_id" row |> to_string) in
  let mic ?recorded request_choice_id =
    let proposal = accepted (Speech.request Play (`Assoc [
      "request_id", `String id; "track_id", `String recording; "request_choice_id", `String request_choice_id;
      "intro", `String words; "delivery", `String "ad_lib"; "consent", `Bool true ])) in
    let checks : Speech.checks = {
      revision = id; needs_intro = true; before = (fun () -> Ok (None, false));
      guest = Fun.const (Ok false); thread = Fun.const (Ok false); excerpt = Fun.const (Ok false) } in
    let desk _ : Submission.desk = {
      actions = { current_settings = true;
                  inputs = { current = Fun.const (Ok true); usable = Fun.const (Ok true);
                             refusal = Fun.const None };
                  retire = (fun _ _ _ -> Alcotest.fail "unexpected script withdrawal") };
      outputs = []; limits = false; origin = Fun.const (Ok None);
      question = (fun _ -> Alcotest.fail "unexpected script");
      follow = (fun _ ~reply:_ -> Alcotest.fail "unexpected panel");
      music = (fun _ ~reserve:_ ~planned:_ ~for_request:_ -> Ok ()) } in
    command db (fun writer ->
      let ctx = Radio_assignment_cases.context (Database.reading writer) reviews_music now in
      Speech.receive writer ctx ~checks ~actor:(Some author) ~desk ~recorded
        ~mark_effect:(fun () -> Alcotest.fail "unexpected effect") ~fits:(Fun.const true) proposal) in
  let page = ask () in
  let request_choice_id = choice page recording in
  refused "request_search_required" (mic request_choice_id);
  page.delivered ();
  refused "request_search_required" (send written);
  refused "request_search_required" (send ~request_choice_id (request ()));
  refused "request_search_required" (mic (choice page other_id));
  refused "invalid_input" (send ~request_choice_id chosen);
  refused "invalid_input" (send ~request_choice_id ~delivery:Scripted written);
  refused "review_required" (send ~request_choice_id ~offered:true written);
  (match accepted (send chosen) with
   | Submission.No_review -> ()
   | Filed _ | Repeated _ -> Alcotest.fail "the listener selected this recording");
  let start proof = match accepted (mic proof) with
    | Speech.Record plan -> plan
    | Preview _ | Immediate _ | Filed _ | Repeated _ -> Alcotest.fail "expected a live recording" in
  let recorded = start request_choice_id in
  let fresh = ask () in
  fresh.delivered ();
  refused "request_search_required" (mic ~recorded request_choice_id);
  let latest = choice fresh recording in
  refused "queue_changed" (mic ~recorded latest);
  (match accepted (mic ~recorded:(start latest) latest) with
   | Speech.Immediate _ -> ()
   | Preview _ | Record _ | Filed _ | Repeated _ -> Alcotest.fail "expected the confirmed recording");
  let delayed = ask () in
  Radio_store.Review_turns.controller_ready db ~generation:1;
  delayed.delivered ();
  refused "request_search_required" (mic latest);
  refused "request_search_required" (mic (choice delayed recording));
  Alcotest.(check (list string)) "no draft for a live introduction or a refusal" [] (scripts db);
  let id = submitted (send ~delivery:Scripted written) in
  Alcotest.(check (list string)) "the presenter can still request review" [id] (scripts db)
