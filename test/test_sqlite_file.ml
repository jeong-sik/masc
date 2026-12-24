let exec db sql =
  let rc = Sqlite3.exec db sql in
  if not (Sqlite3.Rc.is_success rc) then Alcotest.failf "%s: %s" sql (Sqlite3.Rc.to_string rc)
;;

(* Two connections to one new file, the second with its own lock wait. *)
let with_two_connections ~busy_timeout_ms check =
  let path = Filename.temp_file "sqlite-file" ".db" in
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun suffix -> if Sys.file_exists (path ^ suffix) then Sys.remove (path ^ suffix))
        [ ""; "-wal"; "-shm"; "-journal" ])
    (fun () ->
       let first = Sqlite3.db_open path in
       let second = Sqlite3.db_open path in
       Sqlite3.busy_timeout second busy_timeout_ms;
       exec first "CREATE TABLE t (x INTEGER)";
       check ~first ~second;
       Alcotest.(check bool) "first closed" true (Sqlite3.db_close first);
       Alcotest.(check bool) "second closed" true (Sqlite3.db_close second))
;;

(* The first holds its write transaction while the second asks for WAL. *)
let while_the_first_writes ~busy_timeout_ms check =
  with_two_connections ~busy_timeout_ms (fun ~first ~second ->
    exec first "BEGIN IMMEDIATE";
    check ~first ~second)
;;

let test_waits_for_the_writer () =
  while_the_first_writes ~busy_timeout_ms:5000 (fun ~first ~second ->
    let writer =
      Thread.create
        (fun () ->
           Thread.delay 0.2;
           exec first "COMMIT")
        ()
    in
    let result = Sqlite_file.set_journal second Sqlite_file.Wal in
    Thread.join writer;
    Alcotest.(check (result unit string))
      "WAL is in force" (Ok ())
      (Result.map_error Sqlite_file.journal_error_to_string result))
;;

let test_a_connection_that_does_not_wait () =
  while_the_first_writes ~busy_timeout_ms:0 (fun ~first ~second ->
    Alcotest.(check bool)
      "refused while the other writes" true
      (Result.is_error (Sqlite_file.set_journal second Sqlite_file.Wal));
    exec first "COMMIT")
;;

(* [first] is used again after the question, so it stays open while [second]
   asks. *)
let refused_in_time ~first ~second journal =
  let started = Unix.gettimeofday () in
  let result = Sqlite_file.set_journal second journal in
  let took = Unix.gettimeofday () -. started in
  Alcotest.(check bool) "refused" true (Result.is_error result);
  Alcotest.(check bool) "waited its busy timeout" true (took >= 0.25);
  Alcotest.(check bool) "then stopped asking" true (took < 3.);
  exec first "SELECT count(*) FROM t";
  (* Neither a transaction nor a shortened lock wait is left behind. *)
  exec second "BEGIN";
  exec second "COMMIT";
  let stmt = Sqlite3.prepare second "PRAGMA busy_timeout" in
  ignore (Sqlite3.step stmt : Sqlite3.Rc.t);
  Alcotest.(check int) "lock wait as before" 300 (Sqlite3.column_int stmt 0);
  ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)
;;

let test_another_connection_holds_the_wal_open () =
  with_two_connections ~busy_timeout_ms:300 (fun ~first ~second ->
    exec first "PRAGMA journal_mode=WAL";
    exec first "SELECT count(*) FROM t";
    refused_in_time ~first ~second Sqlite_file.Delete)
;;

let test_another_connection_reads () =
  with_two_connections ~busy_timeout_ms:300 (fun ~first ~second ->
    exec first "BEGIN";
    exec first "SELECT count(*) FROM t";
    refused_in_time ~first ~second Sqlite_file.Wal;
    exec first "COMMIT")
;;

let () =
  Alcotest.run
    "sqlite_file"
    [ ( "set_journal"
      , [ Alcotest.test_case "waits for another writer to end" `Quick test_waits_for_the_writer
        ; Alcotest.test_case "keeps a zero busy timeout" `Quick
            test_a_connection_that_does_not_wait
        ; Alcotest.test_case "stops when another connection keeps the WAL open" `Quick
            test_another_connection_holds_the_wal_open
        ; Alcotest.test_case "stops when another connection keeps reading" `Quick
            test_another_connection_reads
        ] )
    ]
;;
