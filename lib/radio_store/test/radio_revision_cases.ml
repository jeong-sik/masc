open Radio_desk_fixture

module Author = Radio_author_cases
module Clock = Radio_store.Clock
module Copy = Radio_store.Copy
module Draft = Radio_script_cases
module Json = Yojson.Safe.Util
module Recap = Radio_recap_cases
module Revision = Radio_store.Script_revision
module Script = Radio_store.Script
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks
module Verdict = Radio_store.Script_verdict

let station =
  { (Radio_aircheck_cases.schedule "host") with
    hosts = ["sangsu"]; panelists = ["guest"] }

let context db at = Clock.inspect db station (Radio_recipient_cases.main station) ~at
let programme db = require "missing show" (ok (context db now)).programme

let send_back ?(id = Draft.draft) ?(other_song = false) db author copy =
  let invitation = Draft.submit ~id ~programme:(programme db) db ~author copy in
  let verdict = Script.Wants_changes { other_song; feedback = "Shorter"; suggestion = None } in
  let returned = write db (fun w ->
    Script.decide w id ~revision:1 verdict ~by:"editor" ~event:(Draft.event invitation) ~at:102.) in
  write db (fun w -> Script.tell_the_author w returned ~queued:false ~at:103.);
  Draft.latest_for db id

let edit ?(id = Draft.draft) ?(revision = 1) ?(words = "A shorter line") fields =
  accepted (Revision.request (`Assoc ([
    "script_id", `String id; "revision", `Int revision;
    "text", `String words; "consent", `Bool true
  ] @ fields)))

let invoke ?(actor = Some "host") ?(fits = Fun.const true) ?in_programme ?(ahead = []) ?(following = [])
    ?(one_song_ahead = station.one_song_ahead) db request =
  let load reading ~at =
    let open Result.Syntax in
    let station = { station with one_song_ahead } in
    let* ctx = Command.failed (Clock.inspect reading station (Radio_recipient_cases.main station) ~at) in
    let programme = if Option.is_some in_programme then in_programme else ctx.programme in
    let current (kept : Script.kept) = Ok (Option.equal String.equal programme (Some kept.script.sc_programme)) in
    let invitation asked =
      Command.failed (Radio_store.Transcript.for_invitation reading ~delivery:false ~preparing_for:actor
        ~waiting:[] ~ready:(Fun.const (Ok true)) asked) in
    let replace _ ~prior:_ track =
      let+ row = Command.failed (Tracks.find reading track) in
      require "replacement missing from the catalogue" row in
    let retire writer (revised : Script.kept) pending =
      let identify (kept : Script.kept) = kept.script.sc_id in
      Alcotest.(check string) "the presenter still owns the turn" Draft.draft (identify revised);
      Alcotest.(check int) "new revision at the microphone" 2 revised.version.revision;
      Alcotest.(check (list string)) "pending on this programme" (ahead @ Draft.draft :: following)
        (List.map identify pending);
      Author.retire_presenter writer in
    let desk : Revision.desk = {
      actions = { current_settings = true;
                  inputs = { current; usable = current; refusal = Fun.const None };
                  retire };
      question = (fun kept -> Ok (Radio_verdict_cases.question kept));
      context = (fun _ -> Ok ctx); replace; invitation;
      origin = (fun _ (song : Copy.song) -> Ok song.offer);
    } in
    Ok (station, desk) in
  let writes = ref 0 in
  let result = Revision.invoke db ~load ~actor
    ~now:(fun () -> now) ~mark_effect:(fun () -> incr writes) ~fits request in
  (match result with
   | Error (Command.Refused _) -> Alcotest.(check int) "refusal before writing" 0 !writes
   | Ok _ -> Alcotest.(check int) "one revision" 1 !writes
   | Error (Command.Failed _) -> ());
  result

let saved db id = require "missing script" (ok (Script.find db id))

let unchanged db id (notice : Signal.kept) =
  Alcotest.(check int) "still the returned revision" 1 (saved db id).version.revision;
  Alcotest.(check string) "feedback still current" notice.id (Draft.latest_for db id).id;
  Draft.check_delivery db "the author can still receive feedback" notice (Some (id, 1))

let resubmit db =
  let notice = send_back db "host" (Draft.presenter ()) in
  let later = String.make 64 'b' and other = String.make 64 'c' in
  Author.add db other "a different show";
  Author.add db later (programme db);
  let waiting = Author.waiting_presenter db in
  let request = edit [] in
  refused "unknown_script" (invoke ~actor:(Some "editor") db request);
  refused "stale_script" (invoke ~actor:None db request);
  refused "stale_script" (invoke db (edit ~revision:2 []));
  refused "invalid_input" (invoke db (edit ~words:"Back to the studio" []));
  unchanged db Draft.draft notice;
  Alcotest.(check bool) "no call withdrawn on refusal" true (waiting ());
  let staged = ref None in
  let reject page =
    Alcotest.(check bool) "call withdrawn in the writer" false (waiting ());
    staged := Some (Json.to_int (Json.member "revision" page));
    false in
  (match invoke ~following:[later] ~fits:reject db request with
   | Error (Command.Failed _) -> ()
   | Ok _ | Error (Command.Refused _) -> Alcotest.fail "an oversized page must roll back");
  Alcotest.(check (option int)) "the new summary had been built" (Some 2) !staged;
  unchanged db Draft.draft notice;
  Alcotest.(check bool) "rollback restores the waiting call" true (waiting ());
  let page = accepted (invoke ~following:[later] db request) in
  Alcotest.(check bool) "withdrawal committed with revision" false (waiting ());
  Author.no_invitation db later;
  Author.no_invitation db other;
  Alcotest.(check int) "retry advanced just once" 2 (Json.to_int (Json.member "revision" page));
  refused "stale_script" (invoke db request);
  Draft.check_delivery db "old feedback retired" notice None;
  Alcotest.(check int) "nobody is written to" 0 (List.length (due db));
  match ok (Verdict.open_ db) with
  | [ asked ] ->
    Alcotest.(check (pair string int)) "the patch is asked about the new words" (Draft.draft, 2)
      (asked.script, asked.revision)
  | others -> Alcotest.failf "expected one question, got %d" (List.length others)

(* A patch is asked about both scripts at once, and the later one comes back
   first. Its author can read why and write it anew before the other answer. *)
let returned_first db =
  let desk = Radio_review_cases.station in
  let ctx = ok (Clock.inspect db desk (Radio_recipient_cases.main desk) ~at:Radio_review_cases.at) in
  let programme = ok (Radio_store.Script_programme.of_context ctx) in
  let file id author =
    write db (fun w ->
      let open Result.Syntax in
      let* kept = Script.add w ~id ~channel:"main" ~author ~programme:programme.id ~context:[]
          (Draft.presenter ()) ~at:100. in
      Verdict.ask w kept (Radio_verdict_cases.question kept) ~at:101.) in
  let earlier = String.make 64 'a' in
  let _waits = file earlier "sangsu" in
  let asked = file Draft.draft "host" in
  let _asked, _kept = Radio_verdict_cases.settle db asked (Radio_verdict_cases.answer "revise" ~note:"Shorter") in
  let notice = Draft.latest db in
  Draft.check_delivery db "the author is told at once" notice (Some (Draft.draft, 1));
  let grant = Draft.event notice in
  let page = accepted (Radio_review_cases.read db (Some "host") (Some grant) [ "webhook_event_id", `String grant ]) in
  Alcotest.(check string) "the notice opens the script" Draft.draft (Json.to_string (Json.member "script_id" page));
  let page = accepted (invoke ~in_programme:programme.id ~ahead:[ earlier ] db (edit [])) in
  Alcotest.(check int) "written anew" 2 (Json.to_int (Json.member "revision" page));
  Alcotest.(check (list (pair string int))) "both are with the patch" [ earlier, 1; Draft.draft, 2 ]
    (List.map (fun (one : Verdict.asked) -> one.script, one.revision) (ok (Verdict.open_ db)));
  Alcotest.(check bool) "the recordings keep their order" false (ok (Script.at_the_head db (saved db Draft.draft)))

let with_the_patch db id revision =
  Alcotest.(check (list (pair string int))) "the new words are with the patch" [ id, revision ]
    (List.map (fun (one : Verdict.asked) -> one.script, one.revision) (ok (Verdict.open_ db)))

let guest_reply db =
  let programme = programme db and thread = "discussion" in
  let earlier = Recap.ask ~programme db ~thread "opening" 1 90. in
  Recap.answer ~programme db ~thread earlier "reply" 92.;
  Recap.voice ~programme db ~thread ~panel:false "question" 95.;
  let item = write db (fun w ->
    Radio_store.Panel.ask w ~question:"question" ~guest:"guest" ~prompt:"Then?" ~review:true ~at:96.) in
  let id = require "missing review" item.review in
  let answer = Copy.Answers {
    words = Some "The earlier answer matters"; reflection = None; note = None;
    about = { ask = item.ask.ak_id; in_thread = thread; callout = None; aside = None;
              shared = false; sources = ["reply"] } } in
  let notice = send_back ~id db "guest" answer in
  let reason = "Shorter, as you asked" in
  let revise () = invoke ~actor:(Some "guest") db (edit ~id [ "break_note", `String reason ]) in
  (* Vary only the earlier answer. Each retry must see the same returned draft. *)
  let status state = Draft.change db "UPDATE segments SET status=? WHERE id='reply'" [Addon_database.text state] in
  status "cancelled";
  refused "stale_script" (revise ());
  unchanged db id notice;
  status "unreadable";
  (match revise () with
   | Error (Command.Failed _) -> ()
   | Error (Command.Refused _) | Ok _ -> Alcotest.fail "an unreadable source must report a failure");
  unchanged db id notice;
  Draft.change db "UPDATE segments SET status='queued', created_at=-700000 WHERE id='reply'" [];
  refused "stale_script" (revise ());
  unchanged db id notice;
  Draft.change db "UPDATE segments SET created_at=92 WHERE id='reply'" [];
  let _ = accepted (revise ()) in
  let revised = saved db id in
  Alcotest.(check int) "guest revised the same answer" 2 revised.version.revision;
  with_the_patch db id 2;
  Alcotest.(check (option string)) "what the guest answers the editor" (Some reason) (Copy.note revised.version.copy);
  match revised.version.copy with
  | Copy.Answers { about; _ } -> Alcotest.(check (list string)) "original source" ["reply"] about.sources
  | Copy.Presents _ | Copy.Reads _ -> Alcotest.fail "guest reply changed kind"

(* The next judge reads what the author answers the last one. A song is not
   needed for that. *)
let explained db =
  let _ = send_back db "host" (Draft.presenter ()) in
  let reason = "The date is gone, as you asked" in
  let _ = accepted (invoke db (edit [ "break_note", `String reason ])) in
  Alcotest.(check (option string)) "the reason goes with the new words" (Some reason)
    (Copy.note (saved db Draft.draft).version.copy);
  with_the_patch db Draft.draft 2

let original = "apple:1220001001"
let replacement = "apple:1220001002"

let introduction db ?request () =
  let row = Radio_curation_cases.register db original 30 in
  let recording : Copy.recording =
    { track = row.id; artist = row.about.de_artist; title = row.about.de_title; seconds = row.about.de_seconds } in
  let song : Copy.song = {
    recording; listen_for = Some "First cue"; station_music = (if Option.is_some request then None else Some true);
    offer = Some { proposals = [{ edition = "first"; curator = "host" }]; deadline = 200 };
  } in
  match Draft.presenter () with
  | Copy.Presents p ->
    let reflection : Copy.reflection = {
      heard = String.make 64 'a'; observation = "Old introduction"; change = "Slow down"
    } in
    Copy.Presents { p with reflection = Some reflection; note = Some "First choice"; about = { p.about with song = Some song; request } }
  | Copy.Answers _ | Copy.Reads _ -> Alcotest.fail "expected a presenter"

let selection = [ "replacement_track_id", `String replacement; "break_note", `String "Second choice" ]

let reselect db =
  let _ = Radio_curation_cases.register db replacement 45 in
  let notice = send_back ~other_song:true db "host" (introduction db ()) in
  refused "invalid_input" (invoke db (edit []));
  refused "invalid_input" (invoke db (edit ["replacement_track_id", `String replacement]));
  unchanged db Draft.draft notice;
  let _ = accepted (invoke db (edit selection)) in
  let copy = (saved db Draft.draft).version.copy in
  let song = require "missing new song" (Copy.song copy) in
  Alcotest.(check (pair string int)) "new catalogue recording" (replacement, 45)
    (Track.to_string song.recording.track, song.recording.seconds);
  Alcotest.(check (option string)) "reason for the replacement" (Some "Second choice") (Copy.note copy);
  Alcotest.(check (option string)) "no old cue" None song.listen_for;
  Alcotest.(check (option bool)) "no inherited substitution permission" None song.station_music;
  Alcotest.(check bool) "no previous offer" true (Option.is_none song.offer);
  match copy with
  | Copy.Presents p -> Alcotest.(check bool) "old observation removed" true (Option.is_none p.reflection)
  | Copy.Answers _ | Copy.Reads _ -> Alcotest.fail "expected the revised introduction"

let unjudged_intro db show copy =
  let first = write db (fun writer ->
    Script.add writer ~id:Draft.draft ~channel:"main" ~author:"host" ~programme:show
      ~context:[] copy ~at:100.) in
  let asked = Radio_verdict_cases.ask db first in
  let _ = Radio_verdict_cases.settle db asked (`Assoc [ "status", `String "invalid_output" ]) in
  ()

(* A judge can ask for a better recording of a song, and then the words still
   fit. So they do when nobody could judge them. *)
let another_recording returned db =
  let _ = Radio_curation_cases.register db replacement 45 in
  returned db (introduction db ());
  let same_words = edit ~words:"Back to the studio" in
  refused "invalid_input" (invoke db (same_words [ "replacement_track_id", `String original; "break_note", `String "No" ]));
  let _ = accepted (invoke db (same_words selection)) in
  let copy = (saved db Draft.draft).version.copy in
  let song = require "missing recording" (Copy.song copy) in
  Alcotest.(check string) "the other recording" replacement (Track.to_string song.recording.track);
  Alcotest.(check (option string)) "under the same words" (Some "Back to the studio") (Copy.words copy);
  Alcotest.(check (option string)) "with its own reason" (Some "Second choice") (Copy.note copy)

let sent_back_for_a_rewrite db copy = ignore (send_back db "host" copy : Signal.kept)
let without_a_verdict db copy = unjudged_intro db (programme db) copy

let unjudged_pick db =
  unjudged_intro db (programme db) (introduction db ());
  let _ = accepted (invoke db (edit [ "drop_track", `Bool true ])) in
  let copy = (saved db Draft.draft).version.copy in
  Alcotest.(check bool) "the author can remove their own pick" true (Option.is_none (Copy.song copy));
  Alcotest.(check (option string)) "and why they had chosen it" None (Copy.note copy)

let unjudged_news db =
  let show = programme db in
  let first = write db (fun writer ->
    Script.add writer ~id:Draft.draft ~channel:"main" ~author:"host" ~programme:show
      ~context:[] Author.bulletin ~at:100.) in
  let asked = Radio_verdict_cases.ask db first in
  let _ = Radio_verdict_cases.settle db asked (`Assoc [ "status", `String "invalid_output" ]) in
  refused "invalid_input" (invoke db (edit [ "drop_track", `Bool true ]));
  let _ = accepted (invoke db (edit [])) in
  with_the_patch db Draft.draft 2

let unjudged_request db =
  let listener = Radio_assignment_cases.new_request db ~channel:"main" ~listener:"listener"
    ~query:"First recording" ~at:99. in
  let show = programme db in
  unjudged_intro db show (introduction db ~request:listener ());
  refused "invalid_input" (invoke db (edit selection));
  refused "invalid_input" (invoke db (edit [ "drop_track", `Bool true ]));
  let other = String.make 64 'e' in
  let another = ok (Copy.of_string
      {|{"text":"Other","track_id":"ZZYYXXWWVVU","recording":{"id":"ZZYYXXWWVVU","source":"youtube","artist":"A","title":"B","seconds":200},"request_id":"another"}|}) in
  Author.add ~copy:another db other show;
  let retry () = invoke ~one_song_ahead:true db (edit []) in
  refused "next_song_reserved" (retry ());
  Alcotest.(check int) "the old revision survives" 1 (saved db Draft.draft).version.revision;
  write db (fun w -> Result.map (ignore : bool -> unit) (Script.withdraw w other ~reason:"withdrawn" ~at:110.));
  let _ = accepted (retry ()) in
  let revised = (saved db Draft.draft).version in
  Alcotest.(check int) "a free slot admits the edit" 2 revised.revision;
  Alcotest.(check (option string)) "the request stays attached" (Some listener) (Copy.request revised.copy);
  let song = require "no recording after revision" (Copy.song revised.copy) in
  Alcotest.(check string) "same recording" original (Track.to_string song.recording.track);
  match ok (Script.versions db Draft.draft ~before:2 ~most:1 ()) with
  | [ previous ] -> Alcotest.(check bool) "no editor verdict was invented" true (Option.is_none previous.review)
  | _ -> Alcotest.fail "missing prior version"

let requested db =
  let request = Radio_assignment_cases.new_request db ~channel:"main" ~listener:"listener"
    ~query:"Catalogue entry" ~at:99. in
  let notice = send_back db "host" (introduction db ~request ()) in
  refused "invalid_input" (invoke db (edit ["drop_track", `Bool true]));
  refused "invalid_input" (invoke db (edit selection));
  refused "invalid_input" (invoke db (edit ["allow_station_music", `Bool true]));
  unchanged db Draft.draft notice;
  let _ = accepted (invoke db (edit [])) in
  let copy = (saved db Draft.draft).version.copy in
  Alcotest.(check (option string)) "same request" (Some request) (Copy.request copy);
  let song = require "listener's choice disappeared" (Copy.song copy) in
  Alcotest.(check string) "same recording" original (Track.to_string song.recording.track)
