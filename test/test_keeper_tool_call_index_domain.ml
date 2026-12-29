(* Where [Keeper_tool_call_index] runs its file and SQLite work. A system
   thread shares its domain's runtime lock, so work in a system thread of the
   main domain holds the lock the main scheduler needs. From an Eio fiber the
   work runs on the system-thread host's domain; from a pool job it stays in
   the job's domain; outside Eio it runs in place. The host is process-wide and
   cannot be stopped, so every case here runs with it started. *)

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

let () =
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
        ] );
    ]
