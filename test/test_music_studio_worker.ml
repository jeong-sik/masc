(* masc.music_studio_worker: who gets at a song, what becomes of a request for a
   phrase when answers are lost, and that a reply never says that nothing
   happened when something may have. The music programs are played by
   [studio]; the last tests run a program of their own. *)

module Companion = Music_studio_worker.Companion
module Request = Music_studio_worker.Request
module State = Music_studio_worker.State
module S = Mcp_protocol.Mcp_types

let check = Alcotest.(check string)
let numbers = Alcotest.(check (list int))
let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let text = function `String text -> text | _ -> Alcotest.fail "not a text"
let items = function `List items -> items | _ -> Alcotest.fail "not a list"
let number = function `Int number -> number | _ -> Alcotest.fail "not a number"

let with_folder run () =
  let folder = Filename.temp_dir "music-worker" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () -> run (Filename.concat folder "projects"))

(* -- The music programs, played. -- *)

type answer = Lines of Yojson.Safe.t list | It_ends

type studio = {
  mutable asked : Yojson.Safe.t list;  (* The last one first. *)
  mutable starts : int;
  mutable saving : unit -> answer;
  mutable source_rows : int;
}

let wire status result : Yojson.Safe.t = `Assoc [ "status", `String status; "result", result ]
let confirmed result = Lines [ wire "confirmed" result ]
let failed ?(status = "failed_before_effect") code =
  Lines [ wire status (`Assoc [ "code", `String code; "message", `String ("the song says " ^ code) ]) ]

let note tick : Yojson.Safe.t =
  `Assoc [ "tick", `Int tick; "duration", `Int 240; "pitch", `Int 40; "velocity", `Int 85; "name", `String "\"낮은\" E" ]

let window ~next ~offset ~total items : Yojson.Safe.t =
  `Assoc [ "total", `Int total; "offset", `Int offset; "next_offset", next; "items", items ]

let page offset total =
  let rows = List.init (Int.max 0 (total - offset)) (fun index -> note (offset + index)) in
  window ~next:`Null ~offset ~total (`List rows)

let play studio question =
  let offset = match get "offset" question with `Int offset -> offset | _ -> 0 in
  match text (get "kind" question) with
  | "count" -> confirmed (`Assoc [ "total", `Int 2 ])
  | "inspect" -> confirmed (`Assoc [ "id", get "project_id" question; "revision", `String "r1" ])
  | "read_notes" -> confirmed (`Assoc [ "notes", page offset studio.source_rows ])
  | "arrangement_source" when get "check_windows" question = `Bool true ->
    let total = studio.source_rows in
    Lines (wire "confirmed" (`Assoc [ "notes", window ~next:`Null ~offset:0 ~total (`Int total) ])
           :: List.init total note)
  | "arrangement_source" -> confirmed (`Assoc [ "notes", page offset studio.source_rows ])
  | "validate_phrase" -> confirmed (`Assoc [ "channel", `Int 3 ])
  | "apply_phrase" -> studio.saving ()
  | kind -> failed ("not to be asked: " ^ kind)

let saved () = confirmed (`Assoc [ "revision", `String "r2" ])
let a_studio () = { asked = []; starts = 0; saving = saved; source_rows = 3 }

let program studio () =
  studio.starts <- studio.starts + 1;
  let lines = Queue.create () in
  Ok { Line_program.send = (fun line ->
      let question = Yojson.Safe.from_string line in
      studio.asked <- question :: studio.asked;
      (match play studio question with
       | Lines answer -> List.iter (fun line -> Queue.add (Ok (Yojson.Safe.to_string line)) lines) answer
       | It_ends -> Queue.add (Error "it ended") lines);
      Ok ());
       next_line = (fun () -> Option.value (Queue.take_opt lines) ~default:(Error "nothing more"));
       stop = ignore }

let worker ?(max_reply_bytes = 65536) studio songs =
  State.create ~songs ~max_reply_bytes ~now:(fun () -> 1_800_000_000.)
    ~companion:(Companion.create ~find:(fun () -> Ok ()) ~start:(program studio))

(* -- The calls. -- *)

let musician worker kind fields =
  let reply = State.answer worker "lane_operator"
      (Some (`Assoc [ "action", `Assoc (("kind", `String kind) :: fields) ])) in
  Option.value reply.S.structured_content ~default:`Null

let call worker ?(who = `Assoc [ "kind", `String "keeper"; "name", `String "scout" ]) tool fields =
  State.answer worker "lane_call"
    (Some (`Assoc [ "tool", `String tool; "arguments", `Assoc fields; "caller", who ]))

let body (reply : S.tool_result) = Option.value reply.structured_content ~default:`Null
let status answer = text (get "status" answer)
let result answer = get "result" answer
let code answer = text (get "code" (result answer))

let song = "project_id", `String "song"
let request = [ song; "request_id", `String "bass" ]

let share ?(enabled = true) worker =
  check "shared" "confirmed" (status (musician worker "set_keeper_access"
                                        [ song; "keeper", `String "scout"; "enabled", `Bool enabled ]))

let ask ?(id = "bass") ?(last = 960) ?(source = [ "part_id", `String "keys" ]) worker =
  musician worker "request_arrangement"
    ([ song; "request_id", `String id; "expected_revision", `String "r1"; "start_tick", `Int 0;
       "end_tick", `Int last; "keeper", `String "scout"; "instruction", `String "A bass line" ] @ source)

let phrase ?(tick = 0) () = [
  "new_part", `Assoc [ "name", `String "Bass"; "program", `Int 33 ];
  "notes", `List [ `Assoc [ "tick", `Int tick; "duration", `Int 240; "pitch", `Int 40; "velocity", `Int 85 ] ] ]

let hand_in ?who ?tick worker = body (call worker ?who "music_propose_arrangement" (request @ phrase ?tick ()))
let state answer = text (get "state" (result answer))

(* A request with a phrase that waits for the musician. *)
let with_a_phrase ?max_reply_bytes studio songs =
  let worker = worker ?max_reply_bytes studio songs in
  share worker;
  check "asked for" "requested" (state (ask worker));
  check "handed in" "proposed" (state (hand_in worker));
  worker

let saves studio = List.filter (fun question -> get "kind" question = `String "apply_phrase") studio.asked

(* -- Who gets at a song. -- *)

let only_a_keeper_it_is_shared_with_opens_a_song songs =
  let studio = a_studio () in
  let worker = worker studio songs in
  let read ?who () = call worker ?who "music_read_notes" [ song; "revision", `String "r1"; "part_id", `String "keys" ] in
  let stays_out what reply =
    check what "forbidden" (code (body reply));
    Alcotest.(check bool) "a failure that changed nothing" true
      (Lane_addon_tool_result.failure reply = (Tool_result.Workflow_rejection, Tool_result.Proven_pre_effect)) in
  stays_out "before it is shared" (read ());
  Alcotest.(check int) "the song was not opened" 0 (List.length studio.asked);
  share worker;
  check "shared" "confirmed" (status (body (read ())));
  stays_out "another Keeper" (read ~who:(`Assoc [ "kind", `String "keeper"; "name", `String "other" ]) ());
  stays_out "an agent with the same name" (read ~who:(`Assoc [ "kind", `String "agent"; "name", `String "scout" ]) ());
  Alcotest.check json "its songs" (`List [ `String "song" ])
    (get "items" (result (body (call worker "music_projects" []))));
  share ~enabled:false worker;
  stays_out "no longer shared" (read ())

let nobody_opens_a_song_while_the_list_cannot_be_read songs =
  let studio = a_studio () in
  let worker = worker studio songs in
  share worker;
  let folder = Filename.concat (Filename.dirname songs) "keeper-access" in
  List.iter (fun name -> Sys.remove (Filename.concat folder name)) (Array.to_list (Sys.readdir folder));
  Out_channel.with_open_bin (Filename.concat folder "grants.sqlite3") (fun out -> output_string out (String.make 4096 'x'));
  let before = List.length studio.asked in
  check "it says why" "unavailable" (code (body (call worker "music_inspect" [ song ])));
  check "and lists nothing" "unavailable" (code (body (call worker "music_projects" [])));
  Alcotest.(check int) "the song was not opened" before (List.length studio.asked)

let a_song_that_is_not_there_is_not_shared songs =
  let studio = a_studio () in
  let worker = State.create ~songs ~max_reply_bytes:65536 ~now:(fun () -> 0.)
      ~companion:(Companion.create ~find:(fun () -> Error "nothing is installed") ~start:(program studio)) in
  let answer = musician worker "set_keeper_access" [ song; "keeper", `String "scout"; "enabled", `Bool true ] in
  check "refused" "failed_before_effect" (status answer);
  check "nobody has it" "forbidden" (code (body (call worker "music_inspect" [ song ])))

(* -- A request for a phrase. -- *)

let a_phrase_goes_from_the_request_to_the_song songs =
  let studio = a_studio () in
  let worker = with_a_phrase studio songs in
  check "the same request again" "proposed" (state (ask worker));
  check "another selection under its id" "conflict" (code (ask ~last:480 worker));
  check "the same phrase again" "proposed" (state (hand_in worker));
  check "another phrase" "conflict" (code (hand_in ~tick:480 worker));
  let read = result (body (call worker "music_get_arrangement" (request @ [ "offset", `Int 1 ]))) in
  numbers "the source from the second note on" [ 1; 2 ]
    (List.map (fun note -> number (get "tick" note)) (items (get "items" (get "notes" (get "source" read)))));
  check "saved" "applied" (state (musician worker "apply_arrangement" request));
  check "with the song's revision" "r2"
    (text (get "applied_revision" (result (musician worker "get_arrangement" request))));
  check "saved once" "applied" (state (musician worker "apply_arrangement" request));
  Alcotest.(check int) "one save was sent" 1 (List.length (saves studio));
  check "it cannot be let go" "conflict" (code (musician worker "discard_arrangement" request));
  let listed = items (get "items" (result (musician worker "list_arrangements" [ song ]))) in
  Alcotest.(check (list string)) "listed without its notes" [ "applied" ]
    (List.map (fun one -> Alcotest.check json "no notes" `Null (get "notes" one); text (get "state" one)) listed)

let what_a_keeper_may_not_hand_in songs =
  let worker = worker (a_studio ()) songs in
  share worker;
  check "nothing selected" "invalid" (code (ask ~id:"empty" ~last:0 worker));
  check "not kept" "missing" (code (musician worker "get_arrangement" [ song; "request_id", `String "empty" ]));
  check "asked for" "requested" (state (ask worker));
  check "a note after the selected bars" "invalid" (code (hand_in ~tick:721 worker));
  check "nothing to save yet" "conflict" (code (musician worker "apply_arrangement" request));
  let other = `Assoc [ "kind", `String "keeper"; "name", `String "other" ] in
  let shared = musician worker "set_keeper_access" [ song; "keeper", `String "other"; "enabled", `Bool true ] in
  check "the song is shared with another" "confirmed" (status shared);
  let of_another = hand_in ~who:other worker in
  let of_nobody = body (call worker ~who:other "music_propose_arrangement"
                          ([ song; "request_id", `String "none" ] @ phrase ())) in
  Alcotest.check json "the request of another looks like none" of_nobody of_another;
  check "let go" "discarded" (state (musician worker "discard_arrangement" request));
  check "too late" "conflict" (code (hand_in worker))

(* The bars that the song was asked to try the last phrase in the place of. *)
let tried_in_place_of studio =
  get "replaces" (List.find (fun question -> get "kind" question = `String "validate_phrase") studio.asked)

let a_phrase_for_the_bars_is_tried_in_their_place songs =
  let studio = a_studio () in
  let worker = with_a_phrase studio songs in
  Alcotest.check json "a part of its own" `Null (tried_in_place_of studio);
  let source = [ "part_id", `String "keys"; "replace", `Bool true ] in
  check "the same bars, to be replaced" "conflict" (code (ask ~source worker));
  check "let go" "discarded" (state (musician worker "discard_arrangement" request));
  check "asked for" "requested" (state (ask ~id:"other" ~source worker));
  let other = [ song; "request_id", `String "other" ] in
  Alcotest.check json "its Keeper is told" (`Bool true)
    (get "replace" (result (body (call worker "music_get_arrangement" other))));
  check "handed in" "proposed" (state (body (call worker "music_propose_arrangement" (other @ phrase ()))));
  Alcotest.check json "with the bars"
    (`Assoc [ "part_id", `String "keys"; "start_tick", `Int 0; "end_tick", `Int 960 ]) (tried_in_place_of studio);
  Alcotest.check json "still so when read again" (`Bool true)
    (get "replace" (result (musician worker "get_arrangement" other)));
  check "an audio track has no notes to replace" "invalid"
    (code (ask ~id:"audio" ~source:[ "track_index", `Int 1; "replace", `Bool true ] worker))

let a_lost_answer_is_not_told_as_nothing_happened songs =
  let studio = a_studio () in
  let worker = with_a_phrase studio songs in
  studio.saving <- (fun () -> It_ends);
  check "in doubt" "outcome_unknown" (status (musician worker "apply_arrangement" request));
  check "it cannot be let go" "conflict" (code (musician worker "discard_arrangement" request));
  studio.saving <- (fun () -> failed "invalid");
  check "still in doubt" "outcome_unknown" (status (musician worker "apply_arrangement" request));
  studio.saving <- saved;
  check "asked again" "applied" (state (musician worker "apply_arrangement" request));
  Alcotest.(check int) "with a new companion" 2 studio.starts;
  let parts = List.sort_uniq compare (List.map (fun save -> text (get "draft_part_id" save)) (saves studio)) in
  Alcotest.(check int) "always as the same part" 1 (List.length parts)

let a_save_that_never_was_gives_the_phrase_back songs =
  let studio = a_studio () in
  let worker = with_a_phrase studio songs in
  studio.saving <- (fun () -> failed "invalid");
  check "refused" "failed_before_effect" (status (musician worker "apply_arrangement" request));
  check "it waits again" "proposed" (state (musician worker "get_arrangement" request));
  studio.saving <- (fun () -> failed ~status:"outcome_unknown" "unavailable");
  check "in doubt" "outcome_unknown" (status (musician worker "apply_arrangement" request));
  check "on its way" "applying" (state (musician worker "get_arrangement" request));
  studio.saving <- (fun () -> failed "conflict");
  check "another save took its place" "failed_before_effect" (status (musician worker "apply_arrangement" request));
  check "it can be let go" "discarded" (state (musician worker "discard_arrangement" request))

let another_worker_sees_the_same_request songs =
  let studio = a_studio () in
  let first = with_a_phrase studio songs in
  let second = worker studio songs in
  check "saved by the first" "applied" (state (musician first "apply_arrangement" request));
  check "known to the second" "applied" (state (musician second "apply_arrangement" request));
  Alcotest.(check int) "one save was sent" 1 (List.length (saves studio))

(* As the Python worker wrote them. *)
let records_are_read_and_written_as_before () =
  let written = {|{"project_id": "song", "request_id": "bass", "expected_revision": "r1", "track_index": 1, "start_tick": 0, "end_tick": 960, "keeper": "scout", "instruction": "\ub099\uc740 \uc74c", "state": "applied", "new_part": {"name": "Drums", "percussion": true}, "notes": [{"tick": 0, "duration": 240, "pitch": 36, "velocity": 100}], "channel": 9, "applied_revision": "r2"}|} in
  let before = Yojson.Safe.from_string written in
  (match Request.of_text written with
   | Ok kept -> Alcotest.check json "unchanged" (Yojson.Safe.sort before) (Yojson.Safe.sort (`Assoc (Request.fields kept)))
   | Error why -> Alcotest.fail why);
  let with_state state = match before with
    | `Assoc fields -> `Assoc (("state", `String state) :: List.remove_assoc "state" fields)
    | _ -> Alcotest.fail "not an object" in
  List.iter (fun state -> match Request.of_text (Yojson.Safe.to_string (with_state state)) with
      | Ok _ -> Alcotest.failf "a saved phrase was read as %s" state
      | Error _ -> ()) [ "requested"; "applying"; "saved" ]

(* -- What a reply holds. -- *)

let long_lists_come_page_by_page songs =
  let studio = a_studio () in
  studio.source_rows <- 90;
  let max_reply_bytes = 3000 in
  let worker = worker ~max_reply_bytes studio songs in
  share worker;
  let rec read offset seen =
    let reply = call worker "music_read_notes"
        [ song; "revision", `String "r1"; "part_id", `String "keys"; "offset", `Int offset ] in
    Alcotest.(check bool) "it fits" true (Lane_worker_reply.bytes reply <= max_reply_bytes);
    let notes = get "notes" (result (body reply)) in
    let seen = seen @ List.map (fun note -> number (get "tick" note)) (items (get "items" notes)) in
    match get "next_offset" notes with
    | `Int next -> Alcotest.(check bool) "it goes on" true (next > offset); read next seen
    | _ -> seen in
  numbers "every note once" (List.init 90 Fun.id) (read 0 [])

let a_request_that_its_keeper_cannot_read_is_not_kept songs =
  let studio = a_studio () in
  let worker = worker ~max_reply_bytes:700 studio songs in
  share worker;
  check "refused" "invalid" (code (ask worker));
  check "not kept" "missing" (code (musician worker "get_arrangement" request))

let a_change_whose_answer_is_too_long_is_in_doubt songs =
  let studio = a_studio () in
  let worker = with_a_phrase ~max_reply_bytes:4000 studio songs in
  studio.saving <- (fun () -> confirmed (`Assoc [ "revision", `String (String.make 5000 'r') ]));
  check "in doubt" "outcome_unknown" (status (musician worker "apply_arrangement" request));
  check "a look at it did nothing" "invalid" (code (musician worker "get_arrangement" request))

let what_is_not_offered_is_refused songs =
  let studio = a_studio () in
  let worker = worker studio songs in
  share worker;
  let before = List.length studio.asked in
  let refused what tool fields = check what "invalid" (code (body (call worker tool fields))) in
  refused "a tool of the musician" "set_keeper_access" [ song ];
  refused "a field that is not known" "music_inspect" [ song; "path", `String "/outside" ];
  refused "no part to add to" "music_add_phrase" [ song; "revision", `String "r1"; List.nth (phrase ()) 1 ];
  refused "a number that is too large" "music_inspect" [ song; "offset", `Int 9007199254740992 ];
  check "another kind" "invalid" (code (musician worker "delete" [ song ]));
  check "a title of wide blanks" "invalid" (code (musician worker "create" [ "title", `String "\u{3000}" ]));
  Alcotest.(check int) "nothing was asked" before (List.length studio.asked);
  let direct = State.answer worker "music_inspect" (Some (`Assoc [ song ])) in
  Alcotest.(check (option bool)) "not without the host" (Some true) direct.is_error

(* -- What the Lane shows. -- *)

let observe worker =
  let sources = "sources", `List [] in
  let reply = State.answer worker "lane_observe" (Some (`Assoc [ "binding", `Assoc [ sources ]; sources ])) in
  items (get "rows" (body reply))

let the_lane_shows_the_songs_and_what_was_done songs =
  let worker = with_a_phrase (a_studio ()) songs in
  let editor reason = musician worker "record_diagnostic"
      [ "event", `String "note_drag"; "outcome", `String "ok"; "reason", `String reason ] in
  check "recorded" "confirmed" (status (editor "draft_changed"));
  check "not one of them" "invalid" (code (editor "C#4 was moved"));
  match observe worker with
  | library :: events ->
    Alcotest.check json "how many songs" (`Assoc [ "total", `Int 2 ]) (get "fields" library);
    Alcotest.(check (list string)) "the newest first" [ "note_drag"; "propose_arrangement"; "request_arrangement" ]
      (List.map (fun event -> text (get "event" (get "fields" event))) events);
    Alcotest.check json "the same row again" library (List.hd (observe worker))
  | [] -> Alcotest.fail "no rows"

let a_record_that_was_only_begun_is_empty songs =
  let folder = Filename.concat songs ".studio-diagnostics" in
  List.iter (fun path -> Unix.mkdir path 0o700) [ songs; folder ];
  Out_channel.with_open_bin (Filename.concat folder "events.sqlite3") ignore;
  Alcotest.(check int) "only the library" 1 (List.length (observe (worker (a_studio ()) songs)))

(* -- How it is started. -- *)

let started_with arguments = match Music_studio_worker.options_of_args arguments with
  | Ok (_ : Music_studio_worker.options) -> "started"
  | Error why -> why

let the_worker_reads_its_manifest songs =
  check "with a folder" "started" (started_with [ "--project-root"; songs ]);
  List.iter (fun arguments ->
      Alcotest.(check bool) "without one" true (String.starts_with ~prefix:"usage: " (started_with arguments)))
    [ []; [ "--project-root" ]; [ "--project-root"; "songs" ] ]

(* The editors tell a diagnostic that is wrong from one that was not kept. *)
let the_editors_learn_how_recording_ended songs =
  let event reason = Printf.sprintf
      {|{"surface":"tui","event":"cpr_open","outcome":"ok","reason":"%s"}|} reason in
  let record ?(arguments = [ songs ]) sent =
    let path = Filename.concat (Filename.dirname songs) "sent.json" in
    Out_channel.with_open_text path (fun out -> output_string out sent);
    In_channel.with_open_text path (fun sent -> Music_studio_worker.diagnostic arguments sent ~now:0.) in
  Alcotest.(check int) "kept" 0 (record (event "inspected"));
  Alcotest.(check int) "it is there" 2 (List.length (observe (worker (a_studio ()) songs)));
  Alcotest.(check int) "no such diagnostic" 2 (record (event "C#4 was moved"));
  Alcotest.(check int) "no JSON" 2 (record "{");
  Alcotest.(check int) "no folder" 1 (record ~arguments:[] (event "inspected"));
  let in_the_way = Filename.concat (Filename.dirname songs) "sent.json" in
  Alcotest.(check int) "it cannot be kept" 1 (record ~arguments:[ in_the_way ] (event "inspected"))

(* -- A program that really runs. -- *)

let with_program ?(node = Fun.const "/bin/sh") script run songs =
  let bundle = Filename.concat (Filename.dirname songs) "programs" in
  Unix.mkdir bundle 0o700;
  let program = Filename.concat bundle "studio-action.mjs" in
  Out_channel.with_open_text program (fun out -> output_string out script);
  Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
          let place = { Line_program.node = node bundle; program } in
          let companion = Companion.create ~find:(fun () -> Ok place)
              ~start:(Companion.start ~sw env ~songs ~max_reply_bytes:200) in
          run (State.create ~songs ~max_reply_bytes:65536 ~now:(fun () -> 0.) ~companion);
          Companion.stop companion))

let inspect worker = musician worker "inspect" [ song ]
let create worker = musician worker "create" [ "title", `String "New" ]

let a_program_answers_line_by_line =
  with_program {|
while read -r question; do
  echo '{"status":"confirmed","result":{"process":'$$',"tracks":{"total":2,"offset":0,"next_offset":null,"items":2}}}'
  echo '{"name":"Keys"}'
  echo '{"name":"Bass"}'
done|} (fun worker ->
      let first = result (inspect worker) in
      let named name = `Assoc [ "name", `String name ] in
      Alcotest.check json "the rows after the answer" (`List [ named "Keys"; named "Bass" ])
        (get "items" (get "tracks" first));
      Alcotest.check json "one program for all questions" (get "process" first) (get "process" (result (inspect worker))))

let a_program_that_breaks_off_is_started_again =
  with_program {|
read -r question
case "$question" in *create*) exit 1 ;; esac
echo '{"status":"confirmed","result":{"process":'$$'}}'
read -r question
head -c 300 /dev/zero | tr '\0' x
echo|} (fun worker ->
      check "a change that got no answer" "outcome_unknown" (status (create worker));
      check "a new one" "confirmed" (status (inspect worker));
      check "a line that is too long" "failed_before_effect" (status (inspect worker));
      check "a new one again" "confirmed" (status (inspect worker)))

let a_program_that_cannot_run_changed_nothing =
  let node bundle =
    let path = Filename.concat bundle "node" in
    Out_channel.with_open_text path (fun out -> output_string out "not a program");
    Unix.chmod path 0o700;
    path in
  with_program ~node "" (fun worker ->
      check "nothing happened" "failed_before_effect" (status (create worker));
      check "it says why" "unavailable" (code (inspect worker)))

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "music_studio_worker" [
    "who opens a song", [
      test "only a Keeper it is shared with" only_a_keeper_it_is_shared_with_opens_a_song;
      test "nobody while the list cannot be read" nobody_opens_a_song_while_the_list_cannot_be_read;
      test "a song that is not there is not shared" a_song_that_is_not_there_is_not_shared ];
    "a request for a phrase", [
      test "from the request to the song" a_phrase_goes_from_the_request_to_the_song;
      test "what is not taken" what_a_keeper_may_not_hand_in;
      test "in the place of bars" a_phrase_for_the_bars_is_tried_in_their_place;
      test "a lost answer is in doubt" a_lost_answer_is_not_told_as_nothing_happened;
      test "a save that never was" a_save_that_never_was_gives_the_phrase_back;
      test "two workers" another_worker_sees_the_same_request;
      Alcotest.test_case "records as before" `Quick records_are_read_and_written_as_before ];
    "a reply", [
      test "long lists come page by page" long_lists_come_page_by_page;
      test "a request that cannot be read is not kept" a_request_that_its_keeper_cannot_read_is_not_kept;
      test "an answer that is too long" a_change_whose_answer_is_too_long_is_in_doubt;
      test "what is not offered" what_is_not_offered_is_refused ];
    "the Lane", [ test "songs and diagnostics" the_lane_shows_the_songs_and_what_was_done;
      test "a record that was only begun" a_record_that_was_only_begun_is_empty ];
    "how it is started", [
      test "with its manifest" the_worker_reads_its_manifest;
      test "the editors' own program" the_editors_learn_how_recording_ended ];
    "the program", [
      test "answers line by line" a_program_answers_line_by_line;
      test "is started again" a_program_that_breaks_off_is_started_again;
      test "cannot be run" a_program_that_cannot_run_changed_nothing ] ]
