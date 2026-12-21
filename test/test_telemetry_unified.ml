module Types = Masc_domain

(** test_telemetry_unified — Tests for unified telemetry read aggregation. *)

open Masc

(* ── Helpers ─────────────────────────────────────── *)

let counter = ref 0

let tmpdir prefix =
  incr counter;
  let dir = Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s_%d_%d_%.0f" prefix !counter (Unix.getpid ())
       (Unix.gettimeofday ()))
  in
  Fs_compat.mkdir_p dir;
  dir

(* Listed stores of a workspace whose base path is [base_path]. The path is
   spelled out here, not taken from the code under test. *)
let masc_root_of base_path = Dated_jsonl.Store.root_of_masc_dir (Filename.concat base_path ".masc")
let root_store base_path store = Dated_jsonl.Store.at (masc_root_of base_path) store
let keeper_store base_path ~keeper store =
  Dated_jsonl.Store.keeper (masc_root_of base_path) ~keeper store

let write_jsonl location entries =
  let store = Dated_jsonl.open_store location in
  List.iter (fun json -> Dated_jsonl.append store json) entries

let today_jsonl_path dir =
  let open Unix in
  let tm = gmtime (gettimeofday ()) in
  let month = Printf.sprintf "%04d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1) in
  let day = Printf.sprintf "%02d.jsonl" tm.tm_mday in
  let month_dir = Filename.concat dir month in
  Fs_compat.mkdir_p month_dir;
  Filename.concat month_dir day

let write_raw_jsonl_rows dir rows =
  let path = today_jsonl_path dir in
  let content =
    List.init rows (fun i ->
      Printf.sprintf
        "{\"timestamp\": %.1f, \"event\": \"e%d\"}\n"
        (float_of_int i) i)
    |> String.concat ""
  in
  Fs_compat.append_lines path content

let jsonl_path_for_unix_seconds dir ts =
  let tm = Unix.gmtime ts in
  let month = Printf.sprintf "%04d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) in
  let day = Printf.sprintf "%02d.jsonl" tm.Unix.tm_mday in
  let month_dir = Filename.concat dir month in
  Fs_compat.mkdir_p month_dir;
  Filename.concat month_dir day

let append_jsonl_entry_for_ts dir ts json =
  let path = jsonl_path_for_unix_seconds dir ts in
  Fs_compat.append_lines path (Yojson.Safe.to_string json ^ "\n")

let json_int_field name = function
  | `Assoc fields -> (
      match List.assoc_opt name fields with
      | Some (`Int value) -> value
      | _ -> -1)
  | _ -> -1

let json_string_field name = function
  | `Assoc fields -> (
      match List.assoc_opt name fields with
      | Some (`String value) -> value
      | _ -> "")
  | _ -> ""

let source_summary source_name = function
  | `Assoc fields -> (
      match List.assoc_opt "sources" fields with
      | Some (`List sources) ->
        List.find
          (fun source_json ->
            String.equal source_name (json_string_field "source" source_json))
          sources
      | _ -> Alcotest.fail "expected sources")
  | _ -> Alcotest.fail "expected summary object"

let source_read_failure_metric source site =
  Otel_metric_store.metric_value_or_zero
    Otel_metric_store.metric_telemetry_unified_source_read_failures
    ~labels:[ ("source", source); ("site", site) ]
    ()

(* ── Source roundtrip ────────────────────────────── *)

let test_source_roundtrip () =
  List.iter (fun source ->
    let s = Telemetry_unified.source_to_string source in
    let result = Telemetry_unified.source_of_string s in
    Alcotest.(check bool) (Printf.sprintf "%s roundtrips" s) true
      (result = Some source)
  ) Telemetry_unified.all_sources

let test_source_of_string_unknown () =
  let result = Telemetry_unified.source_of_string "unknown_source" in
  Alcotest.(check bool) "unknown returns None" true (result = None)

(* ── Empty base_path ─────────────────────────────── *)

let masc_root dir = Filename.concat dir Common.masc_dirname

let test_empty_returns_empty () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_empty" in
  let entries = Telemetry_unified.read_unified ~masc_root:(masc_root dir) () in
  Alcotest.(check int) "no entries" 0 (List.length entries)

let test_summary_empty () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_sum_empty" in
  let json = Telemetry_unified.summary_json ~masc_root:(masc_root dir) () in
  match json with
  | `Assoc fields ->
    let total = match List.assoc_opt "total_entries" fields with
      | Some (`Int n) -> n | _ -> -1 in
    Alcotest.(check int) "zero total" 0 total
  | _ -> Alcotest.fail "expected Assoc"

(* ── Single source read ──────────────────────────── *)

let test_agent_event_source () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_agent_event" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  write_jsonl telemetry_location [
    `Assoc [("timestamp", `Float 1000.0); ("event", `String "test1")];
    `Assoc [("timestamp", `Float 2000.0); ("event", `String "test2")];
  ];
  let entries =
    Telemetry_unified.read_unified ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Agent_event] ()
  in
  Alcotest.(check int) "two entries" 2 (List.length entries);
  (* Check source tag *)
  match List.hd entries with
  | `Assoc fields ->
    let source = match List.assoc_opt "source" fields with
      | Some (`String s) -> s | _ -> "" in
    Alcotest.(check string) "tagged as agent_event" "agent_event" source
  | _ -> Alcotest.fail "expected Assoc"

let test_agent_core_event_source_and_scope_filter () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_agent_core_event" in
  let agent_core_events_location = root_store dir Agent_core_events in
  let agent_core_events_dir = Dated_jsonl.Store.dir agent_core_events_location in
  Fs_compat.mkdir_p agent_core_events_dir;
  write_jsonl agent_core_events_location [
    `Assoc
      [
        ("ts_unix", `Float 1000.0);
        ("event_type", `String "tool_called");
        ("agent_name", `String "alpha");
        ("session_id", `String "sess-1");
        ("worker_run_id", `String "run-1");
        ("tool_name", `String "masc_status");
      ];
    `Assoc
      [
        ("ts_unix", `Float 2000.0);
        ("event_type", `String "turn_completed");
        ("agent_name", `String "beta");
        ("session_id", `String "sess-2");
        ("worker_run_id", `String "run-2");
        ("turn", `Int 3);
      ];
  ];
  let entries =
    Telemetry_unified.read_unified ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Agent_core_event]
      ~session_id:"sess-2" ~worker_run_id:"run-2" ()
  in
  Alcotest.(check int) "one filtered agent_core event" 1 (List.length entries);
  match List.hd entries with
  | `Assoc fields ->
    let source = match List.assoc_opt "source" fields with
      | Some (`String s) -> s | _ -> "" in
    let event_type = match List.assoc_opt "event_type" fields with
      | Some (`String s) -> s | _ -> "" in
    Alcotest.(check string) "tagged as agent_core_event" "agent_core_event" source;
    Alcotest.(check string) "event type preserved" "turn_completed" event_type
  | _ -> Alcotest.fail "expected Assoc"

let test_keeper_tool_called_scope_promoted_for_filters () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_keeper_tool_scope" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  write_jsonl telemetry_location
    [
      `Assoc
        [
          ("timestamp", `Float 1100.0);
          ( "event",
            `List
              [
                `String "Tool_called";
                `Assoc
                  [
                    ("tool_name", `String "keeper_task_claim");
                    ("success", `Bool true);
                    ("duration_ms", `Int 42);
                    ("agent_id", `String "codex-mcp-client");
                    ("session_id", `String "mcp-session-1");
                    ("operation_id", `String "op-1");
                    ("worker_run_id", `String "worker-1");
                  ];
              ] );
        ];
    ];
  let result =
    Telemetry_unified.read_unified_result
      ~masc_root:(masc_root dir) ~sources:[ Telemetry_unified.Agent_event ]
      ~session_id:"mcp-session-1" ~operation_id:"op-1"
      ~worker_run_id:"worker-1" ()
  in
  Alcotest.(check int) "scoped agent tool event visible" 1
    result.total_matching_entries;
  match List.hd result.entries with
  | `Assoc fields ->
    let json = `Assoc fields in
    Alcotest.(check string) "tool promoted" "keeper_task_claim"
      (json_string_field "tool_name" json);
    Alcotest.(check string) "session promoted" "mcp-session-1"
      (json_string_field "session_id" json);
    Alcotest.(check string) "operation promoted" "op-1"
      (json_string_field "operation_id" json);
    Alcotest.(check string) "worker promoted" "worker-1"
      (json_string_field "worker_run_id" json)
  | _ -> Alcotest.fail "expected Assoc"

let test_shadow_keeper_tool_called_deduped_from_unified_view () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_shadow_tool_called" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  let tool_calls_location = root_store dir Tool_calls in
  let tool_calls_dir = Dated_jsonl.Store.dir tool_calls_location in
  Fs_compat.mkdir_p telemetry_dir;
  Fs_compat.mkdir_p tool_calls_dir;
  write_jsonl telemetry_location [
    `Assoc
      [
        ("timestamp", `Float 1000.2);
        ( "event",
          `List
            [
              `String "Tool_called";
              `Assoc
                [
                  ("tool_name", `String "masc_status");
                  ("success", `Bool true);
                  ("duration_ms", `Int 12);
                  ("agent_id", `String "keeper-alpha-agent");
                  ("execution_id", `String "exec-a");
                ];
            ] );
      ];
  ];
  write_jsonl tool_calls_location [
    `Assoc
      [
        ("ts", `Float 1000.0);
        ("keeper", `String "alpha");
        ("tool", `String "masc_status");
        ("success", `Bool true);
        ("duration_ms", `Float 12.0);
        ("execution_id", `String "exec-a");
      ];
  ];
  let result =
    Telemetry_unified.read_unified_result
      ~masc_root:(masc_root dir)
      ~sources:[ Telemetry_unified.Agent_event; Telemetry_unified.Tool_call_io ]
      ()
  in
  Alcotest.(check int) "shadow agent event removed" 1
    (List.length result.entries);
  Alcotest.(check int) "total reflects visible unified entries" 1
    result.total_matching_entries;
  Alcotest.(check string) "full tool call row preserved" "tool_call_io"
    (json_string_field "source" (List.hd result.entries));
  let raw_agent_entries =
    Telemetry_unified.read_unified ~masc_root:(masc_root dir)
      ~sources:[ Telemetry_unified.Agent_event ] ()
  in
  Alcotest.(check int) "source-filtered agent event remains available" 1
    (List.length raw_agent_entries)

(* Two physical calls of the same tool by the same keeper with the same
   outcome, one second apart. Sameness is decided by [execution_id], so both
   agent events survive. The proximity match this replaced treated any two
   such calls inside a five-second window as one report of one call and
   dropped the second agent event. *)
let test_distinct_calls_within_the_old_window_are_both_kept () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_distinct_calls" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  let tool_calls_location = root_store dir Tool_calls in
  let tool_calls_dir = Dated_jsonl.Store.dir tool_calls_location in
  Fs_compat.mkdir_p telemetry_dir;
  Fs_compat.mkdir_p tool_calls_dir;
  let agent_event ~ts ~execution_id =
    `Assoc
      [
        ("timestamp", `Float ts);
        ( "event",
          `List
            [
              `String "Tool_called";
              `Assoc
                [
                  ("tool_name", `String "masc_status");
                  ("success", `Bool true);
                  ("duration_ms", `Int 12);
                  ("agent_id", `String "keeper-alpha-agent");
                  ("execution_id", `String execution_id);
                ];
            ] );
      ]
  in
  let io_row ~ts ~execution_id =
    `Assoc
      [
        ("ts", `Float ts);
        ("keeper", `String "alpha");
        ("tool", `String "masc_status");
        ("success", `Bool true);
        ("duration_ms", `Float 12.0);
        ("execution_id", `String execution_id);
      ]
  in
  write_jsonl telemetry_location
    [ agent_event ~ts:1000.2 ~execution_id:"exec-1"
    ; agent_event ~ts:1001.2 ~execution_id:"exec-2"
    ];
  (* Only the first call reached the durable tool_calls store. *)
  write_jsonl tool_calls_location [ io_row ~ts:1000.0 ~execution_id:"exec-1" ];
  let result =
    Telemetry_unified.read_unified_result
      ~masc_root:(masc_root dir)
      ~sources:[ Telemetry_unified.Agent_event; Telemetry_unified.Tool_call_io ]
      ()
  in
  let sources =
    result.entries |> List.map (json_string_field "source") |> List.sort compare
  in
  Alcotest.(check (list string))
    "the unmatched agent event survives alongside the logged row"
    [ "agent_event"; "tool_call_io" ]
    sources

(* An agent event with no [execution_id] cannot be proven to duplicate any
   row, so it is kept. *)
let test_agent_event_without_execution_id_is_kept () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_unidentified_call" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  let tool_calls_location = root_store dir Tool_calls in
  let tool_calls_dir = Dated_jsonl.Store.dir tool_calls_location in
  Fs_compat.mkdir_p telemetry_dir;
  Fs_compat.mkdir_p tool_calls_dir;
  write_jsonl telemetry_location
    [ `Assoc
        [ ("timestamp", `Float 1000.2)
        ; ( "event"
          , `List
              [ `String "Tool_called"
              ; `Assoc
                  [ ("tool_name", `String "masc_status")
                  ; ("success", `Bool true)
                  ; ("duration_ms", `Int 12)
                  ; ("agent_id", `String "keeper-alpha-agent")
                  ] ] ) ]
    ];
  write_jsonl tool_calls_location
    [ `Assoc
        [ ("ts", `Float 1000.0)
        ; ("keeper", `String "alpha")
        ; ("tool", `String "masc_status")
        ; ("success", `Bool true)
        ; ("duration_ms", `Float 12.0)
        ; ("execution_id", `String "exec-a")
        ]
    ];
  let result =
    Telemetry_unified.read_unified_result
      ~masc_root:(masc_root dir)
      ~sources:[ Telemetry_unified.Agent_event; Telemetry_unified.Tool_call_io ]
      ()
  in
  Alcotest.(check int) "unidentified agent event is not suppressed" 2
    (List.length result.entries)

(* ── Keeper metrics discovery ────────────────────── *)

let test_keeper_metrics_per_keeper () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_keeper_metrics" in
  let beta_location = keeper_store dir ~keeper:"beta" Metrics in
  let beta_dir = Dated_jsonl.Store.dir beta_location in
  let alpha_location = keeper_store dir ~keeper:"alpha" Metrics in
  let alpha_dir = Dated_jsonl.Store.dir alpha_location in
  Fs_compat.mkdir_p beta_dir;
  Fs_compat.mkdir_p alpha_dir;
  write_jsonl beta_location [
    `Assoc [("ts_unix", `Float 3000.0); ("name", `String "beta");
            ("channel", `String "turn")];
  ];
  write_jsonl alpha_location [
    `Assoc [("ts_unix", `Float 4000.0); ("name", `String "alpha");
            ("channel", `String "turn")];
  ];
  (* All keepers *)
  let all = Telemetry_unified.read_unified ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Keeper_metric] () in
  Alcotest.(check int) "two keeper entries" 2 (List.length all);
  (* Filter by keeper *)
  let beta_only = Telemetry_unified.read_unified ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Keeper_metric]
      ~keeper_name:"beta" () in
  Alcotest.(check int) "one beta entry" 1 (List.length beta_only)

let test_keeper_metrics_fast_path_preserves_noisy_keeper_top_n () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_keeper_fast_top" in
  let hot_location = keeper_store dir ~keeper:"hot" Metrics in
  let hot_dir = Dated_jsonl.Store.dir hot_location in
  let old_location = keeper_store dir ~keeper:"old" Metrics in
  let old_dir = Dated_jsonl.Store.dir old_location in
  Fs_compat.mkdir_p hot_dir;
  Fs_compat.mkdir_p old_dir;
  write_jsonl hot_location
    (List.init 120 (fun i ->
         `Assoc
           [
             ("ts_unix", `Float (1_000.0 +. Float.of_int i));
             ("name", `String "hot");
             ("i", `Int i);
           ]));
  write_jsonl old_location
    (List.init 50 (fun i ->
         `Assoc
           [
             ("ts_unix", `Float (Float.of_int i));
             ("name", `String "old");
             ("i", `Int i);
           ]));
  let result =
    Telemetry_unified.read_unified_result
      ~masc_root:(masc_root dir) ~sources:[ Telemetry_unified.Keeper_metric ]
      ~limit:(Telemetry_unified.read_limit_of_int 100) ()
  in
  Alcotest.(check int) "limited result" 100 (List.length result.entries);
  Alcotest.(check int) "marker total" 101 result.total_matching_entries;
  Alcotest.(check bool) "truncated" true result.truncated;
  let indices = List.map (json_int_field "i") result.entries in
  Alcotest.(check int) "newest hot entry first" 119 (List.hd indices);
  Alcotest.(check int) "oldest returned hot entry last" 20 (List.nth indices 99);
  Alcotest.(check (list string)) "only hot top entries returned"
    (List.init 100 (fun _ -> "hot"))
    (List.map (json_string_field "name") result.entries)

let test_keeper_metrics_fast_path_sets_truncated_with_marker () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_keeper_fast_marker" in
  let write_keeper name ts =
    let metrics_location = keeper_store dir ~keeper:name Metrics in
    let metrics_dir = Dated_jsonl.Store.dir metrics_location in
    Fs_compat.mkdir_p metrics_dir;
    write_jsonl metrics_location
      [
        `Assoc
          [
            ("ts_unix", `Float ts);
            ("name", `String name);
            ("channel", `String "turn");
          ];
      ]
  in
  write_keeper "alpha" 3_000.0;
  write_keeper "beta" 2_000.0;
  write_keeper "gamma" 1_000.0;
  let result =
    Telemetry_unified.read_unified_result
      ~masc_root:(masc_root dir) ~sources:[ Telemetry_unified.Keeper_metric ]
      ~limit:(Telemetry_unified.read_limit_of_int 2) ()
  in
  Alcotest.(check int) "returned limit" 2 (List.length result.entries);
  Alcotest.(check int) "marker total" 3 result.total_matching_entries;
  Alcotest.(check bool) "truncated" true result.truncated;
  Alcotest.(check (list string)) "newest keepers"
    [ "alpha"; "beta" ]
    (List.map (json_string_field "name") result.entries)

(* ── Sorting (newest first) ──────────────────────── *)

let test_sorted_newest_first () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_sorted" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  write_jsonl telemetry_location [
    `Assoc [("timestamp", `Float 1000.0); ("event", `String "old")];
    `Assoc [("timestamp", `Float 3000.0); ("event", `String "new")];
    `Assoc [("timestamp", `Float 2000.0); ("event", `String "mid")];
  ];
  let entries =
    Telemetry_unified.read_unified ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Agent_event] ()
  in
  Alcotest.(check int) "three entries" 3 (List.length entries);
  let first_event = match List.hd entries with
    | `Assoc fields ->
      (match List.assoc_opt "event" fields with
       | Some (`String s) -> s | _ -> "")
    | _ -> "" in
  Alcotest.(check string) "newest first" "new" first_event

(* ── Limit ───────────────────────────────────────── *)

let test_n_limits_output () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_limit" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  write_jsonl telemetry_location (
    List.init 50 (fun i ->
      `Assoc [("timestamp", `Float (Float.of_int (i * 100))); ("i", `Int i)])
  );
  let entries =
    Telemetry_unified.read_unified ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Agent_event] ~limit:(Telemetry_unified.read_limit_of_int 10) ()
  in
  Alcotest.(check int) "limited to 10" 10 (List.length entries)

let test_offset_windows_final_page () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_offset_final_page" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  write_jsonl telemetry_location
    (List.init 3 (fun i ->
       `Assoc [ "timestamp", `Float (Float.of_int i); "i", `Int i ]));
  let read offset =
    Telemetry_unified.read_unified_result
      ~masc_root:(masc_root dir)
      ~sources:[ Telemetry_unified.Agent_event ]
      ~limit:(Telemetry_unified.read_limit_of_int 2)
      ~offset
      ()
  in
  let final_page = read 2 in
  Alcotest.(check int) "total remains pre-page" 3
    final_page.total_matching_entries;
  Alcotest.(check bool) "final page is not truncated" false final_page.truncated;
  Alcotest.(check (list int)) "offset drops the preceding rows" [ 0 ]
    (List.map (json_int_field "i") final_page.entries);
  Alcotest.(check int) "offset at end is empty" 0
    (List.length (read 3).entries)

let test_time_window_reports_total_before_limit () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_window_limit" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  let now = Unix.gettimeofday () in
  write_jsonl telemetry_location [
    `Assoc [("timestamp", `Float (now -. 7_200.0)); ("event", `String "too_old")];
    `Assoc [("timestamp", `Float (now -. 1_800.0)); ("event", `String "within_1")];
    `Assoc [("timestamp", `Float (now -. 300.0)); ("event", `String "within_2")];
    `Assoc [("timestamp", `Float (now -. 60.0)); ("event", `String "within_3")];
  ];
  let result =
    Telemetry_unified.read_unified_result ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Agent_event]
      ~since_ts:(now -. 3_600.0) ~until_ts:now ~limit:(Telemetry_unified.read_limit_of_int 2) ()
  in
  Alcotest.(check int) "total matching preserved before limit" 3
    result.total_matching_entries;
  Alcotest.(check bool) "range result truncated" true result.truncated;
  Alcotest.(check int) "returned entry count limited" 2 (List.length result.entries);
  let events =
    List.map (function
      | `Assoc fields ->
        (match List.assoc_opt "event" fields with
         | Some (`String s) -> s
         | _ -> "")
      | _ -> "") result.entries
  in
  Alcotest.(check (list string)) "newest matching entries returned"
    ["within_3"; "within_2"] events

let test_time_window_reads_matching_day_files () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_window_days" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  let now = Unix.gettimeofday () in
  let yesterday = now -. 86_400.0 in
  append_jsonl_entry_for_ts telemetry_dir yesterday
    (`Assoc [("timestamp", `Float yesterday); ("event", `String "yesterday")]);
  append_jsonl_entry_for_ts telemetry_dir now
    (`Assoc [("timestamp", `Float now); ("event", `String "today")]);
  let entries =
    Telemetry_unified.read_unified ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Agent_event]
      ~since_ts:(yesterday -. 60.0) ~until_ts:(now +. 60.0) ()
  in
  let events =
    List.map (function
      | `Assoc fields ->
        (match List.assoc_opt "event" fields with
         | Some (`String s) -> s
         | _ -> "")
      | _ -> "") entries
  in
  Alcotest.(check (list string)) "range spans multiple day files"
    ["today"; "yesterday"] events

let test_time_window_n_zero_is_bounded () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_window_unbounded" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  let now = Unix.gettimeofday () in
  write_jsonl telemetry_location [
    `Assoc [("timestamp", `Float (now -. 900.0)); ("event", `String "a")];
    `Assoc [("timestamp", `Float (now -. 600.0)); ("event", `String "b")];
    `Assoc [("timestamp", `Float (now -. 300.0)); ("event", `String "c")];
  ];
  let result =
    Telemetry_unified.read_unified_result ~masc_root:(masc_root dir)
      ~sources:[Telemetry_unified.Agent_event]
      ~since_ts:(now -. 3_600.0) ~until_ts:now ~limit:(Telemetry_unified.read_limit_of_int 0) ()
  in
  (* n=0 no longer opts out of truncation. It resolves to
     [default_read_entries], which still covers these three entries, so the
     window contract holds — what changed is that a store larger than the
     limit is now truncated instead of scanned whole. *)
  Alcotest.(check int) "window entries within the limit are all returned" 3
    (List.length result.entries);
  Alcotest.(check int) "total matching preserved" 3 result.total_matching_entries;
  Alcotest.(check bool) "below the limit, nothing is truncated" false
    result.truncated

(* n=0 with no time window must reach the tail-bounded reader ([read_recent]),
   not the full-store [read_range] scan (1970->today) that Yojson-parsed the
   whole store and starved keeper fibers, and not the empty list the #20649
   regression produced for fixed sources. n=0 is not "unlimited" at all — it
   resolves to [default_read_entries] — so with fewer entries than that, all
   are returned. *)
let test_n_zero_no_window_returns_bounded () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_n0_no_window" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  let now = Unix.gettimeofday () in
  write_jsonl telemetry_location [
    `Assoc [("timestamp", `Float (now -. 900.0)); ("event", `String "a")];
    `Assoc [("timestamp", `Float (now -. 600.0)); ("event", `String "b")];
    `Assoc [("timestamp", `Float (now -. 300.0)); ("event", `String "c")];
  ];
  let result =
    Telemetry_unified.read_unified_result
      ~masc_root:(masc_root dir)
      ~sources:[ Telemetry_unified.Agent_event ] ~limit:(Telemetry_unified.read_limit_of_int 0) ()
  in
  Alcotest.(check int) "n=0 no-window returns all via bounded reader" 3
    (List.length result.entries)

(* The request-level limit is a closed type. No input can
   express "unbounded", which is what let one request materialise every store
   to its own 50k cap. These are the boundary values a caller can supply. *)
let test_read_limit_has_no_unbounded_form () =
  let to_int n = Telemetry_unified.read_limit_to_int
                   (Telemetry_unified.read_limit_of_int n) in
  Alcotest.(check int) "zero maps to the default, not to unbounded"
    Telemetry_unified.default_read_entries (to_int 0);
  Alcotest.(check int) "negative maps to the default"
    Telemetry_unified.default_read_entries (to_int (-1));
  Alcotest.(check int) "a request above the ceiling is clamped to it"
    Telemetry_unified.max_read_entries
    (to_int (Telemetry_unified.max_read_entries + 1));
  Alcotest.(check int) "an in-range request is preserved" 42 (to_int 42);
  Alcotest.(check bool) "every limit is positive" true
    (to_int 0 > 0 && to_int (-1) > 0)

(* ── Summary with data ───────────────────────────── *)

let test_summary_with_data () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_summary" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  write_jsonl telemetry_location [
    `Assoc [("timestamp", `Float 1000.0); ("event", `String "test")];
  ];
  let json = Telemetry_unified.summary_json ~masc_root:(masc_root dir) () in
  match json with
  | `Assoc fields ->
    let total = match List.assoc_opt "total_entries" fields with
      | Some (`Int n) -> n | _ -> -1 in
    Alcotest.(check bool) "at least 1 entry" true (total >= 1)
  | _ -> Alcotest.fail "expected Assoc"

let test_summary_includes_freshness_metadata () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_summary_freshness" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  let recent_ts = Unix.gettimeofday () -. 42.0 in
  write_jsonl telemetry_location
    [ `Assoc [ ("timestamp", `Float recent_ts); ("event", `String "fresh") ] ];
  let json = Telemetry_unified.summary_json ~masc_root:(masc_root dir) () in
  let source_fields =
    match json with
    | `Assoc fields -> (
        match List.assoc_opt "sources" fields with
        | Some (`List sources) ->
          List.find_map
            (function
              | `Assoc source_fields -> (
                  match List.assoc_opt "source" source_fields with
                  | Some (`String "agent_event") -> Some source_fields
                  | _ -> None)
              | _ -> None)
            sources
        | _ -> None)
    | _ -> None
  in
  match source_fields with
  | Some fields ->
    let latest_ts =
      match List.assoc_opt "latest_ts_unix" fields with
      | Some (`Float ts) -> ts
      | Some (`Int ts) -> float_of_int ts
      | _ -> Alcotest.fail "expected latest_ts_unix"
    in
    let latest_iso =
      match List.assoc_opt "latest_ts_iso" fields with
      | Some (`String iso) -> iso
      | _ -> Alcotest.fail "expected latest_ts_iso"
    in
    let latest_age =
      match List.assoc_opt "latest_age_s" fields with
      | Some (`Float age) -> age
      | Some (`Int age) -> float_of_int age
      | _ -> Alcotest.fail "expected latest_age_s"
    in
    let health =
      match List.assoc_opt "health" fields with
      | Some (`String value) -> value
      | _ -> Alcotest.fail "expected health"
    in
    let producer =
      match List.assoc_opt "producer" fields with
      | Some (`String value) -> value
      | _ -> Alcotest.fail "expected producer"
    in
    let freshness_slo_s =
      match List.assoc_opt "freshness_slo_s" fields with
      | Some (`Float value) -> value
      | Some (`Int value) -> float_of_int value
      | _ -> Alcotest.fail "expected freshness_slo_s"
    in
    Alcotest.(check bool) "latest ts close to event" true
      (abs_float (latest_ts -. recent_ts) < 5.0);
    Alcotest.(check bool) "latest iso present" true (String.length latest_iso > 0);
    Alcotest.(check bool) "latest age bounded" true
      (latest_age >= 0.0 && latest_age < 180.0);
    Alcotest.(check string) "health ok" "ok" health;
    Alcotest.(check string) "producer" "telemetry_eio" producer;
    Alcotest.(check (float 0.1)) "freshness SLO" 900.0 freshness_slo_s
  | None -> Alcotest.fail "expected agent_event source summary"

let test_keeper_metric_summary_freshness_tracks_runtime_cadence () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_keeper_metric_freshness" in
  let json =
    Telemetry_unified.summary_json
      ~keeper_keepalive_interval_s:300.0
      ~masc_root:(masc_root dir)
      ()
  in
  let keeper_metric = source_summary "keeper_metric" json in
  let freshness_slo_s =
    match keeper_metric with
    | `Assoc fields ->
      (match List.assoc_opt "freshness_slo_s" fields with
       | Some (`Float value) -> value
       | Some (`Int value) -> float_of_int value
       | _ -> Alcotest.fail "expected Keeper metric freshness_slo_s")
    | _ -> Alcotest.fail "expected Keeper metric source summary"
  in
  Alcotest.(check (float 0.1))
    "summary receives runtime cadence plus cycle slack"
    420.0
    freshness_slo_s
;;

let test_keeper_metric_summary_stays_healthy_while_producer_active () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_keeper_metric_active" in
  let config = Workspace.default_config dir in
  let keeper_name = "long-running" in
  let old_ts = Unix.gettimeofday () -. 900.0 in
  Dated_jsonl.append
    (Keeper_types_support.keeper_metrics_store config keeper_name)
    (`Assoc
      (Keeper_metrics_record.fields Keeper_metrics_record.Heartbeat
       @ [ "ts", `String (Masc_domain.iso8601_of_unix_seconds old_ts)
         ; "ts_unix", `Float old_ts
         ; "name", `String keeper_name
         ]));
  let summary producer_active =
    Telemetry_unified.summary_json
      ~keeper_keepalive_interval_s:300.0
      ~keeper_metric_producer_active:producer_active
      ~masc_root:(masc_root dir)
      ()
    |> source_summary "keeper_metric"
  in
  let open Yojson.Safe.Util in
  let active = summary true in
  Alcotest.(check string) "active producer suppresses age-only staleness" "ok"
    (active |> member "health" |> to_string);
  Alcotest.(check bool) "active producer evidence is explicit" true
    (active |> member "producer_active" |> to_bool);
  let inactive = summary false in
  Alcotest.(check string) "inactive old producer remains stale" "stale"
    (inactive |> member "health" |> to_string);
  Alcotest.(check bool) "inactive producer evidence is explicit" false
    (inactive |> member "producer_active" |> to_bool)
;;

let test_summary_tool_metric_surface_points_to_raw_metrics () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_summary_tool_metric_surface" in
  Tool_metrics_persist.reset_for_testing ();
  Fun.protect
    ~finally:Tool_metrics_persist.reset_for_testing
    (fun () ->
      Tool_metrics_persist.enqueue
        ~base_path:dir
        (Tool_result.Completed
           { retained_artifacts = []; content_blocks = None; tool_name = "tool_read_file"
           ; data = `Null
           ; metadata = None
           ; duration_ms = 12.0
           });
      let json =
        Telemetry_unified.summary_json
          ~masc_root:(masc_root dir)
          ()
      in
      let summary = source_summary "tool_metric" json in
      Alcotest.(check string) "tool_metric dashboard surface"
        "/api/v1/tool-metrics"
        (json_string_field "dashboard_surface" summary);
      Alcotest.(check string) "tool_metric SQLite path"
        (Filename.concat (masc_root dir) "tool-metrics.sqlite3")
        (json_string_field "path" summary);
      Alcotest.(check int) "tool_metric row count" 1
        (json_int_field "entry_count" summary);
      let rows =
        Telemetry_unified.read_unified
          ~masc_root:(masc_root dir)
          ~sources:[ Tool_metric ]
          ()
      in
      Alcotest.(check int) "one raw tool metric row" 1 (List.length rows);
      Alcotest.(check string) "raw tool metric source" "tool_metric"
        (json_string_field "source" (List.hd rows));
      Alcotest.(check string) "raw tool metric name" "tool_read_file"
        (json_string_field "tool_name" (List.hd rows)))

let test_summary_includes_trajectory_and_execution_receipt_sources () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_summary_tool_lanes" in
  let root = masc_root dir in
  let now = Unix.gettimeofday () in
  let trajectory_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p trajectory_dir;
  Fs_compat.append_lines
    (Filename.concat trajectory_dir "trace-1.jsonl")
    (Yojson.Safe.to_string
       (`Assoc
          [
            ("ts", `Float now);
            ("ts_iso", `String (Masc_domain.iso8601_of_unix_seconds now));
            ("turn", `Int 1);
            ("round", `Int 1);
            ("tool_name", `String "tool_execute");
            ("args", `Assoc []);
            ("gate", `Assoc [ ("status", `String "pass") ]);
            ("result", `String "ok");
            ("duration_ms", `Int 7);
            ("error", `Null);
            ("cost_usd", `Float 0.0);
            ( "runtime_contract",
              `Assoc [ ("keeper_name", `String "alice") ] );
            ( "action_radius",
              `Assoc [ ("tool_name", `String "tool_execute") ] );
          ])
     ^ "\n");
  let receipt_location =
    Dated_jsonl.Store.keeper
      (Dated_jsonl.Store.root_of_masc_dir root)
      ~keeper:"alice"
      Execution_receipts
  in
  let receipt_dir = Dated_jsonl.Store.dir receipt_location in
  Fs_compat.mkdir_p receipt_dir;
  write_jsonl receipt_location
    [ `Assoc
        [
          ("recorded_at", `String (Masc_domain.iso8601_of_unix_seconds now));
          ("ended_at", `String (Masc_domain.iso8601_of_unix_seconds now));
          ("keeper_name", `String "alice");
          ("trace_id", `String "trace-1");
          ("outcome", `String "completed");
        ] ];
  let json = Telemetry_unified.summary_json ~masc_root:root () in
  let trajectory_summary = source_summary "trajectory_tool_call" json in
  let receipt_summary = source_summary "execution_receipt" json in
  Alcotest.(check int) "trajectory count" 1
    (json_int_field "entry_count" trajectory_summary);
  Alcotest.(check int) "trajectory keeper count" 1
    (json_int_field "keeper_count" trajectory_summary);
  Alcotest.(check string) "trajectory health" "ok"
    (json_string_field "health" trajectory_summary);
  Alcotest.(check string) "trajectory dashboard surface"
    "/api/v1/keepers/:name/tool-stats"
    (json_string_field "dashboard_surface" trajectory_summary);
  Alcotest.(check int) "execution receipt count" 1
    (json_int_field "entry_count" receipt_summary);
  Alcotest.(check int) "execution receipt keeper count" 1
    (json_int_field "keeper_count" receipt_summary);
  Alcotest.(check string) "execution receipt health" "ok"
    (json_string_field "health" receipt_summary);
  Alcotest.(check string) "execution receipt dashboard surface"
    "/api/v1/dashboard/execution-trust"
    (json_string_field "dashboard_surface" receipt_summary);
  let next_ts = now +. 1.0 in
  let next_trajectory_dir = Filename.concat root "trajectories/bob" in
  Fs_compat.mkdir_p next_trajectory_dir;
  Fs_compat.append_lines (Filename.concat next_trajectory_dir "trace-2.jsonl")
    (Yojson.Safe.to_string
       (`Assoc ["ts", `Float next_ts; "tool_name", `String "tool_execute"])
     ^ "\n");
  let next_receipt_location =
    Dated_jsonl.Store.keeper
      (Dated_jsonl.Store.root_of_masc_dir root)
      ~keeper:"bob" Execution_receipts in
  Fs_compat.mkdir_p (Dated_jsonl.Store.dir next_receipt_location);
  write_jsonl next_receipt_location
    [`Assoc ["recorded_at", `String (Masc_domain.iso8601_of_unix_seconds next_ts);
             "keeper_name", `String "bob"; "outcome", `String "completed"]];
  let next = Telemetry_unified.summary_json ~masc_root:root () in
  List.iter (fun source ->
    let summary = source_summary source next in
    Alcotest.(check int) (source ^ " discovers the newly added keeper") 2
      (json_int_field "keeper_count" summary);
    Alcotest.(check int) (source ^ " counts that keeper in the same observation") 2
      (json_int_field "entry_count" summary))
    ["trajectory_tool_call"; "execution_receipt"]

let test_read_unified_reads_trajectory_and_execution_receipts () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_read_tool_lanes" in
  let root = masc_root dir in
  let trajectory_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p trajectory_dir;
  Fs_compat.append_lines
    (Filename.concat trajectory_dir "trace-1.jsonl")
    (Yojson.Safe.to_string
       (`Assoc
          [
            ("ts", `Float 2000.0);
            ("ts_iso", `String "1970-01-01T00:33:20Z");
            ("turn", `Int 1);
            ("round", `Int 1);
            ("tool_name", `String "tool_execute");
            ("args", `Assoc []);
            ("gate", `Assoc [ ("status", `String "pass") ]);
            ("result", `String "ok");
            ("duration_ms", `Int 7);
            ("error", `Null);
            ("cost_usd", `Float 0.0);
            ( "runtime_contract",
              `Assoc [ ("keeper_name", `String "alice") ] );
            ( "action_radius",
              `Assoc [ ("tool_name", `String "tool_execute") ] );
          ])
     ^ "\n");
  let receipt_location =
    Dated_jsonl.Store.keeper
      (Dated_jsonl.Store.root_of_masc_dir root)
      ~keeper:"alice"
      Execution_receipts
  in
  let receipt_dir = Dated_jsonl.Store.dir receipt_location in
  Fs_compat.mkdir_p receipt_dir;
  write_jsonl receipt_location
    [ `Assoc
        [
          ("recorded_at", `String "1970-01-01T00:16:40Z");
          ("ended_at", `String "1970-01-01T00:16:40Z");
          ("keeper_name", `String "alice");
          ("trace_id", `String "trace-1");
          ("outcome", `String "completed");
        ] ];
  let entries =
    Telemetry_unified.read_unified
      ~masc_root:root
      ~sources:
        [
          Telemetry_unified.Trajectory_tool_call;
          Telemetry_unified.Execution_receipt;
        ]
      ~keeper_name:"alice"
      ~limit:(Telemetry_unified.read_limit_of_int 10)
      ()
  in
  if List.length entries <> 2 then
    Alcotest.failf "expected two entries, got sources: %s"
      (entries
       |> List.map (json_string_field "source")
       |> String.concat ",");
  Alcotest.(check string) "newest source" "trajectory_tool_call"
    (List.hd entries |> json_string_field "source");
  Alcotest.(check string) "oldest source" "execution_receipt"
    (List.nth entries 1 |> json_string_field "source")

let test_scope_filter_matches_runtime_contract_fields () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_runtime_contract_scope" in
  let root = masc_root dir in
  let trajectory_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p trajectory_dir;
  Fs_compat.append_lines
    (Filename.concat trajectory_dir "trace-1.jsonl")
    (Yojson.Safe.to_string
       (`Assoc
          [
            ("ts", `Float 3000.0);
            ("ts_iso", `String "1970-01-01T00:50:00Z");
            ("turn", `Int 1);
            ("round", `Int 1);
            ("tool_name", `String "tool_execute");
            ("args", `Assoc []);
            ("gate", `Assoc [ ("status", `String "pass") ]);
            ("result", `String "ok");
            ("duration_ms", `Int 7);
            ("error", `Null);
            ("cost_usd", `Float 0.0);
            ( "runtime_contract",
              `Assoc
                [
                  ("keeper_name", `String "alice");
                  ("session_id", `String "sess-nested");
                  ("operation_id", `String "op-nested");
                  ("trace_id", `String "run-nested");
                ] );
            ( "action_radius",
              `Assoc [ ("tool_name", `String "tool_execute") ] );
          ])
     ^ "\n");
  let result =
    Telemetry_unified.read_unified_result
      ~masc_root:root
      ~sources:[ Telemetry_unified.Trajectory_tool_call ]
      ~session_id:"sess-nested"
      ~operation_id:"op-nested"
      ~worker_run_id:"run-nested"
      ~limit:(Telemetry_unified.read_limit_of_int 10)
      ()
  in
  Alcotest.(check int) "runtime contract scoped row visible" 1
    result.total_matching_entries;
  match result.entries with
  | [ entry ] ->
    Alcotest.(check string) "source" "trajectory_tool_call"
      (json_string_field "source" entry);
    Alcotest.(check string) "tool" "tool_execute"
      (json_string_field "tool_name" entry)
  | _ -> Alcotest.fail "expected one scoped trajectory row"

let test_goal_event_source_and_summary () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_goal_event" in
  let root = masc_root dir in
  Fs_compat.mkdir_p root;
  let newer_ts = Unix.gettimeofday () in
  let older_ts = newer_ts -. 1.0 in
  let path = Filename.concat root "goal_events.jsonl" in
  Fs_compat.append_lines path
    (Yojson.Safe.to_string
       (`Assoc
          [
            ("ts", `String (Masc_domain.iso8601_of_unix_seconds older_ts));
            ("goal_id", `String "goal-1");
            ("event_type", `String "transition_requested");
            ("payload", `Assoc [ ("phase", `String "active") ]);
          ])
     ^ "\n");
  Fs_compat.append_lines path
    (Yojson.Safe.to_string
       (`Assoc
          [
            ("ts", `String (Masc_domain.iso8601_of_unix_seconds newer_ts));
            ("goal_id", `String "goal-1");
            ("event_type", `String "transition_completed");
            ("payload", `Assoc [ ("phase", `String "done") ]);
          ])
     ^ "\n");
  let entries =
    Telemetry_unified.read_unified
      ~masc_root:root
      ~sources:[ Telemetry_unified.Goal_event ]
      ~limit:(Telemetry_unified.read_limit_of_int 10)
      ()
  in
  Alcotest.(check int) "two goal events" 2 (List.length entries);
  Alcotest.(check string) "newest source" "goal_event"
    (List.hd entries |> json_string_field "source");
  Alcotest.(check string) "newest event" "transition_completed"
    (List.hd entries |> json_string_field "event_type");
  let summary =
    Telemetry_unified.summary_json ~masc_root:root ()
  in
  let goal_summary = source_summary "goal_event" summary in
  Alcotest.(check int) "goal event count" 2
    (json_int_field "entry_count" goal_summary);
  Alcotest.(check string) "goal event health" "ok"
    (json_string_field "health" goal_summary);
  Alcotest.(check string) "goal dashboard surface"
    "/graphql"
    (json_string_field "dashboard_surface" goal_summary)

let test_goal_event_summary_cache_tracks_append_rewrite_and_removal () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_goal_event_cache" in
  let root = masc_root dir in
  Fs_compat.mkdir_p root;
  let path = Filename.concat root "goal_events.jsonl" in
  let event_line ts kind =
    Yojson.Safe.to_string
      (`Assoc
         [ ("ts", `String (Masc_domain.iso8601_of_unix_seconds ts))
         ; ("goal_id", `String "goal-cache")
         ; ("event_type", `String kind)
         ])
    ^ "\n"
  in
  let stats () =
    let goal_summary =
      Telemetry_unified.summary_json ~masc_root:root ()
      |> source_summary "goal_event"
    in
    let entry_count = json_int_field "entry_count" goal_summary in
    let latest_ts =
      match Yojson.Safe.Util.member "latest_ts_unix" goal_summary with
      | `Float ts -> Some ts
      | `Null -> None
      | other ->
        Alcotest.fail ("unexpected latest_ts_unix: " ^ Yojson.Safe.to_string other)
    in
    (entry_count, latest_ts)
  in
  let now = Float.floor (Unix.gettimeofday ()) in
  let t1 = now -. 10.0 in
  let t2 = now -. 5.0 in
  let t3 = now in
  Fs_compat.append_lines path (event_line t1 "created");
  let c1, ts1 = stats () in
  Alcotest.(check int) "initial count" 1 c1;
  Alcotest.(check (option (float 0.01))) "initial latest_ts" (Some t1) ts1;
  let c1_hit, ts1_hit = stats () in
  Alcotest.(check int) "unchanged cache hit keeps count" 1 c1_hit;
  Alcotest.(check (option (float 0.01))) "unchanged cache hit keeps latest_ts" (Some t1) ts1_hit;
  Fs_compat.append_lines path (event_line t2 "updated");
  let c2, ts2 = stats () in
  Alcotest.(check int) "append invalidates cache" 2 c2;
  Alcotest.(check (option (float 0.01))) "append updates latest_ts" (Some t2) ts2;
  (* Replace with a shorter single-line file. *)
  Fs_compat.save_file path (event_line t3 "replaced");
  let c3, ts3 = stats () in
  Alcotest.(check int) "rewrite invalidates cache" 1 c3;
  Alcotest.(check (option (float 0.01))) "rewrite updates latest_ts" (Some t3) ts3;
  (* Removal evicts cache and reports zero / null timestamp. *)
  Sys.remove path;
  let c4, ts4 = stats () in
  Alcotest.(check int) "removal clears cached count" 0 c4;
  Alcotest.(check (option (float 0.01))) "removal clears cached latest_ts" None ts4

let test_goal_event_missing_reports_not_yet () =
  (* Goal_event store is created lazily by goal_fsm on the first verification.
     A fleet that has not yet verified a goal MUST surface as a neutral
     [not_yet] state, not the alarming [missing] state used for sources that
     should always exist (Tool_call_io, Keeper_metric, ...).
     Locks in the contract added by #10921. *)
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_goal_event_missing" in
  let root = masc_root dir in
  Fs_compat.mkdir_p root;
  (* Intentionally do NOT create goal_events.jsonl. *)
  let summary = Telemetry_unified.summary_json ~masc_root:root () in
  let goal_summary = source_summary "goal_event" summary in
  Alcotest.(check int) "no goal events yet" 0
    (json_int_field "entry_count" goal_summary);
  Alcotest.(check string) "missing-but-optional surfaces as not_yet"
    "not_yet"
    (json_string_field "health" goal_summary);
  Alcotest.(check string) "stale_reason describes the not-yet state"
    "no_entries_yet"
    (json_string_field "stale_reason" goal_summary)

let test_tool_call_io_missing_still_reports_missing () =
  (* Counterpart to [test_goal_event_missing_reports_not_yet]: a non-optional
     source must NOT silently slide into [not_yet]. Tool_call_io is written by
     every keeper turn, so absence of its store is a real write-pipeline alarm.
     Locks in the asymmetry between the two health classifications. *)
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_tool_call_io_missing" in
  let root = masc_root dir in
  Fs_compat.mkdir_p root;
  (* Intentionally do NOT create tool_calls/. *)
  let summary = Telemetry_unified.summary_json ~masc_root:root () in
  let tool_summary = source_summary "tool_call_io" summary in
  Alcotest.(check string) "non-optional missing source stays loud"
    "missing"
    (json_string_field "health" tool_summary);
  Alcotest.(check string) "stale_reason names the missing store"
    "store_missing"
    (json_string_field "stale_reason" tool_summary)

let test_fixed_source_bad_store_type_is_observed () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_bad_fixed_source" in
  let root = masc_root dir in
  Fs_compat.mkdir_p root;
  let telemetry_path = Filename.concat root "telemetry" in
  Fs_compat.save_file telemetry_path "not a directory\n";
  let before = source_read_failure_metric "agent_event" "read_fixed_source_dir" in
  let entries =
    Telemetry_unified.read_unified ~masc_root:root
      ~sources:[ Telemetry_unified.Agent_event ] ()
  in
  Alcotest.(check int) "bad store reads as empty" 0 (List.length entries);
  Alcotest.(check (float 0.001)) "read failure counter increments"
    (before +. 1.0)
    (source_read_failure_metric "agent_event" "read_fixed_source_dir");
  let summary = Telemetry_unified.summary_json ~masc_root:root () in
  let agent_summary = source_summary "agent_event" summary in
  Alcotest.(check string) "bad store is an error, not empty"
    "error"
    (json_string_field "health" agent_summary);
  Alcotest.(check string) "stale reason is read failure"
    "read_failed"
    (json_string_field "stale_reason" agent_summary)

let test_keeper_discovery_bad_root_is_observed () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_bad_keeper_root" in
  let root = masc_root dir in
  Fs_compat.mkdir_p root;
  Fs_compat.save_file (Filename.concat root "keepers") "not a directory\n";
  let before =
    source_read_failure_metric "keeper_metric" "discover_keeper_metric_root"
  in
  let entries =
    Telemetry_unified.read_unified ~masc_root:root
      ~sources:[ Telemetry_unified.Keeper_metric ] ()
  in
  Alcotest.(check int) "bad keeper root reads as empty" 0 (List.length entries);
  Alcotest.(check (float 0.001)) "discovery failure counter increments"
    (before +. 1.0)
    (source_read_failure_metric "keeper_metric" "discover_keeper_metric_root")

let test_trajectory_parse_errors_are_aggregated_per_file () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_bad_trajectory_rows" in
  let root = masc_root dir in
  let trajectory_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p trajectory_dir;
  let path = Filename.concat trajectory_dir "trace-bad.jsonl" in
  Fs_compat.append_lines path
    (String.concat "\n"
       [
         "{not-json";
         Yojson.Safe.to_string
           (`Assoc
              [
                ("ts", `Float 2000.0);
                ("tool_name", `String "tool_execute");
              ]);
         "{still-not-json";
         "";
       ]);
  let before =
    source_read_failure_metric "trajectory_tool_call"
      "read_trajectory_file_parse"
  in
  let entries =
    Telemetry_unified.read_unified ~masc_root:root
      ~sources:[ Telemetry_unified.Trajectory_tool_call ] ()
  in
  Alcotest.(check int) "valid trajectory row still read" 1
    (List.length entries);
  Alcotest.(check (float 0.001)) "parse failures counted once per file"
    (before +. 1.0)
    (source_read_failure_metric "trajectory_tool_call"
       "read_trajectory_file_parse")

let test_summary_bad_trajectory_root_observed_once () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_bad_trajectory_root" in
  let root = masc_root dir in
  Fs_compat.mkdir_p root;
  Fs_compat.save_file (Filename.concat root "trajectories")
    "not a directory\n";
  let before_summary =
    source_read_failure_metric "trajectory_tool_call"
      "summary_trajectory_root"
  in
  let before_discover =
    source_read_failure_metric "trajectory_tool_call"
      "discover_trajectory_root"
  in
  let summary = Telemetry_unified.summary_json ~masc_root:root () in
  let trajectory_summary = source_summary "trajectory_tool_call" summary in
  Alcotest.(check string) "bad trajectory root is error"
    "error"
    (json_string_field "health" trajectory_summary);
  Alcotest.(check (float 0.001)) "summary root counted once"
    (before_summary +. 1.0)
    (source_read_failure_metric "trajectory_tool_call"
       "summary_trajectory_root");
  Alcotest.(check (float 0.001)) "discovery root not double-counted"
    before_discover
    (source_read_failure_metric "trajectory_tool_call"
       "discover_trajectory_root")

let test_summary_surfaces_coverage_gaps () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_summary_gap" in
  let root = masc_root dir in
  let labels =
    [
      ("source", "agent_event");
      ("producer", "telemetry_eio");
      ("dashboard_surface", "/api/v1/dashboard/telemetry");
      ("stale_reason", "append_failed");
    ]
  in
  let before =
    Otel_metric_store.metric_value_or_zero Otel_metric_store.metric_telemetry_coverage_gap
      ~labels ()
  in
  Telemetry_coverage_gap.record
    ~masc_root:root
    ~source:"agent_event"
    ~producer:"telemetry_eio"
    ~durable_store:(Filename.concat root "telemetry")
    ~dashboard_surface:"/api/v1/dashboard/telemetry"
    ~stale_reason:"append_failed"
    ~error:"disk full"
    ();
  Alcotest.(check (float 0.001))
    "coverage gap Otel_metric_store counter increments" (before +. 1.0)
    (Otel_metric_store.metric_value_or_zero Otel_metric_store.metric_telemetry_coverage_gap
       ~labels ());
  let json = Telemetry_unified.summary_json ~masc_root:root () in
  match json with
  | `Assoc fields ->
    let gaps =
      match List.assoc_opt "coverage_gaps" fields with
      | Some (`List values) -> values
      | _ -> Alcotest.fail "expected coverage_gaps"
    in
    Alcotest.(check int) "one coverage gap" 1 (List.length gaps);
    let source_summary =
      match List.assoc_opt "sources" fields with
      | Some (`List sources) ->
        List.find
          (fun source_json ->
            String.equal "agent_event"
              (json_string_field "source" source_json))
          sources
      | _ -> Alcotest.fail "expected sources"
    in
    Alcotest.(check string) "agent_event health" "coverage_gap"
      (json_string_field "health" source_summary);
    Alcotest.(check string) "agent_event stale reason" "append_failed"
      (json_string_field "stale_reason" source_summary)
  | _ -> Alcotest.fail "expected Assoc"

let test_coverage_gap_pressure_requires_errno () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let root = masc_root (tmpdir "telem_gap_errno") in
  let path = Filename.concat root "tokenfile.jsonl" in
  let record ~source ~error ?exn () =
    Telemetry_coverage_gap.record ~masc_root:root ~source
      ~producer:"telemetry_eio" ~durable_store:path
      ~dashboard_surface:"/api/v1/dashboard/telemetry"
      ~stale_reason:"append_failed" ~error ?exn ()
  in
  let missing = path ^ ": No such file or directory" in
  let disk = path ^ ": unable to append telemetry" in
  record ~source:"text_only" ~error:missing ();
  record ~source:"typed_errno" ~error:disk
    ~exn:(Unix.Unix_error (Unix.ENOSPC, "write", path)) ();
  let rows = Telemetry_coverage_gap.read_recent ~masc_root:root ~n:2 in
  let check_row source error_class error =
    let row = List.find (fun row -> json_string_field "source" row = source) rows in
    Alcotest.(check string) "error_class" error_class
      (json_string_field "error_class" row);
    Alcotest.(check string) "raw message unchanged" error
      (json_string_field "error" row)
  in
  check_row "text_only" "other" missing;
  check_row "typed_errno" "disk_exhaustion" disk

let test_summary_ignores_recovered_coverage_gap () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_summary_recovered_gap" in
  let root = masc_root dir in
  Telemetry_coverage_gap.record
    ~masc_root:root
    ~source:"tool_call_io"
    ~producer:"keeper_hooks_agent_core"
    ~durable_store:(Filename.concat root "tool_calls")
    ~dashboard_surface:"/api/v1/keepers/:name/tool-calls"
    ~stale_reason:"tool_call_io_append_failed"
    ~error:"old fd pressure"
    ();
  let recovered_ts = Unix.gettimeofday () +. 10.0 in
  write_jsonl
    (Dated_jsonl.Store.at (Dated_jsonl.Store.root_of_masc_dir root) Tool_calls)
    [
      `Assoc
        [
          ("ts", `Float recovered_ts);
          ("keeper", `String "alice");
          ("tool", `String "masc_status");
          ("success", `Bool true);
        ];
    ];
  let json = Telemetry_unified.summary_json ~masc_root:root () in
  let tool_summary = source_summary "tool_call_io" json in
  Alcotest.(check string) "recovered gap health" "ok"
    (json_string_field "health" tool_summary);
  Alcotest.(check string) "recovered gap stale reason cleared" ""
    (json_string_field "stale_reason" tool_summary);
  Alcotest.(check int) "historical gap count" 1
    (json_int_field "coverage_gap_count" tool_summary);
  Alcotest.(check int) "active gap count" 0
    (json_int_field "active_coverage_gap_count" tool_summary);
  match json with
  | `Assoc fields ->
    let gaps =
      match List.assoc_opt "coverage_gaps" fields with
      | Some (`List values) -> values
      | _ -> Alcotest.fail "expected coverage_gaps"
    in
    Alcotest.(check int) "historical gap retained" 1 (List.length gaps)
  | _ -> Alcotest.fail "expected Assoc"

let test_summary_counts_all_entries_beyond_recent_cap () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_summary_full_count" in
  let telemetry_location = root_store dir Telemetry in
  let telemetry_dir = Dated_jsonl.Store.dir telemetry_location in
  Fs_compat.mkdir_p telemetry_dir;
  write_raw_jsonl_rows telemetry_dir 10_050;
  let json = Telemetry_unified.summary_json ~masc_root:(masc_root dir) () in
  match json with
  | `Assoc fields ->
    let total = match List.assoc_opt "total_entries" fields with
      | Some (`Int n) -> n | _ -> -1 in
    Alcotest.(check int) "counts all rows, not read_recent cap" 10_050 total
  | _ -> Alcotest.fail "expected Assoc"

let test_replay_retention_lists_selected_sources () =
  let dir = tmpdir "telem_replay_retention" in
  let root = masc_root dir in
  let json =
    Telemetry_unified.replay_retention_json ~base_path:dir ~masc_root:root
      ~sources:[ Telemetry_unified.Agent_core_event; Telemetry_unified.Tool_metric ]
      ()
  in
  match json with
  | `Assoc fields ->
    Alcotest.(check string) "scope" "dashboard_telemetry_replay"
      (json_string_field "scope" json);
    Alcotest.(check string) "workspace root" root
      (json_string_field "workspace_root" json);
    let selected_sources =
      match List.assoc_opt "selected_sources" fields with
      | Some (`List values) ->
        List.map
          (function `String value -> value | _ -> Alcotest.fail "bad source")
          values
      | _ -> Alcotest.fail "expected selected_sources"
    in
    Alcotest.(check (list string)) "selected sources"
      [ "agent_core_event"; "tool_metric" ]
      selected_sources;
    let durable_stores =
      match List.assoc_opt "durable_stores" fields with
      | Some (`List values) -> values
      | _ -> Alcotest.fail "expected durable_stores"
    in
    Alcotest.(check int) "durable store count" 2 (List.length durable_stores);
    let agent_core_store =
      List.find
        (fun value ->
          String.equal "agent_core_event" (json_string_field "source" value))
        durable_stores
    in
    Alcotest.(check string) "agent_core durable store"
      (Filename.concat root "agent-core-events")
      (json_string_field "durable_store" agent_core_store);
    Alcotest.(check string) "agent_core dashboard surface"
      "/api/v1/dashboard/telemetry"
      (json_string_field "dashboard_surface" agent_core_store)
  | _ -> Alcotest.fail "expected Assoc"

(* ── Trajectory summary incremental cache ─────────── *)

let trajectory_row ~ts ~tool_name =
  Yojson.Safe.to_string
    (`Assoc
       [ ("ts", `Float ts)
       ; ("turn", `Int 1)
       ; ("tool_name", `String tool_name)
       ; ("args", `Assoc [])
       ; ("result", `String "ok")
       ])
  ^ "\n"

let thinking_row ~ts =
  Yojson.Safe.to_string
    (`Assoc
       [ ("type", `String "thinking")
       ; ("ts", `Float ts)
       ; ("content", `String "reasoning text")
       ])
  ^ "\n"

let test_fast_top_execution_receipts_and_trajectory_cutoff () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_fast_top_receipts_traj" in
  let root = masc_root dir in
  let store_root = Dated_jsonl.Store.root_of_masc_dir root in
  let write_receipt keeper iso trace_id =
    let loc = Dated_jsonl.Store.keeper store_root ~keeper Execution_receipts in
    Fs_compat.mkdir_p (Dated_jsonl.Store.dir loc);
    write_jsonl loc
      [ `Assoc
          [ ("recorded_at", `String iso)
          ; ("ended_at", `String iso)
          ; ("keeper_name", `String keeper)
          ; ("trace_id", `String trace_id)
          ; ("outcome", `String "completed")
          ] ]
  in
  write_receipt "ancient_keeper" "2025-12-31T00:00:01Z" "rcpt-0";
  write_receipt "old_keeper" "2026-01-01T00:00:01Z" "rcpt-1";
  write_receipt "mid_keeper" "2026-01-02T00:00:01Z" "rcpt-2";
  write_receipt "new_keeper" "2026-01-03T00:00:01Z" "rcpt-3";
  let page1 =
    Telemetry_unified.read_unified_result
      ~masc_root:root
      ~sources:[ Telemetry_unified.Execution_receipt ]
      ~limit:(Telemetry_unified.read_limit_of_int 1)
      ~offset:1
      ()
  in
  Alcotest.(check int) "offset=1 returns second newest receipt" 1 (List.length page1.entries);
  Alcotest.(check string) "second newest receipt is mid_keeper" "rcpt-2"
    (List.hd page1.entries |> json_string_field "trace_id");
  Alcotest.(check bool) "truncated when older receipts remain" true page1.truncated;
  let now = Unix.gettimeofday () in
  let old_dir = Filename.concat root "trajectories/old_keeper" in
  let new_dir = Filename.concat root "trajectories/new_keeper" in
  Fs_compat.mkdir_p old_dir;
  Fs_compat.mkdir_p new_dir;
  let old_trace = Filename.concat old_dir "trace-old.jsonl" in
  let new_trace = Filename.concat new_dir "trace-new.jsonl" in
  (* Include a malformed line in the stale file: if mtime cutoff skips reading
     [old_trace], the parse-error metric must not increment. *)
  Fs_compat.append_lines old_trace
    ("{not-json\n" ^ trajectory_row ~ts:(now -. 7200.0) ~tool_name:"old_tool");
  Unix.utimes old_trace (now -. 7200.0) (now -. 7200.0);
  Fs_compat.append_lines new_trace (trajectory_row ~ts:(now -. 10.0) ~tool_name:"new_tool_1");
  Fs_compat.append_lines new_trace (trajectory_row ~ts:(now -. 5.0) ~tool_name:"new_tool_2");
  let parse_failures_before =
    source_read_failure_metric "trajectory_tool_call" "read_trajectory_file_parse"
  in
  let traj =
    Telemetry_unified.read_unified_result
      ~masc_root:root
      ~sources:[ Telemetry_unified.Trajectory_tool_call ]
      ~limit:(Telemetry_unified.read_limit_of_int 1)
      ()
  in
  Alcotest.(check int) "top-1 trajectory returned" 1 (List.length traj.entries);
  Alcotest.(check string) "newest trajectory tool selected" "new_tool_2"
    (List.hd traj.entries |> json_string_field "tool_name");
  Alcotest.(check bool) "trajectory truncated when 2 newest rows exist" true traj.truncated;
  Alcotest.(check (float 0.001)) "stale trajectory file was skipped before parsing"
    parse_failures_before
    (source_read_failure_metric "trajectory_tool_call" "read_trajectory_file_parse")

(* The (count, latest_ts) summary must (a) count only tool-call rows,
   (b) pick appended rows up on the next call without any cache reset —
   the snapshot loop calls this every 2 s and must not re-parse the whole
   store — and (c) agree with a cold-cache recomputation. *)
let test_trajectory_summary_incremental () =
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let dir = tmpdir "telem_traj_summary_incr" in
  let root = masc_root dir in
  let keeper_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p keeper_dir;
  let trace = Filename.concat keeper_dir "trace-1.jsonl" in
  Fs_compat.append_lines trace (trajectory_row ~ts:100.0 ~tool_name:"tool_a");
  Fs_compat.append_lines trace (thinking_row ~ts:150.0);
  Fs_compat.append_lines trace (trajectory_row ~ts:200.0 ~tool_name:"tool_b");
  let count, latest =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "thinking rows excluded from count" 2 count;
  Alcotest.(check (option (float 0.001))) "latest ts from tool rows only"
    (Some 200.0) latest;
  (* Append behind the warm cache: the delta must be picked up without a
     reset (this is the property the 2 s snapshot loop depends on). *)
  Fs_compat.append_lines trace (trajectory_row ~ts:300.0 ~tool_name:"tool_c");
  let count2, latest2 =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "appended tool row visible without reset" 3 count2;
  Alcotest.(check (option (float 0.001))) "latest ts advanced" (Some 300.0) latest2;
  (* Cold cache must agree with the warm incremental result. *)
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let count3, latest3 =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "cold recomputation agrees" count2 count3;
  Alcotest.(check (option (float 0.001))) "cold latest agrees" latest2 latest3


(* The table above is what makes the trajectory read incremental, and it
   lived only in process memory: every boot re-read the whole store (654MB on
   2026-08-29), which is why telemetry_summary's first call after a restart
   was the heavy one -- 23 of 28 heavy-refresh warnings that day landed
   within five minutes of one of the 24 bootstraps.
   [reset_trajectory_summary_cache_for_testing] stands in for the restart:
   it is exactly the state a fresh process has. *)
let test_trajectory_summary_cache_survives_a_restart () =
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let dir = tmpdir "telem_traj_persist" in
  let root = masc_root dir in
  let keeper_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p keeper_dir;
  let trace = Filename.concat keeper_dir "trace-1.jsonl" in
  Fs_compat.append_lines trace (trajectory_row ~ts:100.0 ~tool_name:"tool_a");
  Fs_compat.append_lines trace (trajectory_row ~ts:200.0 ~tool_name:"tool_b");
  let warm, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "warm count" 2 warm;
  let cache_file = Filename.concat dir "trajectory-cache.json" in
  (match Telemetry_unified.save_trajectory_summary_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "save failed: %s" detail);
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  (match Telemetry_unified.load_trajectory_summary_cache ~path:cache_file with
   | Ok rows -> Alcotest.(check bool) "rows restored" true (rows >= 1)
   | Error detail -> Alcotest.failf "load failed: %s" detail);
  (* Growth behind a restored boundary still has to be read: the row is a
     boundary claim, not a count the store no longer has. *)
  Fs_compat.append_lines trace (trajectory_row ~ts:300.0 ~tool_name:"tool_c");
  let after, latest =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "growth behind a restored boundary is counted" 3 after;
  Alcotest.(check (option (float 0.001))) "and latest advances" (Some 300.0)
    latest

(* The test above would pass on a load that installed nothing: recounting
   returns the same number. This one edits the saved tool_calls to a value
   the file cannot produce while leaving its boundary alone, so a count that
   still matches the file proves the load did nothing. It is also the honest
   shape of the risk: a matching boundary is trusted, and the size check is
   the only thing between a stale row and a wrong number. *)
let test_a_restored_trajectory_row_is_actually_used () =
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let dir = tmpdir "telem_traj_consumed" in
  let root = masc_root dir in
  let keeper_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p keeper_dir;
  let trace = Filename.concat keeper_dir "trace-1.jsonl" in
  Fs_compat.append_lines trace (trajectory_row ~ts:100.0 ~tool_name:"tool_a");
  let warm, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "warm count" 1 warm;
  let cache_file = Filename.concat dir "trajectory-cache.json" in
  (match Telemetry_unified.save_trajectory_summary_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "save failed: %s" detail);
  let saved = Fs_compat.load_file cache_file in
  let replace_first ~needle ~replacement haystack =
    let nlen = String.length needle and hlen = String.length haystack in
    let rec scan i =
      if i + nlen > hlen
      then haystack
      else if String.equal (String.sub haystack i nlen) needle
      then
        String.sub haystack 0 i
        ^ replacement
        ^ String.sub haystack (i + nlen) (hlen - i - nlen)
      else scan (i + 1)
    in
    scan 0
  in
  let tampered =
    replace_first ~needle:"\"tool_calls\":1" ~replacement:"\"tool_calls\":77"
      saved
  in
  Alcotest.(check bool) "the fixture edited the saved count" true
    (not (String.equal tampered saved));
  Fs_compat.save_file cache_file tampered;
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  (match Telemetry_unified.load_trajectory_summary_cache ~path:cache_file with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "load failed: %s" detail);
  let after, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "the restored row is the one that answers" 77 after

(* Absent and unreadable cache files are the cold path, which is correct --
   just slower. Neither may break a count. *)
let test_missing_and_corrupt_trajectory_cache_are_survivable () =
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let dir = tmpdir "telem_traj_absent" in
  let root = masc_root dir in
  let keeper_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p keeper_dir;
  let trace = Filename.concat keeper_dir "trace-1.jsonl" in
  Fs_compat.append_lines trace (trajectory_row ~ts:100.0 ~tool_name:"tool_a");
  (match
     Telemetry_unified.load_trajectory_summary_cache
       ~path:(Filename.concat dir "absent.json")
   with
   | Ok rows -> Alcotest.(check int) "a missing cache restores nothing" 0 rows
   | Error detail -> Alcotest.failf "a missing cache must not error: %s" detail);
  let count, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "and the count is exact" 1 count;
  let corrupt = Filename.concat dir "corrupt.json" in
  Fs_compat.save_file corrupt "{not json";
  (match Telemetry_unified.load_trajectory_summary_cache ~path:corrupt with
   | Ok _ -> Alcotest.fail "a corrupt cache must report the failure"
   | Error _ -> ());
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let count2, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "a corrupt cache leaves counting correct" 1 count2

let trajectory_rescan_metric () =
  Otel_metric_store.metric_value_or_zero
    Otel_metric_store.metric_telemetry_cache_rescans
    ~labels:[ ("store", "trajectories") ]
    ()

let replace_trajectory_via_rename path content =
  let tmp = path ^ ".replace-tmp" in
  Out_channel.with_open_bin tmp (fun oc -> output_string oc content);
  Sys.rename tmp path

let trajectory_cache_version_and_paths cache_file =
  match Yojson.Safe.from_file cache_file with
  | `Assoc fields ->
    let version =
      match List.assoc_opt "version" fields with
      | Some (`Int v) -> v
      | _ -> Alcotest.fail "expected integer version field"
    in
    let paths =
      match List.assoc_opt "rows" fields with
      | Some (`List rows) ->
        List.map
          (function
            | `Assoc row ->
              (match List.assoc_opt "path" row with
               | Some (`String p) -> p
               | _ -> Alcotest.fail "expected string path field")
            | _ -> Alcotest.fail "expected row object")
          rows
      | _ -> Alcotest.fail "expected rows list"
    in
    version, paths
  | _ -> Alcotest.fail "expected versioned trajectory cache object"

let test_trajectory_inode_replacement_rescans_even_when_larger () =
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let dir = tmpdir "telem_traj_inode_replace" in
  let root = masc_root dir in
  let keeper_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p keeper_dir;
  let trace = Filename.concat keeper_dir "trace-1.jsonl" in
  Fs_compat.append_lines trace (trajectory_row ~ts:100.0 ~tool_name:"tool_a");
  Fs_compat.append_lines trace (trajectory_row ~ts:200.0 ~tool_name:"tool_b");
  let warm, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "warm count" 2 warm;
  let st1 = Unix.stat trace in
  let rescans_before = trajectory_rescan_metric () in
  let larger_one_row =
    trajectory_row ~ts:500.0
      ~tool_name:"tool_replacement_with_a_much_longer_name_so_file_grows_beyond_prior_boundary_padding_bytes"
  in
  replace_trajectory_via_rename trace larger_one_row;
  let st2 = Unix.stat trace in
  Alcotest.(check bool) "inode changed" true (st2.Unix.st_ino <> st1.Unix.st_ino);
  Alcotest.(check bool) "replacement grew" true (st2.Unix.st_size > st1.Unix.st_size);
  let after_in_memory, latest =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "in-memory cache rescans replaced larger file" 1
    after_in_memory;
  Alcotest.(check (option (float 0.001))) "latest ts reflects replacement"
    (Some 500.0) latest;
  let rescans_after_mem = trajectory_rescan_metric () in
  Alcotest.(check bool) "rescan metric incremented for replaced inode" true
    (rescans_after_mem >= rescans_before +. 1.0);
  let cache_file = Filename.concat dir "trajectory-cache.json" in
  (match Telemetry_unified.save_trajectory_summary_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "save failed: %s" detail);
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  (match Telemetry_unified.load_trajectory_summary_cache ~path:cache_file with
   | Ok rows -> Alcotest.(check int) "saved row restored" 1 rows
   | Error detail -> Alcotest.failf "load failed: %s" detail);
  let larger_two_rows =
    trajectory_row ~ts:600.0
      ~tool_name:"tool_second_replacement_row_one_padding_to_exceed_prior_boundary_size"
    ^ trajectory_row ~ts:700.0
        ~tool_name:"tool_second_replacement_row_two_padding_to_exceed_prior_boundary_size"
  in
  replace_trajectory_via_rename trace larger_two_rows;
  let st3 = Unix.stat trace in
  Alcotest.(check bool) "second inode changed" true
    (st3.Unix.st_ino <> st2.Unix.st_ino);
  Alcotest.(check bool) "second replacement grew" true
    (st3.Unix.st_size > st2.Unix.st_size);
  let after_restore, latest2 =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "restored cache rescans replaced larger file" 2
    after_restore;
  Alcotest.(check (option (float 0.001))) "latest ts reflects second replacement"
    (Some 700.0) latest2;
  Alcotest.(check bool) "rescan metric incremented after restore" true
    (trajectory_rescan_metric () >= rescans_after_mem +. 1.0)

let test_trajectory_cache_prunes_deleted_rows_and_writes_0600 () =
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let dir = tmpdir "telem_traj_prune" in
  let root = masc_root dir in
  let keeper_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p keeper_dir;
  let live = Filename.concat keeper_dir "trace-live.jsonl" in
  let dead = Filename.concat keeper_dir "trace-dead.jsonl" in
  Fs_compat.append_lines live (trajectory_row ~ts:100.0 ~tool_name:"tool_live");
  Fs_compat.append_lines dead (trajectory_row ~ts:200.0 ~tool_name:"tool_dead");
  let warm, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "warm count across both files" 2 warm;
  let cache_file = Filename.concat dir "trajectory-cache.json" in
  (match Telemetry_unified.save_trajectory_summary_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "save failed: %s" detail);
  Alcotest.(check int) "saved cache has mode 0o600" 0o600
    ((Unix.stat cache_file).Unix.st_perm land 0o777);
  let version, saved_paths = trajectory_cache_version_and_paths cache_file in
  Alcotest.(check int) "cache version is 2" 2 version;
  Alcotest.(check int) "both files saved while present" 2 (List.length saved_paths);
  Sys.remove dead;
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  (match Telemetry_unified.load_trajectory_summary_cache ~path:cache_file with
   | Ok rows -> Alcotest.(check int) "deleted row pruned on load" 1 rows
   | Error detail -> Alcotest.failf "load failed: %s" detail);
  let dead2 = Filename.concat keeper_dir "trace-dead2.jsonl" in
  Fs_compat.append_lines dead2 (trajectory_row ~ts:300.0 ~tool_name:"tool_dead2");
  let warm2, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "warm count includes live and dead2" 2 warm2;
  Sys.remove dead2;
  let cache_file2 = Filename.concat dir "trajectory-cache-pruned.json" in
  (match Telemetry_unified.save_trajectory_summary_cache ~path:cache_file2 with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "save pruned failed: %s" detail);
  Alcotest.(check int) "pruned cache has mode 0o600" 0o600
    ((Unix.stat cache_file2).Unix.st_perm land 0o777);
  let version2, saved_paths2 = trajectory_cache_version_and_paths cache_file2 in
  Alcotest.(check int) "pruned cache version is 2" 2 version2;
  Alcotest.(check (list string)) "deleted row pruned on save" [ live ] saved_paths2;
  let legacy = Filename.concat dir "legacy-trajectory-cache.json" in
  let st = Unix.stat live in
  let legacy_json =
    `List
      [ `Assoc
          [ "path", `String live
          ; "boundary", `Int st.Unix.st_size
          ; "tool_calls", `Int 99
          ]
      ]
  in
  Fs_compat.save_file legacy (Yojson.Safe.to_string legacy_json);
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  (match Telemetry_unified.load_trajectory_summary_cache ~path:legacy with
   | Ok rows -> Alcotest.(check int) "unversioned cache misses cleanly" 0 rows
   | Error detail -> Alcotest.failf "legacy load failed: %s" detail);
  let count_after_legacy, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "live file recomputed after legacy miss" 1
    count_after_legacy

let trajectory_cache_rows_by_path cache_file =
  match Yojson.Safe.from_file cache_file with
  | `Assoc fields ->
    (match List.assoc_opt "rows" fields with
     | Some (`List rows) ->
       List.map
         (function
           | `Assoc row ->
             let path =
               match List.assoc_opt "path" row with
               | Some (`String p) -> p
               | _ -> Alcotest.fail "expected string path field"
             in
             path, row
           | _ -> Alcotest.fail "expected row object")
         rows
     | _ -> Alcotest.fail "expected rows list")
  | _ -> Alcotest.fail "expected versioned trajectory cache object"

let test_save_trajectory_cache_merges_untouched_disk_rows_and_prunes_deleted () =
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let dir_disk = tmpdir "telem_traj_merge_disk" in
  let dir_mem = tmpdir "telem_traj_merge_mem" in
  let root_disk = masc_root dir_disk in
  let root_mem = masc_root dir_mem in
  let bob_dir = Filename.concat root_disk "trajectories/bob" in
  let charlie_dir = Filename.concat root_disk "trajectories/charlie" in
  let alice_dir = Filename.concat root_mem "trajectories/alice" in
  Fs_compat.mkdir_p bob_dir;
  Fs_compat.mkdir_p charlie_dir;
  Fs_compat.mkdir_p alice_dir;
  let bob_trace = Filename.concat bob_dir "trace-bob.jsonl" in
  let charlie_trace = Filename.concat charlie_dir "trace-charlie.jsonl" in
  let alice_trace = Filename.concat alice_dir "trace-alice.jsonl" in
  Fs_compat.append_lines bob_trace (trajectory_row ~ts:100.0 ~tool_name:"tool_bob");
  Fs_compat.append_lines charlie_trace (trajectory_row ~ts:150.0 ~tool_name:"tool_charlie");
  Fs_compat.append_lines alice_trace (trajectory_row ~ts:200.0 ~tool_name:"tool_alice_1");
  let cache_file = Filename.concat dir_disk "trajectory-cache.json" in
  let warm_disk, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root_disk
  in
  Alcotest.(check int) "warm disk keepers count" 2 warm_disk;
  (match Telemetry_unified.save_trajectory_summary_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "initial save failed: %s" detail);
  (* Also seed a stale disk row for alice so we confirm memory wins on overlap. *)
  let alice_st = Unix.stat alice_trace in
  let seeded_json =
    match Yojson.Safe.from_file cache_file with
    | `Assoc fields ->
      let rows =
        match List.assoc_opt "rows" fields with
        | Some (`List rows) -> rows
        | _ -> Alcotest.fail "expected rows list"
      in
      let stale_alice =
        `Assoc
          [ "path", `String alice_trace
          ; "dev", `Int alice_st.Unix.st_dev
          ; "ino", `Int alice_st.Unix.st_ino
          ; "boundary", `Int alice_st.Unix.st_size
          ; "tool_calls", `Int 99
          ; "latest_ts", `Float 199.0
          ]
      in
      `Assoc
        (List.map
           (fun (k, v) -> if String.equal k "rows" then k, `List (stale_alice :: rows) else k, v)
           fields)
    | _ -> Alcotest.fail "expected versioned trajectory cache object"
  in
  Fs_compat.save_file cache_file (Yojson.Safe.to_string seeded_json);
  Sys.remove charlie_trace;
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let warm_mem, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root_mem
  in
  Alcotest.(check int) "warm memory keeper count" 1 warm_mem;
  (match Telemetry_unified.save_trajectory_summary_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "merged save failed: %s" detail);
  let version, saved_paths = trajectory_cache_version_and_paths cache_file in
  Alcotest.(check int) "cache version stays 2" 2 version;
  Alcotest.(check (list string))
    "untouched live disk row preserved, deleted row pruned, memory row included"
    (List.sort String.compare [ alice_trace; bob_trace ])
    (List.sort String.compare saved_paths);
  let rows_by_path = trajectory_cache_rows_by_path cache_file in
  let alice_row = List.assoc alice_trace rows_by_path in
  let alice_calls =
    match List.assoc_opt "tool_calls" alice_row with
    | Some (`Int n) -> n
    | _ -> Alcotest.fail "expected int tool_calls for alice"
  in
  Alcotest.(check int) "in-memory row wins over stale disk row" 1 alice_calls;
  let has_finite_float row key =
    match List.assoc_opt key row with
    | Some (`Float f) -> Float.is_finite f
    | Some (`Int _) -> true
    | Some _ | None -> false
  in
  Alcotest.(check bool) "alice row persists mtime" true (has_finite_float alice_row "mtime");
  Alcotest.(check bool) "alice row persists ctime" true (has_finite_float alice_row "ctime")

let test_restored_trajectory_row_rescans_on_same_size_mtime_change () =
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  let dir = tmpdir "telem_traj_mtime_rescan" in
  let root = masc_root dir in
  let keeper_dir = Filename.concat root "trajectories/alice" in
  Fs_compat.mkdir_p keeper_dir;
  let trace = Filename.concat keeper_dir "trace-1.jsonl" in
  Fs_compat.append_lines trace (trajectory_row ~ts:100.0 ~tool_name:"tool_a");
  let warm, _ =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "warm count" 1 warm;
  let cache_file = Filename.concat dir "trajectory-cache.json" in
  (match Telemetry_unified.save_trajectory_summary_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "save failed: %s" detail);
  (* Tamper the saved count so a stale restored hit would return 77 instead of 1. *)
  let tampered_json =
    match Yojson.Safe.from_file cache_file with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (k, v) ->
              if not (String.equal k "rows")
              then k, v
              else (
                match v with
                | `List rows ->
                  k,
                  `List
                    (List.map
                       (function
                         | `Assoc row ->
                           `Assoc
                             (List.map
                                (fun (rk, rv) ->
                                   if String.equal rk "tool_calls" then rk, `Int 77 else rk, rv)
                                row)
                         | other -> other)
                       rows)
                | other -> k, other))
           fields)
    | _ -> Alcotest.fail "expected versioned trajectory cache object"
  in
  Fs_compat.save_file cache_file (Yojson.Safe.to_string tampered_json);
  let st_before = Unix.stat trace in
  let shifted = st_before.Unix.st_mtime +. 5.0 in
  Unix.utimes trace shifted shifted;
  let st_after = Unix.stat trace in
  Alcotest.(check int) "same dev" st_before.Unix.st_dev st_after.Unix.st_dev;
  Alcotest.(check int) "same ino" st_before.Unix.st_ino st_after.Unix.st_ino;
  Alcotest.(check int) "exact same byte length" st_before.Unix.st_size st_after.Unix.st_size;
  Alcotest.(check bool) "mtime changed" true
    (not (Float.equal st_before.Unix.st_mtime st_after.Unix.st_mtime));
  Telemetry_unified.For_testing.reset_trajectory_summary_cache_for_testing ();
  (match Telemetry_unified.load_trajectory_summary_cache ~path:cache_file with
   | Ok rows -> Alcotest.(check int) "restored row loaded" 1 rows
   | Error detail -> Alcotest.failf "load failed: %s" detail);
  let rescans_before = trajectory_rescan_metric () in
  let after, latest =
    Telemetry_unified.For_testing.trajectory_tool_call_summary_stats
      ~masc_root:root
  in
  Alcotest.(check int) "same-size mtime change triggers rescan" 1 after;
  Alcotest.(check (option (float 0.001))) "latest ts recomputed" (Some 100.0) latest;
  Alcotest.(check bool) "rescan metric incremented" true
    (trajectory_rescan_metric () >= rescans_before +. 1.0)

(* ── Runner ──────────────────────────────────────── *)

let test_summary_policy_deadline_and_failed_read_recovery () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir "telem_summary_observation" in
  let root = masc_root dir in
  Fs_compat.mkdir_p root;
  let now = 1_800_000_000.0 in
  let observe now = Telemetry_unified.observe_summary ~now ~masc_root:root () in
  let empty = observe now in
  Alcotest.(check (option (float 0.0))) "missing stores have no healthy clock" None
    empty.next_change_at_unix;
  Alcotest.(check bool) "missing stores are observed, not a failed read" false empty.read_failed;
  let since = now -. Telemetry_unified.source_freshness_slo_s Goal_event +. 1.0 in
  Fs_compat.append_lines (Filename.concat root "goal_events.jsonl")
    (Yojson.Safe.to_string (`Assoc ["ts", `Float since; "event", `String "verified"]) ^ "\n");
  let fresh = observe now in
  let deadline = match fresh.next_change_at_unix with
    | Some at -> at | None -> Alcotest.fail "a real fresh source lost its policy deadline" in
  Alcotest.(check string) "actual current goal row is fresh" "ok"
    (json_string_field "health" (source_summary "goal_event" fresh.json));
  let expired = observe deadline in
  Alcotest.(check string) "that deadline changes the real summary" "stale"
    (json_string_field "health" (source_summary "goal_event" expired.json));
  Alcotest.(check (option (float 0.0))) "stale rows do not create a display-age cadence"
    None expired.next_change_at_unix;
  let unreadable = Filename.concat root "telemetry" in
  Fs_compat.save_file unreadable "a store directory was replaced by a file\n";
  Alcotest.(check bool) "a real invalid source retains failed-read debt" true
    (observe deadline).read_failed;
  Unix.unlink unreadable;
  Alcotest.(check bool) "a current read consumes recovered source debt" false
    (observe deadline).read_failed
;;

let () =
  Alcotest.run "telemetry_unified"
    [
      ( "source",
        [
          Alcotest.test_case "roundtrip" `Quick test_source_roundtrip;
          Alcotest.test_case "unknown" `Quick test_source_of_string_unknown;
        ] );
      ( "read",
        [
          Alcotest.test_case "empty base" `Quick test_empty_returns_empty;
          Alcotest.test_case "agent events" `Quick test_agent_event_source;
          Alcotest.test_case "agent_core events + scope filter" `Quick
            test_agent_core_event_source_and_scope_filter;
          Alcotest.test_case "agent tool_called scope promotion" `Quick
            test_keeper_tool_called_scope_promoted_for_filters;
          Alcotest.test_case "dedupe shadow agent tool_called" `Quick
            test_shadow_keeper_tool_called_deduped_from_unified_view;
          Alcotest.test_case "distinct calls in the old window both survive"
            `Quick test_distinct_calls_within_the_old_window_are_both_kept;
          Alcotest.test_case "agent event without execution_id is kept" `Quick
            test_agent_event_without_execution_id_is_kept;
          Alcotest.test_case "keeper metrics" `Quick test_keeper_metrics_per_keeper;
          Alcotest.test_case "keeper metrics fast path keeps noisy top n" `Quick
            test_keeper_metrics_fast_path_preserves_noisy_keeper_top_n;
          Alcotest.test_case "keeper metrics fast path marker" `Quick
            test_keeper_metrics_fast_path_sets_truncated_with_marker;
          Alcotest.test_case "sorted newest first" `Quick test_sorted_newest_first;
          Alcotest.test_case "n limits output" `Quick test_n_limits_output;
          Alcotest.test_case "offset windows final page" `Quick
            test_offset_windows_final_page;
          Alcotest.test_case "time window reports total before limit" `Quick
            test_time_window_reports_total_before_limit;
          Alcotest.test_case "time window reads matching day files" `Quick
            test_time_window_reads_matching_day_files;
          Alcotest.test_case "time window n=0 is bounded" `Quick
            test_time_window_n_zero_is_bounded;
          Alcotest.test_case "n=0 no-window returns bounded (not full scan)"
            `Quick test_n_zero_no_window_returns_bounded;
          Alcotest.test_case "read_limit has no unbounded form" `Quick
            test_read_limit_has_no_unbounded_form;
          Alcotest.test_case "trajectory and receipts" `Quick
            test_read_unified_reads_trajectory_and_execution_receipts;
          Alcotest.test_case "fast-top execution receipts and trajectory cutoff" `Quick
            test_fast_top_execution_receipts_and_trajectory_cutoff;
          Alcotest.test_case "runtime contract scope filter" `Quick
            test_scope_filter_matches_runtime_contract_fields;
          Alcotest.test_case "goal events" `Quick
            test_goal_event_source_and_summary;
          Alcotest.test_case "fixed source bad store type is observed" `Quick
            test_fixed_source_bad_store_type_is_observed;
          Alcotest.test_case "keeper discovery bad root is observed" `Quick
            test_keeper_discovery_bad_root_is_observed;
          Alcotest.test_case "trajectory parse failures are aggregated"
            `Quick
            test_trajectory_parse_errors_are_aggregated_per_file;
        ] );
      ( "summary",
        [
          Alcotest.test_case "source deadline and failed-read recovery" `Quick
            test_summary_policy_deadline_and_failed_read_recovery;
          Alcotest.test_case "empty" `Quick test_summary_empty;
          Alcotest.test_case "with data" `Quick test_summary_with_data;
          Alcotest.test_case "includes freshness metadata" `Quick
            test_summary_includes_freshness_metadata;
          Alcotest.test_case "keeper metric freshness tracks runtime cadence"
            `Quick
            test_keeper_metric_summary_freshness_tracks_runtime_cadence;
          Alcotest.test_case "active Keeper metric producer stays healthy"
            `Quick
            test_keeper_metric_summary_stays_healthy_while_producer_active;
          Alcotest.test_case "tool_metric surface points to raw metrics" `Quick
            test_summary_tool_metric_surface_points_to_raw_metrics;
          Alcotest.test_case "includes trajectory and execution receipt sources"
            `Quick
            test_summary_includes_trajectory_and_execution_receipt_sources;
          Alcotest.test_case "surfaces coverage gaps" `Quick
            test_summary_surfaces_coverage_gaps;
          Alcotest.test_case "coverage gap pressure requires errno" `Quick
            test_coverage_gap_pressure_requires_errno;
          Alcotest.test_case "ignores recovered coverage gaps" `Quick
            test_summary_ignores_recovered_coverage_gap;
          Alcotest.test_case "goal_event missing reports not_yet" `Quick
            test_goal_event_missing_reports_not_yet;
          Alcotest.test_case "goal_event summary cache tracks append, rewrite, and removal"
            `Quick
            test_goal_event_summary_cache_tracks_append_rewrite_and_removal;
          Alcotest.test_case "tool_call_io missing stays missing" `Quick
            test_tool_call_io_missing_still_reports_missing;
          Alcotest.test_case "bad trajectory root observed once" `Quick
            test_summary_bad_trajectory_root_observed_once;
          Alcotest.test_case "counts all rows beyond recent cap" `Quick
            test_summary_counts_all_entries_beyond_recent_cap;
          Alcotest.test_case "trajectory summary cache is incremental" `Quick
            test_trajectory_summary_incremental;
          Alcotest.test_case "trajectory cache survives a restart" `Quick
            test_trajectory_summary_cache_survives_a_restart;
          Alcotest.test_case "a restored trajectory row is actually used" `Quick
            test_a_restored_trajectory_row_is_actually_used;
          Alcotest.test_case "missing and corrupt trajectory caches survive"
            `Quick test_missing_and_corrupt_trajectory_cache_are_survivable;
          Alcotest.test_case
            "trajectory inode replacement rescans even when larger"
            `Quick test_trajectory_inode_replacement_rescans_even_when_larger;
          Alcotest.test_case
            "trajectory cache prunes deleted rows and writes 0o600"
            `Quick test_trajectory_cache_prunes_deleted_rows_and_writes_0600;
          Alcotest.test_case
            "save trajectory cache merges untouched disk rows and prunes deleted"
            `Quick
            test_save_trajectory_cache_merges_untouched_disk_rows_and_prunes_deleted;
          Alcotest.test_case
            "restored trajectory row rescans on same-size mtime change"
            `Quick
            test_restored_trajectory_row_rescans_on_same_size_mtime_change;
          Alcotest.test_case "replay retention selected sources" `Quick
            test_replay_retention_lists_selected_sources;
        ] );
    ]
