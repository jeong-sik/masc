(* Where [Keeper_tool_call_index] runs its file and SQLite work. A system
   thread shares its domain's runtime lock, so work in a system thread of the
   main domain holds the lock the main scheduler needs. From an Eio fiber the
   work runs on the system-thread host's domain; from a pool job it stays in
   the job's domain; outside Eio it runs in place. The host is process-wide and
   cannot be stopped, so every case here runs with it started. *)

module Keeper_tool_call_index = Masc.Keeper_tool_call_index
module Keeper_tool_call_file_change = Masc.Keeper_tool_call_file_change
module Index = Keeper_tool_call_index.For_testing

let domain_id () = (Domain.self () :> int)

let with_pool ?(domain_count = 1) env f =
  let previous = Domain_pool_ref.get () in
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some pool -> Domain_pool_ref.set pool)
    (fun () ->
      Eio.Switch.run (fun sw ->
        Domain_pool_ref.set
          (Domain_pool.create ~sw ~domain_count (Eio.Stdenv.domain_mgr env));
        f ()))

let test_outside_eio_the_work_runs_in_place () =
  let caller = domain_id () in
  Alcotest.(check int) "the caller's domain" caller (Index.blocking domain_id)

let test_a_fibers_work_runs_on_neither_its_domain_nor_the_pool () =
  Eio_main.run (fun env ->
    with_pool env (fun () ->
      let caller = domain_id () in
      let pool_domain =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ domain_id
      in
      let worker = Index.blocking domain_id in
      Alcotest.(check bool) "not the caller's domain" true (worker <> caller);
      Alcotest.(check bool) "not the pool's domain" true (worker <> pool_domain)))

let test_a_pool_job_keeps_the_work_in_its_domain () =
  Eio_main.run (fun env ->
    with_pool env (fun () ->
      let job_domain, work_domain =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          domain_id (), Index.blocking domain_id)
      in
      Alcotest.(check int) "the job's domain" job_domain work_domain))

(* The index's file helpers rely on running outside Eio: Fs_compat then takes
   its synchronous path. Moving the work off the caller's domain keeps it in
   a system thread. *)
let test_the_work_runs_outside_eio () =
  let outside_eio () =
    match Fs_compat.execution_context () with
    | Fs_compat.Non_eio -> true
    | Fs_compat.Eio_fiber -> false
  in
  Eio_main.run (fun env ->
    Alcotest.(check bool) "from a fiber" true (Index.blocking outside_eio);
    with_pool env (fun () ->
      Alcotest.(check bool) "from a pool job" true
        (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
           Index.blocking outside_eio))))

exception Raised_in_the_work

let test_an_exception_reaches_the_caller () =
  Eio_main.run (fun env ->
    with_pool env (fun () ->
      Alcotest.check_raises "the work's exception" Raised_in_the_work (fun () ->
        Index.blocking (fun () -> raise Raised_in_the_work))))

let with_temp_ledger f =
  let root = Unix.realpath (Filename.temp_dir "tool-call-index-sqlite-" "") in
  let location = Dated_jsonl.Store.(at (root_of_masc_dir root) Root.Tool_calls) in
  let ledger_dir = Dated_jsonl.Store.dir location in
  Fs_compat.mkdir_p ledger_dir;
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
      Fs_compat.remove_tree root)
    (fun () -> f ~ledger_dir ~store:(Dated_jsonl.open_store location))

let write_day_file ~ledger_dir ~rel lines =
  let path = Filename.concat ledger_dir rel in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc ->
    List.iter (fun line -> output_string oc line; output_char oc '\n') lines);
  path

let read_single_pragma ~db_path sql =
  let db = Sqlite3.db_open db_path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
    let stmt = Sqlite3.prepare db sql in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW -> Sqlite3.column stmt 0
      | rc -> Alcotest.fail ("pragma failed: " ^ Sqlite3.Rc.to_string rc)))

let require_ok label = function
  | Ok v -> v
  | Error e -> Alcotest.fail (label ^ ": " ^ e)

let test_early_stop_after_clear () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let row ts trace turn =
    Printf.sprintf
      {|{"keeper":"alpha","ts":%d.0,"tool":"Read","trace_id":"%s","keeper_turn_id":%d}|}
      ts trace turn
  in
  ignore (write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
            [ row 10 "past" 1; row 20 "first" 2; row 30 "first" 3
            ; row 40 "first" 4; row 50 "first" 2; row 60 "now" 1 ]);
  let visited = ref [] in
  let holds ~trace ~turn =
    visited := (trace, turn) :: !visited;
    trace = Some "now" || (trace = Some "first" && turn >= 4)
  in
  let rows =
    require_ok "after clear"
      (Keeper_tool_call_index.recent_turn_rows ~store ~keeper_name:"alpha"
         ~range:(After_clear { first_trace = "first"; first_turn = 4; running_trace = "now" })
         ~max_turns:10 ~holds)
  in
  let identity = Alcotest.(pair (option string) int) in
  Alcotest.(check (list identity)) "both retained traces despite interleaved old calls"
    [Some "first", 4; Some "now", 1]
    (List.filter_map (fun (_, json) -> Keeper_tool_call_index.turn_identity json) rows);
  Alcotest.(check bool) "the search stopped before scanning the entire archive" false
    (List.mem (Some "past", 1) !visited)
;;

let test_tuning_pragmas_batch_indexing_and_query_parity () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let d1 =
    write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
      [ "{\"keeper\":\"alpha\",\"ts\":100.0,\"execution_id\":\"e-1\",\"answer_source_ids\":[\"s-1\",\"s-2\"]}"
      ; "{\"keeper\":\"beta\",\"ts\":101.0,\"execution_id\":\"e-2\"}"
      ]
  in
  let d2 =
    write_day_file ~ledger_dir ~rel:"2026-11/26.jsonl"
      [ "{\"keeper\":\"alpha\",\"ts\":200.0,\"execution_id\":\"e-3\",\"answer_source_ids\":[\"s-1\"]}"
      ; "{\"keeper\":\"alpha\",\"ts\":201.0}"
      ]
  in
  let _d3 =
    write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
      [ "{\"keeper\":\"alpha\",\"ts\":300.0,\"execution_id\":\"e-4\"}" ]
  in
  let recent_all =
    require_ok "recent_rows all" (Keeper_tool_call_index.recent_rows ~store ~n:10 ())
  in
  Alcotest.(check int) "all 5 rows indexed across 3 day files" 5 (List.length recent_all);
  let db_path = Keeper_tool_call_index.database_path ~ledger_dir in
  (match read_single_pragma ~db_path "PRAGMA user_version" with
   | Sqlite3.Data.INT installed ->
     Alcotest.(check int64) "installed version matches the reader"
       (Int64.of_int Index.schema_version) installed
   | _ -> Alcotest.fail "user_version is not an integer");
  (match read_single_pragma ~db_path "PRAGMA journal_mode" with
   | Sqlite3.Data.TEXT mode ->
     Alcotest.(check string) "WAL journal mode" "wal" (String.lowercase_ascii mode)
   | _ -> Alcotest.fail "journal_mode must be WAL");
  let recent_alpha =
    require_ok "recent_rows alpha"
      (Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alpha" ~n:3 ())
  in
  Alcotest.(check int) "filtered recent_rows count" 3 (List.length recent_alpha);
  let by_exec =
    require_ok "by_execution_ids"
      (Keeper_tool_call_index.by_execution_ids ~store ~keeper_name:"alpha"
         ~execution_ids:[ "e-4"; "e-1"; "missing"; "e-1" ])
  in
  Alcotest.(check int) "deduped execution ids returned" 2 (List.length by_exec);
  let src_count =
    require_ok "fold_by_answer_source"
      (Keeper_tool_call_index.fold_by_answer_source ~store ~keeper_name:"alpha"
         ~source_id:"s-1" ~init:0 ~f:(fun n _ -> Ok (n + 1)))
  in
  Alcotest.(check int) "answer_sources indexed across days" 2 src_count;
  (* Remove 2 day files at once to exercise batch stale-path deletion with reused statements. *)
  Sys.remove d1;
  Sys.remove d2;
  let after_delete =
    require_ok "recent_rows after multi-file removal"
      (Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alpha" ~n:10 ())
  in
  Alcotest.(check int) "only d3 row remains after batch stale deletion" 1 (List.length after_delete)

let test_unexpected_column_type_triggers_clean_rebuild () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  ignore
    (write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
       [ "{\"keeper\":\"alpha\",\"ts\":500.0,\"execution_id\":\"e-500\"}" ]);
  let initial =
    require_ok "initial index"
      (Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alpha" ~n:5 ())
  in
  Alcotest.(check int) "initial row count" 1 (List.length initial);
  (* Drop open handle and corrupt a cursor column type to TEXT so direct column
     decoding hits unexpected-type error and triggers authoritative rebuild. *)
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  let db_path = Keeper_tool_call_index.database_path ~ledger_dir in
  let db = Sqlite3.db_open db_path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
    let rc =
      Sqlite3.exec db
        "DROP TABLE cursors; \
         CREATE TABLE cursors (ledger_path TEXT PRIMARY KEY, boundary TEXT, device INTEGER, inode INTEGER, generation TEXT); \
         INSERT INTO cursors VALUES ('bad', 'not-an-int', 1, 1, 'gen');"
    in
    Alcotest.(check bool) "injected corrupt cursor type" true (Sqlite3.Rc.is_success rc));
  let rebuilt =
    require_ok "rebuild after unexpected column type"
      (Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alpha" ~n:5 ())
  in
  Alcotest.(check int) "rebuilt authoritative row survives" 1 (List.length rebuilt)

(* #57004: after a restart one reader proved a changed ledger's prefix for
   278 s. The readers behind it waited inside pool jobs, one pool worker each,
   until every worker waited and the other pool jobs queued behind them for
   up to 203 s. Here the first reader stops inside its scan, two more readers
   queue behind it, and then a pool job is submitted. That job is what lets
   the first reader go, so it can run only if no waiting reader holds a pool
   worker. *)
let test_readers_waiting_for_the_index_hold_no_pool_worker () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  with_pool ~domain_count:2 env @@ fun () ->
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  ignore
    (write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
       [ "{\"keeper\":\"alpha\",\"ts\":500.0,\"execution_id\":\"e-500\"}" ]);
  let scanning = Atomic.make false in
  let go_on = Semaphore.Binary.make false in
  Eio.Switch.run @@ fun sw ->
  let first =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Index.recent_rows
        ~before_scan:(fun ~path:_ ->
          if not (Atomic.exchange scanning true) then Semaphore.Binary.acquire go_on)
        ~store ~keeper_name:"alpha" ~n:5 ())
  in
  while not (Atomic.get scanning) && Option.is_none (Eio.Promise.peek first) do
    Eio.Time.sleep clock 0.001
  done;
  Alcotest.(check bool) "the first reader is inside its scan" true (Atomic.get scanning);
  let waiting =
    List.init 2 (fun _ ->
      Eio.Fiber.fork_promise ~sw (fun () ->
        Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alpha" ~n:5 ()))
  in
  List.iter
    (fun reader ->
      Alcotest.(check bool) "a reader waits for the first" true
        (Option.is_none (Eio.Promise.peek reader)))
    waiting;
  let pool_job () =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Semaphore.Binary.release go_on);
    true
  in
  (* When waiting readers hold the pool's workers the job never starts, and
     so the first reader never ends. The deadline lets the first reader go,
     so every reader ends and the case fails instead of hanging. *)
  let deadline () =
    Eio.Time.sleep clock 30.0;
    Semaphore.Binary.release go_on;
    false
  in
  let ran = Eio.Fiber.first pool_job deadline in
  let rows reader =
    match Eio.Promise.await_exn reader with
    | Ok rows -> List.length rows
    | Error e -> Alcotest.fail e
  in
  let first_rows = rows first in
  let waiting_rows = List.map rows waiting in
  Alcotest.(check bool) "a pool job runs while readers wait for the index" true ran;
  Alcotest.(check int) "the first reader's rows" 1 first_rows;
  Alcotest.(check (list int)) "the waiting readers' rows" [ 1; 1 ] waiting_rows

(* A window is [from, until): the row at [until] belongs to the next window.
   A limit keeps the newest rows and says it cut the rest. *)
let test_rows_between_reads_a_window () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let oldest_day =
    write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
      [ "{\"keeper\":\"beta\",\"ts\":100.0,\"execution_id\":\"e-1\"}"
      ; "{\"keeper\":\"alpha\",\"ts\":101.0,\"execution_id\":\"e-2\"}"
      ]
  in
  let (_ : string) =
    write_day_file ~ledger_dir ~rel:"2026-11/26.jsonl"
      [ "{\"keeper\":\"alpha\",\"ts\":200.0,\"execution_id\":\"e-3\"}"
      ; "{\"keeper\":\"alpha\",\"ts\":201.0}"
      ]
  in
  let (_ : string) =
    write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
      [ "{\"keeper\":\"alpha\",\"ts\":300.0,\"execution_id\":\"e-4\"}" ]
  in
  let ts (window : Keeper_tool_call_index.window) =
    List.map (fun row ->
        match row with
        | `Assoc fields ->
          (match List.assoc_opt "ts" fields with
           | Some (`Float value) -> value
           | Some (`Int value) -> Float.of_int value
           | Some _ | None -> Alcotest.fail "an indexed row has a ts")
        | _ -> Alcotest.fail "an indexed row is an object")
      window.entries
  in
  let all =
    require_ok "every keeper"
      (Keeper_tool_call_index.rows_between ~store ~from:100.0 ~until:201.0 ~limit:10 ())
  in
  Alcotest.(check (list (float 0.0))) "the until bound is left out" [ 100.0; 101.0; 200.0 ] (ts all);
  Alcotest.(check bool) "a window under the limit is whole" false all.truncated;
  let alpha =
    require_ok "one keeper, cut"
      (Keeper_tool_call_index.rows_between ~store ~keeper_name:"alpha" ~from:0.0 ~until:1000.0
         ~limit:2 ())
  in
  Alcotest.(check (list (float 0.0))) "the newest rows, oldest first" [ 201.0; 300.0 ] (ts alpha);
  Alcotest.(check bool) "a cut window says so" true alpha.truncated;
  Alcotest.(check (option (float 0.0)))
    "the oldest row is any keeper's" (Some 100.0) alpha.ledger_from;
  let exact =
    require_ok "exactly the limit"
      (Keeper_tool_call_index.rows_between ~store ~keeper_name:"alpha" ~from:0.0 ~until:1000.0
         ~limit:4 ())
  in
  Alcotest.(check (list (float 0.0)))
    "a window of exactly the limit" [ 101.0; 200.0; 201.0; 300.0 ] (ts exact);
  Alcotest.(check bool) "is whole" false exact.truncated;
  let empty =
    require_ok "empty" (Keeper_tool_call_index.rows_between ~store ~from:300.0 ~until:300.0 ~limit:5 ())
  in
  Alcotest.(check int) "an empty window has no rows" 0 (List.length empty.entries);
  Alcotest.(check (option (float 0.0)))
    "an empty window still names the oldest row" (Some 100.0) empty.ledger_from;
  (match Keeper_tool_call_index.rows_between ~store ~from:300.0 ~until:100.0 ~limit:5 () with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a window that ends before it starts is refused");
  Sys.remove oldest_day;
  let after_retention =
    require_ok "after retention"
      (Keeper_tool_call_index.rows_between ~store ~from:0.0 ~until:1000.0 ~limit:10 ())
  in
  Alcotest.(check (option (float 0.0)))
    "removing the oldest day moves the oldest row" (Some 200.0) after_retention.ledger_from;
  (match Keeper_tool_call_index.rows_between ~store ~from:0.0 ~until:1.0 ~limit:0 () with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a non-positive limit is refused");
  match Keeper_tool_call_index.rows_between ~store ~from:Float.nan ~until:1.0 ~limit:1 () with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "a bound that is not finite is refused"

let test_rows_between_on_an_empty_ledger () =
  with_temp_ledger @@ fun ~ledger_dir:_ ~store ->
  let window =
    require_ok "empty" (Keeper_tool_call_index.rows_between ~store ~from:0.0 ~until:10.0 ~limit:5 ())
  in
  Alcotest.(check int) "no rows" 0 (List.length window.entries);
  Alcotest.(check (option (float 0.0))) "no oldest row" None window.ledger_from

let row keeper ts fields =
  Yojson.Safe.to_string (`Assoc (("ts", `Float ts) :: ("keeper", `String keeper) :: fields))

let tool name = ("tool", `String name)

let test_ledger_refusal_preserves_index problem () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let id = "execution_id", `String "same" in
  let valid = row "alpha" 100. [id; tool "mail"] in
  let path = write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl" [valid] in
  let window () =
    Keeper_tool_call_index.rows_between ~store ~from:0. ~until:200. ~limit:5 ()
    |> Result.map (fun w -> List.length w.Keeper_tool_call_index.entries)
  in
  let addressed () =
    Keeper_tool_call_index.addressed_rows ~store ~codebase:"project" ~keeper_names:[ "alpha" ]
      ~limit:10 ~offset:0
  in
  Alcotest.(check int) "warm the index" 1 (require_ok "warm" (window ()));
  let db = Keeper_tool_call_index.database_path ~ledger_dir in
  In_channel.with_open_bin db @@ fun held ->
  let bad =
    match problem with
    | `Identity -> row "alpha" 101. ["tool_observation", `Assoc []]
    | `Metadata -> row "alpha" 101. ["execution_id", `String "other"; "tool_observation", `Assoc []]
    | `Ambiguous -> row "alpha" 101. [id; tool "mail"]
  in
  Out_channel.with_open_gen [Open_append; Open_binary] 0 path (fun oc ->
    output_string oc (row "alpha" 100.5 [tool "mail"]); output_char oc '\n';
    output_string oc bad; output_char oc '\n');
  for _ = 1 to 2 do
    Alcotest.(check bool) "the ledger still refuses this lookup" true (Result.is_error (addressed ()));
    Alcotest.(check (option int)) "keep the original index"
      (Some (Unix.fstat (Unix.descr_of_in_channel held)).st_ino)
      (if Sys.file_exists db then Some (Unix.stat db).st_ino else None)
  done;
  (match problem with
   | `Identity ->
     Unix.truncate path ((Unix.stat path).st_size - String.length bad - 1);
     Alcotest.(check int) "retry indexes the preceding good row once" 2 (require_ok "repair" (window ()));
     Alcotest.(check int) "no invalid metadata remains" 0 (List.length (require_ok "read" (addressed ())))
   | `Metadata | `Ambiguous ->
     Alcotest.(check int) "the general ledger remains readable" 3 (require_ok "read" (window ())))

let test_directory_error_preserves_index () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let path = write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl" [row "alpha" 100. []] in
  let read () = Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alpha" ~n:2 () in
  let before = require_ok "read the month" (read ()) in
  let db = Keeper_tool_call_index.database_path ~ledger_dir in
  In_channel.with_open_bin db @@ fun held ->
  let month = Filename.dirname path in
  let saved = month ^ ".saved" in
  Unix.rename month saved;
  Out_channel.with_open_bin month ignore;
  Alcotest.(check bool) "unlistable month fails closed" true (Result.is_error (read ()));
  Sys.remove month;
  Unix.rename saved month;
  Alcotest.(check bool) "all rows return after directory repair" true (before = require_ok "retry" (read ()));
  Alcotest.(check int) "listing errors do not invalidate SQLite"
    (Unix.fstat (Unix.descr_of_in_channel held)).st_ino (Unix.stat db).st_ino

let test_source_does_not_imply_execution () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let source = "answer_source_ids", `List [`String "input"] in
  let (_ : string) = write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
      [row "alpha" 100. [source]; row "alpha" 101. [source; "execution_id", `String "done"]] in
  let rows =
    Keeper_tool_call_index.fold_by_answer_source ~store ~keeper_name:"alpha"
      ~source_id:"input" ~init:[]
      ~f:(fun acc json -> Ok (Yojson.Safe.Util.(json |> member "execution_id" |> to_string_option) :: acc))
    |> require_ok "read every answer input"
  in
  Alcotest.(check (list (option string))) "preserve the missing identity"
    [Some "done"; None] rows

let test_projection_error_preserves_index phase () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let (_ : string) = write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
      [row "alpha" 100.0 [tool "mail"]] in
  let spans = [ { Keeper_tool_call_index.keeper_name = "alpha"; from = 0.; until = 200. } ] in
  let count () =
    Keeper_tool_call_index.fold_spans ~store ~start:(fun ~ledger_from:_ -> spans, 0)
      ~wants:(fun ~keeper_name:_ ~tool:_ -> true)
      ~f:(fun total ~keeper_name:_ _ -> total + 1)
    |> require_ok "readable ledger"
  in
  Alcotest.(check int) "warm the index" 1 (count ());
  let path = Keeper_tool_call_index.database_path ~ledger_dir in
  In_channel.with_open_bin path @@ fun held ->
  let calls = ref 0 in
  let fail () = incr calls; raise (Sys_error "caller projection") in
  Alcotest.check_raises "propagate the caller's error" (Sys_error "caller projection") (fun () ->
    ignore (Keeper_tool_call_index.fold_spans ~store
      ~start:(fun ~ledger_from:_ -> if phase = `Start then fail (); spans, ())
      ~wants:(fun ~keeper_name:_ ~tool:_ -> if phase = `Selector then fail () else true)
      ~f:(fun () ~keeper_name:_ _ -> fail ())));
  Alcotest.(check int) "do not repeat an invalid projection" 1 !calls;
  Alcotest.(check int) "the next observation succeeds" 1 (count ());
  Alcotest.(check int) "do not replace a healthy index"
    (Unix.fstat (Unix.descr_of_in_channel held)).st_ino (Unix.stat path).st_ino

(* The name may stand near the start of a row, past the part read first, or
   nowhere. Only the last leaves the choice to [f]. *)
let test_fold_spans_reads_the_rows_of_wanted_tools () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let long = ("output", `String (String.make 1000 'x')) in
  let (_ : string) =
    write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
      [ row "alpha" 100.0 [ tool "mail"; long ]
      ; row "alpha" 101.0 [ tool "shell"; long ]
      ; row "beta" 102.0 [ tool "shell"; long ]
      ; row "alpha" 103.0 [ long; tool "mail" ]
      ; row "alpha" 104.0 [ long; tool "shell" ]
      ; row "alpha" 105.0 [ ("input", `Assoc [ tool "shell" ]); tool "mail" ]
      ; row "alpha" 106.0 [ long ]
      ]
  in
  let (_ : string) =
    write_day_file ~ledger_dir ~rel:"2026-11/26.jsonl"
      [ row "alpha" 200.0 [ tool "shell" ]; row "alpha" 201.0 [ tool "mail" ] ]
  in
  let span keeper_name = { Keeper_tool_call_index.keeper_name; from = 0.0; until = 1000.0 } in
  let seen =
    require_ok "fold"
      (Keeper_tool_call_index.fold_spans ~store
         ~start:(fun ~ledger_from:_ -> [ span "alpha"; span "beta" ], [])
         ~wants:(fun ~keeper_name ~tool ->
           List.mem (keeper_name, tool) [ ("alpha", "mail"); ("beta", "shell") ])
         ~f:(fun seen ~keeper_name row ->
           (keeper_name, Yojson.Safe.Util.(to_float (member "ts" row))) :: seen))
  in
  Alcotest.(check (list (pair string (float 0.0))))
    "each Keeper's wanted rows, and the row that names no tool"
    [ ("alpha", 100.0)
    ; ("alpha", 103.0)
    ; ("alpha", 105.0)
    ; ("alpha", 106.0)
    ; ("alpha", 201.0)
    ; ("beta", 102.0)
    ]
    (List.rev seen)

(* The part of a row read first ends at a fixed byte. The name starts one byte
   later in each of these rows, so that end falls on every byte of it once. *)
let test_a_name_the_first_read_cuts_is_not_mistaken () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let rows = 100 in
  let (_ : string) =
    write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
      (List.init rows (fun n ->
         row "alpha" (100.0 +. Float.of_int n)
           [ ("input", `String (String.make (150 + n) 'x')); tool "mail" ]))
  in
  let handed_over =
    require_ok "fold"
      (Keeper_tool_call_index.fold_spans ~store
         ~start:(fun ~ledger_from:_ ->
           [ { Keeper_tool_call_index.keeper_name = "alpha"; from = 0.0; until = 1000.0 } ], 0)
         ~wants:(fun ~keeper_name:_ ~tool -> String.equal tool "mail")
         ~f:(fun count ~keeper_name:_ (_ : Yojson.Safe.t) -> count + 1))
  in
  Alcotest.(check int) "every row is of the wanted tool" rows handed_over

let test_fold_spans_starts_from_what_the_ledger_holds () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let (_ : string) =
    write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
      [ row "beta" 100.0 [ tool "mail" ]; row "alpha" 101.0 [ tool "mail" ] ]
  in
  let fold start =
    Keeper_tool_call_index.fold_spans ~store ~start
      ~wants:(fun ~keeper_name:_ ~tool:_ -> true)
      ~f:(fun (oldest, rows) ~keeper_name:_ (_ : Yojson.Safe.t) -> oldest, rows + 1)
  in
  let window ~from ~until = { Keeper_tool_call_index.keeper_name = "alpha"; from; until } in
  Alcotest.(check (pair (option (float 0.0)) int))
    "the oldest row of any Keeper, and the rows of the window" (Some 100.0, 1)
    (require_ok "fold" (fold (fun ~ledger_from -> [ window ~from:0.0 ~until:1000.0 ], (ledger_from, 0))));
  Alcotest.(check bool) "a window that ends before it starts is refused" true
    (Result.is_error (fold (fun ~ledger_from -> [ window ~from:2.0 ~until:1.0 ], (ledger_from, 0))));
  Alcotest.(check bool) "the refusal does not cost the index" true
    (Sys.file_exists (Keeper_tool_call_index.database_path ~ledger_dir))

(* The last row is passed over by its tool, so nothing reads as far as the end
   it loses. The rows are read again from the file as it is now. *)
let test_a_file_cut_under_a_read_is_read_again () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let first = row "alpha" 100.0 [ tool "mail" ] in
  let path =
    write_day_file ~ledger_dir ~rel:"2026-11/25.jsonl"
      [ first; row "alpha" 101.0 [ tool "shell"; ("output", `String (String.make 1000 'x')) ] ]
  in
  let cut = ref false in
  let reads = ref 0 in
  let handed_over =
    require_ok "fold"
      (Keeper_tool_call_index.fold_spans ~store
         ~start:(fun ~ledger_from:_ ->
           [ { Keeper_tool_call_index.keeper_name = "alpha"; from = 0.0; until = 1000.0 } ], 0)
         ~wants:(fun ~keeper_name:_ ~tool ->
           if String.equal tool "shell" && not !cut
           then (
             cut := true;
             Unix.truncate path (String.length first + 500));
           String.equal tool "mail")
         ~f:(fun count ~keeper_name:_ (_ : Yojson.Safe.t) -> incr reads; count + 1))
  in
  Alcotest.(check bool) "the file was cut while it was read" true !cut;
  Alcotest.(check int) "the wanted row is read twice" 2 !reads;
  Alcotest.(check int) "and counted once" 1 handed_over

let contains_substring ~haystack ~needle =
  let hlen = String.length haystack in
  let nlen = String.length needle in
  let rec loop i =
    i + nlen <= hlen
    && (String.equal (String.sub haystack i nlen) needle || loop (i + 1))
  in
  loop 0
;;

let explain_query_plan ~db_path sql =
  let db = Sqlite3.db_open db_path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
    let stmt = Sqlite3.prepare db ("EXPLAIN QUERY PLAN " ^ sql) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
      let rec collect acc =
        match Sqlite3.step stmt with
        | Sqlite3.Rc.ROW -> collect (Sqlite3.column_text stmt 3 :: acc)
        | Sqlite3.Rc.DONE -> String.concat "\n" (List.rev acc)
        | rc -> Alcotest.fail ("EXPLAIN QUERY PLAN failed: " ^ Sqlite3.Rc.to_string rc)
      in
      collect []))
;;

let edit_input_json =
  `Assoc
    [ "file_path", `String "lib/a.ml"
    ; "old_string", `String "old"
    ; "new_string", `String "new"
    ]
;;

let tool_obs_json ~codebase ~path ~turn_ref =
  `Assoc
    [ ( "attribution"
      , `Assoc
          [ "kind", `String "addressed"
          ; "codebase", `String codebase
          ; "path", `String path
          ; "checkout", `Null
          ] )
    ; "turn_ref", `String turn_ref
    ; "declared_progress", `Null
    ]
;;

let test_v10_v11_schema_rebuild_and_wal_shm_cleanup () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let _path =
    write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
      [ row "alpha" 100.0
          [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"
          ; "trace_id", `String "trace-rebuild"
          ; "keeper_turn_id", `Int 4
          ; "input", edit_input_json
          ]
      ]
  in
  let initial =
    require_ok "initial v11 file_activity"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:0.0 ~until:200.0)
  in
  Alcotest.(check int) "initial change count" 1 (List.length initial.changes);
  let db_path = Keeper_tool_call_index.database_path ~ledger_dir in
  (match read_single_pragma ~db_path "PRAGMA user_version" with
   | Sqlite3.Data.INT version ->
     Alcotest.(check int64) "v11 schema stamped" 11L version
   | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.FLOAT _
   | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ ->
     Alcotest.fail "user_version is not an integer");
  let write_orphan_sidecars sentinel =
    List.iter
      (fun suffix ->
        Out_channel.with_open_bin (db_path ^ suffix) (fun oc -> output_string oc sentinel))
      [ "-wal"; "-shm" ]
  in
  let read_single_int ~db sql =
    let stmt = Sqlite3.prepare db sql in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW ->
        (match Sqlite3.column stmt 0 with
         | Sqlite3.Data.INT v -> Int64.to_int v
         | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.FLOAT _
         | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ ->
           Alcotest.fail ("expected INT for " ^ sql))
      | rc -> Alcotest.fail (sql ^ " failed: " ^ Sqlite3.Rc.to_string rc))
  in
  let read_single_text ~db sql =
    let stmt = Sqlite3.prepare db sql in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW ->
        (match Sqlite3.column stmt 0 with
         | Sqlite3.Data.TEXT s -> s
         | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.INT _
         | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _ ->
           Alcotest.fail ("expected TEXT for " ^ sql))
      | rc -> Alcotest.fail (sql ^ " failed: " ^ Sqlite3.Rc.to_string rc))
  in
  (* Multi-handle safety (v10->v11): another process/handle stays open on db_path
     while rebuild runs in-place under .continuity.lock. The DB inode and WAL/SHM
     are preserved, and the live peer sees v11 immediately. *)
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  let live_peer = Sqlite3.db_open db_path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close live_peer : bool)) (fun () ->
    let ino_before = (Unix.stat db_path).st_ino in
    let rc = Sqlite3.exec live_peer "PRAGMA user_version=10" in
    Alcotest.(check bool) "live peer stamped v10" true (Sqlite3.Rc.is_success rc);
    let rebuilt =
      require_ok "v10->v11 with live peer"
        (Keeper_tool_call_index.file_activity ~store
           ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
           ~from:0.0 ~until:200.0)
    in
    Alcotest.(check int) "change survives live-peer rebuild" 1 (List.length rebuilt.changes);
    Alcotest.(check int) "in-place rebuild preserves DB inode" ino_before (Unix.stat db_path).st_ino;
    Alcotest.(check int) "live peer immediately observes user_version=11" 11
      (read_single_int ~db:live_peer "PRAGMA user_version");
    Alcotest.(check int) "live peer immediately reads rebuilt rows" 1
      (read_single_int ~db:live_peer "SELECT COUNT(*) FROM rows");
    (* Same-v11 classifier version bump: mutate stored classifier_version and
       force stale is_file_change=0 / unreadable_reason='malformed' on the row.
       Index must detect classifier drift and reclassify in place without
       needing a schema_version bump or unlinking the live peer's DB/WAL. *)
    let rc =
      Sqlite3.exec live_peer
        "UPDATE index_metadata SET value = 'stale-classifier-v0' WHERE key = 'classifier_version'; \
         UPDATE rows SET is_file_change = 0, unreadable_reason = 'malformed'"
    in
    Alcotest.(check bool) "seeded stale classifier metadata" true (Sqlite3.Rc.is_success rc);
    let reclassified =
      require_ok "classifier bump recomputation"
        (Keeper_tool_call_index.file_activity ~store
           ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
           ~from:0.0 ~until:200.0)
    in
    Alcotest.(check int) "reclassified change restored" 1 (List.length reclassified.changes);
    Alcotest.(check int) "stale malformed counter cleared" 0 reclassified.incomplete_malformed;
    Alcotest.(check int) "classifier rebuild keeps DB inode" ino_before (Unix.stat db_path).st_ino;
    Alcotest.(check string) "live peer sees refreshed classifier_version"
      Keeper_tool_call_file_change.classifier_version
      (read_single_text ~db:live_peer
         "SELECT value FROM index_metadata WHERE key = 'classifier_version'"));
  (* Closed-connection version mismatch + orphan -wal/-shm sidecars. *)
  List.iter
    (fun (label, simulated_version) ->
      Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
      let db = Sqlite3.db_open db_path in
      Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
        let rc = Sqlite3.exec db (Printf.sprintf "PRAGMA user_version=%d" simulated_version) in
        Alcotest.(check bool) (label ^ ": stamped version") true (Sqlite3.Rc.is_success rc));
      let sentinel = "ORPHAN-SIDECAR-SENTINEL-" ^ label in
      write_orphan_sidecars sentinel;
      let rebuilt =
        require_ok (label ^ ": rebuild")
          (Keeper_tool_call_index.file_activity ~store
             ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
             ~from:0.0 ~until:200.0)
      in
      Alcotest.(check int) (label ^ ": change survives rebuild") 1 (List.length rebuilt.changes);
      (match read_single_pragma ~db_path "PRAGMA user_version" with
       | Sqlite3.Data.INT version ->
         Alcotest.(check int64) (label ^ ": rebuilt to v11") 11L version
       | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.FLOAT _
       | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ ->
         Alcotest.fail "user_version is not an integer");
      Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
      List.iter
        (fun suffix ->
          let sidecar = db_path ^ suffix in
          if Sys.file_exists sidecar then
            let bytes = Fs_compat.load_file sidecar in
            Alcotest.(check bool) (label ^ ": stale " ^ suffix ^ " sentinel removed") false
              (contains_substring ~haystack:bytes ~needle:sentinel))
        [ "-wal"; "-shm" ])
    [ "v10->v11", 10; "future->v11 rollback inequality", 12 ];
  (* Warm cached handle detects external inode replacement under .continuity.lock. *)
  let _warm =
    require_ok "warm handle before external replacement"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:0.0 ~until:200.0)
  in
  let replacement = db_path ^ ".replaced" in
  let repl_db = Sqlite3.db_open replacement in
  ignore (Sqlite3.db_close repl_db : bool);
  Unix.rename replacement db_path;
  let after_replace =
    require_ok "cached handle reopens replaced DB inode"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:0.0 ~until:200.0)
  in
  Alcotest.(check int) "authoritative row recovered after external inode swap"
    1 (List.length after_replace.changes);
  (* Corrupt non-SQLite DB plus orphan sidecars -> discard unlinks DB + -wal + -shm under lock. *)
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  Out_channel.with_open_bin db_path (fun oc -> output_string oc "corrupt-not-sqlite");
  let discard_sentinel = "ORPHAN-DISCARD-SENTINEL" in
  write_orphan_sidecars discard_sentinel;
  let recovered =
    require_ok "discard rebuild"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:0.0 ~until:200.0)
  in
  Alcotest.(check int) "authoritative row recovered after discard" 1 (List.length recovered.changes);
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  List.iter
    (fun suffix ->
      let sidecar = db_path ^ suffix in
      if Sys.file_exists sidecar then
        let bytes = Fs_compat.load_file sidecar in
        Alcotest.(check bool) ("discard: stale " ^ suffix ^ " sentinel removed") false
          (contains_substring ~haystack:bytes ~needle:discard_sentinel))
    [ "-wal"; "-shm" ]
;;

let test_v11_activity_explain_query_plan_zero_table_scans () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let _path =
    write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
      [ row "alpha" 100.0
          [ "execution_id", `String "exec-plan-1"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"
          ; "input", edit_input_json
          ; "tool_observation", tool_obs_json ~codebase:"github.com_jeong-sik_masc" ~path:"lib/a.ml" ~turn_ref:"t#1"
          ]
      ; row "beta" 101.0
          [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"
          ; "input", `String "truncated over-budget input"
          ]
      ]
  in
  ignore
    (require_ok "warm v11 index"
       (Keeper_tool_call_index.file_activity ~store
          ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
          ~from:0.0 ~until:200.0)
     : Keeper_tool_call_index.file_activity);
  let db_path = Keeper_tool_call_index.database_path ~ledger_dir in
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  let checks =
    [ "calls_in_window", Index.calls_in_window_sql, [ "COVERING INDEX rows_ts" ]
    ; ( "keeperless_calls_in_window"
      , Index.keeperless_calls_in_window_sql
      , [ "COVERING INDEX keeperless_activity_ts" ] )
    ; ( "file_activity_changes"
      , Index.file_activity_changes_sql
      , [ "rows_fc_codebase_file_ts"; "rows_fc_repo_file_ts" ] )
    ; ( "file_activity_unreadable_counters"
      , Index.file_activity_unreadable_counters_sql
      , [ "COVERING INDEX rows_fc_unreadable_ts" ] )
    ; ( "file_activity_keeperless_unreadable_counters"
      , Index.file_activity_keeperless_unreadable_counters_sql
      , [ "COVERING INDEX keeperless_activity_unreadable_ts" ] )
    ; ( "repository_activity_changes_with_codebase"
      , Index.repository_activity_changes_with_codebase_sql
      , [ "rows_fc_codebase_ts"; "rows_fc_repo_ts" ] )
    ; ( "repository_activity_changes_without_codebase"
      , Index.repository_activity_changes_without_codebase_sql
      , [ "rows_fc_repo_ts" ] )
    ; ( "repository_activity_unreadable_counters_with_codebase"
      , Index.repository_activity_unreadable_counters_with_codebase_sql
      , [ "COVERING INDEX rows_fc_unreadable_ts" ] )
    ; ( "repository_activity_unreadable_counters_without_codebase"
      , Index.repository_activity_unreadable_counters_without_codebase_sql
      , [ "COVERING INDEX rows_fc_unreadable_ts" ] )
    ; ( "repository_activity_keeperless_unreadable_counters"
      , Index.repository_activity_keeperless_unreadable_counters_sql
      , [ "COVERING INDEX keeperless_activity_unreadable_ts" ] )
    ]
  in
  List.iter
    (fun (label, sql, expected_indexes) ->
      let plan = explain_query_plan ~db_path sql in
      Alcotest.(check bool) (label ^ " must not table-scan: " ^ plan) false
        (contains_substring ~haystack:plan ~needle:"SCAN ");
      List.iter
        (fun index_name ->
          Alcotest.(check bool) (label ^ " uses " ^ index_name ^ ": " ^ plan) true
            (contains_substring ~haystack:plan ~needle:index_name))
        expected_indexes)
    checks
;;

(* All 8 ur_location = None & attribution parity edge cases from Stage 4 #1381
   asserted against Keeper_tool_call_file_change.classify_all as ground truth. *)
let test_v11_activity_8_edge_cases_parity_with_classify_all () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let masc_codebase = "github.com_jeong-sik_masc" in
  let wkbl_codebase = "github.com_jeong-sik_wkbl" in
  let mk_row keeper ts fields =
    `Assoc (("ts", `Float ts) :: ("keeper", `String keeper) :: fields)
  in
  let in_window_rows =
    [ (* Non-file-change read call: counted in calls_in_window only. *)
      mk_row "reader" 100.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.read_file" ]
        ; "disposition", `String "completed"
        ; "input", `Assoc [ "file_path", `String "lib/a.ml" ]
        ]
    ; (* Case 1a: producer-addressed In_repo *)
      mk_row "c1-in-repo" 101.0
        [ "execution_id", `String "exec-c1a"
        ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
        ; "disposition", `String "completed"
        ; "input", edit_input_json
        ; "tool_observation", tool_obs_json ~codebase:masc_codebase ~path:"lib/a.ml" ~turn_ref:"tr-c1a#1"
        ]
    ; (* Case 1b: producer-addressed In_bundle (own-clone) *)
      mk_row "c1-own-clone" 102.0
        [ "execution_id", `String "exec-c1b"
        ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "masc/lib/a.ml" ]
        ; "disposition", `String "completed"
        ; "input", edit_input_json
        ; "tool_observation", tool_obs_json ~codebase:masc_codebase ~path:"lib/a.ml" ~turn_ref:"tr-c1b#2"
        ]
    ; (* Case 2a: legacy repos/<id>/<rel> targeting lib/a.ml with top-level trace/turn *)
      mk_row "c2-legacy-a" 103.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
        ; "disposition", `String "completed"
        ; "trace_id", `String "tr-c2a"
        ; "keeper_turn_id", `Int 3
        ; "input", edit_input_json
        ]
    ; (* Case 2b: legacy repos/<id>/<rel> targeting another file lib/b.ml *)
      mk_row "c2-legacy-b" 104.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/b.ml" ]
        ; "disposition", `String "completed"
        ; "input", edit_input_json
        ]
    ; (* Case 3: attribution override — repos/masc/lib/a.ml attributed to wkbl *)
      mk_row "c3-override-wkbl" 105.0
        [ "execution_id", `String "exec-c3"
        ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
        ; "disposition", `String "completed"
        ; "input", edit_input_json
        ; "tool_observation", tool_obs_json ~codebase:wkbl_codebase ~path:"lib/a.ml" ~turn_ref:"tr-c3#4"
        ]
    ; (* Case 4a: In_bundle unreadable (ur_location = Some In_bundle -> MUST NOT increment unattributed) *)
      mk_row "c4-bundle-ur" 106.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "scratch/tmp.ml" ]
        ; "disposition", `String "completed"
        ; "input", `String "over-budget bundle"
        ]
    ; (* Case 4b: At_absolute_path unreadable (ur_location = Some At_absolute_path -> MUST NOT increment unattributed) *)
      mk_row "c4-abs-ur" 107.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "/tmp/outside/a.ml" ]
        ; "disposition", `String "completed"
        ; "input", `Assoc [ "file_path", `String "/tmp/outside/a.ml" ]
        ]
    ; (* Case 4c: On_endpoint unreadable (ur_location = Some On_endpoint -> MUST NOT increment unattributed) *)
      mk_row "c4-endpoint-ur" 108.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml"; "endpoint", `String "build-box" ]
        ; "disposition", `String "completed"
        ; "input", `String "over-budget endpoint"
        ]
    ; (* Case 5: Input_exceeded_log_budget with ur_location = None & ur_address = None *)
      mk_row "c5-unattr-budget" 109.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "disposition", `String "completed"
        ; "input", `String "over-budget no location no address"
        ]
    ; (* Case 6: Input_exceeded_log_budget with ur_location = None & ur_address = Some (masc, lib/a.ml)
         -> file-activity counts BOTH incomplete_over_budget AND unattributed_over_budget;
            repo-activity counts incomplete but NOT unattributed! *)
      mk_row "c6-addr-no-loc-budget" 110.0
        [ "execution_id", `String "exec-c6"
        ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "disposition", `String "completed"
        ; "input", `String "over-budget addressed no action_radius"
        ; "tool_observation", tool_obs_json ~codebase:masc_codebase ~path:"lib/a.ml" ~turn_ref:"tr-c6#6"
        ]
    ; (* Case 7a: Unknown_descriptor WITH action_radius (ur_location = Some In_repo) *)
      mk_row "c7-unknown-with-radius" 111.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.future_unknown" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
        ; "disposition", `String "completed"
        ; "input", edit_input_json
        ]
    ; (* Case 7b: Unknown_descriptor WITHOUT action_radius (ur_location = None, ur_address = None) *)
      mk_row "c7-unknown-no-radius" 112.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.future_unknown" ]
        ; "disposition", `String "completed"
        ; "input", edit_input_json
        ]
    ; (* Case 8: Malformed Edit missing old_string on repos/masc/lib/a.ml *)
      mk_row "c8-malformed-edit" 113.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
        ; "disposition", `String "completed"
        ; "input", `Assoc [ "file_path", `String "lib/a.ml"; "new_string", `String "only-new" ]
        ]
    ]
  in
  let out_of_window_rows =
    [ mk_row "too-old" 50.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
        ; "disposition", `String "completed"
        ; "input", edit_input_json
        ]
    ; mk_row "at-until" 200.0
        [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
        ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
        ; "disposition", `String "completed"
        ; "input", edit_input_json
        ]
    ]
  in
  let all_lines =
    List.map Yojson.Safe.to_string (out_of_window_rows @ in_window_rows)
  in
  ignore (write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl" all_lines);
  let tally = Keeper_tool_call_file_change.classify_all in_window_rows in
  let count_reason reason =
    List.fold_left
      (fun n (u : Keeper_tool_call_file_change.unreadable_row) ->
        match reason, u.ur_reason with
        | `Over_budget, Keeper_tool_call_file_change.Input_exceeded_log_budget -> n + 1
        | `Malformed, Keeper_tool_call_file_change.Malformed _ -> n + 1
        | `Over_budget, Keeper_tool_call_file_change.Malformed _
        | `Malformed, Keeper_tool_call_file_change.Input_exceeded_log_budget -> n)
      0
  in
  (* 1. file_activity parity *)
  let expected_file_changes =
    Keeper_tool_call_file_change.for_repo_file
      ~repo_id:"masc" ~codebase:(Some masc_codebase) ~relative_path:"lib/a.ml" tally.changes
  in
  let expected_file_incomplete =
    Keeper_tool_call_file_change.unreadable_for_repo_file
      ~repo_id:"masc" ~codebase:(Some masc_codebase) ~relative_path:"lib/a.ml" tally.unreadable_rows
  in
  let expected_file_unattr =
    List.filter
      (fun (u : Keeper_tool_call_file_change.unreadable_row) -> Option.is_none u.ur_location)
      tally.unreadable_rows
  in
  let actual_file =
    require_ok "file_activity"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:masc_codebase ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:100.0 ~until:200.0)
  in
  Alcotest.(check int) "calls_in_window"
    (Keeper_tool_call_file_change.rows_counted tally) actual_file.calls_in_window;
  Alcotest.(check (list string)) "file_activity change keepers in order"
    (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) expected_file_changes)
    (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) actual_file.changes);
  Alcotest.(check (list (option string))) "file_activity turn_refs preserved"
    [ Some "tr-c1a#1"; Some "tr-c1b#2"; Some "tr-c2a#3" ]
    (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.turn_ref) actual_file.changes);
  Alcotest.(check int) "incomplete_over_budget"
    (count_reason `Over_budget expected_file_incomplete) actual_file.incomplete_over_budget;
  Alcotest.(check int) "incomplete_malformed"
    (count_reason `Malformed expected_file_incomplete) actual_file.incomplete_malformed;
  Alcotest.(check int) "unattributed_over_budget (includes ur_location=None && ur_address=Some)"
    (count_reason `Over_budget expected_file_unattr) actual_file.unattributed_over_budget;
  Alcotest.(check int) "unattributed_malformed (excludes In_bundle/At_absolute_path/On_endpoint)"
    (count_reason `Malformed expected_file_unattr) actual_file.unattributed_malformed;
  (* Sanity check exact expected numbers so a bug in both sides cannot mask itself. *)
  Alcotest.(check (list int)) "exact 4-counter snapshot"
    [ 1; 2; 2; 1 ]
    [ actual_file.incomplete_over_budget
    ; actual_file.incomplete_malformed
    ; actual_file.unattributed_over_budget
    ; actual_file.unattributed_malformed
    ];
  (* 2. repository_activity parity WITH codebase *)
  let check_repo_parity label ~codebase =
    let expected_repo_changes =
      Keeper_tool_call_file_change.in_repository ~repo_id:"masc" ~codebase tally.changes
    in
    let expected_repo_incomplete =
      List.length
        (Keeper_tool_call_file_change.unreadable_in_repository
           ~repo_id:"masc" ~codebase tally.unreadable_rows)
    in
    let expected_repo_unattr =
      List.length
        (List.filter
           (fun (u : Keeper_tool_call_file_change.unreadable_row) ->
             Option.is_none u.ur_location && Option.is_none u.ur_address)
           tally.unreadable_rows)
    in
    let actual_repo =
      require_ok label
        (Keeper_tool_call_index.repository_activity ~store
           ~repo_id:"masc" ~codebase ~from:100.0 ~until:200.0)
    in
    Alcotest.(check (list string)) (label ^ ": keepers in order")
      (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) expected_repo_changes)
      (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) actual_repo.changes);
    Alcotest.(check int) (label ^ ": incomplete") expected_repo_incomplete actual_repo.incomplete;
    Alcotest.(check int) (label ^ ": unattributed") expected_repo_unattr actual_repo.unattributed;
    actual_repo
  in
  let repo_with_cb = check_repo_parity "repo with codebase" ~codebase:(Some masc_codebase) in
  Alcotest.(check (pair int int)) "repo with codebase exact (incomplete, unattributed)"
    (3, 2) (repo_with_cb.incomplete, repo_with_cb.unattributed);
  let repo_no_cb = check_repo_parity "repo without codebase" ~codebase:None in
  Alcotest.(check (pair int int)) "repo without codebase exact (incomplete, unattributed)"
    (2, 2) (repo_no_cb.incomplete, repo_no_cb.unattributed);
  (* 3. Empty window & invalid bounds *)
  let empty =
    require_ok "empty file_activity window"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:masc_codebase ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:150.0 ~until:150.0)
  in
  Alcotest.(check int) "empty window has 0 calls" 0 empty.calls_in_window;
  Alcotest.(check bool) "inverted window refused" true
    (Result.is_error
       (Keeper_tool_call_index.file_activity ~store
          ~codebase:masc_codebase ~repo_id:"masc" ~file_path:"lib/a.ml"
          ~from:200.0 ~until:100.0));
  Alcotest.(check bool) "non-finite bound refused" true
    (Result.is_error
       (Keeper_tool_call_index.repository_activity ~store
          ~repo_id:"masc" ~codebase:None ~from:Float.nan ~until:200.0))
;;

(* Direct parity against legacy [Keeper_tool_call_log.file_change_tally] for:
   1. Rows without [keeper] (valid [ts] counted in [calls_in_window] and
      classified into incomplete/unattributed counters; missing [ts] excluded),
      while general [recent_rows] retains its [keeper] requirement.
   2. Exact ledger append order under timestamp inversion within a segment and
      timestamp ties across rotated (.001.jsonl) vs active (.jsonl) segments. *)
let test_v11_keeperless_and_ledger_order_parity_with_legacy_tally () =
  let module Log = Masc.Keeper_tool_call_log in
  let base_path = Unix.realpath (Filename.temp_dir "tool-call-index-parity-" "") in
  Log.reset_for_testing ();
  Fun.protect
    ~finally:(fun () ->
      Option.iter (fun ledger_dir -> Keeper_tool_call_index.forget_for_ledger ~ledger_dir)
        (Log.store_dir ());
      Option.iter Dated_jsonl.close (Log.store ());
      Log.reset_for_testing ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      Log.init ~base_path ();
      let store =
        match Log.store () with
        | Some s -> s
        | None -> Alcotest.fail "tool-call store was not initialized"
      in
      let active_path =
        match Log.current_log_path () with
        | Some p -> p
        | None -> Alcotest.fail "no active log path"
      in
      let rotated_path = Filename.remove_extension active_path ^ ".001.jsonl" in
      let write_lines path jsons =
        Fs_compat.mkdir_p (Filename.dirname path);
        Out_channel.with_open_bin path (fun oc ->
          List.iter
            (fun json ->
              output_string oc (Yojson.Safe.to_string json);
              output_char oc '\n')
            jsons)
      in
      let now = Unix.gettimeofday () in
      let masc_codebase = "github.com_jeong-sik_masc" in
      let edit_row ~keeper ~ts =
        `Assoc
          [ "ts", `Float ts
          ; "keeper", `String keeper
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"
          ; "input", edit_input_json
          ]
      in
      let tie_ts = now -. 10.0 in
      let rotated_rows =
        [ (* Timestamp inversion inside rotated segment: later ts appended BEFORE earlier ts *)
          edit_row ~keeper:"rot-inverted-later-ts" ~ts:(now -. 20.0)
        ; edit_row ~keeper:"rot-inverted-earlier-ts" ~ts:(now -. 40.0)
        ; (* Tie timestamp at end of rotated segment *)
          edit_row ~keeper:"rot-tie" ~ts:tie_ts
        ; (* Keeper-less malformed edit targeting repos/masc/lib/a.ml *)
          `Assoc
            [ "ts", `Float (now -. 25.0)
            ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
            ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
            ; "disposition", `String "completed"
            ; "input", edit_input_json
            ]
        ; (* Keeper-less over-budget write without action_radius *)
          `Assoc
            [ "ts", `Float (now -. 24.0)
            ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
            ; "disposition", `String "completed"
            ; "input", `String "truncated over-budget without keeper"
            ]
        ]
      in
      let active_rows =
        [ (* Exact tie timestamp at start of active segment (must come AFTER rot-tie) *)
          edit_row ~keeper:"cur-tie" ~ts:tie_ts
        ; (* Timestamp inversion inside active segment *)
          edit_row ~keeper:"cur-earlier-ts" ~ts:(now -. 30.0)
        ; (* Keeper-less read call -> counts in calls_in_window only *)
          `Assoc
            [ "ts", `Float (now -. 15.0)
            ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.read_file" ]
            ; "disposition", `String "completed"
            ; "input", `Assoc [ "file_path", `String "lib/a.ml" ]
            ]
        ; (* Row without ts -> excluded by BOTH legacy and indexed readers *)
          `Assoc
            [ "keeper", `String "missing-ts"
            ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
            ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
            ; "disposition", `String "completed"
            ; "input", edit_input_json
            ]
        ]
      in
      write_lines rotated_path rotated_rows;
      write_lines active_path active_rows;
      (* Legacy fleet tally ground truth *)
      let legacy_tally = Log.file_change_tally ~window_hours:24.0 () in
      let count_reason reason =
        List.fold_left
          (fun n (u : Keeper_tool_call_file_change.unreadable_row) ->
            match reason, u.ur_reason with
            | `Over_budget, Keeper_tool_call_file_change.Input_exceeded_log_budget -> n + 1
            | `Malformed, Keeper_tool_call_file_change.Malformed _ -> n + 1
            | `Over_budget, Keeper_tool_call_file_change.Malformed _
            | `Malformed, Keeper_tool_call_file_change.Input_exceeded_log_budget -> n)
          0
      in
      let legacy_file_changes =
        Keeper_tool_call_file_change.for_repo_file
          ~repo_id:"masc" ~codebase:(Some masc_codebase) ~relative_path:"lib/a.ml"
          legacy_tally.changes
      in
      let legacy_file_inc =
        Keeper_tool_call_file_change.unreadable_for_repo_file
          ~repo_id:"masc" ~codebase:(Some masc_codebase) ~relative_path:"lib/a.ml"
          legacy_tally.unreadable_rows
      in
      let legacy_file_unattr =
        List.filter
          (fun (u : Keeper_tool_call_file_change.unreadable_row) -> Option.is_none u.ur_location)
          legacy_tally.unreadable_rows
      in
      let legacy_repo_changes =
        Keeper_tool_call_file_change.in_repository
          ~repo_id:"masc" ~codebase:(Some masc_codebase) legacy_tally.changes
      in
      let legacy_repo_inc =
        List.length
          (Keeper_tool_call_file_change.unreadable_in_repository
             ~repo_id:"masc" ~codebase:(Some masc_codebase) legacy_tally.unreadable_rows)
      in
      let legacy_repo_unattr =
        List.length
          (List.filter
             (fun (u : Keeper_tool_call_file_change.unreadable_row) ->
               Option.is_none u.ur_location && Option.is_none u.ur_address)
             legacy_tally.unreadable_rows)
      in
      (* Indexed readers *)
      let indexed_file =
        match
          Log.read_file_activity
            ~codebase:masc_codebase ~repo_id:"masc" ~file_path:"lib/a.ml" ~window_hours:24.0 ()
        with
        | Ok v -> v
        | Error (Log.Index_unavailable detail) -> Alcotest.fail ("read_file_activity: " ^ detail)
      in
      let indexed_repo =
        match
          Log.read_repository_activity
            ~repo_id:"masc" ~codebase:(Some masc_codebase) ~window_hours:24.0 ()
        with
        | Ok v -> v
        | Error (Log.Index_unavailable detail) -> Alcotest.fail ("read_repository_activity: " ^ detail)
      in
      let expected_order =
        [ "rot-inverted-later-ts"
        ; "rot-inverted-earlier-ts"
        ; "rot-tie"
        ; "cur-tie"
        ; "cur-earlier-ts"
        ]
      in
      Alcotest.(check (list string)) "legacy tally preserves exact ledger append order"
        expected_order
        (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) legacy_file_changes);
      Alcotest.(check (list string)) "indexed file_activity matches legacy ledger append order"
        (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) legacy_file_changes)
        (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) indexed_file.changes);
      Alcotest.(check (list string)) "indexed repository_activity matches legacy ledger append order"
        (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) legacy_repo_changes)
        (List.map (fun (c : Keeper_tool_call_file_change.t) -> c.keeper) indexed_repo.changes);
      Alcotest.(check int) "calls_in_window matches legacy (includes keeper-less, excludes no-ts)"
        (Keeper_tool_call_file_change.rows_counted legacy_tally) indexed_file.calls_in_window;
      Alcotest.(check int) "calls_in_window exact count" 8 indexed_file.calls_in_window;
      Alcotest.(check int) "incomplete_over_budget parity"
        (count_reason `Over_budget legacy_file_inc) indexed_file.incomplete_over_budget;
      Alcotest.(check int) "incomplete_malformed parity (includes keeper-less malformed edit)"
        (count_reason `Malformed legacy_file_inc) indexed_file.incomplete_malformed;
      Alcotest.(check int) "unattributed_over_budget parity (includes keeper-less over-budget)"
        (count_reason `Over_budget legacy_file_unattr) indexed_file.unattributed_over_budget;
      Alcotest.(check int) "unattributed_malformed parity"
        (count_reason `Malformed legacy_file_unattr) indexed_file.unattributed_malformed;
      Alcotest.(check (list int)) "exact keeper-less file 4-counters"
        [ 0; 1; 1; 0 ]
        [ indexed_file.incomplete_over_budget
        ; indexed_file.incomplete_malformed
        ; indexed_file.unattributed_over_budget
        ; indexed_file.unattributed_malformed
        ];
      Alcotest.(check int) "repo incomplete parity" legacy_repo_inc indexed_repo.incomplete;
      Alcotest.(check int) "repo unattributed parity" legacy_repo_unattr indexed_repo.unattributed;
      Alcotest.(check (pair int int)) "exact keeper-less repo counters"
        (1, 1) (indexed_repo.incomplete, indexed_repo.unattributed);
      (* General index queries still exclude keeper-less rows. *)
      let general_recent =
        require_ok "general recent_rows"
          (Keeper_tool_call_index.recent_rows ~store ~n:50 ())
      in
      Alcotest.(check int) "general recent_rows keeps only keyed rows with keeper"
        5 (List.length general_recent))
;;

let test_transient_reset_failure_preserves_db_and_sidecars () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let _path =
    write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
      [ row "alpha" 100.0
          [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"
          ; "input", edit_input_json
          ]
      ]
  in
  let initial =
    require_ok "initial v11 file_activity"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:0.0 ~until:200.0)
  in
  Alcotest.(check int) "initial change count" 1 (List.length initial.changes);
  let db_path = Keeper_tool_call_index.database_path ~ledger_dir in
  let read_single_int ~db sql =
    let stmt = Sqlite3.prepare db sql in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW ->
        (match Sqlite3.column stmt 0 with
         | Sqlite3.Data.INT v -> Int64.to_int v
         | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.FLOAT _
         | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ ->
           Alcotest.fail ("expected INT for " ^ sql))
      | rc -> Alcotest.fail (sql ^ " failed: " ^ Sqlite3.Rc.to_string rc))
  in
  let read_single_text ~db sql =
    let stmt = Sqlite3.prepare db sql in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW ->
        (match Sqlite3.column stmt 0 with
         | Sqlite3.Data.TEXT s -> s
         | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.INT _
         | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _ ->
           Alcotest.fail ("expected TEXT for " ^ sql))
      | rc -> Alcotest.fail (sql ^ " failed: " ^ Sqlite3.Rc.to_string rc))
  in
  let with_readonly_db f =
    Unix.chmod db_path 0o444;
    Fun.protect ~finally:(fun () -> Unix.chmod db_path 0o600) f
  in
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  let peer = Sqlite3.db_open db_path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close peer : bool)) (fun () ->
    let ino_before = (Unix.stat db_path).st_ino in
    let rc = Sqlite3.exec peer "PRAGMA user_version=10" in
    Alcotest.(check bool) "peer stamped v10" true (Sqlite3.Rc.is_success rc);
    Alcotest.(check bool) "WAL exists with live peer" true (Sys.file_exists (db_path ^ "-wal"));
    Alcotest.(check bool) "SHM exists with live peer" true (Sys.file_exists (db_path ^ "-shm"));
    (* 1. Cold open encountering schema mismatch on a read-only DB (SQLITE_READONLY):
       must return Error without unlinking DB, -wal, or -shm. *)
    with_readonly_db (fun () ->
      let res =
        Keeper_tool_call_index.file_activity ~store
          ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
          ~from:0.0 ~until:200.0
      in
      Alcotest.(check bool) "readonly schema reset returns Error" true (Result.is_error res);
      Alcotest.(check bool) "DB file preserved on readonly error" true (Sys.file_exists db_path);
      Alcotest.(check int) "DB inode preserved on readonly error" ino_before (Unix.stat db_path).st_ino;
      Alcotest.(check bool) "WAL sidecar preserved on readonly error" true
        (Sys.file_exists (db_path ^ "-wal"));
      Alcotest.(check bool) "SHM sidecar preserved on readonly error" true
        (Sys.file_exists (db_path ^ "-shm"));
      Alcotest.(check int) "peer still observes rolled-back user_version=10" 10
        (read_single_int ~db:peer "PRAGMA user_version"));
    (* Restoring write permissions lets the next call rebuild in place cleanly. *)
    let recovered =
      require_ok "rebuild after chmod restored"
        (Keeper_tool_call_index.file_activity ~store
           ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
           ~from:0.0 ~until:200.0)
    in
    Alcotest.(check int) "recovered change count" 1 (List.length recovered.changes);
    Alcotest.(check int) "inode preserved across recovery" ino_before (Unix.stat db_path).st_ino;
    Alcotest.(check int) "peer observes v11 after recovery" 11
      (read_single_int ~db:peer "PRAGMA user_version");
    (* 2. Warm cached handle encountering classifier drift while a peer holds an
       exclusive write transaction (SQLITE_BUSY): must also preserve DB/WAL/SHM
       and return Error, then rebuild in place once the peer rolls back. *)
    let rc =
      Sqlite3.exec peer
        "UPDATE index_metadata SET value = 'stale-classifier-v0' WHERE key = 'classifier_version'"
    in
    Alcotest.(check bool) "peer stamped stale classifier" true (Sqlite3.Rc.is_success rc);
    let rc = Sqlite3.exec peer "BEGIN EXCLUSIVE" in
    Alcotest.(check bool) "peer acquired exclusive write lock" true (Sqlite3.Rc.is_success rc);
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.exec peer "ROLLBACK" : Sqlite3.Rc.t))
      (fun () ->
        let res =
          Keeper_tool_call_index.file_activity ~store
            ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
            ~from:0.0 ~until:200.0
        in
        Alcotest.(check bool) "busy classifier reset returns Error" true (Result.is_error res);
        Alcotest.(check int) "DB inode preserved on classifier busy error"
          ino_before (Unix.stat db_path).st_ino;
        Alcotest.(check bool) "WAL preserved on classifier busy error" true
          (Sys.file_exists (db_path ^ "-wal"));
        Alcotest.(check bool) "SHM preserved on classifier busy error" true
          (Sys.file_exists (db_path ^ "-shm"));
        Alcotest.(check string) "peer still observes rolled-back stale classifier"
          "stale-classifier-v0"
          (read_single_text ~db:peer
             "SELECT value FROM index_metadata WHERE key = 'classifier_version'"));
    let reclassified =
      require_ok "classifier rebuild after peer lock released"
        (Keeper_tool_call_index.file_activity ~store
           ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
           ~from:0.0 ~until:200.0)
    in
    Alcotest.(check int) "reclassified change count" 1 (List.length reclassified.changes);
    Alcotest.(check int) "inode preserved across busy recovery" ino_before (Unix.stat db_path).st_ino;
    Alcotest.(check string) "peer sees refreshed classifier_version"
      Keeper_tool_call_file_change.classifier_version
      (read_single_text ~db:peer
         "SELECT value FROM index_metadata WHERE key = 'classifier_version'"))
;;

let hold_db_lock ~db_path ~ready_path =
  let db = Sqlite3.db_open db_path in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
      let stmt = Sqlite3.prepare db "SELECT COUNT(*) FROM rows" in
      let rc =
        Fun.protect
          ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
          (fun () -> Sqlite3.step stmt)
      in
      if rc <> Sqlite3.Rc.ROW && rc <> Sqlite3.Rc.DONE then (
        Printf.eprintf "hold_db_lock query failed: %s\n%!" (Sqlite3.Rc.to_string rc);
        exit 2);
      Out_channel.with_open_bin ready_path (fun oc -> output_string oc "ready\n");
      let rec wait_eof () =
        match In_channel.input_line In_channel.stdin with
        | Some _ -> wait_eof ()
        | None -> ()
      in
      wait_eof ())
;;

let test_corrupt_db_replacement_respects_live_peer_process_lock () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let _path =
    write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
      [ row "alpha" 100.0
          [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"
          ; "input", edit_input_json
          ]
      ]
  in
  let initial =
    require_ok "initial v11 index"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:0.0 ~until:200.0)
  in
  Alcotest.(check int) "initial change count" 1 (List.length initial.changes);
  (* Close this process's handle so SQLite checkpoints WAL into the main DB file. *)
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  let db_path = Keeper_tool_call_index.database_path ~ledger_dir in
  let ready_path = Filename.concat ledger_dir "peer-lock-ready" in
  let pipe_read, pipe_write = Unix.pipe ~cloexec:true () in
  let write_closed = ref false in
  let close_write () =
    if not !write_closed then (
      write_closed := true;
      Unix.close pipe_write)
  in
  let pid =
    Fun.protect
      ~finally:(fun () -> Unix.close pipe_read)
      (fun () ->
        Unix.create_process
          Sys.executable_name
          [| Sys.executable_name; "--hold-db-lock"; db_path; ready_path |]
          pipe_read
          Unix.stdout
          Unix.stderr)
  in
  let reaped = ref false in
  let wait_child () =
    if not !reaped then (
      reaped := true;
      Some (snd (Unix.waitpid [] pid)))
    else None
  in
  Fun.protect
    ~finally:(fun () ->
      close_write ();
      ignore (wait_child () : Unix.process_status option))
    (fun () ->
      let deadline = Unix.gettimeofday () +. 5.0 in
      let rec wait_ready () =
        if Sys.file_exists ready_path then ()
        else if Unix.gettimeofday () >= deadline then
          Alcotest.fail "peer lock-holder child did not become ready within 5s"
        else (
          (match Unix.waitpid [ Unix.WNOHANG ] pid with
           | 0, _ -> ()
           | _, status ->
             reaped := true;
             let desc =
               match status with
               | Unix.WEXITED n -> Printf.sprintf "exited %d" n
               | Unix.WSIGNALED n -> Printf.sprintf "signaled %d" n
               | Unix.WSTOPPED n -> Printf.sprintf "stopped %d" n
             in
             Alcotest.fail ("peer lock-holder child terminated early: " ^ desc));
          Unix.sleepf 0.01;
          wait_ready ())
      in
      wait_ready ();
      Alcotest.(check bool) "peer opened WAL SHM" true (Sys.file_exists (db_path ^ "-shm"));
      (* Corrupt main DB header bytes in-place (preserving inode) while the peer
         process holds an active WAL handle. *)
      let fd = Unix.openfile db_path [ Unix.O_RDWR ] 0 in
      Fun.protect
        ~finally:(fun () -> Unix.close fd)
        (fun () ->
          let payload = "CORRUPT-HEADER!!" in
          let written = Unix.write_substring fd payload 0 (String.length payload) in
          Alcotest.(check int) "corrupt header bytes written" (String.length payload) written);
      let ino_before = (Unix.stat db_path).st_ino in
      let blocked =
        Keeper_tool_call_index.file_activity ~store
          ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
          ~from:0.0 ~until:200.0
      in
      Alcotest.(check bool) "corrupt replacement refused while peer process holds lock"
        true (Result.is_error blocked);
      Alcotest.(check bool) "corrupt DB not unlinked while peer is live"
        true (Sys.file_exists db_path);
      Alcotest.(check int) "corrupt DB inode unchanged while peer is live"
        ino_before (Unix.stat db_path).st_ino;
      Alcotest.(check bool) "SHM sidecar not unlinked while peer is live"
        true (Sys.file_exists (db_path ^ "-shm"));
      (* Let the peer close its handle cleanly and exit. *)
      close_write ();
      (match wait_child () with
       | Some (Unix.WEXITED 0) -> ()
       | Some (Unix.WEXITED n) -> Alcotest.failf "peer child exited %d" n
       | Some (Unix.WSIGNALED n) -> Alcotest.failf "peer child signaled %d" n
       | Some (Unix.WSTOPPED n) -> Alcotest.failf "peer child stopped %d" n
       | None -> Alcotest.fail "peer child was already reaped");
      (* With zero live peers, corrupt DB + sidecars are safely replaced and rebuilt. *)
      let rebuilt =
        require_ok "rebuild after peer exits"
          (Keeper_tool_call_index.file_activity ~store
             ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
             ~from:0.0 ~until:200.0)
      in
      Alcotest.(check int) "authoritative row restored after peer exited"
        1 (List.length rebuilt.changes))
;;

let test_v11_generation_filename_isolates_legacy_v10_index () =
  with_temp_ledger @@ fun ~ledger_dir ~store ->
  let _path =
    write_day_file ~ledger_dir ~rel:"2026-11/27.jsonl"
      [ row "alpha" 100.0
          [ "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"
          ; "input", edit_input_json
          ]
      ]
  in
  let v11_path = Keeper_tool_call_index.database_path ~ledger_dir in
  Alcotest.(check string) "v11 uses generation-isolated basename"
    "read-index-v11.sqlite3" (Filename.basename v11_path);
  let legacy_files =
    [ "read-index.sqlite3", "LEGACY-V10-DB-SENTINEL"
    ; "read-index.sqlite3-wal", "LEGACY-V10-WAL-SENTINEL"
    ; "read-index.sqlite3-shm", "LEGACY-V10-SHM-SENTINEL"
    ]
  in
  let legacy_inodes =
    List.map
      (fun (name, sentinel) ->
        let p = Filename.concat ledger_dir name in
        Out_channel.with_open_bin p (fun oc -> output_string oc sentinel);
        Alcotest.(check bool) (name ^ " recognized as index side file") true
          (Common.is_tool_call_read_index_file p);
        p, sentinel, (Unix.stat p).st_ino)
      legacy_files
  in
  Alcotest.(check bool) "v11 DB recognized as index side file" true
    (Common.is_tool_call_read_index_file v11_path);
  Alcotest.(check bool) "v11 WAL recognized as index side file" true
    (Common.is_tool_call_read_index_file (v11_path ^ "-wal"));
  Alcotest.(check bool) "unrelated file not recognized as index side file" false
    (Common.is_tool_call_read_index_file (Filename.concat ledger_dir "notes.txt"));
  (* 1. Initial v11 build leaves legacy v10 files untouched and Dated_jsonl ignores both. *)
  let initial =
    require_ok "initial v11 build beside legacy v10 files"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:0.0 ~until:200.0)
  in
  Alcotest.(check int) "initial change count" 1 (List.length initial.changes);
  Alcotest.(check bool) "Dated_jsonl strict read ignores both v10 and v11 index files" true
    (Result.is_ok (Dated_jsonl.read_recent_result store 10));
  (* 2. Trigger v11 corrupt replacement (F_TLOCK held across unlink): legacy v10 files untouched. *)
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  Out_channel.with_open_bin v11_path (fun oc -> output_string oc "CORRUPT-V11-ONLY!!");
  let rebuilt =
    require_ok "v11 corrupt rebuild leaves legacy v10 files untouched"
      (Keeper_tool_call_index.file_activity ~store
         ~codebase:"github.com_jeong-sik_masc" ~repo_id:"masc" ~file_path:"lib/a.ml"
         ~from:0.0 ~until:200.0)
  in
  Alcotest.(check int) "rebuilt change count" 1 (List.length rebuilt.changes);
  List.iter
    (fun (p, sentinel, ino_before) ->
      Alcotest.(check bool) (Filename.basename p ^ " still exists") true (Sys.file_exists p);
      Alcotest.(check int) (Filename.basename p ^ " inode unchanged")
        ino_before (Unix.stat p).st_ino;
      Alcotest.(check string) (Filename.basename p ^ " contents untouched")
        sentinel (Fs_compat.load_file p))
    legacy_inodes;
  (* 3. Verify the documented v11 -> v10 rollback runbook:
     v10's strict Dated_jsonl and blob reference scanners only recognize
     [read-index.sqlite3{,-wal,-shm,-journal}] and [.continuity], so leftover
     [read-index-v11.sqlite3*] must be removed before starting v10. *)
  let v10_allowed_side_files =
    [ "read-index.sqlite3"
    ; "read-index.sqlite3-wal"
    ; "read-index.sqlite3-shm"
    ; "read-index.sqlite3-journal"
    ; ".continuity"
    ]
  in
  let v10_rejected_entries () =
    Sys.readdir ledger_dir
    |> Array.to_list
    |> List.filter (fun entry ->
      let is_dotfile = String.length entry > 0 && Char.equal entry.[0] '.' in
      let is_month_dir = String.equal entry "2026-11" in
      let is_v10_side_file = List.mem entry v10_allowed_side_files in
      not (is_dotfile || is_month_dir || is_v10_side_file))
  in
  Alcotest.(check bool) "before rollback cleanup, v11 DB would be rejected by v10" true
    (List.mem "read-index-v11.sqlite3" (v10_rejected_entries ()));
  (* Execute rollback runbook: stop v11 reader, remove v11 DB + sidecars. *)
  Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
  List.iter
    (fun suffix ->
      let target = v11_path ^ suffix in
      if Sys.file_exists target then Sys.remove target)
    [ ""; "-wal"; "-shm"; "-journal" ];
  Alcotest.(check (list string)) "after rollback cleanup, zero entries would fail v10 layout/blob checks"
    [] (v10_rejected_entries ());
  Alcotest.(check bool) "Dated_jsonl strict read still succeeds after rollback cleanup" true
    (Result.is_ok (Dated_jsonl.read_recent_result store 10));
  List.iter
    (fun (p, sentinel, ino_before) ->
      Alcotest.(check bool) (Filename.basename p ^ " intact after rollback cleanup") true
        (Sys.file_exists p);
      Alcotest.(check int) (Filename.basename p ^ " inode intact after rollback cleanup")
        ino_before (Unix.stat p).st_ino;
      Alcotest.(check string) (Filename.basename p ^ " content intact after rollback cleanup")
        sentinel (Fs_compat.load_file p))
    legacy_inodes
;;

let () =
  match Sys.argv with
  | [| _; "--hold-db-lock"; db_path; ready_path |] -> hold_db_lock ~db_path ~ready_path
  | _ ->
  Systhread_host.start ~minor_heap:Minor_heap.Runtime_default ();
  Alcotest.run "keeper_tool_call_index_domain"
    [
      ( "domain",
        [
          Alcotest.test_case "outside Eio the work runs in place" `Quick
            test_outside_eio_the_work_runs_in_place;
          Alcotest.test_case "a fiber's work runs on neither its domain nor the pool" `Quick
            test_a_fibers_work_runs_on_neither_its_domain_nor_the_pool;
          Alcotest.test_case "a pool job keeps the work in its domain" `Quick
            test_a_pool_job_keeps_the_work_in_its_domain;
          Alcotest.test_case "the work runs outside Eio" `Quick
            test_the_work_runs_outside_eio;
          Alcotest.test_case "an exception reaches the caller" `Quick
            test_an_exception_reaches_the_caller;
          Alcotest.test_case "readers waiting for the index hold no pool worker" `Quick
            test_readers_waiting_for_the_index_hold_no_pool_worker;
        ] );
      ( "sqlite tuning and direct decoders",
        [
          Alcotest.test_case "late calls after a clear do not require the full archive" `Quick
            test_early_stop_after_clear;
          Alcotest.test_case "tuning PRAGMAs, batch indexing, and stale deletion parity" `Quick
            test_tuning_pragmas_batch_indexing_and_query_parity;
          Alcotest.test_case "unexpected column types fail closed and rebuild cleanly" `Quick
            test_unexpected_column_type_triggers_clean_rebuild;
          Alcotest.test_case "rows_between reads [from, until) and keeps the newest under a limit" `Quick
            test_rows_between_reads_a_window;
          Alcotest.test_case "rows_between on an empty ledger names no oldest row" `Quick
            test_rows_between_on_an_empty_ledger;
          Alcotest.test_case "an invalid observation identity preserves the index" `Quick
            (test_ledger_refusal_preserves_index `Identity);
          Alcotest.test_case "invalid metadata refuses only addressed reads" `Quick
            (test_ledger_refusal_preserves_index `Metadata);
          Alcotest.test_case "ambiguous execution refuses only addressed reads" `Quick
            (test_ledger_refusal_preserves_index `Ambiguous);
          Alcotest.test_case "a broken month directory preserves the index" `Quick
            test_directory_error_preserves_index;
          Alcotest.test_case "source inputs need no execution identity" `Quick
            test_source_does_not_imply_execution;
          Alcotest.test_case "an initializer error does not rebuild a healthy index" `Quick
            (test_projection_error_preserves_index `Start);
          Alcotest.test_case "a selector error does not rebuild a healthy index" `Quick
            (test_projection_error_preserves_index `Selector);
          Alcotest.test_case "a projection error does not rebuild a healthy index" `Quick
            (test_projection_error_preserves_index `Projection);
          Alcotest.test_case "fold_spans hands over the rows of wanted tools" `Quick
            test_fold_spans_reads_the_rows_of_wanted_tools;
          Alcotest.test_case "fold_spans starts from what the ledger holds" `Quick
            test_fold_spans_starts_from_what_the_ledger_holds;
          Alcotest.test_case "a name the first read cuts is not mistaken" `Quick
            test_a_name_the_first_read_cuts_is_not_mistaken;
          Alcotest.test_case "a file cut under a read is read again" `Quick
            test_a_file_cut_under_a_read_is_read_again;
          Alcotest.test_case "v10/v11 schema rebuild and -wal/-shm sidecar cleanup" `Quick
            test_v10_v11_schema_rebuild_and_wal_shm_cleanup;
          Alcotest.test_case "v11 activity EXPLAIN QUERY PLAN uses partial/covering indexes with zero scans" `Quick
            test_v11_activity_explain_query_plan_zero_table_scans;
          Alcotest.test_case "v11 activity matches classify_all across all 8 edge cases" `Quick
            test_v11_activity_8_edge_cases_parity_with_classify_all;
          Alcotest.test_case "v11 keeper-less rows and ledger order match legacy file_change_tally" `Quick
            test_v11_keeperless_and_ledger_order_parity_with_legacy_tally;
          Alcotest.test_case "transient SQLite reset failures preserve DB and -wal/-shm sidecars" `Quick
            test_transient_reset_failure_preserves_db_and_sidecars;
          Alcotest.test_case "corrupt DB replacement refuses unlink while a live peer process holds a lock" `Quick
            test_corrupt_db_replacement_respects_live_peer_process_lock;
          Alcotest.test_case "v11 generation filename isolates legacy v10 index files across rebuilds" `Quick
            test_v11_generation_filename_isolates_legacy_v10_index;
        ] );
    ]
