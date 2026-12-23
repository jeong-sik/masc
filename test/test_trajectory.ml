(** Unit tests for Trajectory module — JSONL trajectory logging. *)

open Masc

let record_accepted acc entry =
  match Trajectory.record_entry acc entry with
  | Trajectory.Recorded -> ()
  | Trajectory.Recorder_closed -> Alcotest.fail "recording unexpectedly closed"

let finalize_durable acc outcome =
  match Trajectory.finalize acc outcome with
  | Trajectory.Finalized trajectory -> trajectory
  | Trajectory.Finalization_pending state ->
    Alcotest.failf "finalization not durable: %s" (Trajectory_buffer.outcome_label state)

let flush_durable acc =
  match Trajectory.flush_pending acc with
  | Trajectory_buffer.Flushed _ -> ()
  | state -> Alcotest.failf "append not durable: %s" (Trajectory_buffer.outcome_label state)

let () =
  (* Ensure RNG is initialized for any code that may need it *)
  ignore (Unix.gettimeofday ())

(* ================================================================ *)
(* Test: gate_decision types                                         *)
(* ================================================================ *)

let test_gate_decision_pass () =
  match Trajectory.Pass with
  | Trajectory.Pass -> ()
  | Trajectory.Reject _ -> Alcotest.fail "Expected Pass"

let test_gate_decision_reject () =
  match Trajectory.Reject "test reason" with
  | Trajectory.Reject reason ->
      Alcotest.(check string) "reject reason" "test reason" reason
  | Trajectory.Pass -> Alcotest.fail "Expected Reject"

(* ================================================================ *)
(* Test: create_accumulator and basic state                          *)
(* ================================================================ *)

let with_tmpdir f =
  let dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "test_trajectory_%d" (Random.int 100000)) in
  (try Unix.mkdir dir 0o755 with _ -> ());
  Fun.protect ~finally:(fun () ->
    (* Best effort cleanup *)
    Fs_compat.remove_tree dir
  ) (fun () -> f dir)

let test_create_accumulator () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-001" () in
    Alcotest.(check int) "initial turn" 0 acc.Trajectory.turn;
    Alcotest.(check int) "initial entries" 0 (List.length acc.Trajectory.entries))

(* ================================================================ *)
(* Test: record_entry updates accumulator                            *)
(* ================================================================ *)

let test_record_entry () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-002" () in
    let entry : Trajectory.tool_call_entry = {
      ts = 1000.0;
      ts_iso = "2026-01-01T00:00:00Z";
      turn = 1;
      round = 0;
      tool_name = "tool_execute";
      args_json = "{\"command\": \"pwd\"}";
      gate_decision = Trajectory.Pass;
      result = Some "/home/test";
      duration_ms = 50;
      error = None;
      execution_id = Some "exec-1000-0001";
    } in
    record_accepted acc entry;
    Alcotest.(check int) "entries count" 1 (List.length acc.Trajectory.entries);
    ())

let test_structurally_redacted_tool_arguments_persist_without_secrets () =
  with_tmpdir (fun masc_root ->
    let keeper_name = "redaction-fixture" and trace_id = "redaction-trace" in
    let input = `Assoc
      [ "token_hash_prefix", `String "sk-synthetic-trajectory-credential"
      ; "credential_file", `String "/fixture/credentials.toml"
      ; "token", `String "opaque-listed-key-credential"
      ; "correlation", `Assoc [ "token_hash_prefix", `String "9c723fa1" ]
      ] in
    (* The MCP and Keeper trajectory producers use this direct structural
       path, without the tool-preview wrappers' later pattern pass. *)
    let args_json = input |> Observability_redact.redact_json_value
      |> Yojson.Safe.to_string in
    let entry : Trajectory.tool_call_entry =
      { ts = 1000.0; ts_iso = "2026-01-01T00:00:00Z"; turn = 1; round = 0
      ; tool_name = "probe"; args_json; gate_decision = Trajectory.Pass
      ; result = Some "ok"; duration_ms = 0; error = None; execution_id = None
      } in
    Trajectory.append_entry ~masc_root ~keeper_name ~trace_id entry;
    let raw = In_channel.with_open_bin
      (Trajectory.trajectory_path masc_root keeper_name trace_id)
      In_channel.input_all in
    List.iter (fun secret ->
      Alcotest.(check bool) "no credential persisted in JSONL" false
        (String_util.contains_substring raw secret))
      [ "sk-synthetic-trajectory-credential"; "opaque-listed-key-credential" ];
    match Trajectory.read_entries ~masc_root ~keeper_name ~trace_id with
    | [ persisted ] ->
      Alcotest.(check string) "metadata and scalar shape survive persistence"
        {|{"token_hash_prefix":"[REDACTED]","credential_file":"/fixture/credentials.toml","token":"[REDACTED]","correlation":{"token_hash_prefix":"9c723fa1"}}|}
        persisted.args_json
    | entries -> Alcotest.failf "expected one persisted call, got %d" (List.length entries))

(* ================================================================ *)
(* Test: increment_turn                                              *)
(* ================================================================ *)

let test_increment_turn () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-005" () in
    Alcotest.(check int) "turn 0" 0 acc.Trajectory.turn;
    Trajectory.increment_turn acc;
    Alcotest.(check int) "turn 1" 1 acc.Trajectory.turn;
    Trajectory.increment_turn acc;
    Alcotest.(check int) "turn 2" 2 acc.Trajectory.turn)

let test_set_turn_adopts_runtime_turn () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-005b" () in
    Alcotest.(check int) "turn starts at 0" 0 acc.Trajectory.turn;
    (* The runtime numbers turns itself; the accumulator adopts that number
       so tool-call entries land on the same turn as the reasoning entries
       the transcript joins them with. *)
    Trajectory.set_turn acc 7;
    Alcotest.(check int) "adopts runtime turn" 7 acc.Trajectory.turn;
    (* Monotonic: a stale or repeated lower number must not rewind the
       counter, which would make calls_in_current_turn recount an earlier
       turn's rounds. *)
    Trajectory.set_turn acc 3;
    Alcotest.(check int) "lower turn is ignored" 7 acc.Trajectory.turn;
    Trajectory.set_turn acc 7;
    Alcotest.(check int) "same turn is a no-op" 7 acc.Trajectory.turn)

(* ================================================================ *)
(* Test: finalize creates trajectory record                          *)
(* ================================================================ *)

let test_finalize () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-006" () in
    Trajectory.increment_turn acc;
    let entry : Trajectory.tool_call_entry = {
      ts = 1000.0; ts_iso = "2026-01-01T00:00:00Z";
      turn = 1; round = 0;
      tool_name = "tool_execute"; args_json = "{}";
      gate_decision = Trajectory.Pass;
      result = Some "ok"; duration_ms = 100;
      error = None;
      execution_id = None;
    } in
    record_accepted acc entry;
    let traj = finalize_durable acc Trajectory.Completed in
    Alcotest.(check int) "total turns" 1 traj.Trajectory.total_turns;
    Alcotest.(check int) "total calls" 1 traj.Trajectory.total_tool_calls;
    Alcotest.(check string) "trace_id" "trace-006" traj.Trajectory.trace_id)

(* ================================================================ *)
(* Test: outcome_to_string                                           *)
(* ================================================================ *)

let test_outcome_to_string () =
  Alcotest.(check string) "completed" "completed"
    (Trajectory.outcome_to_string Trajectory.Completed);
  Alcotest.(check string) "failed" "failed: oops"
    (Trajectory.outcome_to_string (Trajectory.Failed "oops"));
  Alcotest.(check string) "gated" "gated: blocked"
    (Trajectory.outcome_to_string (Trajectory.Gated "blocked"))

(* ================================================================ *)
(* Test: calls_in_current_turn                                       *)
(* ================================================================ *)

let test_calls_in_current_turn () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-007" () in
    Trajectory.increment_turn acc;
    let mk tool = { Trajectory.
      ts = 1000.0; ts_iso = ""; turn = acc.Trajectory.turn; round = 0;
      tool_name = tool; args_json = "{}";
      gate_decision = Trajectory.Pass;
      result = Some "ok"; duration_ms = 10;
      error = None;
      execution_id = None;
    } in
    record_accepted acc (mk "tool_execute");
    record_accepted acc (mk "tool_read_file");
    let count = Trajectory.calls_in_current_turn acc in
    Alcotest.(check int) "calls in turn 1" 2 count)

(* ================================================================ *)
(* Test: task_id binding and propagation                             *)
(* ================================================================ *)

let test_task_id_default_none () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-tid-001" () in
    Alcotest.(check (option string)) "task_id default" None acc.Trajectory.task_id)

let test_set_task_id () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-tid-002" () in
    Trajectory.set_task_id acc "task-042";
    Alcotest.(check (option string)) "task_id set"
      (Some "task-042") acc.Trajectory.task_id)

let test_clear_task_id () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-tid-003" () in
    Trajectory.set_task_id acc "task-042";
    Trajectory.clear_task_id acc;
    Alcotest.(check (option string)) "task_id cleared" None acc.Trajectory.task_id)

let test_finalize_propagates_task_id () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-tid-004" () in
    Trajectory.set_task_id acc "task-099";
    Trajectory.increment_turn acc;
    let traj = finalize_durable acc Trajectory.Completed in
    Alcotest.(check (option string)) "task_id propagated"
      (Some "task-099") traj.Trajectory.task_id)

let test_task_id_in_trajectory_json () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-tid-005" () in
    Trajectory.set_task_id acc "task-json-test";
    let traj = finalize_durable acc Trajectory.Completed in
    let json = Trajectory.trajectory_to_json traj in
    let open Yojson.Safe.Util in
    let task_id_val = json |> member "task_id" in
    match task_id_val with
    | `String s ->
      Alcotest.(check string) "task_id in json" "task-json-test" s
    | _ -> Alcotest.fail "Expected task_id to be a string in trajectory JSON")

let test_task_id_null_when_none () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-tid-006" () in
    let traj = finalize_durable acc Trajectory.Completed in
    let json = Trajectory.trajectory_to_json traj in
    let open Yojson.Safe.Util in
    let task_id_val = json |> member "task_id" in
    match task_id_val with
    | `Null -> ()
    | _ -> Alcotest.fail "Expected task_id to be null when not set")

(* ================================================================ *)
(* Test: aggregate_tool_stats                                        *)
(* ================================================================ *)

let mk_entry ?(ts = 1000.0) ?(error = None) ?(gate = Trajectory.Pass) name dur ts_iso =
  { Trajectory.
    ts; ts_iso; turn = 1; round = 0;
    tool_name = name; args_json = "{}";
    gate_decision = gate;
    result = Some "ok"; duration_ms = dur;
    error;
    execution_id = None;
  }

let test_aggregate_basic () =
  let entries = [
    mk_entry "tool_execute" 100 "2026-04-06T10:00:00Z";
    mk_entry "tool_execute" 200 "2026-04-06T10:01:00Z";
    mk_entry "tool_execute" 300 "2026-04-06T10:02:00Z";
    mk_entry "tool_read_file" 50 "2026-04-06T10:03:00Z";
  ] in
  let stats = Trajectory.aggregate_tool_stats entries in
  Alcotest.(check int) "tool count" 2 (List.length stats);
  (* tool_execute has more calls, should be first *)
  let bash = List.hd stats in
  Alcotest.(check string) "first tool" "tool_execute" bash.Trajectory.name;
  Alcotest.(check int) "bash call count" 3 bash.Trajectory.call_count;
  Alcotest.(check int) "bash success count" 3 bash.Trajectory.success_count;
  Alcotest.(check int) "bash failure count" 0 bash.Trajectory.failure_count;
  Alcotest.(check int) "bash avg duration" 200 bash.Trajectory.avg_duration_ms;
  Alcotest.(check int) "bash max duration" 300 bash.Trajectory.max_duration_ms

let test_aggregate_with_errors () =
  let entries = [
    mk_entry "tool_execute" 100 "2026-04-06T10:00:00Z";
    mk_entry ~error:(Some "timeout") "tool_execute" 5000 "2026-04-06T10:01:00Z";
    mk_entry ~gate:(Trajectory.Reject "denied") "tool_execute" 0 "2026-04-06T10:02:00Z";
  ] in
  let stats = Trajectory.aggregate_tool_stats entries in
  Alcotest.(check int) "tool count" 1 (List.length stats);
  let s = List.hd stats in
  Alcotest.(check int) "call count" 3 s.Trajectory.call_count;
  Alcotest.(check int) "success" 1 s.Trajectory.success_count;
  Alcotest.(check int) "failure" 2 s.Trajectory.failure_count

let test_aggregate_empty () =
  let stats = Trajectory.aggregate_tool_stats [] in
  Alcotest.(check int) "empty" 0 (List.length stats)

let test_aggregate_p95 () =
  let p95 durations =
    let entries = List.mapi (fun i duration ->
      mk_entry "tool_execute" duration (Printf.sprintf "2026-04-06T10:%02d:00Z" i)
    ) durations in
    let s = List.hd (Trajectory.aggregate_tool_stats entries) in
    s.Trajectory.p95_duration_ms in
  (* 100, 200, ..., 2000: index round(19 * 0.95) = 18 *)
  Alcotest.(check int) "p95" 1900 (p95 (List.init 20 (fun i -> (i + 1) * 100)));
  Alcotest.(check int) "one slow call of twenty is the maximum, not the p95" 10
    (p95 (60_000 :: List.init 19 (fun _ -> 10)))

(* ================================================================ *)
(* Test: hourly_timeline                                             *)
(* ================================================================ *)

let test_hourly_single_bucket () =
  let entries = [
    { (mk_entry "tool_execute" 100 "2026-04-06T10:05:00Z") with Trajectory.ts = 1743937500.0 };
    { (mk_entry "tool_execute" 100 "2026-04-06T10:30:00Z") with Trajectory.ts = 1743939000.0 };
  ] in
  let timeline = Trajectory.hourly_timeline entries in
  (* Both entries fall in the same hour bucket (25 min apart) *)
  Alcotest.(check int) "bucket count" 1 (List.length timeline);
  let b = List.hd timeline in
  Alcotest.(check int) "call count" 2 b.Trajectory.call_count;
  Alcotest.(check int) "error count" 0 b.Trajectory.error_count

let test_hourly_with_errors () =
  let entries = [
    { (mk_entry "tool_execute" 100 "2026-04-06T10:05:00Z") with Trajectory.ts = 1743937500.0 };
    { (mk_entry ~error:(Some "fail") "tool_execute" 100 "2026-04-06T10:30:00Z") with Trajectory.ts = 1743939000.0 };
  ] in
  let timeline = Trajectory.hourly_timeline entries in
  let b = List.hd timeline in
  Alcotest.(check int) "error count" 1 b.Trajectory.error_count

(* The tool-stats route reads persisted rows once and derives both views.
   Reject-without-error must survive that same window and hour projection. *)
let test_persisted_hourly_rejections_match_tool_failures () =
  with_tmpdir (fun masc_root ->
    let keeper_name = "hourly-rejection-keeper" in
    let old = mk_entry ~ts:1. ~gate:(Trajectory.Reject "old refusal")
        "tool_execute" 0 "1970-01-01T00:00:01Z" in
    let passed = mk_entry ~ts:7201. "tool_execute" 10 "1970-01-01T02:00:01Z" in
    let rejected = { (mk_entry ~ts:7202. ~gate:(Trajectory.Reject "denied")
        "tool_execute" 0 "1970-01-01T02:00:02Z") with result = None } in
    let errored = mk_entry ~ts:7203. ~error:(Some "process failure")
        "tool_execute" 10 "1970-01-01T02:00:03Z" in
    let both = { rejected with ts = 7204.; ts_iso = "1970-01-01T02:00:04Z";
                               error = Some "denied detail" } in
    let later = mk_entry ~ts:10801. "tool_execute" 10 "1970-01-01T03:00:01Z" in
    List.iter (Trajectory.append_entry ~masc_root ~keeper_name ~trace_id:"first")
      [old; passed];
    List.iter (Trajectory.append_entry ~masc_root ~keeper_name ~trace_id:"second")
      [later; both; errored; rejected];
    let entries = Trajectory.read_entries_since ~masc_root ~keeper_name ~since:7200. in
    Alcotest.(check int) "window excludes only the old refusal" 5 (List.length entries);
    let timeline = Trajectory.hourly_timeline entries in
    (match timeline with
     | [first; second] ->
       Alcotest.(check string) "first hour" "1970-01-01T02:00:00Z" first.hour;
       Alcotest.(check int) "first hour calls" 4 first.call_count;
       Alcotest.(check int) "rejection, error and both each count once" 3 first.error_count;
       Alcotest.(check string) "second hour" "1970-01-01T03:00:00Z" second.hour;
       Alcotest.(check int) "second hour calls" 1 second.call_count;
       Alcotest.(check int) "successful hour remains clean" 0 second.error_count;
       let wire = Trajectory.hourly_bucket_to_json first in
       Alcotest.(check int) "public hourly error_count includes rejection" 3
         Yojson.Safe.Util.(wire |> member "error_count" |> to_int)
     | buckets -> Alcotest.failf "expected two hours, got %d" (List.length buckets));
    match Trajectory.aggregate_tool_stats entries with
    | [tool] ->
      Alcotest.(check int) "tool calls share the same window" 5 tool.call_count;
      Alcotest.(check int) "tool failures agree with hourly total" 3 tool.failure_count;
      Alcotest.(check int) "tool successes retain both successful calls" 2 tool.success_count
    | tools -> Alcotest.failf "expected one tool, got %d" (List.length tools))

let test_tool_activity_settled_cache_and_window_expiry () =
  with_tmpdir (fun masc_root ->
    let keeper_name = "settled-activity-keeper" in
    Fs_compat.mkdir_p (Trajectory.trajectories_dir masc_root keeper_name);
    let path = Trajectory.trajectory_path masc_root keeper_name "settled" in
    let row ~ts ~duration label =
      mk_entry ~ts ~gate:Trajectory.Pass "tool_execute" duration label
      |> Trajectory.entry_to_json |> Yojson.Safe.to_string
    in
    Out_channel.with_open_bin path (fun oc ->
      output_string oc
        (row ~ts:1000. ~duration:10 "r1" ^ "\n"
         ^ row ~ts:1100. ~duration:20 "r2" ^ "\n"
         ^ row ~ts:1200. ~duration:30 "r3" ^ "\n"));
    Unix.sleepf 0.08;
    let count_of (act : Trajectory.tool_activity) =
      List.fold_left (fun acc (s : Trajectory.tool_stat) -> acc + s.call_count) 0 act.tools
    in
    let a1 = Trajectory.read_tool_activity ~masc_root ~keeper_name ~since:1050. ~retain_since:1000. in
    Alcotest.(check int) "initial window counts 2 rows" 2 (count_of a1);
    let a2 = Trajectory.read_tool_activity ~masc_root ~keeper_name ~since:1090. ~retain_since:1000. in
    Alcotest.(check int) "shifted cutoff inside bounds hits cache" 2 (count_of a2);
    let a3 = Trajectory.read_tool_activity ~masc_root ~keeper_name ~since:1100.5 ~retain_since:1000. in
    Alcotest.(check int) "cutoff past 1100. expires row immediately" 1 (count_of a3);
    Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0 path (fun oc ->
      output_string oc (row ~ts:1300. ~duration:40 "r4" ^ "\n"));
    let a4 = Trajectory.read_tool_activity ~masc_root ~keeper_name ~since:1100.5 ~retain_since:1000. in
    Alcotest.(check int) "appended row visible immediately" 2 (count_of a4))

let test_hourly_empty () =
  let timeline = Trajectory.hourly_timeline [] in
  Alcotest.(check int) "empty" 0 (List.length timeline)

let test_tool_activity_follows_trace_changes () =
  with_tmpdir (fun masc_root ->
    let keeper_name = "activity-keeper" in
    Fs_compat.mkdir_p (Trajectory.trajectories_dir masc_root keeper_name);
    let path = Trajectory.trajectory_path masc_root keeper_name "active" in
    let second = Trajectory.trajectory_path masc_root keeper_name "other" in
    let row ?(gate = Trajectory.Pass) ~ts ~duration label =
      mk_entry ~ts ~gate "tool_execute" duration label
      |> Trajectory.entry_to_json |> Yojson.Safe.to_string
    in
    let old = row ~ts:3600. ~duration:11 "old" in
    let normal = row ~ts:7200. ~duration:15 "normal" in
    let tail = row ~gate:(Reject "deny") ~ts:10800. ~duration:20 "tail" in
    let other = row ~ts:10800. ~duration:31 "other" in
    let check label ~since ~retain_since =
      let entries = Trajectory.read_entries_since ~masc_root ~keeper_name ~since in
      let expected = Trajectory.{
        tools = aggregate_tool_stats entries;
        timeline = hourly_timeline entries;
        latest_ts = List.fold_left (fun _ (entry : tool_call_entry) -> Some entry.ts) None entries;
      } in
      let observed = Trajectory.read_tool_activity ~masc_root ~keeper_name ~since ~retain_since in
      Alcotest.(check bool) label true (expected = observed)
    in
    Out_channel.with_open_bin path (fun oc ->
      output_string oc (old ^ "\n{broken\n" ^ normal ^ "\n" ^ tail));
    Out_channel.with_open_bin second (fun oc -> output_string oc (other ^ "\n"));
    check "a valid unterminated row is counted once" ~since:7200. ~retain_since:3600.;
    check "same file and tail can be observed again" ~since:7200. ~retain_since:3600.;
    Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0 path (fun oc ->
      output_string oc ("\n" ^ row ~ts:7200. ~duration:55 "backdated" ^ "\n"));
    check "completed tail and backdated append" ~since:7200. ~retain_since:3600.;
    check "time alone expires rows" ~since:10800. ~retain_since:10800.;
    check "earlier cutoff reopens discarded history" ~since:3600. ~retain_since:3600.;
    let rewritten = row ~ts:10800. ~duration:32 "other" in
    Out_channel.with_open_bin second (fun oc -> output_string oc (rewritten ^ "\n"));
    Unix.utimes second 1. 1.;
    check "same-size edit reloads the trace" ~since:3600. ~retain_since:3600.;
    Out_channel.with_open_bin (path ^ ".next") (fun oc -> output_string oc (normal ^ "\n"));
    Unix.rename (path ^ ".next") path;
    check "replacement drops rows from the old file" ~since:3600. ~retain_since:3600.;
    Unix.unlink second;
    check "removal drops all rows of that trace" ~since:3600. ~retain_since:3600.)

(* ================================================================ *)
(* Test: tool_stat_to_json / hourly_bucket_to_json                   *)
(* ================================================================ *)

let test_tool_stat_json_roundtrip () =
  let stat : Trajectory.tool_stat = {
    name = "tool_execute";
    call_count = 10;
    success_count = 9;
    failure_count = 1;
    avg_duration_ms = 150;
    p95_duration_ms = 500;
    max_duration_ms = 800;
    last_used_at = "2026-04-06T12:00:00Z";
  } in
  let json = Trajectory.tool_stat_to_json stat in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "name" "tool_execute" (json |> member "name" |> to_string);
  Alcotest.(check int) "call_count" 10 (json |> member "call_count" |> to_int);
  Alcotest.(check int) "p95" 500 (json |> member "p95_duration_ms" |> to_int);
  Alcotest.(check int) "failure" 1 (json |> member "failure_count" |> to_int)

let test_hourly_bucket_json () =
  let b : Trajectory.hourly_bucket = {
    hour = "2026-04-06T10:00:00Z";
    call_count = 5;
    error_count = 1;
  } in
  let json = Trajectory.hourly_bucket_to_json b in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "hour" "2026-04-06T10:00:00Z" (json |> member "hour" |> to_string);
  Alcotest.(check int) "calls" 5 (json |> member "call_count" |> to_int);
  Alcotest.(check int) "errors" 1 (json |> member "error_count" |> to_int)

let test_entry_to_json_includes_contract_and_radius () =
  let entry : Trajectory.tool_call_entry = {
    ts = 1000.0;
    ts_iso = "2026-04-06T10:00:00Z";
    turn = 1;
    round = 1;
    tool_name = "tool_execute";
    args_json = {|{"command":"pwd"}|};
    gate_decision = Trajectory.Pass;
    result = Some "/tmp/work";
    duration_ms = 25;
    error = None;
    execution_id = Some "exec-1000-0001";
  } in
  let runtime_contract =
    Keeper_runtime_contract.runtime_observability_contract_json_from_fields
      ~keeper_name:"alpha"
      ~trace_id:"trace-alpha"
      ~sandbox_profile:"docker"
      ()
  in
  (* [cwd] is what tool_execute.toml declares [role = "path"]; [note_path] is
     not declared by anyone, and its spelling does not make it a path
     (#49742). *)
  let action_radius =
    Keeper_runtime_contract.action_radius_json
      ~tool_name:"tool_execute"
      ~input:(`Assoc [("cwd", `String "/tmp/work"); ("note_path", `String "/elsewhere")])
      ~duration_ms:25.0
      ()
  in
  let json =
    Trajectory.entry_to_json ~runtime_contract ~action_radius entry
  in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "runtime keeper" "alpha"
    (json |> member "runtime_contract" |> member "keeper_name" |> to_string);
  Alcotest.(check string) "action tool" "tool_execute"
    (json |> member "action_radius" |> member "tool_name" |> to_string);
  Alcotest.(check (list string)) "observed paths are the declared ones only" [ "/tmp/work" ]
    (json |> member "action_radius" |> member "observed_paths" |> to_list
     |> List.map to_string);
  Alcotest.(check string) "execution_id persisted" "exec-1000-0001"
    (json |> member "execution_id" |> to_string)

(* The canonical join key survives the JSONL round-trip,
   and rows written before the field existed decode as [None]. *)
let test_execution_id_roundtrip () =
  let entry : Trajectory.tool_call_entry = {
    ts = 1000.0; ts_iso = "2026-06-12T00:00:00Z"; turn = 3; round = 1;
    tool_name = "tool_execute"; args_json = "{}";
    gate_decision = Trajectory.Pass;
    result = Some "ok"; duration_ms = 10; error = None;
    execution_id = Some "exec-1718150400000-0001";
  } in
  (match Trajectory.tool_call_entry_of_json (Trajectory.entry_to_json entry) with
   | Some decoded ->
       Alcotest.(check (option string)) "round-trip"
         (Some "exec-1718150400000-0001") decoded.Trajectory.execution_id
   | None -> Alcotest.fail "entry did not decode");
  let without_execution_id = Trajectory.entry_to_json { entry with execution_id = None } in
  match Trajectory.tool_call_entry_of_json without_execution_id with
  | Some decoded ->
      Alcotest.(check (option string)) "absent execution_id decodes as None" None
        decoded.Trajectory.execution_id
  | None -> Alcotest.fail "entry without execution_id did not decode"

(* ================================================================ *)
(* Test: read_entries_since (file-based)                             *)
(* ================================================================ *)

let test_read_entries_since () =
  with_tmpdir (fun dir ->
    let masc_root = dir in
    let keeper = "test-keeper" in
    (* Create a trajectory file manually *)
    let traj_dir = Filename.concat masc_root (Printf.sprintf "trajectories/%s" keeper) in
    Fs_compat.mkdir_p traj_dir;
    let path = Filename.concat traj_dir "trace-100.jsonl" in
    (* [gate] is written unconditionally by [entry_to_json]; a row without it is
       not a shape the writer produces, and the reader no longer invents one. *)
    let entry_json ts = Printf.sprintf
      {|{"ts":%.1f,"ts_iso":"2026-04-06T10:00:00Z","turn":1,"round":0,"tool_name":"tool_execute","args":{},"gate":{"status":"pass"},"result":"ok","duration_ms":100,"error":null}|}
      ts
    in
    let oc = open_out path in
    Printf.fprintf oc "%s\n" (entry_json 1000.0);
    Printf.fprintf oc "%s\n" (entry_json 2000.0);
    Printf.fprintf oc "%s\n" (entry_json 3000.0);
    close_out oc;
    (* Read since ts=1500 should get 2 entries *)
    let entries = Trajectory.read_entries_since ~masc_root ~keeper_name:keeper ~since:1500.0 in
    Alcotest.(check int) "entries since 1500" 2 (List.length entries);
    (* Read since ts=0 should get all 3 *)
    let all = Trajectory.read_entries_since ~masc_root ~keeper_name:keeper ~since:0.0 in
    Alcotest.(check int) "all entries" 3 (List.length all))

(* The other members [entry_to_json] writes are required the same way. A row
   without [ts] used to arrive at 0.0 and one with a numeric [tool_name] as
   [""]; neither is a call the keeper recorded. *)
let test_rows_missing_a_written_member_are_not_read () =
  with_tmpdir (fun dir ->
    let masc_root = dir in
    let keeper = "test-keeper" in
    let traj_dir = Filename.concat masc_root (Printf.sprintf "trajectories/%s" keeper) in
    Fs_compat.mkdir_p traj_dir;
    let path = Filename.concat traj_dir "trace-102.jsonl" in
    let rows =
      [
        {|{"ts":1000.0,"ts_iso":"2026-04-06T10:00:00Z","turn":1,"round":1,"tool_name":"tool_execute","args":{},"gate":{"status":"pass"},"result":"ok","duration_ms":100,"error":null}|};
        {|{"ts_iso":"2026-04-06T10:01:00Z","turn":1,"round":2,"tool_name":"tool_execute","args":{},"gate":{"status":"pass"},"result":"ok","duration_ms":100,"error":null}|};
        {|{"ts":3000.0,"ts_iso":"2026-04-06T10:02:00Z","turn":1,"round":3,"tool_name":7,"args":{},"gate":{"status":"pass"},"result":"ok","duration_ms":100,"error":null}|};
      ]
    in
    let oc = open_out path in
    List.iter (Printf.fprintf oc "%s\n") rows;
    close_out oc;
    let entries = Trajectory.read_entries_since ~masc_root ~keeper_name:keeper ~since:0.0 in
    Alcotest.(check (list (float 0.0))) "only the complete row is read" [ 1000.0 ]
      (List.map (fun (entry : Trajectory.tool_call_entry) -> entry.ts) entries))

let test_rows_without_a_gate_object_are_not_read () =
  with_tmpdir (fun dir ->
    let masc_root = dir in
    let keeper = "test-keeper" in
    let traj_dir = Filename.concat masc_root (Printf.sprintf "trajectories/%s" keeper) in
    Fs_compat.mkdir_p traj_dir;
    let path = Filename.concat traj_dir "trace-101.jsonl" in
    let rows =
      [
        {|{"ts":1000.0,"ts_iso":"2026-04-06T10:00:00Z","turn":1,"round":1,"tool_name":"tool_execute","args":{},"gate":{"status":"pass"},"result":"ok","duration_ms":100,"error":null}|};
        {|{"ts":2000.0,"ts_iso":"2026-04-06T10:01:00Z","turn":1,"round":2,"tool_name":"tool_execute","args":{},"gate":{"status":"reject","reason":"blocked"},"result":null,"duration_ms":0,"error":"blocked"}|};
        {|{"ts":3000.0,"ts_iso":"2026-04-06T10:02:00Z","turn":1,"round":3,"tool_name":"tool_execute","args":{},"result":"legacy","duration_ms":10,"error":null}|};
      ]
    in
    let oc = open_out path in
    List.iter (Printf.fprintf oc "%s\n") rows;
    close_out oc;
    let entries = Trajectory.read_entries_since ~masc_root ~keeper_name:keeper ~since:0.0 in
    (* The third row carries no gate object. It used to arrive as [Pass], a
       verdict it never recorded; it is now not an entry at all. *)
    Alcotest.(check int) "only the two rows with a gate object" 2 (List.length entries);
    match List.nth entries 1 with
    | { Trajectory.gate_decision = Trajectory.Reject reason; _ } ->
      Alcotest.(check string) "reject reason parsed" "blocked" reason
    | _ -> Alcotest.fail "expected persisted reject gate")

let test_read_entries_since_no_dir () =
  with_tmpdir (fun dir ->
    let entries = Trajectory.read_entries_since ~masc_root:dir ~keeper_name:"nonexistent" ~since:0.0 in
    Alcotest.(check int) "no dir" 0 (List.length entries))

(* P2 silent-failure fix: a malformed/corrupted row in the trajectory JSONL
   used to vanish from [read_recent_lines]/[read_all_lines] with zero
   signal (bare [List.filter_map] swallowing the parse exception). This
   pins the still-correct filtering behavior (malformed rows drop, valid
   rows survive) after switching to a fold that also tracks skipped/total
   for a per-read WARN summary (mirrors
   [Server_dashboard_http_keeper_api_trace.log_internal_history_skips]). *)
let write_raw_line ~masc_root ~keeper_name ~trace_id raw_line =
  let dir = Trajectory.trajectories_dir masc_root keeper_name in
  Fs_compat.mkdir_p dir;
  let path = Trajectory.trajectory_path masc_root keeper_name trace_id in
  let oc = open_out_gen [ Open_append; Open_creat ] 0o644 path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () ->
    output_string oc raw_line;
    output_char oc '\n')

let test_read_recent_lines_skips_malformed_rows () =
  with_tmpdir (fun dir ->
    let acc =
      Trajectory.create_accumulator
        ~masc_root:dir ~keeper_name:"test-keeper" ~trace_id:"trace-malformed" ()
    in
    record_accepted acc
      (mk_entry "tool_execute" 10 "2026-07-01T00:00:00Z");
    flush_durable acc;
    write_raw_line ~masc_root:dir ~keeper_name:"test-keeper"
      ~trace_id:"trace-malformed" "{not valid json";
    let recent =
      Trajectory.read_recent_lines ~masc_root:dir ~keeper_name:"test-keeper"
        ~trace_id:"trace-malformed" ~max_lines:100
    in
    Alcotest.(check int)
      "malformed row dropped, valid row kept (read_recent_lines)"
      1
      (List.length recent);
    let all_lines =
      Trajectory.read_all_lines ~masc_root:dir ~keeper_name:"test-keeper"
        ~trace_id:"trace-malformed"
    in
    Alcotest.(check int)
      "malformed row dropped, valid row kept (read_all_lines)"
      1
      (List.length all_lines))

(* trajectory_summary rows are intentionally written to the same JSONL file at
   session end; they must not inflate the "malformed JSON or unrecognized
   shape" skip counter that the dashboard read paths log. *)
let test_summary_row_not_counted_as_malformed () =
  let lines =
    [
      {|{"ts":1000.0,"ts_iso":"2026-07-01T00:00:00Z","turn":1,"round":0,"tool_name":"tool_execute","args":{},"gate":{"status":"pass"},"result":"ok","duration_ms":10,"error":null}|}
    ; {|{"type":"trajectory_summary","keeper_name":"k","trace_id":"t","total_turns":0,"total_tool_calls":0,"outcome":{"status":"completed"},"task_id":null,"started_at":0.0,"ended_at":0.0}|}
    ; "{not valid json"
    ]
  in
  let parsed, skipped, total =
    Trajectory.trajectory_lines_of_jsonl_lines ~trace_id:"t" lines
  in
  Alcotest.(check int) "parsed lines (tool call only)" 1 (List.length parsed);
  Alcotest.(check int) "skipped count counts only malformed" 1 skipped;
  Alcotest.(check int) "total rows processed" 3 total

(* ================================================================ *)
(* Test: next_round tail-read hydration                              *)
(* ================================================================ *)

(* A trajectory JSONL row carrying the fields next_round reads. next_round only
   inspects the "turn" field, but the row mirrors a real tool-call entry. *)
let next_round_row ~turn ~round : Yojson.Safe.t =
  `Assoc
    [
      ("ts", `Float 1000.0);
      ("ts_iso", `String "2026-07-01T00:00:00Z");
      ("turn", `Int turn);
      ("round", `Int round);
      ("tool_name", `String "tool_execute");
      ("args", `Assoc []);
      ("result", `String "ok");
      ("duration_ms", `Int 1);
      ("error", `Null);
    ]

let next_round_summary_row : Yojson.Safe.t =
  `Assoc
    [
      ("type", `String "trajectory_summary");
      ("keeper_name", `String "k");
      ("trace_id", `String "t");
    ]

(* Append rows to the trajectory JSONL for a keeper/trace. Uses a single append
   fd so the large-turn fixture stays fast, and appends (not truncates) so the
   cache-hit test can add rows after hydration. *)
let append_trajectory_rows ~masc_root ~keeper_name ~trace_id (rows : Yojson.Safe.t list) =
  let dir = Trajectory.trajectories_dir masc_root keeper_name in
  Fs_compat.mkdir_p dir;
  let path = Trajectory.trajectory_path masc_root keeper_name trace_id in
  let oc = open_out_gen [ Open_append; Open_creat ] 0o644 path in
  Fun.protect
    ~finally:(fun () -> close_out oc)
    (fun () ->
      List.iter
        (fun row ->
          output_string oc (Yojson.Safe.to_string row);
          output_char oc '\n')
        rows)

let test_next_round_empty_or_missing_file () =
  with_tmpdir (fun dir ->
    Trajectory.reset_round_counters_for_testing ();
    (* Missing file: first round is 1. *)
    let r_missing =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k"
        ~trace_id:"t-missing" ~turn:1
    in
    Alcotest.(check int) "missing file -> round 1" 1 r_missing;
    (* Present but empty (0-byte) file: still round 1. *)
    let dir2 = Trajectory.trajectories_dir dir "k" in
    Fs_compat.mkdir_p dir2;
    let empty_path = Trajectory.trajectory_path dir "k" "t-empty" in
    close_out (open_out empty_path);
    let r_empty =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-empty"
        ~turn:1
    in
    Alcotest.(check int) "empty file -> round 1" 1 r_empty)

let test_next_round_past_turns_only () =
  with_tmpdir (fun dir ->
    Trajectory.reset_round_counters_for_testing ();
    append_trajectory_rows ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-past"
      (List.init 5 (fun i -> next_round_row ~turn:3 ~round:i));
    (* No entries for turn 4 yet: first round is 1. *)
    let r =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-past"
        ~turn:4
    in
    Alcotest.(check int) "past turns only -> round 1" 1 r)

let test_next_round_counts_current_turn () =
  with_tmpdir (fun dir ->
    Trajectory.reset_round_counters_for_testing ();
    let rows =
      List.init 2 (fun i -> next_round_row ~turn:6 ~round:i)
      @ List.init 3 (fun i -> next_round_row ~turn:7 ~round:i)
    in
    append_trajectory_rows ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-cur" rows;
    let r =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-cur"
        ~turn:7
    in
    Alcotest.(check int) "3 current-turn entries -> round 4" 4 r)

let test_next_round_ignores_summary_rows_without_turn () =
  with_tmpdir (fun dir ->
    Trajectory.reset_round_counters_for_testing ();
    append_trajectory_rows ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-summary"
      [
        next_round_row ~turn:7 ~round:0;
        next_round_row ~turn:7 ~round:1;
        next_round_summary_row;
      ];
    let r =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k"
        ~trace_id:"t-summary" ~turn:7
    in
    Alcotest.(check int) "summary row skipped -> round 3" 3 r)

let test_next_round_widens_past_initial_window () =
  with_tmpdir (fun dir ->
    Trajectory.reset_round_counters_for_testing ();
    (* 600 current-turn rows (> the 512-line initial tail window, < 1024) sit
       above a 3-row previous-turn boundary. The first tail read misses the
       boundary; the window must widen once to count exactly. *)
    let current_count = 600 in
    let rows =
      List.init 3 (fun i -> next_round_row ~turn:9 ~round:i)
      @ List.init current_count (fun i -> next_round_row ~turn:10 ~round:i)
    in
    append_trajectory_rows ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-wide" rows;
    let r =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-wide"
        ~turn:10
    in
    Alcotest.(check int) "600 current-turn entries -> round 601"
      (current_count + 1) r)

let test_next_round_full_scan_fallback () =
  with_tmpdir (fun dir ->
    Trajectory.reset_round_counters_for_testing ();
    (* Single-turn file larger than the tail cap (currently 8192 lines) with no
       older-turn boundary anywhere. Forces the doubling loop to the cap and
       then the full-scan fallback; the count must still be exact. 9000 is
       chosen to exceed the internal max_hydrate_tail_lines constant. *)
    let current_count = 9000 in
    let rows = List.init current_count (fun i -> next_round_row ~turn:1 ~round:i) in
    append_trajectory_rows ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-huge" rows;
    let r =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-huge"
        ~turn:1
    in
    Alcotest.(check int) "9000 current-turn entries via full-scan -> round 9001"
      (current_count + 1) r)

let test_next_round_cache_hit_skips_disk () =
  with_tmpdir (fun dir ->
    Trajectory.reset_round_counters_for_testing ();
    append_trajectory_rows ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-cache"
      [ next_round_row ~turn:2 ~round:0; next_round_row ~turn:2 ~round:1 ];
    let r1 =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-cache"
        ~turn:2
    in
    Alcotest.(check int) "hydrate 2 rows -> round 3" 3 r1;
    (* Append two more turn-2 rows AFTER hydration; a cache hit must ignore the
       disk and increment purely in memory. *)
    append_trajectory_rows ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-cache"
      [ next_round_row ~turn:2 ~round:9; next_round_row ~turn:2 ~round:9 ];
    let r2 =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-cache"
        ~turn:2
    in
    Alcotest.(check int) "cache hit ignores new disk rows -> round 4" 4 r2)

let test_next_round_evicts_past_turn_keys () =
  with_tmpdir (fun dir ->
    Trajectory.reset_round_counters_for_testing ();
    append_trajectory_rows ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-evict"
      [ next_round_row ~turn:5 ~round:0; next_round_row ~turn:5 ~round:1 ];
    let r5a =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-evict"
        ~turn:5
    in
    Alcotest.(check int) "turn 5 hydrate -> round 3" 3 r5a;
    let r5b =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-evict"
        ~turn:5
    in
    Alcotest.(check int) "turn 5 cache hit -> round 4" 4 r5b;
    (* Advancing to turn 6 evicts the turn-5 cache key. *)
    let r6 =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-evict"
        ~turn:6
    in
    Alcotest.(check int) "turn 6 first round -> 1" 1 r6;
    (* The active turn-5 key was evicted, but the issued high-water mark is
       retained so an out-of-order caller cannot receive a duplicate round. *)
    let r5c =
      Trajectory.next_round ~masc_root:dir ~keeper_name:"k" ~trace_id:"t-evict"
        ~turn:5
    in
    Alcotest.(check int) "turn 5 after eviction stays monotonic" 5 r5c)

let thinking_line ?(turn = 1) ?(block_index = 0)
    ?(reasoning_kind = Trajectory.Thinking_block) () =
  Trajectory.Withheld_thinking
    { ts = 1000.0
    ; ts_iso = "2026-06-29T00:00:00Z"
    ; turn
    ; block_index
    ; reasoning_kind
    ; char_count = 12
    }

let check_tool_call label expected = function
  | Trajectory.Tool_call entry ->
      Alcotest.(check string) label expected entry.Trajectory.tool_name
  | Trajectory.Withheld_thinking _ ->
    Alcotest.fail (label ^ ": expected tool call line")

let test_dedupe_thinking_lines_uses_structural_key () =
  let tool_call =
    Trajectory.Tool_call
      (mk_entry ~ts:1000.5 "tool_execute" 20 "2026-06-29T00:00:00Z")
  in
  let lines =
    [
      thinking_line ();
      tool_call;
      thinking_line ();
      thinking_line ~block_index:1 ();
      thinking_line ~reasoning_kind:Trajectory.Reasoning_details ();
    ]
  in
  let deduped =
    Server_dashboard_http_keeper_api_trace.dedupe_thinking_lines lines
  in
  Alcotest.(check int) "one exact duplicate removed" 4 (List.length deduped);
  (match List.nth deduped 0 with
   | Trajectory.Withheld_thinking entry ->
     Alcotest.(check int) "first reasoning identity preserved" 0 entry.block_index
   | Trajectory.Tool_call _ -> Alcotest.fail "expected withheld reasoning line");
  check_tool_call "tool call preserved" "tool_execute" (List.nth deduped 1);
  (match List.nth deduped 3 with
   | Trajectory.Withheld_thinking entry ->
     Alcotest.(check bool)
       "reasoning kind is part of identity"
       true
       (entry.reasoning_kind = Trajectory.Reasoning_details)
   | Trajectory.Tool_call _ -> Alcotest.fail "expected withheld reasoning line")

(* ================================================================ *)
(* Runner                                                            *)
(* ================================================================ *)

(* ================================================================ *)
(* Test: reasoning trajectory — metadata only, per-turn              *)
(* ================================================================ *)

let read_thinking_jsonl ~masc_root ~keeper_name ~trace_id =
  let path = Filename.concat masc_root
    (Printf.sprintf "trajectories/%s/%s.jsonl" keeper_name trace_id) in
  if not (Sys.file_exists path) then []
  else begin
    let ic = open_in path in
    Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
      let rec loop acc =
        match input_line ic with
        | line -> loop (Yojson.Safe.from_string line :: acc)
        | exception End_of_file -> List.rev acc
      in
      loop [])
  end

let test_content_bearing_thinking_row_is_rejected () =
  let legacy =
    {|{"type":"thinking","ts":1000.0,"ts_iso":"2026-06-09T00:00:00Z","turn":4,"content":"secret","content_length":6,"redacted":false}|}
  in
  let parsed, skipped, total =
    Trajectory.trajectory_lines_of_jsonl_lines ~trace_id:"legacy" [ legacy ]
  in
  Alcotest.(check int) "legacy row is not projected" 0 (List.length parsed);
  Alcotest.(check int) "legacy row is rejected loudly" 1 skipped;
  Alcotest.(check int) "one row inspected" 1 total

(* persist_response_content stamps every metadata row with the hook's ~turn
   (not acc.turn) and writes one withheld row per reasoning block. *)
let test_persist_response_content_per_turn_withheld () =
  with_tmpdir (fun dir ->
    let acc = Trajectory.create_accumulator
      ~masc_root:dir ~keeper_name:"k" ~trace_id:"th2" () in
    (* acc.turn stays 0; the hook passes ~turn:11 — assert ~turn wins. *)
    let big = String.make 5000 'a' in
    let content = [
      Llm_provider.Types.Thinking { signature = None; content = big };
      Llm_provider.Types.Thinking { signature = None; content = "second block" };
    ] in
    Keeper_agent_run_thinking_trajectory.persist_response_content
      ~keeper_name:"k" ~trajectory_acc:(Some acc) ~turn:11 content;
    let lines = read_thinking_jsonl ~masc_root:dir ~keeper_name:"k" ~trace_id:"th2" in
    let open Yojson.Safe.Util in
    Alcotest.(check int) "both thinking blocks persisted" 2 (List.length lines);
    List.iter (fun row ->
      Alcotest.(check int) "turn stamped from hook (11), not acc.turn (0)" 11
        (row |> member "turn" |> to_int)) lines;
    List.iter
      (fun row ->
         Alcotest.(check bool) "content is withheld" true
           (row |> member "content" = `Null);
         Alcotest.(check bool) "withheld marker is explicit" true
           (row |> member "content_withheld" |> to_bool))
      lines)

let test_read_recent_lines_settled_cache_hit_and_invalidation () =
  with_tmpdir (fun dir ->
    let keeper_name = "cache-keeper" in
    let trace_id = "trace-settled-cache" in
    let entry_row i =
      mk_entry ~ts:(1000.0 +. float_of_int i)
        (Printf.sprintf "tool_%d" i) (10 * i) "2026-11-28T00:00:00Z"
    in
    for i = 1 to 5 do
      Trajectory.append_entry ~masc_root:dir ~keeper_name ~trace_id (entry_row i)
    done;
    write_raw_line ~masc_root:dir ~keeper_name ~trace_id "{malformed json";
    Unix.sleepf 0.08;
    let first =
      Trajectory.read_recent_lines ~masc_root:dir ~keeper_name ~trace_id ~max_lines:10
    in
    Alcotest.(check int) "cold settled read decodes 5 valid lines" 5 (List.length first);
    let second =
      Trajectory.read_recent_lines ~masc_root:dir ~keeper_name ~trace_id ~max_lines:10
    in
    Alcotest.(check bool) "warm settled read returns cached list (physical equality)"
      true (first == second);
    let smaller =
      Trajectory.read_recent_lines ~masc_root:dir ~keeper_name ~trace_id ~max_lines:3
    in
    (* Last 3 raw lines are entry 4, entry 5, and the malformed line -> 2 decoded. *)
    Alcotest.(check int) "different max_lines uses separate cache key" 2
      (List.length smaller);
    (* Appending invalidates immediately even within the 50ms settle window. *)
    Trajectory.append_entry ~masc_root:dir ~keeper_name ~trace_id (entry_row 6);
    let after_append =
      Trajectory.read_recent_lines ~masc_root:dir ~keeper_name ~trace_id ~max_lines:10
    in
    Alcotest.(check int) "append immediately observed" 6 (List.length after_append);
    Alcotest.(check bool) "post-append list is freshly decoded" false
      (first == after_append);
    (* Deleting the file evicts the cache entry and returns empty. *)
    Unix.unlink (Trajectory.trajectory_path dir keeper_name trace_id);
    let after_unlink =
      Trajectory.read_recent_lines ~masc_root:dir ~keeper_name ~trace_id ~max_lines:10
    in
    Alcotest.(check int) "removed file returns empty" 0 (List.length after_unlink))

let () =
  Alcotest.run "Trajectory" [
    ("gate_decision", [
      Alcotest.test_case "pass" `Quick test_gate_decision_pass;
      Alcotest.test_case "reject" `Quick test_gate_decision_reject;
    ]);
    ("accumulator", [
      Alcotest.test_case "create" `Quick test_create_accumulator;
      Alcotest.test_case "record_entry" `Quick test_record_entry;
      Alcotest.test_case "increment_turn" `Quick test_increment_turn;
      Alcotest.test_case "set_turn adopts runtime turn" `Quick test_set_turn_adopts_runtime_turn;
      Alcotest.test_case "calls_in_current_turn" `Quick test_calls_in_current_turn;
    ]);
    ("finalize", [
      Alcotest.test_case "finalize completed" `Quick test_finalize;
    ]);
    ("outcome", [
      Alcotest.test_case "outcome_to_string" `Quick test_outcome_to_string;
    ]);
    ("task_id", [
      Alcotest.test_case "default none" `Quick test_task_id_default_none;
      Alcotest.test_case "set_task_id" `Quick test_set_task_id;
      Alcotest.test_case "clear_task_id" `Quick test_clear_task_id;
      Alcotest.test_case "finalize propagates" `Quick test_finalize_propagates_task_id;
      Alcotest.test_case "json with task_id" `Quick test_task_id_in_trajectory_json;
      Alcotest.test_case "json null when none" `Quick test_task_id_null_when_none;
    ]);
    ("aggregate_tool_stats", [
      Alcotest.test_case "basic aggregation" `Quick test_aggregate_basic;
      Alcotest.test_case "with errors and rejected gates" `Quick test_aggregate_with_errors;
      Alcotest.test_case "empty input" `Quick test_aggregate_empty;
      Alcotest.test_case "p95 calculation" `Quick test_aggregate_p95;
    ]);
    ("hourly_timeline", [
      Alcotest.test_case "single bucket" `Quick test_hourly_single_bucket;
      Alcotest.test_case "with errors" `Quick test_hourly_with_errors;
      Alcotest.test_case "persisted hourly rejections match tool failures" `Quick
        test_persisted_hourly_rejections_match_tool_failures;
      Alcotest.test_case "tool activity follows time and trace changes" `Quick
        test_tool_activity_follows_trace_changes;
      Alcotest.test_case "tool activity settled cache respects window expiry and appends" `Quick
        test_tool_activity_settled_cache_and_window_expiry;
      Alcotest.test_case "empty input" `Quick test_hourly_empty;
    ]);
    ("json_serialization", [
      Alcotest.test_case "structural redaction survives trajectory persistence" `Quick
        test_structurally_redacted_tool_arguments_persist_without_secrets;
      Alcotest.test_case "tool_stat to json" `Quick test_tool_stat_json_roundtrip;
      Alcotest.test_case "hourly_bucket to json" `Quick test_hourly_bucket_json;
      Alcotest.test_case "entry carries runtime/action telemetry" `Quick
        test_entry_to_json_includes_contract_and_radius;
      Alcotest.test_case "execution_id JSONL round-trip + legacy None" `Quick
        test_execution_id_roundtrip;
    ]);
    ("next_round", [
      Alcotest.test_case "empty or missing file -> 1" `Quick
        test_next_round_empty_or_missing_file;
      Alcotest.test_case "past turns only -> 1" `Quick
        test_next_round_past_turns_only;
      Alcotest.test_case "counts current-turn entries" `Quick
        test_next_round_counts_current_turn;
      Alcotest.test_case "ignores summary rows without turn" `Quick
        test_next_round_ignores_summary_rows_without_turn;
      Alcotest.test_case "widens window past initial 512" `Quick
        test_next_round_widens_past_initial_window;
      Alcotest.test_case "full-scan fallback past cap" `Quick
        test_next_round_full_scan_fallback;
      Alcotest.test_case "cache hit skips disk" `Quick
        test_next_round_cache_hit_skips_disk;
      Alcotest.test_case "evicts past-turn keys" `Quick
        test_next_round_evicts_past_turn_keys;
    ]);
    ("read_entries_since", [
      Alcotest.test_case "filter by timestamp" `Quick test_read_entries_since;
      Alcotest.test_case "rows without a gate object are not read" `Quick
        test_rows_without_a_gate_object_are_not_read;
      Alcotest.test_case "rows missing a written member are not read" `Quick
        test_rows_missing_a_written_member_are_not_read;
      Alcotest.test_case "nonexistent directory" `Quick test_read_entries_since_no_dir;
      Alcotest.test_case "read_recent_lines/read_all_lines skip malformed rows" `Quick
        test_read_recent_lines_skips_malformed_rows;
      Alcotest.test_case "summary row not counted as malformed" `Quick
        test_summary_row_not_counted_as_malformed;
      Alcotest.test_case "read_recent_lines caches settled files and invalidates on append" `Quick
        test_read_recent_lines_settled_cache_hit_and_invalidation;
    ]);
    ("keeper_trace", [
      Alcotest.test_case "dedupe_thinking_lines uses structural key" `Quick
        test_dedupe_thinking_lines_uses_structural_key;
    ]);
    ("thinking_trajectory", [
      Alcotest.test_case "content-bearing legacy row is rejected" `Quick
        test_content_bearing_thinking_row_is_rejected;
      Alcotest.test_case "persist_response_content stamps withheld block metadata" `Quick
        test_persist_response_content_per_turn_withheld;
    ]);
  ]
