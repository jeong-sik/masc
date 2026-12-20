(** Tests for the single SQLite tool-metrics store. *)

module P = Masc.Tool_metrics_persist
module R = Tool_result

let make_result ~name ~success ~duration_ms : R.result =
  if success
  then R.Completed { retained_artifacts = []; content_blocks = None; R.tool_name = name; data = `Null; metadata = None; duration_ms }
  else
    R.Failed
      { R.class_ = Runtime_failure
      ; effect_disposition = R.Effect_outcome_unknown
      ; message = ""
      ; data_source = R.Explicit_data `Null
      ; metadata = None
      ; tool_name = name
      ; duration_ms
      }

let eio_test name fn =
  Alcotest.test_case name `Quick (fun () ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    fn ())

let with_tmp_dir f =
  let dir = Filename.temp_dir "test-tool-metrics-persist-" "" in
  P.reset_for_testing ();
  Fun.protect
    ~finally:(fun () ->
      P.reset_for_testing ();
      Tool_metrics.clear ();
      Fs_compat.remove_tree dir)
    (fun () -> f dir)

let masc_root base_path = Filename.concat base_path ".masc"

let get_ok label = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %s" label error

let string_field key json =
  match Safe_ops.json_string_opt key json with
  | Some value -> value
  | None -> Alcotest.failf "missing string field %s" key

let test_enqueue_writes_directly_to_sqlite () =
  with_tmp_dir (fun base_path ->
    P.enqueue
      ~base_path
      (make_result ~name:"alpha" ~success:true ~duration_ms:10.0);
    P.enqueue
      ~base_path
      (make_result ~name:"alpha" ~success:false ~duration_ms:5.0);
    P.enqueue
      ~base_path
      (R.Deferred
         { R.retained_artifacts = []
         ; tool_name = "alpha"
         ; data = `Null
         ; metadata = None
         ; content_blocks = None
         ; duration_ms = 3.0
         });
    P.enqueue
      ~base_path
      (make_result ~name:"beta" ~success:true ~duration_ms:20.0);
    let summary =
      Tool_metrics_store.summary ~masc_root:(masc_root base_path)
      |> get_ok "store summary"
    in
    Alcotest.(check bool) "database exists" true summary.exists;
    Alcotest.(check int) "four rows committed" 4 summary.entry_count;
    Alcotest.(check string)
      "runtime-state database path"
      (Filename.concat base_path ".masc/tool-metrics.sqlite3")
      summary.path;
    Alcotest.(check bool)
      "no bulk-data metrics copy"
      false
      (Sys.file_exists (Filename.concat base_path "data/tool-metrics"));
    let rows =
      Tool_metrics_store.read_recent
        ~masc_root:(masc_root base_path)
        ~n:10
        ()
      |> Result.map (List.map Tool_metrics_store.row_to_json)
      |> get_ok "read recent rows"
    in
    Alcotest.(check int) "four rows readable" 4 (List.length rows);
    Alcotest.(check (list string))
      "all dispositions retained"
      [ "completed"; "completed"; "deferred"; "failed" ]
      (rows
       |> List.map (string_field "disposition")
       |> List.sort String.compare))

let test_retained_metric_time_windows () =
  with_tmp_dir (fun base_path ->
    let root = masc_root base_path in
    List.iter (fun (record_id, ts) ->
      let row : Tool_metrics_store.row =
        { record_id; ts; tool_name = "windowed"; disposition = "completed"; duration_ms = 1.0 }
      in
      Tool_metrics_store.insert ~masc_root:root ~result_bytes:0 ~failure_class:None row |> get_ok "insert window fixture")
      ["older", 10.; "same-a", 20.; "same-b", 20.; "newer", 30.];
    let read ?since_ts ?until_ts ?(n = 10) () =
      Tool_metrics_store.read_recent ~masc_root:root ?since_ts ?until_ts ~n ()
      |> get_ok "read metric time window"
      |> List.map (fun (row : Tool_metrics_store.row) -> row.record_id)
    in
    let check label expected actual = Alcotest.(check (list string)) label expected actual in
    check "unbounded retains timestamp and identity ordering"
      ["newer"; "same-b"; "same-a"; "older"] (read ());
    check "lower boundary is inclusive" ["newer"; "same-b"; "same-a"] (read ~since_ts:20. ());
    check "upper boundary is inclusive" ["same-b"; "same-a"; "older"] (read ~until_ts:20. ());
    check "both bounds and limit bind independently" ["same-b"]
      (read ~since_ts:20. ~until_ts:20. ~n:1 ());
    check "empty future window" [] (read ~since_ts:31. ());
    check "inverted window" [] (read ~since_ts:30. ~until_ts:10. ());
    check "zero limit" [] (read ~since_ts:20. ~n:0 ());
    check "SQLite NULL lower bound remains unbounded"
      ["same-b"; "same-a"; "older"] (read ~since_ts:nan ~until_ts:20. ());
    check "infinite lower bound has no stored timestamps" [] (read ~since_ts:infinity ()))

let test_restart_hydrates_without_duplicates () =
  with_tmp_dir (fun base_path ->
    P.enqueue
      ~base_path
      (make_result ~name:"alpha" ~success:true ~duration_ms:10.0);
    P.enqueue
      ~base_path
      (R.Deferred
         { R.retained_artifacts = []
         ; tool_name = "alpha"
         ; data = `Null
         ; metadata = None
         ; content_blocks = None
         ; duration_ms = 20.0
         });
    P.enqueue
      ~base_path
      (make_result ~name:"beta" ~success:false ~duration_ms:30.0);
    P.reset_for_testing ();
    Tool_metrics.clear ();
    let report =
      P.hydrate ~base_path ~retention_days:30
      |> get_ok "first hydrate"
    in
    Alcotest.(check int) "three rows loaded" 3 report.loaded_records;
    Alcotest.(check int) "nothing pruned" 0 report.pruned_records;
    let alpha = Option.get (Tool_metrics.stats_for "alpha") in
    Alcotest.(check int) "alpha calls restored" 2 alpha.call_count;
    Alcotest.(check int) "alpha completed restored" 1 alpha.success_count;
    Alcotest.(check int) "alpha deferred restored" 1 alpha.deferred_count;
    let beta = Option.get (Tool_metrics.stats_for "beta") in
    Alcotest.(check int) "beta failed restored" 1 beta.failure_count;
    let second =
      P.hydrate ~base_path ~retention_days:30
      |> get_ok "second hydrate"
    in
    Alcotest.(check int) "second load sees same rows" 3 second.loaded_records;
    Alcotest.(check int)
      "second hydration replaces aggregate"
      2
      (Option.get (Tool_metrics.stats_for "alpha")).call_count)

let insert_old_row ~base_path =
  P.reset_for_testing ();
  Tool_metrics_store.insert
    ~masc_root:(masc_root base_path)
    ~result_bytes:0
    ~failure_class:None
    { record_id = "old-record"
    ; ts = 1.0
    ; tool_name = "expired"
    ; disposition = "completed"
    ; duration_ms = 1.0
    }
  |> get_ok "insert old row"

let test_hydrate_prunes_expired_rows () =
  with_tmp_dir (fun base_path ->
    P.enqueue
      ~base_path
      (make_result ~name:"current" ~success:true ~duration_ms:2.0);
    insert_old_row ~base_path;
    let report =
      P.hydrate ~base_path ~retention_days:30
      |> get_ok "hydrate after prune"
    in
    Alcotest.(check int) "one expired row pruned" 1 report.pruned_records;
    Alcotest.(check int) "one current row loaded" 1 report.loaded_records;
    Alcotest.(check bool)
      "expired metric absent"
      true
      (Option.is_none (Tool_metrics.stats_for "expired"));
    Alcotest.(check int)
      "database contains current row only"
      1
      (Tool_metrics_store.summary ~masc_root:(masc_root base_path)
       |> get_ok "summary after prune").entry_count)

let count_rows ~masc_root table =
  let db = Sqlite3.db_open ~mode:`READONLY (Tool_metrics_store.database_path ~masc_root) in
  let count = ref (-1) in
  let rc =
    Sqlite3.exec
      db
      ~cb:(fun row _ ->
        match row.(0) with
        | Some value -> count := int_of_string value
        | None -> ())
      ("SELECT COUNT(*) FROM " ^ table)
  in
  let closed = Sqlite3.db_close db in
  if not (Sqlite3.Rc.is_success rc && closed)
  then Alcotest.failf "count %s: %s" table (Sqlite3.Rc.to_string rc);
  !count

let first_text ~masc_root sql =
  let db = Sqlite3.db_open ~mode:`READONLY (Tool_metrics_store.database_path ~masc_root) in
  let text = ref None in
  let rc =
    Sqlite3.exec
      db
      ~cb:(fun row _ -> if Option.is_none !text then text := row.(0))
      sql
  in
  let closed = Sqlite3.db_close db in
  if not (Sqlite3.Rc.is_success rc && closed)
  then Alcotest.failf "select %s: %s" sql (Sqlite3.Rc.to_string rc);
  !text

let test_hydrate_prunes_the_sizes_of_expired_rows () =
  with_tmp_dir (fun base_path ->
    let masc_root = masc_root base_path in
    P.enqueue ~base_path (make_result ~name:"current" ~success:true ~duration_ms:2.0);
    insert_old_row ~base_path;
    Alcotest.(check int) "a size for each row before pruning" 2 (count_rows ~masc_root "tool_metric_result_sizes");
    ignore (P.hydrate ~base_path ~retention_days:30 |> get_ok "hydrate after prune");
    Alcotest.(check int) "events after pruning" 1 (count_rows ~masc_root "tool_metric_events");
    Alcotest.(check int) "sizes after pruning" 1 (count_rows ~masc_root "tool_metric_result_sizes"))

let test_enqueue_stores_the_size_of_the_result_message () =
  with_tmp_dir (fun base_path ->
    let masc_root = masc_root base_path in
    let message = "twelve bytes" in
    let result =
      R.Failed
        { R.class_ = Runtime_failure
        ; effect_disposition = R.Effect_outcome_unknown
        ; message
        ; data_source = R.Explicit_data `Null
        ; metadata = None
        ; tool_name = "sized"
        ; duration_ms = 1.0
        }
    in
    Alcotest.(check string) "the message the size is taken from" message (R.message result);
    P.enqueue ~base_path result;
    P.enqueue ~base_path (make_result ~name:"empty" ~success:false ~duration_ms:1.0);
    let now = Time_compat.now () in
    let window =
      Tool_metrics_series.window
        ~since:(now -. 3600.0)
        ~until:(now +. 3600.0)
        ~width:Tool_metrics_series.Hour
        ~utc_offset_min:0
      |> get_ok "window"
    in
    let read tool_name =
      Tool_metrics_store.read_series ~masc_root ~window ~tool_name ()
      |> get_ok "read series"
    in
    let sized = read "sized" in
    Alcotest.(check int) "bytes of the message" (String.length message) sized.total.result_bytes_total;
    Alcotest.(check int) "one sized call" 1 sized.total.result_observed_count;
    Alcotest.(check (list int))
      "the failure class the result carried, and no failure left unclassified"
      [ 1; 0 ]
      [ sized.total.failure_classes.runtime_failure; sized.total.failure_unclassified_count ];
    let empty = read "empty" in
    Alcotest.(check int) "an empty message is a size of zero, observed" 1 empty.total.result_observed_count;
    Alcotest.(check int) "and adds no bytes" 0 empty.total.result_bytes_total)

let test_enqueue_stores_the_calling_keeper () =
  with_tmp_dir (fun base_path ->
    let masc_root = masc_root base_path in
    P.enqueue
      ~base_path
      ~caller:"keeper-a"
      (make_result ~name:"by_keeper" ~success:true ~duration_ms:1.0);
    P.enqueue ~base_path (make_result ~name:"outside" ~success:true ~duration_ms:1.0);
    Alcotest.(check int) "both calls are stored" 2 (count_rows ~masc_root "tool_metric_events");
    Alcotest.(check int)
      "only the call a Keeper made has a caller"
      1
      (count_rows ~masc_root "tool_metric_callers");
    Alcotest.(check (option string))
      "the caller is the Keeper that made that call"
      (Some "by_keeper|keeper-a")
      (first_text
         ~masc_root
         "SELECT e.tool_name || '|' || c.caller FROM tool_metric_events e \
          JOIN tool_metric_callers c ON c.record_id = e.record_id"))

let test_hydrate_prunes_the_callers_of_expired_rows () =
  with_tmp_dir (fun base_path ->
    let masc_root = masc_root base_path in
    P.enqueue
      ~base_path
      ~caller:"keeper-a"
      (make_result ~name:"current" ~success:true ~duration_ms:2.0);
    P.reset_for_testing ();
    Tool_metrics_store.insert
      ~masc_root
      ~result_bytes:0
      ~failure_class:None
      ~caller:"keeper-b"
      { record_id = "old-record"
      ; ts = 1.0
      ; tool_name = "expired"
      ; disposition = "completed"
      ; duration_ms = 1.0
      }
    |> get_ok "insert old row with a caller";
    Alcotest.(check int) "a caller for each row before pruning" 2 (count_rows ~masc_root "tool_metric_callers");
    ignore (P.hydrate ~base_path ~retention_days:30 |> get_ok "hydrate after prune");
    Alcotest.(check int) "callers after pruning" 1 (count_rows ~masc_root "tool_metric_callers"))

let test_multidomain_writes_are_serialized () =
  with_tmp_dir (fun base_path ->
    P.enqueue
      ~base_path
      (make_result ~name:"seed" ~success:true ~duration_ms:1.0);
    let spawn producer =
      Domain.spawn (fun () ->
        for i = 1 to 250 do
          P.enqueue
            ~base_path
            (make_result
               ~name:(Printf.sprintf "domain-%d-tool-%03d" producer i)
               ~success:true
               ~duration_ms:1.0)
        done)
    in
    let domains = List.init 4 spawn in
    List.iter Domain.join domains;
    let summary =
      Tool_metrics_store.summary ~masc_root:(masc_root base_path)
      |> get_ok "multidomain store summary"
    in
    Alcotest.(check int) "all concurrent rows committed" 1001 summary.entry_count)

let test_duplicate_record_id_is_idempotent () =
  with_tmp_dir (fun base_path ->
    let row : Tool_metrics_store.row =
      { record_id = "same-record"
      ; ts = 1.0
      ; tool_name = "alpha"
      ; disposition = "completed"
      ; duration_ms = 1.0
      }
    in
    Tool_metrics_store.insert ~masc_root:(masc_root base_path) ~result_bytes:0 ~failure_class:None row
    |> get_ok "first insert";
    let masc_root = masc_root base_path in
    Tool_metrics_store.insert ~masc_root ~result_bytes:100
      ~failure_class:(Some Tool_result.Policy_rejection) ~caller:"late"
      { row with disposition = "failed" }
    |> get_ok "duplicate insert";
    let recent = Tool_metrics_store.read_recent_with_caller ~masc_root ~n:1 ()
      |> get_ok "read replayed call" in
    Alcotest.(check bool) "unchanged event and absent caller" true
      (recent = [row, None]);
    Alcotest.(check int) "no failure class attached to a completed call" 0
      (count_rows ~masc_root "tool_metric_failure_classes");
    Alcotest.(check int)
      "duplicate record id keeps one row"
      1
      (Tool_metrics_store.summary ~masc_root
       |> get_ok "summary after duplicate").entry_count)

let test_rejected_metric_writes_are_atomic () =
  with_tmp_dir (fun base_path ->
    let masc_root = masc_root base_path in
    let row : Tool_metrics_store.row =
      { record_id = "invalid"
      ; ts = 1.0
      ; tool_name = "alpha"
      ; disposition = "failed"
      ; duration_ms = 5.
      }
    in
    let insert row =
      Tool_metrics_store.insert ~masc_root ~result_bytes:42
        ~failure_class:(Some Tool_result.Policy_rejection) ~caller:"keeper" row
    in
    insert {row with record_id = "first"} |> get_ok "valid insert";
    let reject row = Alcotest.(check bool) "rejected" true
        (Result.is_error (insert row)) in
    List.iter (fun invalid ->
      reject {row with ts = invalid};
      reject {row with duration_ms = invalid})
      [Float.nan; Float.infinity; Float.neg_infinity; -1.];
    List.iter reject
      [{row with disposition = "unknown"}; {row with disposition = "completed"};
       {row with disposition = "deferred"}; {row with tool_name = ""}];
    let tables = ["tool_metric_events"; "tool_metric_result_sizes";
                  "tool_metric_failure_classes"; "tool_metric_callers"] in
    List.iter (fun table ->
      Alcotest.(check int) "no partial metadata" 1 (count_rows ~masc_root table))
      tables;
    insert row |> get_ok "valid retry";
    List.iter (fun table ->
      Alcotest.(check int) "metadata committed with event" 2 (count_rows ~masc_root table))
      tables)

let test_incomplete_records_are_not_adopted () =
  with_tmp_dir (fun base_path ->
    let masc_root = masc_root base_path in
    let insert record_id =
      Tool_metrics_store.insert ~masc_root ~result_bytes:1 ~failure_class:None
        { record_id; ts = 1.; tool_name = "alpha"; disposition = "completed"; duration_ms = 5. }
    in
    insert "complete" |> get_ok "first insert";
    let db = Sqlite3.db_open (Tool_metrics_store.database_path ~masc_root) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db)) (fun () ->
      let execute sql =
        Alcotest.(check bool) "seed orphan annotation" true
          (Sqlite3.Rc.is_success (Sqlite3.exec db sql))
      in
      execute "INSERT INTO tool_metric_result_sizes VALUES ('size',500)";
      execute "INSERT INTO tool_metric_callers (record_id, caller) VALUES ('caller','earlier')";
      execute "INSERT INTO tool_metric_failure_classes VALUES ('class','runtime_failure')");
    List.iter (fun id ->
      Alcotest.(check bool) "orphan cannot describe another call" true
        (Result.is_error (insert id)))
      ["caller"; "class"; "size"];
    let summary = Tool_metrics_store.summary ~masc_root |> get_ok "after refusal" in
    Alcotest.(check int) "event rolled back" 1 summary.entry_count;
    Alcotest.(check int) "no new sizes" 2 (count_rows ~masc_root "tool_metric_result_sizes");
    insert "after" |> get_ok "next write still commits")

let string_contains ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  let rec loop i =
    if i + nlen > hlen then false
    else if String.equal (String.sub haystack i nlen) needle then true
    else loop (i + 1)
  in
  loop 0

let explain_plan_details ~masc_root sql =
  let db = Sqlite3.db_open ~mode:`READONLY (Tool_metrics_store.database_path ~masc_root) in
  let details = ref [] in
  let rc =
    Sqlite3.exec
      db
      ~cb:(fun row _ ->
        if Array.length row >= 4 then
          match row.(3) with
          | Some detail -> details := detail :: !details
          | None -> ())
      ("EXPLAIN QUERY PLAN " ^ sql)
  in
  let closed = Sqlite3.db_close db in
  if not (Sqlite3.Rc.is_success rc && closed)
  then Alcotest.failf "explain %s: %s" sql (Sqlite3.Rc.to_string rc);
  List.rev !details

let test_v0_callers_table_migrates_and_avoids_temp_btree () =
  with_tmp_dir (fun base_path ->
    let masc_root = masc_root base_path in
    Fs_compat.mkdir_p masc_root;
    let db_path = Tool_metrics_store.database_path ~masc_root in
    let seed_db = Sqlite3.db_open db_path in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.db_close seed_db : bool))
      (fun () ->
        let exec sql =
          let rc = Sqlite3.exec seed_db sql in
          Alcotest.(check bool) sql true (Sqlite3.Rc.is_success rc)
        in
        exec
          "CREATE TABLE tool_metric_events (\
           record_id TEXT PRIMARY KEY NOT NULL, \
           ts REAL NOT NULL CHECK (ts >= 0), \
           tool_name TEXT NOT NULL CHECK (tool_name <> ''), \
           disposition TEXT NOT NULL CHECK (disposition IN ('completed', 'deferred', 'failed')), \
           duration_ms REAL NOT NULL CHECK (duration_ms >= 0))";
        exec
          "CREATE TABLE tool_metric_callers (\
           record_id TEXT PRIMARY KEY NOT NULL, \
           caller TEXT NOT NULL) WITHOUT ROWID";
        exec
          "CREATE INDEX tool_metric_callers_caller ON tool_metric_callers(caller)";
        exec "PRAGMA user_version = 0";
        List.iter
          (fun (record_id, ts, caller) ->
            exec
              (Printf.sprintf
                 "INSERT INTO tool_metric_events (record_id, ts, tool_name, disposition, duration_ms) \
                  VALUES ('%s', %.1f, 't', 'completed', 1.0)"
                 record_id ts);
            exec
              (Printf.sprintf
                 "INSERT INTO tool_metric_callers (record_id, caller) \
                  VALUES ('%s', '%s')"
                 record_id caller))
          [ "b-1", 50.0, "keeper-b"
          ; "a-1", 20.0, "keeper-a"
          ; "a-3", 40.0, "keeper-a"
          ; "a-2", 20.0, "keeper-a"
          ; "a-0", 10.0, "keeper-a"
          ; "a-4", 60.0, "keeper-a"
          ; "b-2", 35.0, "keeper-b"
          ]);
    Unix.chmod db_path 0o600;
    let rows =
      Tool_metrics_store.read_recent_with_caller
        ~masc_root
        ~caller:"keeper-a"
        ~since_ts:20.0
        ~until_ts:40.0
        ~n:2
        ()
      |> get_ok "read recent caller after v0 migration"
    in
    Alcotest.(check (list string))
      "descending (ts, record_id) order within bounds"
      [ "a-3"; "a-2" ]
      (List.map (fun ((r : Tool_metrics_store.row), _) -> r.record_id) rows);
    Alcotest.(check (list (option string)))
      "caller preserved"
      [ Some "keeper-a"; Some "keeper-a" ]
      (List.map snd rows);
    Alcotest.(check (option string))
      "schema version bumped to 1"
      (Some "1")
      (first_text ~masc_root "PRAGMA user_version");
    Alcotest.(check (option string))
      "legacy caller index dropped"
      None
      (first_text
         ~masc_root
         "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'tool_metric_callers_caller'");
    Alcotest.(check (option string))
      "covering caller-ts index present"
      (Some "tool_metric_callers_caller_ts")
      (first_text
         ~masc_root
         "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'tool_metric_callers_caller_ts'");
    List.iter
      (fun (label, where_extra) ->
        let sql =
          "SELECT e.record_id, e.ts, e.tool_name, e.disposition, e.duration_ms, c.caller \
           FROM tool_metric_callers c INNER JOIN tool_metric_events e ON e.record_id = c.record_id \
           WHERE c.caller = 'keeper-a'"
          ^ where_extra
          ^ " ORDER BY c.ts DESC, c.record_id DESC LIMIT 2"
        in
        let plan = String.concat "\n" (explain_plan_details ~masc_root sql) in
        Alcotest.(check bool)
          (label ^ " uses tool_metric_callers_caller_ts")
          true
          (string_contains ~needle:"tool_metric_callers_caller_ts" plan);
        Alcotest.(check bool)
          (label ^ " avoids TEMP B-TREE")
          false
          (string_contains ~needle:"TEMP B-TREE" plan))
      [ "unbounded", ""
      ; "since", " AND c.ts >= 20.0"
      ; "until", " AND c.ts <= 40.0"
      ; "both", " AND c.ts >= 20.0 AND c.ts <= 40.0"
      ])

let test_summary_cache_tracks_inserts_prunes_and_external_writes () =
  with_tmp_dir (fun base_path ->
    let root = masc_root base_path in
    let attempt ~record_id ~ts =
      Tool_metrics_store.insert
        ~masc_root:root
        ~result_bytes:0
        ~failure_class:None
        { record_id
        ; ts
        ; tool_name = "alpha"
        ; disposition = "completed"
        ; duration_ms = 1.0
        }
    in
    let insert ~record_id ~ts =
      attempt ~record_id ~ts |> get_ok ("insert " ^ record_id)
    in
    let now = Unix.gettimeofday () in
    insert ~record_id:"r1" ~ts:(now -. 10.0);
    let s1 = Tool_metrics_store.summary ~masc_root:root |> get_ok "first summary" in
    Alcotest.(check int) "initial count" 1 s1.entry_count;
    Alcotest.(check (option (float 0.001))) "initial latest_ts" (Some (now -. 10.0)) s1.latest_ts;
    (* Duplicate insert must not double-count in the cached summary. *)
    insert ~record_id:"r1" ~ts:(now +. 50.0);
    let s2 = Tool_metrics_store.summary ~masc_root:root |> get_ok "after duplicate" in
    Alcotest.(check int) "duplicate does not increment count" 1 s2.entry_count;
    Alcotest.(check (option (float 0.001))) "duplicate does not advance latest_ts" (Some (now -. 10.0)) s2.latest_ts;
    (* Older timestamp increments count without regressing latest_ts. *)
    insert ~record_id:"r-old" ~ts:1.0;
    let s3 = Tool_metrics_store.summary ~masc_root:root |> get_ok "after older row" in
    Alcotest.(check int) "older insert increments count" 2 s3.entry_count;
    Alcotest.(check (option (float 0.001))) "older insert keeps max latest_ts" (Some (now -. 10.0)) s3.latest_ts;
    (* Newer timestamp increments count and advances latest_ts. *)
    insert ~record_id:"r-new" ~ts:now;
    let s4 = Tool_metrics_store.summary ~masc_root:root |> get_ok "after newer row" in
    Alcotest.(check int) "newer insert increments count" 3 s4.entry_count;
    Alcotest.(check (option (float 0.001))) "newer insert advances latest_ts" (Some now) s4.latest_ts;
    (* Prune invalidates the cached summary so removed rows are reflected. *)
    let pruned = Tool_metrics_store.prune ~masc_root:root ~retention_days:30 |> get_ok "prune" in
    Alcotest.(check int) "one expired row pruned" 1 pruned;
    let s5 = Tool_metrics_store.summary ~masc_root:root |> get_ok "after prune" in
    Alcotest.(check int) "count after prune" 2 s5.entry_count;
    Alcotest.(check (option (float 0.001))) "latest_ts after prune" (Some now) s5.latest_ts;
    (* External SQLite connection write bumps PRAGMA data_version and invalidates cache. *)
    let ext_db = Sqlite3.db_open (Tool_metrics_store.database_path ~masc_root:root) in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.db_close ext_db : bool))
      (fun () ->
        let ext_ts = now +. 100.0 in
        let sql =
          Printf.sprintf
            "INSERT INTO tool_metric_events (record_id, ts, tool_name, disposition, duration_ms) \
             VALUES ('ext-1', %.6f, 'ext', 'completed', 1.0)"
            ext_ts
        in
        let rc = Sqlite3.exec ext_db sql in
        Alcotest.(check bool) "external insert succeeded" true (Sqlite3.Rc.is_success rc));
    let s6 = Tool_metrics_store.summary ~masc_root:root |> get_ok "after external write" in
    Alcotest.(check int) "external write refreshes count" 3 s6.entry_count;
    Alcotest.(check (option (float 0.01))) "external write refreshes latest_ts" (Some (now +. 100.0)) s6.latest_ts;
    (* External write followed by a local insert must still invalidate the cache via data_version. *)
    let ext_db2 = Sqlite3.db_open (Tool_metrics_store.database_path ~masc_root:root) in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.db_close ext_db2 : bool))
      (fun () ->
        let sql =
          Printf.sprintf
            "INSERT INTO tool_metric_events (record_id, ts, tool_name, disposition, duration_ms) \
             VALUES ('ext-2', %.6f, 'ext', 'completed', 1.0)"
            (now +. 200.0)
        in
        let rc = Sqlite3.exec ext_db2 sql in
        Alcotest.(check bool) "second external insert succeeded" true (Sqlite3.Rc.is_success rc));
    insert ~record_id:"r-after-ext" ~ts:(now +. 150.0);
    let s7 = Tool_metrics_store.summary ~masc_root:root |> get_ok "after ext + local insert" in
    Alcotest.(check int) "ext write + local insert refreshes count" 5 s7.entry_count;
    Alcotest.(check (option (float 0.01))) "ext write + local insert refreshes latest_ts" (Some (now +. 200.0)) s7.latest_ts;
    List.iter (fun ts ->
      Alcotest.(check bool) "invalid timestamp rejected" true
        (Result.is_error (attempt ~record_id:"invalid" ~ts)))
      [Float.nan; -1.; Float.infinity];
    let s8 = Tool_metrics_store.summary ~masc_root:root |> get_ok "after rejected invalid ts" in
    Alcotest.(check int) "rejected invalid inserts do not change count" 5 s8.entry_count;
    Alcotest.(check (option (float 0.01))) "rejected invalid inserts do not poison latest_ts" (Some (now +. 200.0)) s8.latest_ts)

let test_private_mode_auto_vacuum_and_periodic_maintenance () =
  with_tmp_dir (fun base_path ->
    let root = masc_root base_path in
    let report =
      P.hydrate ~base_path ~retention_days:30
      |> get_ok "hydrate arms periodic maintenance"
    in
    Alcotest.(check int) "fresh store prunes nothing" 0 report.pruned_records;
    let db_path = Tool_metrics_store.database_path ~masc_root:root in
    Alcotest.(check int)
      "database file created with mode 0600"
      0o600
      ((Unix.stat db_path).Unix.st_perm land 0o777);
    Alcotest.(check (option string))
      "auto_vacuum is INCREMENTAL (2)"
      (Some "2")
      (first_text ~masc_root:root "PRAGMA auto_vacuum");
    let now = Unix.gettimeofday () in
    Tool_metrics_store.insert
      ~masc_root:root
      ~result_bytes:0
      ~failure_class:None
      { record_id = "expired-periodic"
      ; ts = now -. (31.0 *. P.For_testing.maintenance_interval_s)
      ; tool_name = "alpha"
      ; disposition = "completed"
      ; duration_ms = 1.0
      }
    |> get_ok "insert expired row";
    P.For_testing.maybe_run_maintenance ~base_path ~now:(now +. 60.0);
    Alcotest.(check int)
      "before 24h interval expires row is retained"
      1
      (Tool_metrics_store.summary ~masc_root:root
       |> get_ok "summary before interval").entry_count;
    P.For_testing.maybe_run_maintenance
      ~base_path
      ~now:(now +. P.For_testing.maintenance_interval_s +. 1.0);
    Alcotest.(check int)
      "after 24h interval expires row is pruned"
      0
      (Tool_metrics_store.summary ~masc_root:root
       |> get_ok "summary after interval").entry_count)

let test_write_failure_does_not_raise () =
  with_tmp_dir (fun base_path ->
    let masc_path = Filename.concat base_path ".masc" in
    Fs_compat.save_file masc_path "not-a-directory";
    P.enqueue
      ~base_path
      (make_result ~name:"unpersisted" ~success:true ~duration_ms:1.0);
    Alcotest.(check bool)
      "database was not created"
      false
      (Sys.file_exists (Tool_metrics_store.database_path ~masc_root:masc_path)))

let with_metric_observations f =
  let seen = ref [] in
  let unsubscribe = Masc.Dashboard_observation_commit.subscribe (function
    | Workspace { base_path; payload } ->
        if payload.topic = `Tool_metrics then seen := (base_path, payload.scope) :: !seen
    | Process _ -> ()) in
  Fun.protect ~finally:unsubscribe (fun () -> f seen)

let test_writes_publish_workspace_owner () =
  with_tmp_dir (fun directory ->
    (* Keep the caller's raw owner spelling in metadata, while the store
       resolves its runtime directory from exactly that owner. *)
    let base_path = Filename.concat directory "." in
    with_metric_observations (fun seen ->
      let stop_failing = Masc.Dashboard_observation_commit.subscribe (fun _ -> raise Exit) in
      Fun.protect ~finally:stop_failing (fun () ->
        P.enqueue ~base_path (make_result ~name:"observed" ~success:true ~duration_ms:2.0));
      Alcotest.(check bool) "workspace metadata retained"
        true (!seen = [base_path, `Workspace]);
      let summary = Tool_metrics_store.summary ~masc_root:(masc_root base_path)
        |> get_ok "committed row" in
      Alcotest.(check int) "row committed before return" 1 summary.entry_count;
      ignore (Tool_metrics_store.read_recent ~masc_root:(masc_root base_path) ~n:10 ());
      Alcotest.(check int) "reads send no invalidation" 1 (List.length !seen);
      ignore (P.hydrate ~base_path ~retention_days:30 |> get_ok "hydrate observed store");
      Alcotest.(check int) "retention write attempt invalidates once" 2 (List.length !seen)))

let test_uncertain_write_notifies_without_claiming_success () =
  with_tmp_dir (fun base_path ->
    Fs_compat.save_file (masc_root base_path) "not-a-directory";
    with_metric_observations (fun seen ->
      P.enqueue ~base_path (make_result ~name:"unpersisted" ~success:true ~duration_ms:1.0);
      Alcotest.(check bool) "failed attempt invalidates owning workspace"
        true (!seen = [base_path, `Workspace]);
      Alcotest.(check bool) "notification does not create a database" false
        (Sys.file_exists (Tool_metrics_store.database_path ~masc_root:(masc_root base_path)))))

let crash_child_arg = "--tool-metrics-crash-child"
let crash_child_rows = 250

let test_sigkill_recovery () =
  with_tmp_dir (fun base_path ->
    let argv = [| Sys.executable_name; crash_child_arg; base_path |] in
    let pid =
      Unix.create_process
        Sys.executable_name
        argv
        Unix.stdin
        Unix.stdout
        Unix.stderr
    in
    let rec wait_for_child () =
      try Unix.waitpid [] pid with
      | Unix.Unix_error (Unix.EINTR, _, _) -> wait_for_child ()
    in
    let _, status = wait_for_child () in
    (match status with
     | Unix.WSIGNALED signal ->
       Alcotest.(check int) "child stopped by SIGKILL" Sys.sigkill signal
     | Unix.WEXITED code -> Alcotest.failf "crash child exited %d" code
     | Unix.WSTOPPED signal ->
       Alcotest.failf "crash child stopped by signal %d" signal);
    Tool_metrics.clear ();
    let report =
      P.hydrate ~base_path ~retention_days:30
      |> get_ok "hydrate after SIGKILL"
    in
    Alcotest.(check int)
      "all committed rows survive SIGKILL"
      crash_child_rows
      report.loaded_records)

let run_crash_child base_path =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  for i = 1 to crash_child_rows do
    P.enqueue
      ~base_path
      (make_result
         ~name:(Printf.sprintf "crash-tool-%03d" i)
         ~success:true
         ~duration_ms:1.0)
  done;
  Unix.kill (Unix.getpid ()) Sys.sigkill;
  Stdlib.exit 2

let () =
  if Array.length Sys.argv = 3 && String.equal Sys.argv.(1) crash_child_arg
  then run_crash_child Sys.argv.(2)
  else
    Alcotest.run
      "Tool_metrics_persist"
      [ ( "persistence"
        , [ eio_test
              "enqueue commits directly to SQLite"
              test_enqueue_writes_directly_to_sqlite
          ; eio_test
              "retained metric time windows preserve bounds and ordering"
              test_retained_metric_time_windows
          ; eio_test
              "restart hydration replaces the aggregate"
              test_restart_hydrates_without_duplicates
          ; eio_test
              "startup hydration prunes expired rows"
              test_hydrate_prunes_expired_rows
          ; eio_test
              "startup hydration prunes the sizes of expired rows"
              test_hydrate_prunes_the_sizes_of_expired_rows
          ; eio_test
              "enqueue stores the size of the result message"
              test_enqueue_stores_the_size_of_the_result_message
          ; eio_test
              "enqueue stores the Keeper that made the call"
              test_enqueue_stores_the_calling_keeper
          ; eio_test
              "startup hydration prunes the callers of expired rows"
              test_hydrate_prunes_the_callers_of_expired_rows
          ; eio_test
              "writes from multiple domains are serialized"
              test_multidomain_writes_are_serialized
          ; eio_test
              "duplicate record ids are idempotent"
              test_duplicate_record_id_is_idempotent
          ; eio_test "refused metrics leave no partial event or metadata"
              test_rejected_metric_writes_are_atomic
          ; eio_test "an orphan annotation cannot be attributed to a new call"
              test_incomplete_records_are_not_adopted
          ; eio_test
              "v0 callers table migrates and avoids TEMP B-TREE"
              test_v0_callers_table_migrates_and_avoids_temp_btree
          ; eio_test
              "summary cache tracks inserts, prunes, and external writes"
              test_summary_cache_tracks_inserts_prunes_and_external_writes
          ; eio_test
              "database uses mode 0600, incremental auto_vacuum, and 24h maintenance"
              test_private_mode_auto_vacuum_and_periodic_maintenance
          ; eio_test
              "storage failure does not change tool completion"
              test_write_failure_does_not_raise
          ; eio_test "writes publish the raw workspace owner" test_writes_publish_workspace_owner
          ; eio_test "uncertain writes retain read invalidation"
              test_uncertain_write_notifies_without_claiming_success
          ; eio_test
              "committed rows survive SIGKILL"
              test_sigkill_recovery
          ] )
      ]
