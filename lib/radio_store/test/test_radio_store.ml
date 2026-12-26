(* Which files the station takes for its records, and what it writes itself.
   Reading what the Python station wrote is addons/tests/test_radio_store_in_ocaml.py. *)

module Channels = Radio_store.Channels
module Config = Radio_station.Config
module Database = Radio_store.Database
module Db = Addon_database
module Lineup = Radio_station.Lineup
module Stage = Radio_store.Stage

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason

let in_folder act () =
  let folder = Filename.temp_dir "radio-store" "" in
  let state = Filename.concat folder "state" in
  let file = Filename.concat state "radio.sqlite3" in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists state then begin
        Array.iter (fun name -> Sys.remove (Filename.concat state name)) (Sys.readdir state);
        Unix.rmdir state
      end;
      Unix.rmdir folder)
    (fun () -> act ~state ~file)

let using state act =
  let db = ok (Database.open_ ~state) in
  Fun.protect ~finally:(fun () -> Database.close db) (fun () -> act db)

let change_file file sql =
  let db = Sqlite3.db_open file in
  Sqlite3.Rc.check (Sqlite3.exec db sql);
  ignore (Sqlite3.db_close db : bool)

let refused state = match Database.open_ ~state with
  | Error reason -> reason
  | Ok db -> Database.close db; Alcotest.fail "the file was taken"

let test_a_first_start ~state ~file =
  using state (fun db -> Alcotest.(check (option string)) "mode" (Some "live") (ok (Database.meta db "mode")));
  Alcotest.(check int) "only its owner" 0o600 ((Unix.stat file).st_perm land 0o777);
  using state (fun db ->
    ok (Database.transaction db (fun db -> Database.set_meta db "mode" "off")));
  using state (fun db -> Alcotest.(check (option string)) "kept" (Some "off") (ok (Database.meta db "mode")))

let test_files_of_other_stations ~state ~file =
  using state ignore;
  (* A file that has been in use since an earlier radio. *)
  change_file file "ALTER TABLE tracks ADD COLUMN old_note TEXT; CREATE TABLE old_mail(id TEXT NOT NULL)";
  using state ignore;
  change_file file "ALTER TABLE tracks ADD COLUMN must TEXT NOT NULL DEFAULT ''; DROP INDEX idx_segments_queue";
  Alcotest.(check string) "an index" "radio.sqlite3 is not of this station: idx_segments_queue is missing"
    (refused state);
  change_file file "DROP TABLE old_mail; DROP TABLE meta; CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT, who TEXT NOT NULL)";
  Alcotest.(check string) "a column" "radio.sqlite3 is not of this station: meta.value is TEXT, not TEXT NOT NULL"
    (refused state);
  change_file file "DROP TABLE meta; CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL, who TEXT NOT NULL)";
  Alcotest.(check string) "a column that a new row would leave out"
    "radio.sqlite3 is not of this station: meta.who needs a value that this station does not know" (refused state)

let journal file =
  let db = Sqlite3.db_open file in
  let mode = ok (Result.bind (Db.rows db "PRAGMA journal_mode" [] (fun row -> Db.text_at row 0)) Db.only) in
  ignore (Sqlite3.db_close db : bool);
  mode

let test_a_refused_file_stays_as_it_was ~state ~file =
  using state ignore;
  change_file file "PRAGMA journal_mode = DELETE; DROP INDEX idx_segments_queue";
  ignore (refused state : string);
  Alcotest.(check string) "its journal" "delete" (journal file)

let test_a_transaction_that_is_over ~state ~file:_ =
  using state (fun db ->
    let kept = ok (Database.transaction db Result.ok) in
    Alcotest.(check bool) "refused" true (Result.is_error (Database.set_meta kept "mode" "off"));
    Alcotest.(check (option string)) "unchanged" (Some "live") (ok (Database.meta db "mode")))

let test_nothing_of_a_failed_change_is_kept ~state ~file:_ =
  using state (fun db ->
    let failed = Database.transaction db (fun writing ->
      ok (Database.set_meta writing "mode" "off");
      Alcotest.(check (option string)) "inside" (Some "off") (ok (Database.meta db "mode"));
      Result.map ignore (Database.change writing "INSERT INTO meta(key) VALUES('half')" [])) in
    Alcotest.(check bool) "failed" true (Result.is_error failed);
    Alcotest.(check (option string)) "outside" (Some "live") (ok (Database.meta db "mode")))

let table fields = Otoml.TomlTable fields
let text value = Otoml.TomlString value
let whole value = Otoml.TomlInteger value

let station = {|
station = { timezone = "UTC" }
[[channels]]
id = "main"
name = "Main"
default_host = "rin"
shows = [ { start_hour = 0, end_hour = 12, title = "Morning", host = "sangsu" } ]
|}

let hosts db hour =
  let station = ok (Channels.on_air db (ok (Config.of_toml station))) in
  List.map (fun (channel : Config.channel) -> channel.id, Radio_schedule_laws.host_at hour channel.air) station.channels

let on_air = Alcotest.(list (pair string (option string)))

let test_added_on_the_air ~state ~file:_ =
  let pop_up =
    ok (Lineup.pop_up (table [ "id", text "night"; "name", text "Night"; "host", text "guest"; "start_hour", whole 6;
                               "panelists", Otoml.TomlArray [ text "Mina.K"; text "a" ] ])) in
  let timetable =
    ok (Lineup.timetable "main"
          [ table [ "start_hour", whole 6; "end_hour", whole 9; "title", text "Anybody" ];
            table [ "start_hour", whole 9; "end_hour", whole 10; "title", text "A book"; "format", text "reading" ] ]) in
  using state (fun db ->
    let write act = ok (Database.transaction db act) in
    Alcotest.check on_air "as in the file" [ "main", Some "sangsu" ] (hosts db 6);
    write (fun writing -> Channels.open_pop_up writing pop_up ~at:1.5);
    write (fun writing -> Channels.set_timetable writing "main" timetable ~at:1.5);
    Alcotest.check on_air "06:00" [ "main", Some "rin"; "night", Some "guest" ] (hosts db 6);
    Alcotest.check on_air "09:00" [ "main", None; "night", Some "guest" ] (hosts db 9);
    Alcotest.check on_air "05:00" [ "main", Some "rin"; "night", None ] (hosts db 5);
    Alcotest.(check (list string)) "as Python writes it" [ {|["Mina.K", "a"]|} ]
      (ok (Database.rows db "SELECT panelists_json FROM dynamic_channels" [] (fun row -> Db.text_at row 0)));
    write (fun writing -> Channels.set_timetable writing "night" timetable ~at:2.);
    Alcotest.(check bool) "closed" true (write (fun writing -> Channels.close_pop_up writing "night"));
    Alcotest.(check bool) "closed before" false (write (fun writing -> Channels.close_pop_up writing "night"));
    Alcotest.(check (list string)) "its timetable went with it" [ "main" ]
      (List.map fst (ok (Channels.timetables db)));
    Alcotest.(check int) "two programmes" 2 (write (fun writing -> Channels.clear_timetable writing "main"));
    Alcotest.check on_air "as in the file again" [ "main", Some "sangsu" ] (hosts db 6))

let test_listener_reply ~state ~file:_ =
  let module Requests = Radio_store.Requests in
  let module Command = Radio_store.Command in
  let station = ok (Config.of_toml station) in
  using state (fun db ->
    let new_request () =
      match ok (Database.transaction db (fun writing ->
        Requests.add writing ~channel:"main" ~listener:"reader" ~query:"A song?"
          ~note:"" ~at:1. ())) with
      | Requests.Added kept -> kept.id
      | Requests.Full -> Alcotest.fail "the test inbox is full"
    in
    let read id =
      match ok (Requests.find db id) with
      | Some kept -> kept
      | None -> Alcotest.fail "the request disappeared"
    in
    let effects = ref 0 in
    let answer id ~by ~at =
      let args = `Assoc [ "request_id", `String id; "status", `String "replied" ] in
      match Requests.reply args with
      | Ok reply -> Requests.answer db station ~by ~now:(fun () -> at)
          ~mark_effect:(fun () -> incr effects) reply
      | Error _ -> Alcotest.fail "the reply input was rejected"
    in
    let refused label expected = function
      | Error (Command.Refused { code; _ }) -> Alcotest.(check string) label expected code
      | Error (Command.Failed reason) -> Alcotest.fail reason
      | Ok _ -> Alcotest.failf "%s: the reply was accepted" label
    in
    let accepted = function
      | Ok _ -> ()
      | Error (Command.Refused { code; reason }) -> Alcotest.failf "%s: %s" code reason
      | Error (Command.Failed reason) -> Alcotest.fail reason
    in
    let id = new_request () in
    refused "a stranger is outside the roster" "unauthorized_participant"
      (answer id ~by:(Some "stranger") ~at:3600.);
    refused "the default host is off air" "refused" (answer id ~by:(Some "rin") ~at:3600.);
    Alcotest.(check int) "neither refusal marks an effect" 0 !effects;
    Alcotest.(check (option string)) "nobody handled the refused request" None (read id).handled_by;
    accepted (answer id ~by:(Some "sangsu") ~at:3600.);
    accepted (answer id ~by:None ~at:3601.);
    let kept = read id in
    Alcotest.(check string) "the reply is stored" "replied"
      (Requests.state_to_string kept.request.rq_state);
    Alcotest.(check (option string)) "a repeat preserves the first presenter" (Some "sangsu") kept.handled_by;
    Alcotest.(check (float 0.)) "a repeat preserves the first write time" 3600. kept.updated_at;
    Alcotest.(check int) "only the first reply marks an effect" 1 !effects;
    let queued = new_request () in
    ok (Database.transaction db (fun writing ->
      ok (Database.change writing
        "INSERT INTO segments(id, kind, status, duration, created_at) VALUES ('queued-reply', 'voice', 'queued', 2, 1)"
        []) |> ignore;
      Result.map ignore (Database.change writing
        "UPDATE listener_requests SET reply_segment_id = 'queued-reply' WHERE id = ?" [ Db.text queued ])));
    refused "a queued reply cannot be replaced" "already_handled"
      (answer queued ~by:(Some "sangsu") ~at:3602.);
    let kept = read queued in
    Alcotest.(check string) "a queued reply is still pending" "pending"
      (Requests.state_to_string kept.request.rq_state);
    Alcotest.(check (option string)) "the queued segment is retained" (Some "queued-reply") kept.request.rq_reply;
    Alcotest.(check int) "the queued refusal marks no effect" 1 !effects)

let with_stage state act =
  let stage = ok (Stage.open_ ~state) in
  Fun.protect ~finally:(fun () -> Stage.close stage) (fun () -> act stage)

type close_after = Stop_recorded | Cues_ended | Stop_acknowledged

(* The station and the stage have separate commits. Open a second connection
   as the stage producer, so the test sees only committed changes. *)
let test_stop_recovery close_after ~state ~file =
  let channel = "studio" and at = 12.5 and original_end = 60. in
  let cue_id = String.make 64 in
  let playing = cue_id 'a' and scheduled = cue_id 'b' in
  let other = cue_id 'c' and later = cue_id 'd' in
  let hub act =
    Db.using (Sqlite3.db_open ~mode:`NO_CREATE (Filename.concat state "broadcast.sqlite3")) act
  in
  let put id channel started =
    hub (fun db ->
      let count = ok (Db.change db
        "INSERT INTO stage_cues(cue_id, channel_id, mode, title, actor, audio_asset, \
         speakers, chyron, started, until, created_at) \
         VALUES(?1, ?2, 'audio', 'test', 'host', ?1, '[]', '[]', ?3, ?4, ?3)"
        [ Db.text id; Db.text channel; Db.real started; Db.real original_end ]) in
      Alcotest.(check int) "one cue entered the stage" 1 count)
  in
  let check_end label id expected =
    let observed = hub (fun db ->
      ok (Result.bind (Db.rows db "SELECT until FROM stage_cues WHERE cue_id = ?"
        [ Db.text id ] (fun row -> Db.real_at row 0)) Db.only)) in
    Alcotest.(check (float 0.)) label expected observed
  in
  let check_stops expected =
    check_end "the playing cue" playing expected;
    check_end "the scheduled cue" scheduled expected;
    check_end "the other channel" other original_end
  in
  let pending stage =
    Alcotest.(check bool) "a pending stop prevents a stale clock reading" true
      (Result.is_error (Stage.has_audio stage ~channel ~at))
  in
  with_stage state (fun stage ->
    put playing channel 10.;
    put scheduled channel 40.;
    put other "elsewhere" 10.;
    let db = Stage.database stage in
    let clear writer = Stage.clear stage writer ~channel ~at in
    let rolled_back = Database.transaction db (fun writer ->
      Alcotest.(check int) "both cues would stop" 2 (ok (clear writer));
      Error "the queue change failed") in
    Alcotest.(check bool) "the change rolled back" true (Result.is_error rolled_back);
    ok (Stage.settle stage);
    check_stops original_end;
    Alcotest.(check bool) "the original cue still plays" true (ok (Stage.has_audio stage ~channel ~at));
    Alcotest.(check int) "the stop commits with two cue identities" 2 (ok (Database.transaction db clear));
    pending stage;
    check_stops original_end;
    match close_after with
    | Stop_recorded -> ()
    | Cues_ended ->
        (* Let the real stage commit, then abort only the acknowledgement. *)
        change_file file "CREATE TRIGGER refuse_ack BEFORE DELETE ON meta \
                          BEGIN SELECT RAISE(ABORT, 'acknowledgement interrupted'); END";
        Alcotest.(check bool) "the caller learns that acknowledgement failed" true
          (Result.is_error (Stage.settle stage));
        change_file file "DROP TRIGGER refuse_ack";
        check_stops at;
        pending stage
    | Stop_acknowledged ->
        ok (Stage.settle stage);
        Alcotest.(check bool) "the acknowledged channel is silent" false
          (ok (Stage.has_audio stage ~channel ~at)));
  put later channel 13.;
  with_stage state (fun stage ->
    check_stops at;
    Alcotest.(check bool) "the station reopens without pending stops" false
      (ok (Stage.has_audio stage ~channel ~at));
    ok (Stage.settle stage);
    check_end "a retry leaves the new cue alone" later original_end;
    Alcotest.(check bool) "the new cue plays" true (ok (Stage.has_audio stage ~channel ~at:14.)))

let () =
  let case name test = Alcotest.test_case name `Quick (in_folder test) in
  Alcotest.run "radio store"
    [ "file", [ case "a first start" test_a_first_start; case "files of other stations" test_files_of_other_stations;
                case "a refused file" test_a_refused_file_stays_as_it_was;
                case "a failed change" test_nothing_of_a_failed_change_is_kept;
                case "a transaction that is over" test_a_transaction_that_is_over ];
      "stage", [ case "reopen after recording a stop" (test_stop_recovery Stop_recorded);
                 case "reopen after ending the cues" (test_stop_recovery Cues_ended);
                 case "reopen after acknowledgement" (test_stop_recovery Stop_acknowledged) ];
      "channels", [ case "added on the air" test_added_on_the_air ];
      "listener requests", [ case "reply authority and persistence" test_listener_reply ] ]
