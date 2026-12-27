(* The statement and transaction rules every store shares, on real SQLite. *)
module Sql = Sqlite_statement.Text

let require = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let refused what = function
  | Ok _ -> Alcotest.failf "%s must be refused" what
  | Error (_ : string) -> ()
;;

(* A database that closes only when no statement was left behind. *)
let with_db check () =
  let db = Sqlite3.db_open ":memory:" in
  require
    (Sql.exec db ~operation:"create"
       "PRAGMA foreign_keys=ON; \
        CREATE TABLE owner (id INTEGER PRIMARY KEY); \
        CREATE TABLE item (id INTEGER PRIMARY KEY, \
          owner INTEGER REFERENCES owner(id) DEFERRABLE INITIALLY DEFERRED);");
  check db;
  Alcotest.(check bool) "every statement was finalized" true (Sqlite3.db_close db)
;;

let insert db ~id ~owner =
  Sql.run db ~operation:"insert" "INSERT INTO item(id, owner) VALUES (?1, ?2)"
    [ Sqlite3.Data.INT id; owner ]
;;

let items db =
  require
    (Sql.rows db ~operation:"list" "SELECT id FROM item ORDER BY id" [] (fun stmt ->
       Ok (Sqlite3.column_int stmt 0)))
;;

(* The next write shows that nothing of the refused one is left, and that the
   connection can begin again. *)
let the_next_write_stands_alone db =
  require (Sql.transaction db Write (fun () -> insert db ~id:9L ~owner:Sqlite3.Data.NULL));
  Alcotest.(check (list int)) "only the next write" [ 9 ] (items db)
;;

let test_a_failed_body_is_rolled_back =
  with_db (fun db ->
    refused "the body"
      (Sql.transaction db Write (fun () ->
         require (insert db ~id:1L ~owner:Sqlite3.Data.NULL);
         Error "the store said no"));
    the_next_write_stands_alone db)
;;

exception Stopped

let test_an_exception_is_rolled_back_and_goes_on =
  with_db (fun db ->
    Alcotest.check_raises "the caller sees the exception" Stopped (fun () ->
      require
        (Sql.transaction db Write (fun () ->
           require (insert db ~id:1L ~owner:Sqlite3.Data.NULL);
           raise Stopped)));
    the_next_write_stands_alone db)
;;

(* SQLite checks a deferred key at COMMIT and leaves the transaction open. *)
let test_a_refused_commit_is_rolled_back =
  with_db (fun db ->
    refused "a commit with a missing owner"
      (Sql.transaction db Write (fun () -> insert db ~id:1L ~owner:(Sqlite3.Data.INT 404L)));
    the_next_write_stands_alone db)
;;

let test_a_read_stops_at_the_first_error =
  with_db (fun db ->
    List.iter
      (fun id -> require (insert db ~id ~owner:Sqlite3.Data.NULL))
      [ 1L; 2L; 3L ];
    let read = ref [] in
    refused "the second row"
      (Sql.rows db ~operation:"list" "SELECT id FROM item ORDER BY id" [] (fun stmt ->
         let id = Sqlite3.column_int stmt 0 in
         read := id :: !read;
         if id = 2 then Error "unreadable" else Ok id));
    Alcotest.(check (list int)) "no row after it" [ 2; 1 ] !read)
;;

let test_no_row_is_told_from_a_failure =
  with_db (fun db ->
    let first sql =
      Sql.first db ~operation:"look" sql [] (fun stmt -> Ok (Sqlite3.column_int stmt 0))
    in
    Alcotest.(check (option int)) "an empty table" None (require (first "SELECT id FROM item"));
    refused "a table that is not there" (first "SELECT id FROM missing");
    refused "a count without a row" (Sql.int64 db ~operation:"count" "SELECT id FROM item");
    refused "a statement that gives a row" (Sql.run db ~operation:"run" "SELECT 1" []))
;;

let () =
  Alcotest.run "sqlite statement"
    [ ( "transaction"
      , [ Alcotest.test_case "a failed body" `Quick test_a_failed_body_is_rolled_back
        ; Alcotest.test_case "an exception" `Quick test_an_exception_is_rolled_back_and_goes_on
        ; Alcotest.test_case "a refused commit" `Quick test_a_refused_commit_is_rolled_back
        ] )
    ; ( "rows"
      , [ Alcotest.test_case "the first error ends a read" `Quick
            test_a_read_stops_at_the_first_error
        ; Alcotest.test_case "no row and a failure" `Quick test_no_row_is_told_from_a_failure
        ] )
    ]
;;
