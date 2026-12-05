(** Exact-run activity projection guards for Keeper_autonomous_turn_source. *)

open Masc

let keeper_name = "keeper-autonomous-source"
let agent_name = "keeper-autonomous-agent"
let runtime_agent_name = "agent_core-test-runtime"
let trace_id = "trace-test-0000"

let temp_dir () =
  let dir =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "test_keeper_autonomous_turn_source_%d_%d" (Unix.getpid ())
         (Random.int 1_000_000))
  in
  (try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  dir
;;

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () -> f (Workspace.default_config dir))
;;

let ensure_trace_dir config =
  let dir = Keeper_types_support.keeper_raw_trace_dir config keeper_name in
  let rec mkdir_p path =
    if not (Sys.file_exists path)
    then (
      mkdir_p (Filename.dirname path);
      try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  mkdir_p dir;
  dir
;;

let raw_record ~worker_run_id ~seq ~ts ~record_type fields =
  `Assoc
    (("trace_version", `Int Agent_core.Raw_trace.trace_version)
     :: ("worker_run_id", `String worker_run_id)
     :: ("seq", `Int seq)
     :: ("ts", `Float ts)
     :: ("agent_name", `String runtime_agent_name)
     :: ("session_id", `String trace_id)
     :: ("record_type", `String (Agent_core.Raw_trace.record_type_to_string record_type))
     :: fields)
;;

let run_lines ~worker_run_id ~start_seq ~base_ts ~prompt ~final_text =
  [ raw_record ~worker_run_id ~seq:start_seq ~ts:base_ts
      ~record_type:Agent_core.Raw_trace.Run_started
      [ "prompt", `String prompt; "model", `String "test-model" ]
  ; raw_record ~worker_run_id ~seq:(start_seq + 1) ~ts:(base_ts +. 1.)
      ~record_type:Agent_core.Raw_trace.Assistant_block
      [ "block_index", `Int 0
      ; "block_kind", `String "thinking"
      ; ( "assistant_block"
        , `Assoc
            [ "type", `String "thinking"
            ; "thinking", `String "private chain of thought"
            ] )
      ]
  ; raw_record ~worker_run_id ~seq:(start_seq + 2) ~ts:(base_ts +. 2.)
      ~record_type:Agent_core.Raw_trace.Tool_execution_started
      [ "tool_name", `String "Read"
      ; "tool_input", `Assoc [ "path", `String "secret.ml" ]
      ; "tool_use_id", `String ("tool-" ^ worker_run_id)
      ; "tool_turn", `Int 1
      ; "tool_planned_index", `Int 0
      ; "tool_batch_index", `Int 0
      ; "tool_batch_size", `Int 1
      ; "tool_execution_mode", `String "serial"
      ]
  ; raw_record ~worker_run_id ~seq:(start_seq + 3) ~ts:(base_ts +. 3.)
      ~record_type:Agent_core.Raw_trace.Tool_execution_finished
      [ "tool_name", `String "Read"
      ; "tool_result", `String {|{"files":["target.ml"]}|}
      ; "tool_error", `Bool false
      ; "tool_use_id", `String ("tool-" ^ worker_run_id)
      ; "tool_turn", `Int 1
      ; "tool_planned_index", `Int 0
      ; "tool_batch_index", `Int 0
      ; "tool_batch_size", `Int 1
      ]
  ; raw_record ~worker_run_id ~seq:(start_seq + 4) ~ts:(base_ts +. 4.)
      ~record_type:Agent_core.Raw_trace.Run_finished
      [ "final_text", `String final_text; "stop_reason", `String "end_turn" ]
  ]
;;

let write_lines path lines =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out oc)
    (fun () ->
      List.iter
        (fun line -> output_string oc (Yojson.Safe.to_string line ^ "\n"))
        lines)
;;

let run_ref ~path ~worker_run_id ~start_seq =
  { Turn_record.worker_run_id
  ; path
  ; start_seq
  ; end_seq = start_seq + 4
  ; agent_name = runtime_agent_name
  ; session_id = trace_id
  }
;;

let write_turn_record ?(execution_ids = []) config ~absolute_turn ~turn_kind ~raw_trace_run_ref =
  Keeper_turn_record_writer.write ~request_observations:[]
    ~model_input_window:None
    ~response_observed_model_input:None ~refused_model_input:None
    ~config
    ~keeper_name
    ~agent_name
    ~turn_kind
    ~trace_id
    ~absolute_turn
    ~runtime_profile:"test-runtime"
    ~selected_model:(Some "public-model")
    ~finish_reason:(Some "completed")
    ~context_window:None
    ~price_input_per_million:None
    ~price_output_per_million:None
    ~request_latency_ms:None
    ~ttfrc_ms:None
    ~request_wire_observation:None
    ~raw_trace_run_ref
    ~sampling:
      { temperature = None
      ; top_p = None
      ; max_tokens = None
      ; enable_thinking = None
      }
    ~turn_output_tokens:None
    ~usage:
      { input_tokens = None
      ; output_tokens = None
      ; cache_creation_input_tokens = None
      ; cache_read_input_tokens = None
      ; scope = Runtime_usage_scope.Usage_scope_unavailable
      ; input_provenance = None
      }
    ~execution_ids
    ~blocks:[]
    ~input_components:None
    ~tool_surface_ref:None
    ()
;;

let keeper_chat_appended_for expected_name frame =
  match Sse.data_payload_of_frame frame with
  | Error Sse.Missing_data_payload -> false
  | Ok payload ->
    (match Yojson.Safe.from_string payload with
     | `Assoc fields ->
       List.assoc_opt "type" fields = Some (`String "keeper_chat_appended")
       && List.assoc_opt "name" fields = Some (`String expected_name)
     | _ -> false
     | exception Yojson.Json_error _ -> false)
;;

let trace_path config suffix =
  Filename.concat (ensure_trace_dir config) ("turn-0000000000000-" ^ suffix ^ ".jsonl")
;;

let test_projects_exact_run_outcome_and_activity () =
  with_workspace @@ fun config ->
  let path = trace_path config "exact" in
  let first = run_lines ~worker_run_id:"run-first" ~start_seq:1 ~base_ts:1000.
      ~prompt:"direct user text" ~final_text:"wrong provider attempt" in
  let selected = run_lines ~worker_run_id:"run-selected" ~start_seq:5 ~base_ts:2000.
      ~prompt:Keeper_unified_prompt.autonomous_wake_marker ~final_text:"selected outcome" in
  write_lines path (first @ selected);
  write_turn_record config ~absolute_turn:41 
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id:"run-selected" ~start_seq:5));
  match Keeper_autonomous_turn_source.load_recent ~config ~keeper_name () with
  | [ turn ] ->
    Alcotest.(check string) "typed turn ref" "trace-test-0000#41" turn.turn_id;
    Alcotest.(check (option string)) "only selected run outcome"
      (Some "selected outcome") turn.final_text;
    Alcotest.(check (float 0.001)) "selected run timestamp" 2000. turn.started_at;
    (match turn.trace with
     | [ Keeper_chat_blocks.Trace_think thinking
       ; Keeper_chat_blocks.Trace_tool tool
       ] ->
       Alcotest.(check bool) "thinking step declares withheld content" true
         thinking.content_withheld;
       Alcotest.(check string) "thinking content is not public" "" thinking.text;
       Alcotest.(check string) "tool name" "Read" tool.name;
       Alcotest.(check (option string)) "provider correlation identity is not public" None tool.tool_call_id;
       Alcotest.(check (option string)) "tool duration" (Some "1000ms") tool.dur;
       Alcotest.(check bool) "tool input is not public" true (tool.args = None);
       Alcotest.(check bool) "tool result is not public" true (tool.result = None)
     | trace ->
       Alcotest.failf "expected think + tool trace, got %d step(s)"
         (List.length trace))
  | turns -> Alcotest.failf "expected one exact turn, got %d" (List.length turns)
;;

let test_execution_identity_joins_exact_occurrence () =
  with_workspace @@ fun config ->
  let path = trace_path config "execution" in
  let worker_run_id = "run-selected" in
  let original = run_lines ~worker_run_id ~start_seq:1 ~base_ts:2000.
      ~prompt:Keeper_unified_prompt.autonomous_wake_marker ~final_text:"edited twice" in
  let replace fields = function
    | `Assoc old -> `Assoc (fields @ List.filter (fun (key, _) -> not (List.mem_assoc key fields)) old)
    | _ -> Alcotest.fail "raw fixture must be an object"
  in
  let start = List.nth original 2 and finish = List.nth original 3 in
  let second_start = replace [ "seq", `Int 5; "ts", `Float 2004.; "tool_turn", `Int 2 ] start in
  let second_finish = replace [ "seq", `Int 6; "ts", `Float 2005.; "tool_turn", `Int 2 ] finish in
  write_lines path [ List.nth original 0; List.nth original 1; start; finish;
    second_start; second_finish; replace [ "seq", `Int 7; "ts", `Float 2006. ] (List.nth original 4) ];
  let execution_ids = List.map Ids.Execution_id.of_string [ "exec-first"; "exec-second"; "exec-foreign"; "exec-child"; "exec-second-child"; "exec-malformed-child" ] in
  let selected_run = { (run_ref ~path ~worker_run_id ~start_seq:1) with end_seq = 7 } in
  write_turn_record ~execution_ids config ~absolute_turn:428 ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some selected_run);
  let ledger =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace.dated_store_root config) Tool_calls)
  in
  let row ~id ~invocation_turn ~keeper_turn =
    `Assoc [ "record_kind", `String "tool_call"; "ts", `Float 2005.;
      "keeper", `String keeper_name; "execution_id", `String id;
      "trace_id", `String trace_id; "session_id", `String trace_id;
      "turn_kind", `String "autonomous"; "keeper_turn_id", `Int keeper_turn;
      "turn", `Int invocation_turn; "planned_index", `Int 0;
      "tool_use_id", `String "tool-run-selected"; "tool", `String "Read" ]
  in
  List.iter (Dated_jsonl.append ledger)
    [ row ~id:"exec-first" ~invocation_turn:1 ~keeper_turn:428;
      row ~id:"exec-second" ~invocation_turn:2 ~keeper_turn:428;
      row ~id:"exec-foreign" ~invocation_turn:1 ~keeper_turn:429;
      (* The TurnRecord also owns these committed inline child executions.
         Their local slot zero must not obscure the outer raw invocation. *)
      replace [ "composition_node_id", `String "comment";
        "tool", `String "masc_board_comment" ]
        (row ~id:"exec-child" ~invocation_turn:1 ~keeper_turn:428);
      replace [ "composition_node_id", `String "reaction";
        "tool", `String "masc_board_reaction" ]
        (row ~id:"exec-second-child" ~invocation_turn:2 ~keeper_turn:428);
      replace [ "composition_node_id", `Int 0 ]
        (row ~id:"exec-malformed-child" ~invocation_turn:1 ~keeper_turn:428) ];
  let ids () =
    match Keeper_autonomous_turn_source.load_recent ~config ~keeper_name () with
    | [ turn ] -> List.filter_map (function
        | Keeper_chat_blocks.Trace_tool tool -> Some (Option.map Ids.Execution_id.to_string tool.execution_id)
        | _ -> None) turn.trace
    | _ -> Alcotest.fail "expected selected autonomous turn"
  in
  Alcotest.(check (list (option string))) "top-level identities survive repeated provider ids and inline child slots"
    [ Some "exec-first"; Some "exec-second" ] (ids ());
  Dated_jsonl.append ledger (row ~id:"exec-first" ~invocation_turn:1 ~keeper_turn:428);
  Alcotest.(check (list (option string))) "ambiguous canonical id remains unlinked"
    [ None; Some "exec-second" ] (ids ());
  (* A different raw sequence cannot make a duplicated invocation unique. *)
  write_lines path [ List.nth original 0; List.nth original 1;
    replace [ "tool_turn", `Int 2 ] start;
    replace [ "seq", `Int 4; "ts", `Float 2002.5; "tool_turn", `Int 2 ] start;
    replace [ "seq", `Int 5; "tool_turn", `Int 2 ] finish;
    replace [ "seq", `Int 7; "ts", `Float 2006. ] (List.nth original 4) ];
  Alcotest.(check (list (option string))) "duplicate raw starts cannot share unique exec-second"
    [ None; None; None ] (ids ())
;;

(* A history read remembers what a run said while the run's file keeps the
   identity it had when read (device, inode, size, modification time), and
   reads the run again once any of them changes. The first proof rewrites the
   file in place to the same length with a different outcome and puts its
   modification time back: the remembered outcome is served, so the run was
   not parsed again. The second changes the length. *)
let pinned_mtime = 1_700_000_000.

let final_text_of_single_turn config =
  match Keeper_autonomous_turn_source.load_recent ~config ~keeper_name () with
  | [ turn ] -> turn.final_text
  | turns -> Alcotest.failf "expected one turn, got %d" (List.length turns)
;;

let test_a_run_is_parsed_again_only_when_its_file_changes () =
  with_workspace @@ fun config ->
  let path = trace_path config "remembered" in
  let lines final_text =
    run_lines ~worker_run_id:"run-remembered" ~start_seq:1 ~base_ts:5000.
      ~prompt:Keeper_unified_prompt.autonomous_wake_marker ~final_text
  in
  write_lines path (lines "first outcome");
  Unix.utimes path pinned_mtime pinned_mtime;
  write_turn_record config ~absolute_turn:44
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id:"run-remembered" ~start_seq:1));
  Alcotest.(check (option string)) "the run is read" (Some "first outcome")
    (final_text_of_single_turn config);
  let same_length =
    String.concat "" (List.map (fun line -> Yojson.Safe.to_string line ^ "\n") (lines "other outcome"))
  in
  let inode_before = (Unix.stat path).Unix.st_ino in
  let channel = open_out_gen [ Open_wronly; Open_binary ] 0o644 path in
  Fun.protect ~finally:(fun () -> close_out channel) (fun () -> output_string channel same_length);
  Unix.utimes path pinned_mtime pinned_mtime;
  Alcotest.(check int) "rewritten in place" inode_before (Unix.stat path).Unix.st_ino;
  Alcotest.(check (option string)) "an unchanged identity serves what was read"
    (Some "first outcome") (final_text_of_single_turn config);
  write_lines path (lines "a longer revised outcome");
  Unix.utimes path pinned_mtime pinned_mtime;
  Alcotest.(check (option string)) "a changed length is read again"
    (Some "a longer revised outcome") (final_text_of_single_turn config)
;;

let test_direct_marker_spoof_is_excluded () =
  with_workspace @@ fun config ->
  let path = trace_path config "direct" in
  write_lines path
    (run_lines ~worker_run_id:"run-direct" ~start_seq:1 ~base_ts:3000.
       ~prompt:Keeper_unified_prompt.autonomous_wake_marker ~final_text:"spoof");
  write_turn_record config ~absolute_turn:42 
    ~turn_kind:Turn_record.Direct
    ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id:"run-direct" ~start_seq:1));
  Alcotest.(check int) "producer-owned kind excludes direct marker spoof" 0
    (List.length (Keeper_autonomous_turn_source.load_recent ~config ~keeper_name ()))
;;

let test_missing_or_outside_trace_is_skipped () =
  with_workspace @@ fun config ->
  let outside = Filename.concat config.Workspace.base_path "outside.jsonl" in
  write_lines outside
    (run_lines ~worker_run_id:"run-outside" ~start_seq:1 ~base_ts:4000.
       ~prompt:"ignored" ~final_text:"must not leak");
  write_turn_record config ~absolute_turn:43 
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path:outside ~worker_run_id:"run-outside" ~start_seq:1));
  Alcotest.(check int) "path outside keeper trace store is rejected" 0
    (List.length (Keeper_autonomous_turn_source.load_recent ~config ~keeper_name ()))
;;

let replace_raw_field_at ~index ~field ~value records =
  List.mapi
    (fun current record ->
      if current <> index
      then record
      else
        match record with
        | `Assoc fields -> `Assoc ((field, value) :: List.remove_assoc field fields)
        | other -> other)
    records
;;

(* The trace format is a hard cut: a run written with an older
   trace_version can never become readable, so the reader caches the
   rejection per (path, run). The proof is behavioral — after the first
   rejection, overwriting the file with a current-version trace must NOT
   resurrect the run, because the reader never opens the file again. *)
let test_version_rejected_run_is_not_reread () =
  with_workspace @@ fun config ->
  let path = trace_path config "old-version" in
  let records =
    run_lines ~worker_run_id:"run-old" ~start_seq:1 ~base_ts:5000.
      ~prompt:"ignored" ~final_text:"stale"
    |> replace_raw_field_at ~index:0 ~field:"trace_version" ~value:(`Int 3)
  in
  write_lines path records;
  let turn_count () =
    List.length (Keeper_autonomous_turn_source.load_recent ~config ~keeper_name ())
  in
  write_turn_record config ~absolute_turn:47
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id:"run-old" ~start_seq:1));
  Alcotest.(check int) "old trace_version run is rejected" 0 (turn_count ());
  (* Same path and run id, now with a current-version trace: the cached
     rejection must suppress the re-read. *)
  write_lines path
    (run_lines ~worker_run_id:"run-old" ~start_seq:1 ~base_ts:5000.
       ~prompt:Keeper_unified_prompt.autonomous_wake_marker
       ~final_text:"resurrected");
  Alcotest.(check int) "rejected run is not re-read after rewrite" 0 (turn_count ())
;;

(* Deletion is one-way (hard-cut cleanup, retention pruning): a missing
   referenced file never comes back, so the reader caches the miss per
   (path, run) the same way it caches a version rejection. The proof: a
   record whose trace file never exists, then a valid trace placed at the
   same path -- the second load must still skip it. *)
let test_missing_trace_run_is_not_reread () =
  with_workspace @@ fun config ->
  let path = trace_path config "vanished" in
  let turn_count () =
    List.length (Keeper_autonomous_turn_source.load_recent ~config ~keeper_name ())
  in
  write_turn_record config ~absolute_turn:48
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id:"run-gone" ~start_seq:1));
  Alcotest.(check int) "missing trace run is rejected" 0 (turn_count ());
  write_lines path
    (run_lines ~worker_run_id:"run-gone" ~start_seq:1 ~base_ts:5000.
       ~prompt:Keeper_unified_prompt.autonomous_wake_marker
       ~final_text:"too late");
  Alcotest.(check int) "missing run is not re-read after the file appears" 0
    (turn_count ())
;;

let test_mismatched_raw_trace_runtime_identity_is_skipped () =  with_workspace @@ fun config ->
  let path = trace_path config "runtime-identity-mismatch" in
  let records =
    run_lines ~worker_run_id:"run-mismatch" ~start_seq:1 ~base_ts:4500.
      ~prompt:"ignored" ~final_text:"must not be attributed"
    |> replace_raw_field_at ~index:3 ~field:"agent_name"
         ~value:(`String "agent_core-other-runtime")
  in
  write_lines path records;
  write_turn_record config ~absolute_turn:44 
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:
      (Some (run_ref ~path ~worker_run_id:"run-mismatch" ~start_seq:1));
  Alcotest.(check int) "raw runtime identity mismatch is rejected" 0
    (List.length (Keeper_autonomous_turn_source.load_recent ~config ~keeper_name ()))
;;

let test_mismatched_raw_trace_session_identity_is_skipped () =
  with_workspace @@ fun config ->
  let path = trace_path config "session-identity-mismatch" in
  let records =
    run_lines ~worker_run_id:"run-mismatch" ~start_seq:1 ~base_ts:4600.
      ~prompt:"ignored" ~final_text:"must not be attributed"
    |> replace_raw_field_at ~index:4 ~field:"session_id"
         ~value:(`String "trace-other-9999")
  in
  write_lines path records;
  write_turn_record config ~absolute_turn:45 
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:
      (Some (run_ref ~path ~worker_run_id:"run-mismatch" ~start_seq:1));
  Alcotest.(check int) "raw session identity mismatch is rejected" 0
    (List.length (Keeper_autonomous_turn_source.load_recent ~config ~keeper_name ()))
;;

let test_since_and_limit_use_current_records () =
  with_workspace @@ fun config ->
  let write index base_ts text =
    let path = trace_path config (string_of_int index) in
    let worker_run_id = "run-" ^ string_of_int index in
    write_lines path
      (run_lines ~worker_run_id ~start_seq:1 ~base_ts ~prompt:"ignored" ~final_text:text);
    write_turn_record config ~absolute_turn:index 
      ~turn_kind:Turn_record.Autonomous
      ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id ~start_seq:1))
  in
  write 1 1000. "older";
  write 2 5000. "newer";
  let turns =
    Keeper_autonomous_turn_source.load_recent ~config ~keeper_name ~limit:1 ~since:2000. ()
  in
  Alcotest.(check (list (option string))) "newest exact record only"
    [ Some "newer" ]
    (List.map (fun (turn : Keeper_autonomous_turn_source.turn) -> turn.final_text) turns)
;;

let test_committed_autonomous_turn_invalidates_live_chat () =
  with_workspace @@ fun config ->
  let path = trace_path config "live-chat" in
  let worker_run_id = "run-live-chat" in
  write_lines path
    (run_lines ~worker_run_id ~start_seq:1 ~base_ts:6000.
       ~prompt:Keeper_unified_prompt.autonomous_wake_marker
       ~final_text:"visible without reload");
  let visible_turns_at_broadcast = ref None in
  let subscriber_id =
    Printf.sprintf "autonomous-chat-live-%d-%d" (Unix.getpid ())
      (Random.int 1_000_000)
  in
  Eio.Switch.run @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external subscriber_id);
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:subscriber_id
    ~callback:(fun (ev : Sse.external_event) ->
      let frame = ev.Sse.ext_frame in
      if keeper_chat_appended_for keeper_name frame
      then
        visible_turns_at_broadcast :=
          Some
            (Keeper_autonomous_turn_source.load_recent
               ~config ~keeper_name ()))
    ();
  write_turn_record config ~absolute_turn:46 
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:
      (Some (run_ref ~path ~worker_run_id ~start_seq:1));
  match !visible_turns_at_broadcast with
  | Some [ turn ] ->
    Alcotest.(check (option string)) "committed outcome is readable at broadcast"
      (Some "visible without reload") turn.final_text
  | Some turns ->
    Alcotest.failf "expected one committed turn at broadcast, got %d"
      (List.length turns)
  | None -> Alcotest.fail "committed autonomous turn emitted no chat invalidation"
;;

let test_direct_turn_does_not_duplicate_chat_invalidation () =
  with_workspace @@ fun config ->
  let invalidations = ref 0 in
  let subscriber_id =
    Printf.sprintf "direct-chat-live-%d-%d" (Unix.getpid ())
      (Random.int 1_000_000)
  in
  Eio.Switch.run @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external subscriber_id);
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:subscriber_id
    ~callback:(fun (ev : Sse.external_event) ->
      let frame = ev.Sse.ext_frame in
      if keeper_chat_appended_for keeper_name frame then incr invalidations)
    ();
  write_turn_record config ~absolute_turn:47 
    ~turn_kind:Turn_record.Direct ~raw_trace_run_ref:None;
  Alcotest.(check int) "direct chat path owns its invalidation" 0 !invalidations
;;

(* The AGENT_CORE runtime identity is opaque here. The reader validates it against
   the selected raw rows without comparing it to the Keeper identity. *)
let agent_core_run_ref ~agent_name ~session_id : Agent_core.Raw_trace.run_ref =
  { worker_run_id = "wr-exact-run"
  ; path = "/keepers/" ^ keeper_name ^ "/raw-traces/turn-exact.jsonl"
  ; start_seq = 1
  ; end_seq = 4
  ; agent_name
  ; session_id
  }
;;

let test_runtime_identity_is_recorded_not_compared () =
  let runtime_agent_name = "agent_core-ollama_cloud.deepseek-v4-flash" in
  match
    Keeper_agent_run.For_testing.turn_record_raw_trace_run_ref
      ~expected_session_id:trace_id
      (agent_core_run_ref ~agent_name:runtime_agent_name ~session_id:(Some trace_id))
  with
  | Error detail -> Alcotest.failf "runtime identity was compared, not recorded: %s" detail
  | Ok (recorded : Turn_record.raw_trace_run_ref) ->
    Alcotest.(check string) "records the runtime identity verbatim" runtime_agent_name
      recorded.agent_name;
    Alcotest.(check string) "records the keeper session identity" trace_id
      recorded.session_id
;;

let test_keeper_agent_identity_is_also_accepted () =
  match
    Keeper_agent_run.For_testing.turn_record_raw_trace_run_ref
      ~expected_session_id:trace_id
      (agent_core_run_ref ~agent_name ~session_id:(Some trace_id))
  with
  | Error detail -> Alcotest.failf "expected the reference to be recorded: %s" detail
  | Ok (recorded : Turn_record.raw_trace_run_ref) ->
    Alcotest.(check string) "records the supplied identity" agent_name recorded.agent_name
;;

let test_session_identity_mismatch_is_rejected () =
  match
    Keeper_agent_run.For_testing.turn_record_raw_trace_run_ref
      ~expected_session_id:trace_id
      (agent_core_run_ref ~agent_name ~session_id:(Some "trace-other-9999"))
  with
  | Ok _ -> Alcotest.fail "a foreign session identity was recorded"
  | Error _ -> ()
;;

let test_absent_session_identity_is_rejected () =
  match
    Keeper_agent_run.For_testing.turn_record_raw_trace_run_ref
      ~expected_session_id:trace_id
      (agent_core_run_ref ~agent_name ~session_id:None)
  with
  | Ok _ -> Alcotest.fail "a reference without session identity was recorded"
  | Error _ -> ()
;;

(* The wake prompt is the user turn every autonomous cycle is woken with, and
   it is kept by the durable checkpoint, so it is worth bounding: its cost
   recurs on every later turn that replays the history. *)

let test_wake_prompt_validation_rejects_blank_and_unbounded () =
  let validate = Env_config_keeper.KeeperAutonomous.validate_wake_prompt in
  Alcotest.(check bool)
    "blank is rejected rather than folded into the default"
    true
    (Result.is_error (validate "   "));
  Alcotest.(check bool) "empty is rejected" true (Result.is_error (validate ""));
  let bound = Env_config_keeper.KeeperAutonomous.max_wake_prompt_bytes in
  Alcotest.(check bool)
    "a value at the bound is admitted"
    true
    (Result.is_ok (validate (String.make bound 'x')));
  Alcotest.(check bool)
    "one byte over the bound is rejected"
    true
    (Result.is_error (validate (String.make (bound + 1) 'x')));
  match validate "  ask a better question  " with
  | Error reason -> Alcotest.failf "a valid prompt was rejected: %s" reason
  | Ok value ->
    Alcotest.(check string) "surrounding whitespace is trimmed"
      "ask a better question" value
;;

(* Ordering matters: the literal case must run before this process sets the
   fleet variable, because OCaml's Unix has no unsetenv to undo it. *)
let test_wake_prompt_resolution_order () =
  let resolve () = Env_config_keeper.KeeperAutonomous.wake_prompt () in
  Alcotest.(check string)
    "no fleet value resolves to the literal"
    Keeper_unified_prompt.autonomous_wake_marker
    (resolve ());
  Unix.putenv "MASC_KEEPER_AUTONOMOUS_WAKE_PROMPT" "fleet asks";
  Alcotest.(check string)
    "a set fleet value is used"
    "fleet asks"
    (resolve ());
  (* A set-but-invalid fleet value must surface, not silently restore the
     default -- otherwise a typo reads as "configuration had no effect". *)
  Unix.putenv "MASC_KEEPER_AUTONOMOUS_WAKE_PROMPT" "   ";
  Alcotest.check_raises
    "a blank fleet value raises instead of falling back"
    (Env_config_core.Config_error
       "autonomous.wake_prompt: autonomous wake prompt must not be blank")
    (fun () -> ignore (resolve ()))
;;

(* Every row of the full-history body carries a non-blank [id]. The autonomous
   rows are projected from turn records instead of the chat store, so the
   projection has to mint one. The dashboard, the TUI and the Linux app do not
   read this body: they read /chat/history/page, which carries chat-store rows
   only. *)
let test_dashboard_history_autonomous_rows_carry_id () =
  with_workspace @@ fun config ->
  let path = trace_path config "history-id" in
  let worker_run_id = "run-history-id" in
  write_lines path
    (run_lines ~worker_run_id ~start_seq:1 ~base_ts:7000.
       ~prompt:Keeper_unified_prompt.autonomous_wake_marker
       ~final_text:"visible in history");
  write_turn_record config ~absolute_turn:48 
    ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id ~start_seq:1));
  match
    Server_dashboard_http_keeper_chat_history.keeper_chat_history_json config keeper_name
  with
  | Ok (`List rows) ->
    Alcotest.(check int) "one autonomous row in history" 1 (List.length rows);
    List.iter
      (fun row ->
        match row with
        | `Assoc fields ->
          (match List.assoc_opt "id" fields with
           | Some (`String id) when String.length id > 0 ->
             Alcotest.(check string) "id is namespaced off the turn ref"
               "autonomous:trace-test-0000#48" id
           | _ ->
             Alcotest.fail
               "autonomous history row carries no id")
        | _ -> Alcotest.fail "history row is not an object")
      rows
  | Ok _ -> Alcotest.fail "history body is not a list"
  | Error error -> Alcotest.fail (Server_keeper_chat_history_read.error_to_string error)
;;

let test_transcript_rows_keep_stream_contract () =
  (* Positive control for the page route's omission (#42200): the transcript
     route keeps [stream_contract] because the dashboard reads it there.
     Threading [~omit_stream_contract:true] into the transcript call site
     fails this. *)
  with_workspace @@ fun config ->
  let base_dir = (config : Workspace.config).base_path in
  let masc_dir = Common.masc_dir_from_base_path ~base_path:base_dir in
  let rec mkdir_p path =
    if not (Sys.file_exists path)
    then (
      mkdir_p (Filename.dirname path);
      try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  let dir = Filename.concat masc_dir "keeper_chat" in
  mkdir_p dir;
  let oc = open_out (Filename.concat dir (keeper_name ^ ".jsonl")) in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () ->
    output_string oc
      (Yojson.Safe.to_string
         (`Assoc
            [ "id", `String "t1"
            ; "role", `String "user"
            ; "content", `String "hi"
            ; "ts", `Float 1.0
            ])
       ^ "\n"));
  match
    Server_dashboard_http_keeper_chat_history.keeper_chat_history_json config keeper_name
  with
  | Ok (`List rows) ->
    Alcotest.(check int) "one direct row in history" 1 (List.length rows);
    List.iter
      (fun row ->
        Alcotest.(check bool)
          "transcript row keeps stream_contract"
          true
          (match row with
           | `Assoc fields -> List.mem_assoc "stream_contract" fields
           | _ -> false))
      rows
  | Ok _ -> Alcotest.fail "history body is not a list"
  | Error error -> Alcotest.fail (Server_keeper_chat_history_read.error_to_string error)
;;

let test_failed_exact_run_never_caches_empty_history () =
  with_workspace @@ fun config ->
  let path = trace_path config "strict-history-read" in
  let worker_run_id = "run-strict-history-read" in
  let lines = run_lines ~worker_run_id ~start_seq:1 ~base_ts:8000.
      ~prompt:Keeper_unified_prompt.autonomous_wake_marker ~final_text:"repaired exact run" in
  write_lines path lines;
  write_turn_record config ~absolute_turn:49 ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id ~start_seq:1));
  let oc = open_out path in
  output_string oc "{unreadable exact run}\n";
  close_out oc;
  let result = Server_keeper_chat_history_read.cached_json ~config ~keeper_name ~ttl:60.
      ~render:(fun _ _ -> Alcotest.fail "failed exact run reached successful rendering") in
  (match result with
   | Error (Server_keeper_chat_history_read.History_unavailable _) -> ()
   | Error Server_keeper_chat_history_read.Unknown_keeper | Ok _ ->
     Alcotest.fail "failed exact run became a successful empty history");
  let key = Printf.sprintf "keeper:chat-history:%s:%s" (Workspace.masc_dir config) keeper_name in
  Alcotest.(check bool) "failed exact run publishes no cache" false
    (Option.is_some (Dashboard_cache.peek key));
  Alcotest.(check int) "best-effort activity reader retains its skip behavior" 0
    (Keeper_autonomous_turn_source.load_recent ~config ~keeper_name () |> List.length);
  write_lines path lines;
  match Server_dashboard_http_keeper_chat_history.keeper_chat_history_json config keeper_name with
  | Ok (`List [ _ ]) -> ()
  | Ok _ -> Alcotest.fail "repaired exact run did not return its autonomous row"
  | Error error -> Alcotest.fail (Server_keeper_chat_history_read.error_to_string error)
;;

let require_snapshot = function
  | Ok snapshot -> snapshot
  | Error detail -> Alcotest.fail detail
;;

let test_snapshot_revalidation_keeps_current_records () =
  with_workspace @@ fun config ->
  let module Source = Keeper_autonomous_turn_source in
  write_turn_record config ~absolute_turn:1 ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:None;
  let previous = Source.read_snapshot_result ~config ~keeper_name () |> require_snapshot in
  let unchanged = Source.read_snapshot_result ~config ~keeper_name ~previous () |> require_snapshot in
  Alcotest.(check string) "unchanged selected records retain their fingerprint"
    (Source.snapshot_fingerprint previous) (Source.snapshot_fingerprint unchanged);
  write_turn_record config ~absolute_turn:2 ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:None;
  let changed = Source.read_snapshot_result ~config ~keeper_name ~previous () |> require_snapshot in
  Alcotest.(check bool) "later committed record changes freshness" true
    (not (String.equal (Source.snapshot_fingerprint previous) (Source.snapshot_fingerprint changed)));
  let store = Dated_jsonl.open_store
      (Dated_jsonl.Store.keeper (Workspace.dated_store_root config)
         ~keeper:keeper_name Dated_jsonl.Store.Keeper.Turn_records) in
  Dated_jsonl.append store (`Assoc ["invalid_turn_record", `Bool true]);
  match Source.read_snapshot_result ~config ~keeper_name ~previous:changed () with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "previous valid snapshot hid a current invalid record"
;;

let test_snapshot_revalidation_keeps_storage_errors () =
  with_workspace @@ fun config ->
  let module Source = Keeper_autonomous_turn_source in
  write_turn_record config ~absolute_turn:1 ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:None;
  let previous = Source.read_snapshot_result ~config ~keeper_name () |> require_snapshot in
  let location = Dated_jsonl.Store.keeper (Workspace.dated_store_root config)
      ~keeper:keeper_name Dated_jsonl.Store.Keeper.Turn_records in
  let root = Dated_jsonl.Store.dir location in
  let retained = root ^ ".retained" in
  Unix.rename root retained;
  Unix.symlink retained root;
  Fun.protect
    ~finally:(fun () -> Unix.unlink root; Unix.rename retained root)
    (fun () ->
      match Source.read_snapshot_result ~config ~keeper_name ~previous () with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "previous snapshot hid a current symbolic-link store")
;;

let test_initial_reply_reads_only_latest_exact_run_without_tool_ledger () =
  with_workspace @@ fun config ->
  let old_path = trace_path config "initial-old" in
  let latest_path = trace_path config "initial-latest" in
  let oc = open_out old_path in
  output_string oc "not JSON\n"; close_out oc;
  write_turn_record config ~absolute_turn:600 ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path:old_path ~worker_run_id:"old" ~start_seq:1));
  write_lines latest_path (run_lines ~worker_run_id:"initial-latest" ~start_seq:1
    ~base_ts:3000. ~prompt:"wake" ~final_text:"latest committed reply");
  write_turn_record ~execution_ids:[Ids.Execution_id.of_string "initial-execution"]
    config ~absolute_turn:601 ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path:latest_path ~worker_run_id:"initial-latest" ~start_seq:1));
  (* A tool-ledger read would fail: the store root is a regular file. *)
  let ledger_root = Dated_jsonl.Store.dir
      (Dated_jsonl.Store.at (Workspace.dated_store_root config) Tool_calls) in
  write_lines ledger_root [];
  let read () = Server_dashboard_http_keeper_chat_history.keeper_chat_initial_reply_json
      config keeper_name in
  (match read () with
   | Ok (`List [`Assoc fields]) ->
     Alcotest.(check (option string)) "exact newest committed reply" (Some "latest committed reply")
       (Json_util.get_string (`Assoc fields) "content");
     Alcotest.(check (option string)) "identity survives partial/full merge"
       (Some "autonomous:trace-test-0000#601") (Json_util.get_string (`Assoc fields) "id");
     Alcotest.(check bool) "no unverified execution blocks" false (List.mem_assoc "blocks" fields)
   | Ok _ -> Alcotest.fail "latest reply was not one canonical row"
   | Error error -> Alcotest.fail (Server_keeper_chat_history_read.error_to_string error));
  write_turn_record config ~absolute_turn:602 ~turn_kind:Turn_record.Direct
    ~raw_trace_run_ref:None;
  (match read () with
   | Ok (`List []) -> ()
   | Ok _ -> Alcotest.fail "a newer direct turn reused an older autonomous reply"
   | Error error -> Alcotest.fail (Server_keeper_chat_history_read.error_to_string error));
  let store = Dated_jsonl.open_store
      (Dated_jsonl.Store.keeper (Workspace.dated_store_root config)
         ~keeper:keeper_name Dated_jsonl.Store.Keeper.Turn_records) in
  Dated_jsonl.append store (`Assoc ["invalid_turn_record", `Bool true]);
  match read () with
  | Error (Server_keeper_chat_history_read.History_unavailable _) -> ()
  | Error Server_keeper_chat_history_read.Unknown_keeper | Ok _ ->
    Alcotest.fail "invalid newest TurnRecord became an empty successful partial read"
;;

let test_initial_reply_preserves_owner_and_trace_read_failures () =
  with_workspace @@ fun config ->
  let module Source = Keeper_autonomous_turn_source in
  let path = trace_path config "initial-failure" in
  write_lines path (run_lines ~worker_run_id:"initial-failure" ~start_seq:1
    ~base_ts:4000. ~prompt:"wake" ~final_text:"same exact run");
  write_turn_record config ~absolute_turn:610 ~turn_kind:Turn_record.Autonomous
    ~raw_trace_run_ref:(Some (run_ref ~path ~worker_run_id:"initial-failure" ~start_seq:1));
  let snapshot = Source.read_snapshot_result ~config ~keeper_name ~limit:1 () |> require_snapshot in
  (match Source.project_latest_reply_result ~config ~keeper_name:"foreign" snapshot with
   | Error _ -> () | Ok _ -> Alcotest.fail "foreign Keeper accepted snapshot");
  let foreign_config = Workspace.default_config (Filename.concat config.base_path "another-workspace") in
  (match Source.project_latest_reply_result ~config:foreign_config ~keeper_name snapshot with
   | Error _ -> () | Ok _ -> Alcotest.fail "foreign workspace accepted snapshot");
  let oc = open_out path in output_string oc "not JSON\n"; close_out oc;
  match Server_dashboard_http_keeper_chat_history.keeper_chat_initial_reply_json config keeper_name with
  | Error (Server_keeper_chat_history_read.History_unavailable _) -> ()
  | Error Server_keeper_chat_history_read.Unknown_keeper | Ok _ ->
    Alcotest.fail "unreadable latest exact run became successful partial history"
;;

let () =
  Alcotest.run "keeper_autonomous_turn_source"
    [ ( "load_recent"
      , [ Alcotest.test_case "projects exact run outcome and activity" `Quick
            test_projects_exact_run_outcome_and_activity
        ; Alcotest.test_case "exact execution occurrence survives repeated provider ids" `Quick
            test_execution_identity_joins_exact_occurrence
        ; Alcotest.test_case "typed direct kind defeats marker spoof" `Quick
            test_direct_marker_spoof_is_excluded
        ; Alcotest.test_case "rejects trace paths outside keeper store" `Quick
            test_missing_or_outside_trace_is_skipped
        ; Alcotest.test_case "rejects mismatched raw runtime identity" `Quick
            test_mismatched_raw_trace_runtime_identity_is_skipped
        ; Alcotest.test_case "version-rejected run is not re-read" `Quick
            test_version_rejected_run_is_not_reread
        ; Alcotest.test_case "missing-trace run is not re-read" `Quick
            test_missing_trace_run_is_not_reread
        ; Alcotest.test_case "a run is parsed again only when its file changes" `Quick
            test_a_run_is_parsed_again_only_when_its_file_changes
        ; Alcotest.test_case "rejects mismatched raw session identity" `Quick
            test_mismatched_raw_trace_session_identity_is_skipped
        ; Alcotest.test_case "since and limit use current records" `Quick
            test_since_and_limit_use_current_records
        ; Alcotest.test_case "committed autonomous turn invalidates live chat" `Quick
            test_committed_autonomous_turn_invalidates_live_chat
        ; Alcotest.test_case "direct turn does not duplicate chat invalidation" `Quick
            test_direct_turn_does_not_duplicate_chat_invalidation
        ] )
    ; ( "exact_run_reference"
      , [ Alcotest.test_case "records the AGENT_CORE runtime identity" `Quick
            test_runtime_identity_is_recorded_not_compared
        ; Alcotest.test_case "records a keeper-shaped identity" `Quick
            test_keeper_agent_identity_is_also_accepted
        ; Alcotest.test_case "rejects a foreign session identity" `Quick
            test_session_identity_mismatch_is_rejected
        ; Alcotest.test_case "rejects an absent session identity" `Quick
            test_absent_session_identity_is_rejected
        ] )
    ; ( "dashboard_history"
      , [ Alcotest.test_case "autonomous rows carry a schema-required id" `Quick
            test_dashboard_history_autonomous_rows_carry_id
        ; Alcotest.test_case "initial reply reads one exact run without tool ledger" `Quick
            test_initial_reply_reads_only_latest_exact_run_without_tool_ledger
        ; Alcotest.test_case "initial reply preserves owner and trace failures" `Quick
            test_initial_reply_preserves_owner_and_trace_read_failures
        ; Alcotest.test_case "transcript rows keep stream_contract" `Quick
            test_transcript_rows_keep_stream_contract
        ; Alcotest.test_case "failed exact run never caches empty history" `Quick
            test_failed_exact_run_never_caches_empty_history
        ; Alcotest.test_case "snapshot revalidation keeps current records and errors" `Quick
            test_snapshot_revalidation_keeps_current_records
        ; Alcotest.test_case "snapshot revalidation keeps current storage errors" `Quick
            test_snapshot_revalidation_keeps_storage_errors
        ] )
    ; ( "wake_prompt"
      , [ Alcotest.test_case "rejects blank and over-bound values" `Quick
            test_wake_prompt_validation_rejects_blank_and_unbounded
        ; Alcotest.test_case "fleet value then literal" `Quick
            test_wake_prompt_resolution_order
        ] )
    ]
