(** The rows of a trace, the record a run fills, and the tool counts read from them. *)

open Masc

module Activity = Trajectory_tool_activity

let keeper_name = "test-keeper"

let with_tmpdir f =
  let dir = Filename.temp_dir "trajectory-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)

let call ?(ts = 1000.0) ?(turn = 1) ?error ?disposition ?execution_id ?(duration_ms = 10)
    ?(args = `Assoc []) tool_name : Trajectory.tool_call_entry =
  { ts
  ; ts_iso = Masc_domain.iso8601_of_unix_seconds ts
  ; turn
  ; tool_name
  ; args
  ; result = Some "ok"
  ; duration_ms
  ; error
  ; disposition
  ; execution_id
  }

let row entry = Yojson.Safe.to_string (Trajectory.entry_to_json entry)

let prepare_path ~masc_root trace_id =
  Fs_compat.mkdir_p (Trajectory.trajectories_dir masc_root keeper_name);
  Trajectory.trajectory_path masc_root keeper_name trace_id

let write path text = Out_channel.with_open_bin path (fun oc -> output_string oc text)

let append path text =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0 path (fun oc ->
    output_string oc text)

let lines rows = String.concat "" (List.map (fun row -> row ^ "\n") rows)

(* {1 Rows} *)

let test_a_call_is_read_back_as_it_was_written () =
  List.iter
    (fun entry ->
      match Trajectory.tool_call_entry_of_json (Trajectory.entry_to_json entry) with
      | Some read -> Alcotest.(check bool) "the same call" true (read = entry)
      | None -> Alcotest.fail "the row did not decode")
    [ call "tool_execute" ~execution_id:"exec-1718150400000-0001"
        ~args:(`Assoc [ "command", `String "pwd" ])
    ; call "tool_execute" ~error:"exit 1"
    ]

let test_a_row_carries_its_contract_and_radius () =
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
  let json = Trajectory.entry_to_json ~runtime_contract ~action_radius (call "tool_execute") in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "runtime keeper" "alpha"
    (json |> member "runtime_contract" |> member "keeper_name" |> to_string);
  Alcotest.(check string) "action tool" "tool_execute"
    (json |> member "action_radius" |> member "tool_name" |> to_string);
  Alcotest.(check (list string)) "observed paths are the declared ones only" [ "/tmp/work" ]
    (json |> member "action_radius" |> member "observed_paths" |> to_list
     |> List.map to_string)

let test_a_row_without_a_written_member_is_no_call () =
  let fields =
    match Trajectory.entry_to_json (call "tool_execute") with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "a row is an object"
  in
  let decodes fields = Option.is_some (Trajectory.tool_call_entry_of_json (`Assoc fields)) in
  Alcotest.(check bool) "the whole row" true (decodes fields);
  List.iter
    (fun name ->
      Alcotest.(check bool) ("without " ^ name) false (decodes (List.remove_assoc name fields)))
    [ "ts"; "ts_iso"; "turn"; "tool_name"; "args"; "duration_ms" ];
  Alcotest.(check bool) "a name that is a number" false
    (decodes (("tool_name", `Int 7) :: List.remove_assoc "tool_name" fields))

let test_redacted_arguments_reach_the_file_without_secrets () =
  with_tmpdir (fun masc_root ->
    let trace_id = "redaction-trace" in
    let args =
      Observability_redact.redact_json_value
        (`Assoc
          [ "token_hash_prefix", `String "sk-synthetic-trajectory-credential"
          ; "credential_file", `String "/fixture/credentials.toml"
          ; "token", `String "opaque-listed-key-credential"
          ; "correlation", `Assoc [ "token_hash_prefix", `String "9c723fa1" ]
          ])
    in
    Trajectory.append_entry ~masc_root ~keeper_name ~trace_id (call "probe" ~args);
    let raw =
      In_channel.with_open_bin
        (Trajectory.trajectory_path masc_root keeper_name trace_id)
        In_channel.input_all
    in
    List.iter
      (fun secret ->
        Alcotest.(check bool) "no credential in the file" false
          (String_util.contains_substring raw secret))
      [ "sk-synthetic-trajectory-credential"; "opaque-listed-key-credential" ];
    match Trajectory.read_recent_lines ~masc_root ~keeper_name ~trace_id with
    | [ Trajectory.Tool_call persisted ] ->
      Alcotest.(check string) "the other values survive"
        {|{"token_hash_prefix":"[REDACTED]","credential_file":"/fixture/credentials.toml","token":"[REDACTED]","correlation":{"token_hash_prefix":"9c723fa1"}}|}
        (Yojson.Safe.to_string persisted.args)
    | read -> Alcotest.failf "expected one call, got %d lines" (List.length read))

(* {1 The record a run fills} *)

let accumulator ?task_id ~masc_root trace_id =
  Trajectory.create_accumulator ?task_id ~masc_root ~keeper_name ~trace_id ()

let test_set_turn_adopts_runtime_turn () =
  with_tmpdir (fun masc_root ->
    let acc = accumulator ~masc_root "turns" in
    let turn () = acc.Trajectory.turn in
    (* The runtime numbers turns itself; the record adopts that number so its
       calls land on the same turn as the reasoning entries the transcript joins
       them with. *)
    Trajectory.set_turn acc 7;
    Alcotest.(check int) "adopts the runtime's turn" 7 (turn ());
    Trajectory.set_turn acc 3;
    Alcotest.(check int) "a lower turn is ignored" 7 (turn ()))

let test_finalize () =
  with_tmpdir (fun masc_root ->
    let acc = accumulator ~task_id:"task-099" ~masc_root "sealed" in
    Trajectory.set_turn acc 1;
    (match Trajectory.record_entry acc (call "tool_execute") with
     | Trajectory.Recorded -> ()
     | Trajectory.Recorder_closed -> Alcotest.fail "recording closed early");
    match Trajectory.finalize acc Trajectory.Completed with
    | Trajectory.Finalization_pending state ->
      Alcotest.failf "finalization not durable: %s" (Trajectory_buffer.outcome_label state)
    | Trajectory.Finalized summary ->
      Alcotest.(check int) "turns" 1 summary.total_turns;
      Alcotest.(check int) "calls" 1 summary.total_tool_calls;
      Alcotest.(check (option string)) "the Task it was opened with" (Some "task-099")
        summary.task_id)

(* {1 Reading a trace} *)

let recent ~masc_root trace_id = Trajectory.read_recent_lines ~masc_root ~keeper_name ~trace_id

let test_only_calls_and_withheld_reasoning_are_read () =
  with_tmpdir (fun masc_root ->
    write (prepare_path ~masc_root "mixed")
      (lines
         [ row (call "tool_execute")
         ; {|{"type":"trajectory_summary","keeper_name":"k","trace_id":"t","total_turns":0,"total_tool_calls":0,"outcome":"completed","task_id":null,"started_at":0.0,"ended_at":0.0}|}
         ; {|{"type":"thinking","ts":1000.0,"ts_iso":"2026-06-09T00:00:00Z","turn":4,"content":"secret","content_length":6,"redacted":false}|}
         ; "{not valid json"
         ]);
    match recent ~masc_root "mixed" with
    | [ Trajectory.Tool_call entry ] ->
      Alcotest.(check string) "the call" "tool_execute" entry.tool_name
    | read -> Alcotest.failf "expected the call alone, got %d lines" (List.length read))

let test_a_settled_trace_is_decoded_once () =
  with_tmpdir (fun masc_root ->
    let path = prepare_path ~masc_root "settled" in
    write path (lines (List.init 5 (fun i -> row (call (Printf.sprintf "tool_%d" i)))));
    Unix.sleepf 0.08;
    let first = recent ~masc_root "settled" in
    Alcotest.(check int) "every call" 5 (List.length first);
    Alcotest.(check bool) "the same list again" true (first == recent ~masc_root "settled");
    append path (row (call "tool_5") ^ "\n");
    Alcotest.(check int) "a call added since" 6 (List.length (recent ~masc_root "settled"));
    Unix.unlink path;
    Alcotest.(check int) "a trace that is gone" 0 (List.length (recent ~masc_root "settled")))

(* {1 Tool counts} *)

let tool name (activity : Activity.t) =
  match List.find_opt (fun (tool : Activity.tool_stat) -> tool.name = name) activity.tools with
  | Some tool -> tool
  | None -> Alcotest.failf "%s is not counted" name

let test_counts_and_durations () =
  with_tmpdir (fun masc_root ->
    write (prepare_path ~masc_root "counts")
      (lines
         (List.map row
            ([ call "tool_read_file" ~duration_ms:50
             ; call "tool_execute" ~disposition:Completed ~ts:1003.0 ~duration_ms:300
             ; call "tool_execute" ~disposition:Completed ~ts:1001.0 ~duration_ms:100
             ; call "tool_execute" ~disposition:Failed ~ts:1002.0 ~duration_ms:200 ~error:"timeout"
             ]
             (* 100, 200, ..., 2000: index round(19 * 0.95) = 18 *)
             @ List.init 20 (fun i -> call "steps" ~duration_ms:((i + 1) * 100))
             @ (call "one_slow" ~duration_ms:60_000
                :: List.init 19 (fun _ -> call "one_slow")))));
    let activity = Activity.read ~masc_root ~keeper_name ~since:0. ~retain_since:0. in
    let execute = tool "tool_execute" activity in
    Alcotest.(check (list int)) "calls, successes, failures, average, longest"
      [ 3; 2; 1; 200; 300 ]
      [ execute.call_count; execute.success_count; execute.failure_count
      ; execute.avg_duration_ms; execute.max_duration_ms ];
    Alcotest.(check string) "the newest call, not the last row"
      (Masc_domain.iso8601_of_unix_seconds 1003.0) execute.last_used_at;
    Alcotest.(check int) "p95" 1900 (tool "steps" activity).p95_duration_ms;
    Alcotest.(check int) "one slow call of twenty is the maximum, not the p95" 10
      (tool "one_slow" activity).p95_duration_ms;
    Alcotest.(check int) "the least used comes last" 1
      (List.nth activity.tools (List.length activity.tools - 1)).call_count)

let test_execution_receipts_and_missing_observations () =
  with_tmpdir (fun masc_root ->
    let path = prepare_path ~masc_root "receipts" in
    let receipt id disposition =
      row (call "send" ~execution_id:id ~disposition)
    in
    write path (lines
      [ receipt "a" Completed; receipt "b" Deferred; receipt "c" Failed
      ; row (call "send" ~execution_id:"legacy"); receipt "a" Completed ]);
    let read () = Activity.read ~masc_root ~keeper_name ~since:0. ~retain_since:0. in
    let counts expected =
      let activity = read () in
      let stats = tool "send" activity in
      Alcotest.(check (list int)) "one count per execution" expected
        [stats.call_count; stats.success_count; stats.deferred_count;
         stats.failure_count; stats.unknown_count];
      match activity.timeline with
      | [ hour ] ->
        Alcotest.(check (list int)) "hourly outcomes agree"
          [stats.call_count; stats.deferred_count; stats.failure_count; stats.unknown_count]
          [hour.call_count; hour.deferred_count; hour.error_count; hour.unknown_count]
      | _ -> Alcotest.fail "one observed hour"
    in
    counts [4; 1; 1; 1; 1];
    append path (lines [receipt "b" Completed; receipt "b" Deferred]);
    counts [4; 2; 0; 1; 1];
    append path (lines [receipt "c" Completed]);
    counts [4; 2; 0; 0; 2];
    Alcotest.(check int) "two different terminal receipts disagree" 1 (read ()).conflicting_executions;
    Alcotest.(check bool) "a conflict prevents a complete answer" true (read ()).partial_read)
;;

let test_conflicts_ignore_arrival_order () =
  with_tmpdir (fun masc_root ->
    let path = prepare_path ~masc_root "order" in
    let emit id ts tool disposition =
      row (call tool ~ts ~execution_id:id ~disposition)
    in
    write path (lines
      [ emit "a" 1. "send" Completed; emit "a" 9. "send" Deferred; emit "a" 4. "send" Failed
      ; emit "b" 4. "send" Failed; emit "b" 1. "send" Completed; emit "b" 9. "send" Deferred
      ; emit "c" 4. "send" Failed; emit "c" 8. "read" Completed; emit "c" 9. "read" Completed ]);
    let read since = Activity.read ~masc_root ~keeper_name ~since ~retain_since:0. in
    let at = read 9. in
    Alcotest.(check int) "conflicts at the latest observed time" 3 at.conflicting_executions;
    Alcotest.(check int) "no arbitrary tool attribution" 1 (List.length at.tools);
    Alcotest.(check int) "each named conflict counted once" 2 (tool "send" at).unknown_count;
    (match at.timeline with
     | [hour] -> Alcotest.(check int) "all three executions in the hour" 3 hour.unknown_count
     | _ -> Alcotest.fail "expected one observed hour");
    let expired = read 10. in
    Alcotest.(check bool) "all conflict markers leave the window" false expired.partial_read;
    Alcotest.(check int) "no later calls" 0 (List.length expired.timeline))
;;

let test_resolution_precedes_the_window () =
  with_tmpdir (fun masc_root ->
    let path = prepare_path ~masc_root "boundary" in
    let receipt ts execution_id disposition =
      row (call "send" ~ts ~execution_id ~disposition)
    in
    write path (lines
      [receipt 99. "first" Failed; receipt 100. "first" Completed
      ;receipt 99. "second" Deferred; receipt 101. "second" Completed
      ;receipt 99. "third" Completed; receipt 110. "third" Deferred
      ;row (call "send" ~ts:102. ~error:"refused")
      ;row (call "send" ~ts:102.)
      ;row (call "send" ~ts:102. ~disposition:Completed ~error:"delivery")]);
    let check ~since ~retain_since expected =
      let activity = Activity.read ~masc_root ~keeper_name ~since ~retain_since in
      let stats = tool "send" activity in
      Alcotest.(check (list int)) "outcome first, then window"
        expected [stats.call_count; stats.success_count; stats.failure_count; stats.deferred_count;
                  stats.unknown_count; activity.conflicting_executions]
    in
    check ~since:100. ~retain_since:0. [5; 2; 1; 0; 2; 1];
    check ~since:101. ~retain_since:0. [4; 2; 1; 0; 1; 0];
    check ~since:100. ~retain_since:100. [6; 3; 1; 1; 1; 0];
    check ~since:100. ~retain_since:0. [5; 2; 1; 0; 2; 1])
;;

let test_damage_survives_append_and_clears_on_repair () =
  with_tmpdir (fun masc_root ->
    let path = prepare_path ~masc_root "integrity" in
    let now = Time_compat.now () in
    let valid = row (call "send" ~ts:now ~disposition:Completed) in
    let summary = {|{"type":"trajectory_summary","keeper_name":"k","trace_id":"t","total_turns":1,"total_tool_calls":1,"outcome":{"status":"completed"},"task_id":null,"started_at":1.0,"ended_at":2.0}|} in
    let malformed =
      match Trajectory.entry_to_json (call "wrong" ~ts:now) with
      | `Assoc fields -> Yojson.Safe.to_string (`Assoc (("disposition", `String "accepted") :: fields))
      | _ -> Alcotest.fail "expected trace object"
    in
    write path (lines [valid; summary; "{broken"; malformed]);
    let read () =
      Keeper_tool_stats.read ~masc_root ~keeper_name ~window_hours:24
    in
    let check_damage n =
      let stats = read () in
      Alcotest.(check int) "only valid calls" n stats.total_entries;
      Alcotest.(check string) "partial across reads" "coverage_gap" stats.health;
      match stats.read_issues with
      | [ issue ] ->
        Alcotest.(check string) "damaged trace" "integrity.jsonl" issue.file;
        Alcotest.(check (pair int int)) "syntax and record errors" (1, 1)
          (issue.invalid_json, issue.invalid_record);
        Alcotest.(check (pair (option int) (option int))) "nonblank record positions"
          (Some 3, Some 4) (issue.first_skipped_record, issue.last_skipped_record)
      | _ -> Alcotest.fail "expected one damaged trace"
    in
    check_damage 1;
    check_damage 1;
    append path (lines [valid]);
    check_damage 2;
    write (path ^ ".fixed") (lines [valid; summary]);
    Unix.rename (path ^ ".fixed") path;
    let repaired = read () in
    Alcotest.(check int) "the replaced trace has no damage" 0 (List.length repaired.read_issues);
    Alcotest.(check bool) "the fresh source is complete" false (repaired.health = "coverage_gap"))
;;

let test_unreadable_listing () =
  with_tmpdir (fun masc_root ->
    let dir = Trajectory.trajectories_dir masc_root keeper_name in
    Fs_compat.mkdir_p (Filename.dirname dir);
    write dir "not a directory";
    let result = Activity.read ~masc_root ~keeper_name ~since:0. ~retain_since:0. in
    Alcotest.(check bool) "unreadable directory cannot prove an empty window" true result.partial_read)
;;

let test_hours () =
  with_tmpdir (fun masc_root ->
    write (prepare_path ~masc_root "first")
      (lines [ row (call "t" ~ts:1. ~error:"old"); row (call "t" ~ts:7201.) ]);
    write (prepare_path ~masc_root "second")
      (lines
         [ row (call "t" ~ts:10801.); row (call "t" ~ts:7203. ~disposition:Failed ~error:"exit 1"); row (call "t" ~ts:7202.) ]);
    let activity = Activity.read ~masc_root ~keeper_name ~since:7200. ~retain_since:0. in
    Alcotest.(check (list (triple string int int))) "hour, calls, errors"
      [ "1970-01-01T02:00:00Z", 3, 1; "1970-01-01T03:00:00Z", 1, 0 ]
      (List.map
         (fun (bucket : Activity.hourly_bucket) ->
           bucket.hour, bucket.call_count, bucket.error_count)
         activity.timeline);
    Alcotest.(check int) "the tools share the window" 4 (tool "t" activity).call_count)

(* How many calls are counted and when the newest was made. *)
let check_window ~masc_root label ~since ~retain_since expected =
  let activity = Activity.read ~masc_root ~keeper_name ~since ~retain_since in
  let calls =
    List.fold_left
      (fun calls (tool : Activity.tool_stat) -> calls + tool.call_count) 0 activity.tools
  in
  Alcotest.(check (pair int (option (float 0.)))) label expected (calls, activity.latest_ts)

let test_the_window_moves_over_files_that_stay () =
  with_tmpdir (fun masc_root ->
    let path = prepare_path ~masc_root "settled" in
    write path (lines (List.map (fun ts -> row (call "t" ~ts)) [ 1000.; 1100.; 1200. ]));
    let check = check_window ~masc_root ~retain_since:1000. in
    check "two calls" ~since:1050. (2, Some 1200.);
    check "a cutoff that lets the same calls through" ~since:1090. (2, Some 1200.);
    check "a call at the cutoff" ~since:1100. (2, Some 1200.);
    check "a cutoff past it" ~since:1100.5 (1, Some 1200.);
    check "back again" ~since:1050. (2, Some 1200.);
    check "after every call" ~since:1300. (0, None);
    append path (row (call "t" ~ts:1300.) ^ "\n");
    check "a call added since" ~since:1100.5 (2, Some 1300.))

let test_counts_follow_the_files () =
  with_tmpdir (fun masc_root ->
    let path = prepare_path ~masc_root "active" in
    let second = prepare_path ~masc_root "other" in
    let row ts = row (call "t" ~ts) in
    let check = check_window ~masc_root in
    write path (row 3600. ^ "\n{broken\n" ^ row 7200. ^ "\n" ^ row 10800.);
    write second (row 10800. ^ "\n");
    check "a last row without its newline is counted once" ~since:7200. ~retain_since:3600.
      (3, Some 10800.);
    check "and once again" ~since:7200. ~retain_since:3600. (3, Some 10800.);
    append path ("\n" ^ row 7200. ^ "\n");
    check "its newline and an older call" ~since:7200. ~retain_since:3600. (4, Some 10800.);
    check "time alone lets calls go" ~since:10800. ~retain_since:10800. (2, Some 10800.);
    check "an earlier cutoff brings them back" ~since:3600. ~retain_since:3600.
      (5, Some 10800.);
    write second (row 14400. ^ "\n");
    Unix.utimes second 1. 1.;
    check "an edit of the same size" ~since:3600. ~retain_since:3600. (5, Some 14400.);
    write (path ^ ".next") (row 7200. ^ "\n");
    Unix.rename (path ^ ".next") path;
    check "another file in its place" ~since:3600. ~retain_since:3600. (2, Some 14400.);
    Unix.unlink second;
    check "a file that is gone" ~since:3600. ~retain_since:3600. (1, Some 7200.);
    Unix.unlink path;
    check "no file left" ~since:3600. ~retain_since:3600. (0, None))

let test_unread_trace_reports_partial_counts () =
  with_tmpdir (fun masc_root ->
    let good = prepare_path ~masc_root "readable" in
    let unread = prepare_path ~masc_root "unreadable" in
    write good (lines [ row (call "t" ~ts:7200.) ]);
    let read () = Activity.read ~masc_root ~keeper_name ~since:0. ~retain_since:0. in
    Alcotest.(check bool) "first scan is complete" false (read ()).partial_read;
    Unix.mkdir unread 0o700;
    let partial = read () in
    Alcotest.(check bool) "read failure marks even a cached answer" true partial.partial_read;
    Alcotest.(check (option (float 0.))) "the readable file still counts" (Some 7200.)
      partial.latest_ts;
    Unix.rmdir unread;
    Alcotest.(check bool) "a successful scan clears the flag" false (read ()).partial_read)

(* {1 Reasoning entries} *)

let test_dedupe_thinking_lines_uses_structural_key () =
  let thinking ?(block_index = 0) ?(reasoning_kind = Trajectory.Thinking_block) () =
    Trajectory.Withheld_thinking
      { ts = 1000.0
      ; ts_iso = "2026-06-29T00:00:00Z"
      ; turn = 1
      ; block_index
      ; reasoning_kind
      ; byte_count = 12
      ; codepoint_count = Some 12
      }
  in
  let first = thinking () in
  let tool_call = Trajectory.Tool_call (call "tool_execute") in
  let next_block = thinking ~block_index:1 () in
  let other_kind = thinking ~reasoning_kind:Trajectory.Reasoning_details () in
  Alcotest.(check bool) "only the repeated block is dropped" true
    (Server_dashboard_http_keeper_api_trace.dedupe_thinking_lines
       [ first; tool_call; thinking (); next_block; other_kind ]
     = [ first; tool_call; next_block; other_kind ])

let test_withheld_size_units () =
  let row fields =
    Trajectory.trajectory_line_of_json
      (`Assoc
         ([ "type", `String "thinking"; "ts", `Float 1000.; "ts_iso", `String "now"
          ; "turn", `Int 1
          ; "identity", `Assoc [ "source", `String "trajectory_block"; "block_index", `Int 1 ]
          ; "observation", `String "withheld"; "reasoning_kind", `String "thinking"
          ; "present", `Bool true; "content", `Null; "redacted", `Bool false
          ] @ fields))
  in
  let sizes fields =
    match row fields with
    | Trajectory.Parsed_line (Withheld_thinking entry) ->
        Some (entry.byte_count, entry.codepoint_count)
    | Parsed_line (Tool_call _) | Skipped_line -> Alcotest.fail "unexpected line classification"
    | Malformed_line -> None
  in
  let check = Alcotest.(check (option (pair int (option int)))) in
  let legacy = ["char_count", `Int 8] in
  let measured = ["byte_count", `Int 8; "codepoint_count", `Int 3] in
  check "historical byte count gives no scalar count" (Some (8, None)) (sizes legacy);
  check "new measurement" (Some (8, Some 3)) (sizes measured);
  check "malformed UTF-8 has only bytes" (Some (1, None))
    (sizes ["byte_count", `Int 1; "codepoint_count", `Null]);
  check "reject ambiguous units" None (sizes (legacy @ measured));
  check "reject duplicate values" None (sizes (measured @ measured));
  check "a code point cannot span five bytes" None
    (sizes ["byte_count", `Int 5; "codepoint_count", `Int 1])

(* Every row carries the hook's turn, not the record's, and none its content. *)
let test_reasoning_blocks_are_withheld () =
  with_tmpdir (fun masc_root ->
    let acc = accumulator ~masc_root "reasoning" in
    Keeper_agent_run_thinking_trajectory.persist_response_content
      ~keeper_name ~trajectory_acc:(Some acc) ~turn:11
      [ Llm_provider.Types.Thinking { signature = None; content = String.make 5000 'a' }
      ; Llm_provider.Types.Thinking { signature = None; content = "second block" }
      ];
    Alcotest.(check (list (pair int int))) "turn and size of each block"
      [ 11, 5000; 11, 12 ]
      (List.map
         (function
          | Trajectory.Withheld_thinking entry -> entry.turn, entry.byte_count
          | Trajectory.Tool_call _ -> Alcotest.fail "expected reasoning alone")
         (recent ~masc_root "reasoning"));
    Alcotest.(check bool) "no content in the file" false
      (String_util.contains_substring
         (In_channel.with_open_bin
            (Trajectory.trajectory_path masc_root keeper_name "reasoning")
            In_channel.input_all)
         "second block"))

let test_trajectory_gap_is_scoped_and_reconciled () =
  with_tmpdir (fun masc_root ->
    let now = Time_compat.now () in
    let path = prepare_path ~masc_root "audit" in
    let gap keeper_name execution_id row_ts =
      Telemetry_coverage_gap.record ~masc_root ~source:"trajectory_tool_call" ~producer:"test"
        ~durable_store:path ~dashboard_surface:Keeper_tool_stats.dashboard_surface
        ~stale_reason:"lost" ~keeper_name ~trace_id:"audit" ~execution_id ~row_ts () in
    let read () = Keeper_tool_stats.read ~masc_root ~keeper_name ~window_hours:1 in
    let lost = now -. 20. in
    gap keeper_name "lost" lost;
    gap keeper_name "outside" (now -. 7200.);
    for i = 1 to 40 do gap "other" (string_of_int i) now done;
    write path (lines [row (call "send" ~ts:now ~execution_id:"new" ~disposition:Completed)]);
    let first = read () in
    Alcotest.(check string) "newer calls cannot clear the gap" "coverage_gap" first.health;
    Alcotest.(check int) "one in scope" 1 (List.length first.coverage_gaps);
    append path (lines [row (call "send" ~ts:lost ~execution_id:"lost" ~disposition:Completed)]);
    let after = read () in
    Alcotest.(check string) "the row returned" "ok" after.health;
    Alcotest.(check int) "resolved" 0 (List.length after.coverage_gaps);
    Alcotest.(check (option int)) "one recovery" (Some 1)
      (Json_util.get_int after.gap_summary "confirmed");
    gap keeper_name "lost" (lost -. 2.);
    Alcotest.(check string) "the same id at a different time cannot clear the gap"
      "coverage_gap" (read ()).health)

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "Trajectory"
    [ ( "rows"
      , [ case "trajectory coverage follows the lost execution" test_trajectory_gap_is_scoped_and_reconciled
        ; case "a call is read back as it was written" test_a_call_is_read_back_as_it_was_written
        ; case "a row carries its contract and radius" test_a_row_carries_its_contract_and_radius
        ; case "a row without a written member is no call"
            test_a_row_without_a_written_member_is_no_call
        ; case "redacted arguments reach the file without secrets"
            test_redacted_arguments_reach_the_file_without_secrets
        ] )
    ; ( "the record of a run"
      , [ case "set_turn adopts the runtime's turn" test_set_turn_adopts_runtime_turn
        ; case "finalize" test_finalize
        ] )
    ; ( "reading a trace"
      , [ case "only calls and withheld reasoning" test_only_calls_and_withheld_reasoning_are_read
        ; case "a settled trace is decoded once" test_a_settled_trace_is_decoded_once
        ] )
    ; ( "tool counts"
      , [ case "counts and durations" test_counts_and_durations
        ; case "the same execution settles at most once" test_execution_receipts_and_missing_observations
        ; case "conflict order and tool ownership" test_conflicts_ignore_arrival_order
        ; case "settlement and conflicts cross the cutoff" test_resolution_precedes_the_window
        ; case "trace damage survives a cache hit and append" test_damage_survives_append_and_clears_on_repair
        ; case "unreadable listing" test_unreadable_listing
        ; case "hours" test_hours
        ; case "the window moves over files that stay" test_the_window_moves_over_files_that_stay
        ; case "counts follow the files" test_counts_follow_the_files
        ; case "an unread trace reports partial counts" test_unread_trace_reports_partial_counts
        ] )
    ; ( "reasoning"
      , [ case "a repeated block is dropped" test_dedupe_thinking_lines_uses_structural_key
        ; case "historical and measured sizes" test_withheld_size_units
        ; case "blocks are withheld" test_reasoning_blocks_are_withheld
        ] )
    ]
