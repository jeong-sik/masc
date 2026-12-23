let exec db sql =
  let rc = Sqlite3.exec db sql in
  if not (Sqlite3.Rc.is_success rc) then Alcotest.failf "%s: %s" sql (Sqlite3.Rc.to_string rc)
;;

(* Two connections to one new file. The first holds its write transaction while
   the second asks for WAL. *)
let while_the_first_writes ~busy_timeout_ms check =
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
       exec first "BEGIN IMMEDIATE";
       check ~first ~second;
       Alcotest.(check bool) "first closed" true (Sqlite3.db_close first);
       Alcotest.(check bool) "second closed" true (Sqlite3.db_close second))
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

let () =
  Alcotest.run
    "sqlite_file"
    [ ( "set_journal"
      , [ Alcotest.test_case "waits for another writer to end" `Quick test_waits_for_the_writer
        ; Alcotest.test_case "keeps a zero busy timeout" `Quick
            test_a_connection_that_does_not_wait
        ] )
    ]
;;
