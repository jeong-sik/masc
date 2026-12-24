(* Which files the station takes for its records, and what it writes itself.
   Reading what the Python station wrote is addons/tests/test_radio_store_in_ocaml.py. *)

module Channels = Radio_store.Channels
module Config = Radio_station.Config
module Database = Radio_store.Database
module Db = Addon_database
module Lineup = Radio_station.Lineup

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

let () =
  let case name test = Alcotest.test_case name `Quick (in_folder test) in
  Alcotest.run "radio store"
    [ "file", [ case "a first start" test_a_first_start; case "files of other stations" test_files_of_other_stations;
                case "a refused file" test_a_refused_file_stays_as_it_was;
                case "a failed change" test_nothing_of_a_failed_change_is_kept;
                case "a transaction that is over" test_a_transaction_that_is_over ];
      "channels", [ case "added on the air" test_added_on_the_air ] ]
