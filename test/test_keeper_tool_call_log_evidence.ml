open Masc
open Test_keeper_tool_call_log_fixture

let artifact_ref_exn ~sha256 ~bytes ~preview ~mime =
  match Tool_output.make_artifact_ref ~sha256 ~bytes ~preview ~mime with
  | Ok r -> r
  | Error e -> Alcotest.fail (Tool_output.make_error_to_string e)

(* ── Redaction: tool names do not suppress evidence ────────────── *)

let test_sensitive_named_tool_logged_with_redaction () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"mcp_auth_create"
      ~input:(`Assoc [("token", `String "secret123")]) ~output_text:"done"
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let result = read_recent () in
    Alcotest.(check int) "tool call logged" 1 (List.length result);
    let encoded = Yojson.Safe.to_string (List.hd result) in
    Alcotest.(check bool)
      "sensitive value redacted"
      false
      (String_util.contains_substring encoded "secret123"))

(* ── Redaction: sensitive fields stripped ────────────── *)

let test_sensitive_input_fields_redacted () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"masc_status"
      ~input:(`Assoc [
        ("token", `String "sk-proj-abcdefghijklmnop12345678");
        ("content", `String "hello");
      ])
      ~output_text:"done"
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let entries = read_recent () in
    Alcotest.(check int) "one entry logged" 1 (List.length entries);
    let entry_str = Yojson.Safe.to_string (List.hd entries) in
    Alcotest.(check bool) "token value redacted" false
      (String_util.contains_substring entry_str "sk-proj-abcdefghijklmnop12345678"))

(* ── Model field redacted ───────────────────────────── *)

let test_model_field_stored () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"masc_status"
      ~input:(`Assoc []) ~output_text:"ok"
      ~wire_outcome:Tool_result.Ok ~duration_ms:2.0
      ~model:"glm-4-9b"
      ~runtime_profile:"local_qwen3_27b_only"
      ();
    let entries = read_recent () in
    Alcotest.(check int) "one entry" 1 (List.length entries);
    let entry_str = Yojson.Safe.to_string (List.hd entries) in
    Alcotest.(check bool) "raw model absent" false
      (String_util.contains_substring entry_str "glm-4-9b");
    Alcotest.(check (option string)) "model redacted to runtime"
      (Some "runtime")
      (Safe_ops.json_string_opt "model" (List.hd entries));
    Alcotest.(check (option string)) "runtime profile stored"
      (Some "local_qwen3_27b_only")
      (Safe_ops.json_string_opt "runtime_profile" (List.hd entries)))

let test_turn_context_fields_stored () =
  with_tmp_log (fun () ->
    (* Mirrors the production reader (keeper_hooks_agent_core): context is
       written to a per-run cell, read back as a record, and passed
       explicitly to log_call — there is no ambient fallback. *)
    let cell = Keeper_tool_call_log.create_turn_ctx_cell () in
    Keeper_tool_call_log.set_turn_context
      ~cell
      ~agent_name:"keeper-k-agent"
      ~lane:"tool_optional"
      ~tool_choice:"auto"
      ~thinking_enabled:false
      ~prompt_fingerprint:"prompt-fp-k"
      ~trace_id:"trace-k"
      ~session_id:"trace-k"
      ~turn:7
      ~keeper_turn_id:7
      ~task_id:"task-runtime-trust"
      ~sandbox_profile:Keeper_types_profile_sandbox.Docker
      ~sandbox_root:"/tmp/k-sandbox"
      ~sandbox_roots:["/tmp/k-sandbox"; "/tmp/shared"]
      ~network_mode:Keeper_types_profile_sandbox.Network_inherit
      ~runtime_profile:"tool_use_strict"
      ();
    let tctx : Keeper_tool_call_log_context.turn_context =
      Keeper_tool_call_log_context.get_turn_context_record ~cell ()
    in
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"masc_status"
      ~input:(`Assoc [("path", `String "/tmp/k-sandbox/status.json")])
      ~output_text:"ok"
      ~wire_outcome:Tool_result.Ok ~duration_ms:2.0
      ?agent_name:tctx.agent_name
      ?lane:tctx.lane ?tool_choice:tctx.tool_choice
      ?thinking_enabled:tctx.thinking_enabled
      ?prompt_fingerprint:tctx.prompt_fingerprint
      ?trace_id:tctx.trace_id ?session_id:tctx.session_id
      ?turn:tctx.turn ?keeper_turn_id:tctx.keeper_turn_id
      ?task_id:tctx.task_id
      ?sandbox_profile:(Option.map Keeper_types_profile_sandbox.sandbox_profile_to_string tctx.sandbox_profile)
      ?sandbox_root:tctx.sandbox_root
      ?sandbox_roots:tctx.sandbox_roots
      ?network_mode:tctx.network_mode
      ?runtime_profile:tctx.runtime_profile
      ();
    let entries = read_recent () in
    Alcotest.(check int) "one entry" 1 (List.length entries);
    let entry = List.hd entries in
    Alcotest.(check (option string)) "lane field"
      (Some "tool_optional")
      (Safe_ops.json_string_opt "lane" entry);
    Alcotest.(check (option string)) "tool_choice field"
      (Some "auto")
      (Safe_ops.json_string_opt "tool_choice" entry);
    Alcotest.(check bool) "thinking_enabled present" true
      (match Yojson.Safe.Util.member "thinking_enabled" entry with
       | `Bool false -> true
       | _ -> false);
    Alcotest.(check (option string)) "prompt_fingerprint field"
      (Some "prompt-fp-k")
      (Safe_ops.json_string_opt "prompt_fingerprint" entry);
    Alcotest.(check (option string)) "trace_id field"
      (Some "trace-k")
      (Safe_ops.json_string_opt "trace_id" entry);
    Alcotest.(check (option string)) "session_id field"
      (Some "trace-k")
      (Safe_ops.json_string_opt "session_id" entry);
    Alcotest.(check int) "turn field" 7
      (Safe_ops.json_int ~default:0 "turn" entry);
    Alcotest.(check int) "keeper_turn_id field" 7
      (Safe_ops.json_int ~default:0 "keeper_turn_id" entry);
    Alcotest.(check (option string)) "runtime_profile field"
      (Some "tool_use_strict")
      (Safe_ops.json_string_opt "runtime_profile" entry);
    Alcotest.(check (option string)) "task_id field"
      (Some "task-runtime-trust")
      (Safe_ops.json_string_opt "task_id" entry);
    Alcotest.(check (option string)) "sandbox_profile field"
      (Some "docker")
      (Safe_ops.json_string_opt "sandbox_profile" entry);
    Alcotest.(check (option string)) "network_mode field"
      (Some "inherit")
      (Safe_ops.json_string_opt "network_mode" entry);
    let runtime_contract =
      Yojson.Safe.Util.member "runtime_contract" entry
    in
    Alcotest.(check (option string)) "runtime_contract keeper"
      (Some "k")
      (Safe_ops.json_string_opt "keeper_name" runtime_contract);
    (* Top level, not inside runtime_contract: that is where the readers look.
       The dashboard's turn-actor resolver takes entry.agent_name first and
       never descends into the contract, and no producer has ever put the name
       there. Asserting the contract slot pinned a field nothing wrote and
       nothing read. *)
    Alcotest.(check (option string)) "agent_name field"
      (Some "keeper-k-agent")
      (Safe_ops.json_string_opt "agent_name" entry);
    Alcotest.(check bool) "agent_name is not duplicated into runtime_contract" true
      (match Yojson.Safe.Util.member "agent_name" runtime_contract with
       | `Null -> true
       | _ -> false);
    Alcotest.(check (list string)) "runtime_contract sandbox_roots"
      ["/tmp/k-sandbox"; "/tmp/shared"]
      Yojson.Safe.Util.(
        runtime_contract |> member "sandbox_roots" |> to_list |> List.map to_string);
    let path_resolution =
      Yojson.Safe.Util.member "path_resolution" runtime_contract
    in
    Alcotest.(check bool)
      "runtime contract explains Execute repo cwd path basis"
      true
      (String_util.contains_substring
         Yojson.Safe.Util.(member "execute_path_basis" path_resolution |> to_string)
         "do not repeat the cwd prefix");
    Alcotest.(check bool)
      "runtime contract points .masc state at task/context tools"
      true
      (String_util.contains_substring
         Yojson.Safe.Util.(member "masc_state_basis" path_resolution |> to_string)
         "Use keeper task/context tools");
    let omits_field name =
      match runtime_contract with
      | `Assoc fields -> not (List.mem_assoc name fields)
      | _ -> false
    in
    Alcotest.(check bool) "runtime_contract omits required_tools" true
      (omits_field "required_tools");
    Alcotest.(check bool) "runtime_contract omits required_tool_candidates" true
      (omits_field "required_tool_candidates");
    Alcotest.(check bool) "runtime_contract omits missing_required_tools" true
      (omits_field "missing_required_tools");
    Alcotest.(check (option string)) "runtime_contract runtime_profile"
      (Some "tool_use_strict")
      (Safe_ops.json_string_opt "runtime_profile" runtime_contract);
    let action_radius = Yojson.Safe.Util.member "action_radius" entry in
    Alcotest.(check (option string)) "action_radius tool"
      (Some "masc_status")
      (Safe_ops.json_string_opt "tool_name" action_radius);
    Alcotest.(check (option string)) "action_radius target path"
      (Some "/tmp/k-sandbox/status.json")
      (Safe_ops.json_string_opt "target_path" action_radius);
    Alcotest.(check bool) "action_radius carries no verdict of its own" false
      (match action_radius with
       | `Assoc fields -> List.mem_assoc "success" fields
       | _ -> true);
    Alcotest.(check (option string)) "the row's wire outcome is the verdict"
      (Some "ok")
      (Safe_ops.json_string_opt "wire_outcome" entry))

(* Regression: two runs of the SAME keeper each carry their
   own cell — setting one must not disturb the other. Under the previous
   keeper_name-keyed global the second set overwrote the first and the
   first run's tool calls were logged with the second run's identity. *)
let test_turn_context_cells_do_not_cross_runs () =
  let cell_a = Keeper_tool_call_log.create_turn_ctx_cell () in
  let cell_b = Keeper_tool_call_log.create_turn_ctx_cell () in
  Keeper_tool_call_log.set_turn_context
    ~cell:cell_a ~trace_id:"trace-a" ~keeper_turn_id:1 ();
  Keeper_tool_call_log.set_turn_context
    ~cell:cell_b ~trace_id:"trace-b" ~keeper_turn_id:2 ();
  let ctx_a : Keeper_tool_call_log_context.turn_context =
    Keeper_tool_call_log_context.get_turn_context_record ~cell:cell_a ()
  in
  let ctx_b : Keeper_tool_call_log_context.turn_context =
    Keeper_tool_call_log_context.get_turn_context_record ~cell:cell_b ()
  in
  Alcotest.(check (option string)) "run A keeps its trace_id"
    (Some "trace-a") ctx_a.trace_id;
  Alcotest.(check (option int)) "run A keeps its keeper_turn_id"
    (Some 1) ctx_a.keeper_turn_id;
  Alcotest.(check (option string)) "run B keeps its trace_id"
    (Some "trace-b") ctx_b.trace_id;
  Alcotest.(check (option int)) "run B keeps its keeper_turn_id"
    (Some 2) ctx_b.keeper_turn_id;
  let fresh : Keeper_tool_call_log_context.turn_context =
    Keeper_tool_call_log_context.get_turn_context_record
      ~cell:(Keeper_tool_call_log.create_turn_ctx_cell ()) ()
  in
  Alcotest.(check (option string)) "fresh cell reads empty" None
    fresh.trace_id

let test_turn_context_fields_absent_without_context () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"masc_status"
      ~input:(`Assoc []) ~output_text:"ok"
      ~wire_outcome:Tool_result.Ok ~duration_ms:2.0 ();
    let entries = read_recent () in
    Alcotest.(check int) "one entry" 1 (List.length entries);
    let entry = List.hd entries in
    Alcotest.(check (option string)) "lane absent"
      None
      (Safe_ops.json_string_opt "lane" entry);
    Alcotest.(check (option string)) "tool_choice absent"
      None
      (Safe_ops.json_string_opt "tool_choice" entry);
    Alcotest.(check bool) "thinking_enabled absent" true
      (match Yojson.Safe.Util.member "thinking_enabled" entry with
       | `Null -> true
       | _ -> false);
    Alcotest.(check bool) "prompt_fingerprint absent" true
      (match Yojson.Safe.Util.member "prompt_fingerprint" entry with
       | `Null -> true
       | _ -> false);
    Alcotest.(check bool) "trace_id absent" true
      (match Yojson.Safe.Util.member "trace_id" entry with
       | `Null -> true
       | _ -> false);
    Alcotest.(check bool) "session_id absent" true
      (match Yojson.Safe.Util.member "session_id" entry with
       | `Null -> true
       | _ -> false);
    Alcotest.(check bool) "turn absent" true
      (match Yojson.Safe.Util.member "turn" entry with
       | `Null -> true
       | _ -> false))

(* #39035: a completed Execute keeps its route in execution evidence, which
   the model does not read. The row stores it and route evidence reads it
   beside the output's status. *)
let test_execution_evidence_is_recorded_and_routes () =
  with_tmp_log (fun () ->
    let execution_evidence =
      `Assoc
        [ "shim_execution_evidence"
        , `Assoc [ "status", `String "recorded"; "receipts", `List [] ]
        ; "via", `String "docker"
        ; "sandbox_profile", `String "docker"
        ]
    in
    Keeper_tool_call_log.log_call
      ~keeper_name:"omega"
      ~tool_name:"tool_execute"
      ~input:(`Assoc [ "argv", `List [ `String "true" ] ])
      ~output_text:
        {|{"ok":true,"status":{"kind":"exit","code":0},"cwd":"/home/keeper/playground/omega","output":""}|}
      ~execution_evidence
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:1.0
      ();
    match read_recent ~n:1 () with
    | [ entry ] ->
      Alcotest.(check string)
        "the row keeps the evidence the model did not read"
        (Yojson.Safe.to_string execution_evidence)
        (Yojson.Safe.Util.member "execution_evidence" entry |> Yojson.Safe.to_string);
      let route = Yojson.Safe.Util.member "route_evidence" entry in
      Alcotest.(check (option string)) "via comes from the evidence"
        (Some "docker") (Safe_ops.json_string_opt "via" route);
      Alcotest.(check (option string)) "sandbox_profile comes from the evidence"
        (Some "docker") (Safe_ops.json_string_opt "sandbox_profile" route);
      Alcotest.(check (option string)) "status still comes from the output"
        (Some "exit")
        (Yojson.Safe.Util.member "status" route |> Safe_ops.json_string_opt "kind")
    | _ -> Alcotest.fail "expected exactly one entry")

let test_long_receipt_keeps_process_status () =
  with_tmp_log_dir (fun base_path ->
    let module Command = Keeper_command_result in
    let module Actions = Keeper_own_recent_actions in
    let keeper_name = "omega" and trace = "command-history" in
    let trace_id = Keeper_id.Trace_id.of_string trace |> Result.get_ok in
    let record = Keeper_session_record.place ~base_path ~keeper_name in
    let collect ~max_turns =
      Keeper_tool_call_log.flush_now ();
      match Result.bind (Keeper_session_record.conversation record ~trace_id)
              (fun conversation -> Actions.collect ~config:(Workspace.default_config base_path)
                ~conversation ~keeper_name ~max_turns) with
      | Error detail -> Alcotest.fail detail
      | Ok turns ->
        List.map (fun (turn : Actions.turn) ->
          let observation (call : Actions.call) = match call.outcome with
            | Command_call { result; reply_failed = false; _ } -> result
            | _ -> Alcotest.fail "command lost its observation in the retained history"
          in
          turn.turn_id, List.map observation turn.calls) turns
    in
    let outcome =
      Alcotest.testable
        (fun ppf result -> Format.pp_print_string ppf (Yojson.Safe.to_string (Command.to_json result)))
        ( = )
    in
    let check = Alcotest.(check (list (pair int (list outcome)))) in
    let log keeper_turn_id evidence =
      Keeper_tool_call_log.log_call ~keeper_name ~trace_id:trace ~keeper_turn_id ~tool_name:"Execute"
        ~input:(`Assoc [ "argv", `List [ `String "git"; `String "status" ] ])
        ~output_text:"text withheld" ~duration_ms:1. ~wire_outcome:Tool_result.Ok
        ~disposition:(Tool_result.Completed ()) ~execution_evidence:evidence ()
    in
    let emit turn result = log turn (`Assoc [ Command.evidence_field result ]) in
    let zero = Command.Process (Unix.WEXITED 0) in
    let nonzero = Command.Process (Unix.WEXITED 128) in
    let first = [ zero; nonzero; zero; zero; zero; zero ] in
    List.iter (emit 12) first;
    let large = String.make Keeper_tool_call_row.max_output_len 'x' in
    let command = Command.Timed_out (Keeper_tool_execute_input.Default 45.) in
    let metadata =
      Keeper_tool_call_log.execution_evidence_metadata
        [ "shim_execution_evidence", `Assoc [ "receipts", `List [ `String large ] ]
        ; "via", `String "remote_ssh"
        ; Command.evidence_field command ]
    in
    (match Keeper_tool_call_log.execution_evidence_of_metadata
             (Some (`Assoc [ "producer", metadata ])) with
     | Some evidence -> log 12 evidence
     | None -> Alcotest.fail "the authorized result lost its evidence");
    let at_start = 12, first @ [ command ] in
    check "a nonzero exit and a deadline survive the first read" [at_start] (collect ~max_turns:1);
    let rows = read_recent ~n:1 () in
    (match rows with
     | [ row ] ->
       (match Yojson.Safe.Util.member "execution_evidence" row with
        | `String _ -> ()
        | _ -> Alcotest.fail "fixture did not reach the bounded diagnostics path")
     | _ -> Alcotest.fail "missing Execute row");
    let child = Command.Process (Unix.WEXITED 124) and started = Command.Started "run-15" in
    emit 13 child;
    emit 14 started;
    emit 15 zero;
    let later = [ 13, [child]; 14, [started]; 15, [zero] ] in
    check "a later success never rewrites an earlier result"
      (at_start :: later) (collect ~max_turns:4);
    check "the selected conversation drops only the oldest turn"
      later (collect ~max_turns:3))
;;

let test_execution_evidence_metadata_round_trip () =
  Alcotest.(check (option string)) "metadata carries the evidence object"
    (Some {|{"via":"docker"}|})
    (Keeper_tool_call_log.execution_evidence_of_metadata
       (Some (Keeper_tool_call_log.execution_evidence_metadata [ "via", `String "docker" ]))
     |> Option.map Yojson.Safe.to_string);
  Alcotest.(check bool) "metadata without the key carries none" true
    (Option.is_none
       (Keeper_tool_call_log.execution_evidence_of_metadata
          (Some (`Assoc [ "masc.artifact_manifest", `Null ]))));
  Alcotest.(check bool) "no metadata carries none" true
    (Option.is_none (Keeper_tool_call_log.execution_evidence_of_metadata None));
  (* A Gate-authorized Execute keeps its producer metadata under "producer"
     (Keeper_gate.authorization_metadata); the reader must look there. *)
  Alcotest.(check (option string)) "evidence under a Gate authorization is found"
    (Some {|{"via":"docker"}|})
    (Keeper_tool_call_log.execution_evidence_of_metadata
       (Some
          (`Assoc
              [ "gate", `Assoc [ "decision", `String "allow" ]
              ; ( "producer"
                , Keeper_tool_call_log.execution_evidence_metadata
                    [ "via", `String "docker" ] )
              ]))
     |> Option.map Yojson.Safe.to_string)

let test_route_evidence_stored_for_git_push () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"omega"
      ~tool_name:"tool_execute"
      ~input:
        (`Assoc
           [
             ( "argv",
               `List
                 [
                   `String "git";
                   `String "push";
                   `String "-u";
                   `String "origin";
                   `String "keeper/executor-direct-clone-pr-proof-20260506-1039";
                 ] );
             ( "cwd",
               `String "repos/masc-keeper-direct-proof-20260506-1039" );
           ])
      ~output_text:
        {|{"ok":true,"via":"docker","cwd":"repos/masc-keeper-direct-proof-20260506-1039","sandbox_profile":"docker","network_mode":"bridge","status":{"label":"success","kind":"exit","code":0},"output":"branch pushed"}|}
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:42.0
      ();
    let entries = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length entries);
    match entries with
    | [ entry ] ->
      let evidence = Yojson.Safe.Util.member "route_evidence" entry in
      Alcotest.(check (option string)) "tool name"
        (Some "tool_execute")
        (Safe_ops.json_string_opt "tool_name" evidence);
      Alcotest.(check (option string)) "descriptor id"
        (Some "agent.execute")
        (Safe_ops.json_string_opt "descriptor_id" evidence);
      Alcotest.(check (option string)) "public name"
        (Some "Execute")
        (Safe_ops.json_string_opt "public_name" evidence);
      Alcotest.(check (option string)) "canonical name"
        (Some "tool_execute")
        (Safe_ops.json_string_opt "canonical_name" evidence);
      Alcotest.(check (option string)) "command captured"
        (Some "[REDACTED]")
        (Safe_ops.json_string_opt "command" evidence);
      Alcotest.(check (option string)) "cwd captured"
        (Some "[REDACTED]")
        (Safe_ops.json_string_opt "cwd" evidence);
      Alcotest.(check (option string)) "via captured"
        (Some "docker")
        (Safe_ops.json_string_opt "via" evidence);
      Alcotest.(check (option string)) "sandbox profile captured"
        (Some "docker")
        (Safe_ops.json_string_opt "sandbox_profile" evidence);
      Alcotest.(check (option string)) "network mode captured"
        (Some "bridge")
        (Safe_ops.json_string_opt "network_mode" evidence);
      let status = Yojson.Safe.Util.member "status" evidence in
      Alcotest.(check (option string)) "status label"
        (Some "success")
        (Safe_ops.json_string_opt "label" status)
    | _ -> Alcotest.fail "expected exactly one entry")

let test_route_evidence_stored_for_blob_backed_git_push () =
  with_tmp_log (fun () ->
    let marker =
      Tool_output.encode_for_agent_core
        (Tool_output.Stored
           (artifact_ref_exn
              ~sha256:(digest_of_digit 'b')
              ~bytes:8192
              ~mime:"application/json"
              ~preview:{|{"ok":true,"via":"docker","sandbox_profile":"docker","network_mode":"bridge","status":{"label":"success","kind":"exit","code":0},"output":"branch pushed"}|}))
    in
    Keeper_tool_call_log.log_call
      ~keeper_name:"omega"
      ~tool_name:"tool_execute"
      ~input:
        (`Assoc
           [
             ( "argv",
               `List
                 [
                   `String "git";
                   `String "push";
                   `String "-u";
                   `String "origin";
                   `String "keeper/large-route-proof";
                 ] );
             ("cwd", `String "repos/masc-keeper-direct-proof");
           ])
      ~output_text:marker
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:42.0
      ();
    let entries = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length entries);
    match entries with
    | [ entry ] ->
      let evidence = Yojson.Safe.Util.member "route_evidence" entry in
      Alcotest.(check (option string)) "via captured from blob preview"
        (Some "docker")
        (Safe_ops.json_string_opt "via" evidence);
      Alcotest.(check (option string)) "network mode captured"
        (Some "bridge")
        (Safe_ops.json_string_opt "network_mode" evidence);
      let status = Yojson.Safe.Util.member "status" evidence in
      Alcotest.(check (option string)) "status label captured"
        (Some "success")
        (Safe_ops.json_string_opt "label" status);
      Alcotest.(check (option string)) "command captured"
        (Some "[REDACTED]")
        (Safe_ops.json_string_opt "command" evidence)
    | _ -> Alcotest.fail "expected exactly one entry")

let test_route_evidence_redacts_wrapped_git_push () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"omega"
      ~tool_name:"tool_execute"
      ~input:
        (`Assoc
           [
             ( "cmd",
               `String
                 "env FOO=bar git -C repos/private-worktree push origin feature/private-proof"
             );
           ])
      ~output_text:
        {|{"ok":true,"via":"docker","sandbox_profile":"docker","network_mode":"bridge","status":{"label":"success","kind":"exit","code":0},"output":"branch pushed"}|}
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:42.0
      ();
    let entries = read_recent ~n:1 () in
    match entries with
    | [ entry ] ->
      let evidence = Yojson.Safe.Util.member "route_evidence" entry in
      Alcotest.(check (option string)) "wrapped command redacted"
        (Some "[REDACTED]")
        (Safe_ops.json_string_opt "command" evidence)
    | _ -> Alcotest.fail "expected exactly one entry")

let test_route_evidence_command_redaction_fails_closed () =
  let commands =
    [
      "git push --repo /Users/worker/private origin feature/private-proof";
      "git push --repo=/Users/worker/private origin feature/private-proof";
      "git -c safe.directory=/Users/worker/private push origin feature/private-proof";
      "env FOO=bar git push origin 'feature/private proof'";
    ]
  in
  List.iter
    (fun command ->
       with_tmp_log (fun () ->
         Keeper_tool_call_log.log_call
           ~keeper_name:"omega"
           ~tool_name:"tool_execute"
           ~input:(`Assoc [ ("cmd", `String command) ])
           ~output_text:
             {|{"ok":true,"via":"docker","sandbox_profile":"docker","network_mode":"bridge","status":{"label":"success","kind":"exit","code":0},"output":"branch pushed"}|}
           ~wire_outcome:Tool_result.Ok
           ~duration_ms:42.0
           ();
         match read_recent ~n:1 () with
         | [ entry ] ->
           let evidence = Yojson.Safe.Util.member "route_evidence" entry in
           Alcotest.(check (option string))
             "command is fail-closed"
             (Some "[REDACTED]")
             (Safe_ops.json_string_opt "command" evidence);
           let evidence_text = Yojson.Safe.to_string evidence in
           Alcotest.(check bool)
             "absolute path is absent"
             false
             (String_util.contains_substring evidence_text "/Users/worker");
           Alcotest.(check bool)
             "private branch marker is absent"
             false
             (String_util.contains_substring evidence_text "private-proof")
           ;
           Alcotest.(check bool)
             "quoted private branch marker is absent"
             false
             (String_util.contains_substring evidence_text "private proof")
         | _ -> Alcotest.fail "expected exactly one entry"))
    commands
;;

let test_route_evidence_records_descriptor_for_filesystem_calls () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"omega"
      ~tool_name:"Read"
      ~input:(`Assoc [ ("file_path", `String "README.md") ])
      ~output_text:"file contents"
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:4.0
      ();
    let entries = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length entries);
    match entries with
    | [ entry ] ->
      let evidence = Yojson.Safe.Util.member "route_evidence" entry in
      Alcotest.(check (option string)) "tool name"
        (Some "Read")
        (Safe_ops.json_string_opt "tool_name" evidence);
      Alcotest.(check (option string)) "descriptor id"
        (Some "agent.read_file")
        (Safe_ops.json_string_opt "descriptor_id" evidence);
      Alcotest.(check (option string)) "public name"
        (Some "Read")
        (Safe_ops.json_string_opt "public_name" evidence);
      Alcotest.(check (option string)) "canonical name"
        (Some "tool_read_file")
        (Safe_ops.json_string_opt "canonical_name" evidence);
      Alcotest.(check (option string)) "executor"
        (Some "filesystem")
        (Safe_ops.json_string_opt "executor" evidence);
      Alcotest.(check (option string)) "backend"
        (Some "sandbox_process")
        (Safe_ops.json_string_opt "backend" evidence);
      Alcotest.(check (option string)) "sandbox"
        (Some "backend_selected")
        (Safe_ops.json_string_opt "sandbox" evidence)
    | _ -> Alcotest.fail "expected exactly one entry")

let test_route_evidence_records_internal_descriptor () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"omega"
      ~tool_name:"keeper_lane_status"
      ~input:(`Assoc [])
      ~output_text:
        {|{"profile":"docker","lane":null,"endpoint":null,"operator_action":null}|}
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:1.0
      ();
    let entries = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length entries);
    match entries with
    | [ entry ] ->
      let evidence = Yojson.Safe.Util.member "route_evidence" entry in
      Alcotest.(check (option string)) "tool name"
        (Some "keeper_lane_status")
        (Safe_ops.json_string_opt "tool_name" evidence);
      Alcotest.(check (option string)) "descriptor id"
        (Some "keeper.lane.status")
        (Safe_ops.json_string_opt "descriptor_id" evidence);
      Alcotest.(check (option string)) "public name"
        (Some "keeper_lane_status")
        (Safe_ops.json_string_opt "public_name" evidence);
      Alcotest.(check (option string)) "canonical name"
        (Some "keeper_lane_status")
        (Safe_ops.json_string_opt "canonical_name" evidence);
      Alcotest.(check (option string)) "executor"
        (Some "in_process")
        (Safe_ops.json_string_opt "executor" evidence);
      Alcotest.(check (option string)) "backend"
        (Some "ocaml_runtime")
        (Safe_ops.json_string_opt "backend" evidence);
      Alcotest.(check (option string)) "sandbox"
        (Some "none")
        (Safe_ops.json_string_opt "sandbox" evidence);
      Alcotest.(check (option string)) "runtime handler"
        (Some "tool_lane_status")
        (Safe_ops.json_string_opt "runtime_handler" evidence)
    | _ -> Alcotest.fail "expected exactly one entry")

let test_route_evidence_records_masc_board_descriptor () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"omega"
      ~tool_name:"mcp__masc__masc_board_post"
      ~input:(`Assoc [ "body", `String "descriptor evidence test" ])
      ~output_text:{|{"ok":true,"post_id":"post-1"}|}
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:2.0
      ();
    let entries = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length entries);
    match entries with
    | [ entry ] ->
      let evidence = Yojson.Safe.Util.member "route_evidence" entry in
      Alcotest.(check (option string)) "tool name"
        (Some "mcp__masc__masc_board_post")
        (Safe_ops.json_string_opt "tool_name" evidence);
      Alcotest.(check (option string)) "descriptor id"
        (Some "masc.board.post")
        (Safe_ops.json_string_opt "descriptor_id" evidence);
      Alcotest.(check (option string)) "public name"
        (Some "masc_board_post")
        (Safe_ops.json_string_opt "public_name" evidence);
      Alcotest.(check (option string)) "canonical name"
        (Some "masc_board_post")
        (Safe_ops.json_string_opt "canonical_name" evidence);
      Alcotest.(check (option string)) "executor"
        (Some "in_process")
        (Safe_ops.json_string_opt "executor" evidence);
      Alcotest.(check (option string)) "runtime handler"
        (Some "tool_board_dispatch")
        (Safe_ops.json_string_opt "runtime_handler" evidence)
    | _ -> Alcotest.fail "expected exactly one entry")

let route_evidence_for_tool tool_name =
  match
    Keeper_tool_call_row.route_evidence_json_of_tool_io
      ~tool_name
      ~input:(`Assoc [])
      ~output_text:"{}"
      ~execution_evidence:None
  with
  | Some evidence -> evidence
  | None -> Alcotest.failf "missing route evidence for %s" tool_name
;;

(* An Execute result too large to return inline reaches the model as an
   envelope: its payload beside the manifest's reference. The exit status is
   in that payload, and the row's route evidence reads it there. *)
let test_route_evidence_reads_status_inside_an_inline_result_envelope () =
  let manifest =
    artifact_ref_exn
      ~sha256:(digest_of_digit 'e')
      ~bytes:128
      ~mime:Tool_output.artifact_manifest_mime
      ~preview:""
  in
  let status = `Assoc [ "kind", `String "exit"; "code", `Int 3 ] in
  let envelope =
    Tool_output.artifact_result_envelope_to_json
      ~artifact_manifest:manifest
      ~structured_content:(`Assoc [ "ok", `Bool false; "status", status ])
      ()
    |> Yojson.Safe.to_string
  in
  match
    Keeper_tool_call_row.route_evidence_json_of_tool_io
      ~tool_name:"tool_execute"
      ~input:(`Assoc [])
      ~output_text:envelope
      ~execution_evidence:None
  with
  | None -> Alcotest.fail "an Execute envelope has route evidence"
  | Some evidence ->
    Alcotest.(check string)
      "the exit status is read from the payload the envelope wraps"
      (Yojson.Safe.to_string status)
      (Yojson.Safe.to_string (Yojson.Safe.Util.member "status" evidence))
;;

let check_eval_tags tool_name expected =
  let evidence = route_evidence_for_tool tool_name in
  Alcotest.(check (list string))
    (tool_name ^ " eval tags")
    expected
    (Safe_ops.json_string_list "eval_tags" evidence)
;;

let test_route_evidence_records_descriptor_eval_tags () =
  check_eval_tags "keeper_tools_list" [ "capability_introspection" ];
  check_eval_tags "keeper_surface_read" [ "surface_context_read" ];
  check_eval_tags "masc_agent_card" [ "agent_profile_lookup" ];
  check_eval_tags "keeper_lane_status" []
;;

let test_non_object_input_still_logs_action_radius () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"omega"
      ~tool_name:"tool_write_file"
      ~input:(`String "raw pre-tool gate payload")
      ~output_text:"gate_waiting_for_operator"
      ~wire_outcome:Tool_result.Error
      ~duration_ms:3.0
      ();
    let entries = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length entries);
    match entries with
    | [ entry ] ->
      let action_radius = Yojson.Safe.Util.member "action_radius" entry in
      Alcotest.(check (option string)) "action key falls back to tool"
        (Some "tool_write_file")
        (Safe_ops.json_string_opt "action_key" action_radius);
      Alcotest.(check (option string)) "target kind falls back to tool"
        (Some "tool")
        (Safe_ops.json_string_opt "target_kind" action_radius);
      Alcotest.(check bool) "input preserved as string" true
        (match Yojson.Safe.Util.member "input" entry with
         | `String "raw pre-tool gate payload" -> true
         | _ -> false)
    | _ -> Alcotest.fail "expected exactly one entry")

let test_append_failure_records_coverage_gap () =
  with_tmp_corrupt_tool_call_store (fun ~dir:_ ~masc_root ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"masc_status"
      ~input:(`Assoc []) ~output_text:"ok"
      ~wire_outcome:Tool_result.Ok ~duration_ms:2.0
      ~trace_id:"trace-gap" ();
    let gaps = Telemetry_coverage_gap.read_recent ~masc_root ~n:10 in
    Alcotest.(check int) "one coverage gap" 1 (List.length gaps);
    match gaps with
    | [ gap ] ->
      Alcotest.(check (option string)) "coverage source"
        (Some "tool_call_io")
        (Safe_ops.json_string_opt "source" gap);
      Alcotest.(check (option string)) "coverage stale reason"
        (Some "tool_call_io_append_failed")
        (Safe_ops.json_string_opt "stale_reason" gap);
      Alcotest.(check (option string)) "coverage keeper"
        (Some "k")
        (Safe_ops.json_string_opt "keeper_name" gap);
      Alcotest.(check (option string)) "coverage trace"
        (Some "trace-gap")
      (Safe_ops.json_string_opt "trace_id" gap)
    | _ -> Alcotest.fail "expected exactly one coverage gap")

(* ── UTF-8 sanitization ────────────────────────────── *)

(* Regression guard: tool output may contain invalid UTF-8 bytes from
   subprocess captures or truncated multi-byte sequences. Without the
   writer-side sanitize, Python / dashboard readers fail to decode the
   entire JSONL file and silently drop rows. *)
let test_output_invalid_utf8_sanitized () =
  with_tmp_log_dir (fun dir ->
    Safe_ops.reset_persistence_utf8_repair_stats_for_tests ();
    let raw_output = "prefix\xecsuffix" in
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"tool_bin"
      ~input:(`Assoc []) ~output_text:raw_output
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let results = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length results);
    let today =
      let open Unix in
      let tm = gmtime (gettimeofday ()) in
      Printf.sprintf "%04d-%02d/%02d.jsonl"
        (tm.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday
    in
    let file =
      Filename.concat dir (Filename.concat ".masc/tool_calls" today)
    in
    let contents =
      let ic = open_in_bin file in
      Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
        let n = in_channel_length ic in
        really_input_string ic n)
    in
    let len = String.length contents in
    let rec scan i =
      if i >= len then true
      else
        let dec = String.get_utf_8_uchar contents i in
        let dlen = Uchar.utf_decode_length dec in
        if dlen > 0 && Uchar.utf_decode_is_valid dec then scan (i + dlen)
        else false
    in
    Alcotest.(check bool) "persisted file is valid UTF-8" true (scan 0);
    let repair_stats = Safe_ops.persistence_utf8_repair_stats () in
    Alcotest.(check int)
      "writer-side tool output parsing does not emit persistence repair"
      0
      repair_stats.repaired_reads)

let test_output_valid_utf8_untouched () =
  with_tmp_log (fun () ->
    let korean = "한글 메시지" in
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"tool_ok"
      ~input:(`Assoc []) ~output_text:korean
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let results = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length results);
    match results with
    | [ json ] ->
        let output = Safe_ops.json_string ~default:"" "output" json in
        Alcotest.(check string) "valid UTF-8 preserved verbatim" korean output
    | _ -> Alcotest.fail "expected exactly one entry")

(* When the tool output is the quoted [masc:blob ...] marker
   produced by Tool_output.encode_for_agent_core, the persisted record must
   normalize it into a structured _blob object so that telemetry readers
   (UI, jq scripts) see a clean JSON shape instead of doubly-escaped
   string fields. *)
let test_output_blob_marker_normalized () =
  with_tmp_log (fun () ->
    let marker =
      Tool_output.encode_for_agent_core
        (Tool_output.Stored
           (artifact_ref_exn
              ~sha256:(digest_of_digit 'a')
              ~bytes:6436
              ~mime:"text/plain"
              ~preview:"{\"ok\":true,\"result\":\"42\"}"))
    in
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"tool_blob"
      ~input:(`Assoc []) ~output_text:marker
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let results = read_recent ~n:1 () in
    Alcotest.(check int) "entry persisted" 1 (List.length results);
    match results with
    | [ json ] ->
      let output =
        match json with
        | `Assoc fields -> List.assoc_opt "output" fields
        | _ -> None
      in
      (match output with
       | Some (`Assoc [("_blob", `Assoc blob)]) ->
         let sha = Safe_ops.json_string ~default:"" "sha256" (`Assoc blob) in
         let bytes = Safe_ops.json_int ~default:0 "bytes" (`Assoc blob) in
         let mime = Safe_ops.json_string ~default:"" "mime" (`Assoc blob) in
         let preview = Safe_ops.json_string ~default:"" "preview" (`Assoc blob) in
         Alcotest.(check string) "sha256 round-trips" (String.make 64 'a') sha;
         Alcotest.(check int) "bytes round-trips" 6436 bytes;
         Alcotest.(check string) "mime round-trips" "text/plain" mime;
         Alcotest.(check string) "preview round-trips"
           "{\"ok\":true,\"result\":\"42\"}" preview
       | Some (`String s) ->
         Alcotest.failf "expected normalized _blob object, got string: %s" s
       | _ -> Alcotest.fail "missing/unexpected output field")
    | _ -> Alcotest.fail "expected exactly one entry")

(* A result that went to the model inline is logged as its envelope text.
   Past [max_output_len] the log rewrites that text, which is then no longer
   the envelope a reader of references recognises. The row names the manifest
   in [artifact_refs], read before the cut, for a short envelope and a long
   one alike. *)
let test_inline_result_manifest_is_named_on_the_row () =
  with_tmp_log (fun () ->
    let manifest =
      artifact_ref_exn
        ~sha256:(digest_of_digit 'c')
        ~bytes:128
        ~mime:Tool_output.artifact_manifest_mime
        ~preview:""
    in
    let envelope structured_content =
      Tool_output.artifact_result_envelope_to_json
        ~artifact_manifest:manifest
        ~structured_content
        ()
      |> Yojson.Safe.to_string
    in
    let short = envelope (`Assoc [ "status", `String "ok" ]) in
    let long =
      envelope
        (`Assoc
          [ "stdout", `String (String.make (2 * Keeper_tool_call_row.max_output_len) 'o') ])
    in
    Alcotest.(check bool)
      "the long envelope is past the log's output bound"
      true
      (String.length long > Keeper_tool_call_row.max_output_len);
    List.iter
      (fun (label, output_text) ->
         Keeper_tool_call_log.log_call
           ~keeper_name:"k" ~tool_name:"tool_inline_result"
           ~input:(`Assoc []) ~output_text
           ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
         match read_recent ~n:1 () with
         | [ `Assoc fields ] ->
           Alcotest.(check bool)
             (label ^ ": the row names the manifest")
             true
             (match List.assoc_opt "artifact_refs" fields with
              | Some (`List refs) ->
                List.mem (Tool_output.normalized_artifact_ref_to_json manifest) refs
              | Some _ | None -> false)
         | _ -> Alcotest.failf "%s: expected one row" label)
      [ "short envelope", short; "long envelope", long ])

(* Inline outputs (below the externalization threshold) must stay as
   plain JSON strings so legacy jq pipelines and the UI's string-render
   path keep working. *)
let test_output_inline_string_preserved () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"tool_inline"
      ~input:(`Assoc []) ~output_text:"small inline result"
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let results = read_recent ~n:1 () in
    match results with
    | [ json ] ->
      let s = Safe_ops.json_string ~default:"" "output" json in
      Alcotest.(check string) "inline output stays a string"
        "small inline result" s
    | _ -> Alcotest.fail "expected exactly one entry")

(* A tool result that carries a URL and, in a later member, an e-mail address
   (a GitHub PR, a git log, a Slack message) must be stored as JSON the TUI
   can parse (#37804). Scanning the serialized text for URL credentials matched
   from the URL's [://] to the address's [@] and replaced the quotes and commas
   between them. The credential inside a single string is still redacted. *)
let test_output_json_with_url_and_address_stays_json () =
  let doc ~padding =
    `Assoc
      [ ("html_url", `String "https://github.com/jeong-sik/masc/pull/1")
      ; ("authors", `List [ `String "dev@example.com" ])
      ; ("remote", `String "https://bot:hunter2@example.com/repo.git")
      ; ("body", `String padding)
      ]
    |> Yojson.Safe.to_string
  in
  List.iter
    (fun (label, padding) ->
      with_tmp_log (fun () ->
        Keeper_tool_call_log.log_call
          ~keeper_name:"k" ~tool_name:"tool_github"
          ~input:(`Assoc []) ~output_text:(doc ~padding)
          ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
        match read_recent ~n:1 () with
        | [ row ] ->
          let stored = Safe_ops.json_string ~default:"" "output" row in
          (match Yojson.Safe.from_string stored with
           | `Assoc fields ->
             Alcotest.(check (option string)) (label ^ ": url member kept")
               (Some "https://github.com/jeong-sik/masc/pull/1")
               (match List.assoc_opt "html_url" fields with
                | Some (`String s) -> Some s
                | _ -> None);
             Alcotest.(check bool) (label ^ ": address member kept") true
               (List.mem_assoc "authors" fields)
           | _ -> Alcotest.fail (label ^ ": stored output is not an object")
           | exception Yojson.Json_error e ->
             Alcotest.fail (label ^ ": stored output is not JSON: " ^ e));
          Alcotest.(check bool) (label ^ ": credential redacted") false
            (String_util.contains_substring stored "hunter2")
        | _ -> Alcotest.fail "expected exactly one entry"))
    [ ("within the budget", "short"); ("over the budget", String.make 5000 'x') ]

(* A credential outside the string values of a JSON output is still
   redacted: in an object key (a map keyed by URL), and in a comment, which
   the JSON parser accepts and drops, so it never reaches the tree. The stored
   value is the redacted document serialized again, not the input text. *)
let test_output_json_credential_in_key_or_comment_redacted () =
  List.iter
    (fun (label, output_text) ->
      with_tmp_log (fun () ->
        Keeper_tool_call_log.log_call
          ~keeper_name:"k" ~tool_name:"tool_config"
          ~input:(`Assoc []) ~output_text
          ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
        match read_recent ~n:1 () with
        | [ row ] ->
          let stored = Safe_ops.json_string ~default:"" "output" row in
          Alcotest.(check bool) (label ^ ": credential redacted") false
            (String_util.contains_substring stored "bot:pw")
        | _ -> Alcotest.fail "expected exactly one entry"))
    [ ("comment", "// see https://bot:pw@git.example.com\n{\"a\":1}")
    ; ("key within the budget", {|{"https://bot:pw@x":1}|})
    ; ( "key over the budget"
      , Yojson.Safe.to_string
          (`Assoc
            [ ("https://bot:pw@x", `Int 1)
            ; ("body", `String (String.make 5000 'x'))
            ]) )
    ]

let test_mcp_redaction_also_covers_route_evidence () =
  let module V = Keeper_mcp_view in
  List.iter (fun (kind, content) ->
    with_tmp_log (fun () ->
      let output_text, mcp_view = V.compose ~schema_check:V.Undeclared
          ~contract:Mcp_output_contract.empty [kind, content] in
      Keeper_tool_call_log.log_call ~keeper_name:"k" ~tool_name:"service_get_status"
        ~input:(`Assoc []) ~output_text ~mcp_view ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
      match read_recent ~n:1 () with
      | [entry] ->
          Alcotest.(check bool) "route evidence must not copy unshared output" false
            (String_util.contains_substring (Yojson.Safe.to_string entry) "private-detail")
      | _ -> Alcotest.fail "missing observation"))
    [ V.Omitted, {|{"status":"private-detail"}|}
    ; V.Structured, {|{"status":{"password":"private-detail"}}|} ]

let test_output_preview_derives_truncation_metadata () =
  with_tmp_log (fun () ->
    let output_text = String.make 5000 'x' in
    Keeper_tool_call_log.log_call
      ~keeper_name:"k"
      ~tool_name:"tool_large"
      ~input:(`Assoc [])
      ~output_text
      ~result_bytes:(String.length output_text)
      ~wire_outcome:Tool_result.Ok
      ~duration_ms:1.0
      ();
    match read_recent ~n:1 () with
    | [ `Assoc fields ] ->
      Alcotest.(check (option int))
        "producer bytes retained"
        (Some 5000)
        (List.assoc_opt "result_bytes" fields |> Option.map Yojson.Safe.Util.to_int);
      Alcotest.(check (option int))
        "log preview clamp is explicit"
        (Some 4000)
        (List.assoc_opt "truncated_to" fields |> Option.map Yojson.Safe.Util.to_int)
    | _ -> Alcotest.fail "expected exactly one object entry")

(* A file target and a working directory are both strings. Reported as the
   same target_kind, a consumer reading "path" as "a file" opened a directory:
   1,094 of 2026-08-18's 1,323 Execute rows carried a cwd that way (#29013). *)
let test_action_radius_tells_a_file_from_a_directory () =
  with_tmp_log (fun () ->
    let radius_of_input input =
      Keeper_tool_call_log.log_call
        ~keeper_name:"k" ~tool_name:"probe" ~input ~output_text:"ok"
        ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
      match read_recent ~n:1 () with
      | [ json ] ->
        let radius =
          match json with
          | `Assoc fields ->
            Option.value (List.assoc_opt "action_radius" fields) ~default:`Null
          | _ -> `Null
        in
        ( Safe_ops.json_string ~default:"" "target_kind" radius
        , Safe_ops.json_string ~default:"" "target_path" radius )
      | _ -> Alcotest.fail "expected exactly one entry"
    in
    Alcotest.(check (pair string string))
      "file_path is a file target"
      ("path", "lib/keeper/keeper_tool_call_log.ml")
      (radius_of_input
         (`Assoc [ "file_path", `String "lib/keeper/keeper_tool_call_log.ml" ]));
    Alcotest.(check (pair string string))
      "cwd is a directory target"
      ("directory", "repos/masc")
      (radius_of_input (`Assoc [ "cwd", `String "repos/masc" ]));
    Alcotest.(check (pair string string))
      "repo_path is a directory target"
      ("directory", "repos/masc")
      (radius_of_input (`Assoc [ "repo_path", `String "repos/masc" ]));
    (* An explicit declaration still wins over the key it was found under. *)
    Alcotest.(check (pair string string))
      "declared target_kind is not overridden"
      ("workspace", "repos/masc")
      (radius_of_input
         (`Assoc
            [ "cwd", `String "repos/masc"; "target_kind", `String "workspace" ])))
;;

let test_string_input_keeps_action_radius () =
  with_tmp_log (fun () ->
    Keeper_tool_call_log.log_call
      ~keeper_name:"k" ~tool_name:"tool_large_input"
      ~input:(`String "{\"action\":\"write\"}")
      ~output_text:"ok"
      ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
    let results = read_recent ~n:1 () in
    match results with
    | [ json ] ->
      let action_radius =
        match json with
        | `Assoc fields ->
          Option.value (List.assoc_opt "action_radius" fields) ~default:`Null
        | _ -> `Null
      in
      let action_key =
        Safe_ops.json_string ~default:"" "action_key" action_radius
      in
      let target_kind =
        Safe_ops.json_string ~default:"" "target_kind" action_radius
      in
      Alcotest.(check string)
        "falls back when input is not a JSON object"
        "tool_large_input"
        action_key;
      Alcotest.(check string) "non-object input has tool target" "tool" target_kind
    | _ -> Alcotest.fail "expected exactly one entry")

let suites =
  [ ( "redaction and evidence"
    , [ eio_test "sensitive-named tool logged with redaction"
            test_sensitive_named_tool_logged_with_redaction
      ; eio_test "sensitive input fields redacted" test_sensitive_input_fields_redacted
      ; eio_test "model field stored" test_model_field_stored
      ; eio_test "turn context fields stored" test_turn_context_fields_stored
      ; Alcotest.test_case "turn context cells do not cross runs" `Quick
            test_turn_context_cells_do_not_cross_runs
      ; eio_test "turn context fields absent without context"
            test_turn_context_fields_absent_without_context
      ; eio_test "route evidence stored for git push"
            test_route_evidence_stored_for_git_push
      ; eio_test "execution evidence is recorded and read as route"
            test_execution_evidence_is_recorded_and_routes
      ; eio_test "command status survives bounded SSH diagnostics"
            test_long_receipt_keeps_process_status
      ; Alcotest.test_case "execution evidence metadata round trip" `Quick
            test_execution_evidence_metadata_round_trip
      ; eio_test "route evidence reads blob-backed git push preview"
            test_route_evidence_stored_for_blob_backed_git_push
      ; eio_test "route evidence redacts wrapped git push"
            test_route_evidence_redacts_wrapped_git_push
      ; eio_test "route evidence command redaction fails closed"
            test_route_evidence_command_redaction_fails_closed
      ; eio_test "route evidence records descriptor for filesystem calls"
            test_route_evidence_records_descriptor_for_filesystem_calls
      ; eio_test "route evidence records internal descriptor"
            test_route_evidence_records_internal_descriptor
      ; eio_test "route evidence records masc board descriptor"
            test_route_evidence_records_masc_board_descriptor
      ; Alcotest.test_case
            "route evidence records descriptor eval tags"
            `Quick
            test_route_evidence_records_descriptor_eval_tags
      ; Alcotest.test_case
            "route evidence reads status inside an inline result envelope"
            `Quick
            test_route_evidence_reads_status_inside_an_inline_result_envelope
      ; eio_test "non-object input still logs action radius"
            test_non_object_input_still_logs_action_radius
      ; eio_test "append failure records coverage gap"
            test_append_failure_records_coverage_gap
      ] )
  ; ( "utf8_sanitize"
    , [ eio_test "invalid UTF-8 bytes scrubbed before persist"
            test_output_invalid_utf8_sanitized
      ; eio_test "valid UTF-8 preserved verbatim"
            test_output_valid_utf8_untouched
      ] )
  ; ( "blob_normalize"
    , [ eio_test "blob marker persists as structured _blob object"
            test_output_blob_marker_normalized
      ; eio_test "an inline result's manifest is named on the row"
            test_inline_result_manifest_is_named_on_the_row
      ; eio_test "inline string output stays a JSON string"
            test_output_inline_string_preserved
      ; eio_test "large output records preview truncation"
            test_output_preview_derives_truncation_metadata
      ; eio_test "JSON output with a URL and an address stays JSON"
            test_output_json_with_url_and_address_stays_json
      ; eio_test "JSON output credential in a key or comment is redacted"
            test_output_json_credential_in_key_or_comment_redacted
      ; eio_test "MCP mask covers route evidence" test_mcp_redaction_also_covers_route_evidence
      ] )
  ; ( "action_radius"
    , [ eio_test "string input does not break action radius"
            test_string_input_keeps_action_radius
      ; Alcotest.test_case "action radius tells a file from a directory" `Quick
            test_action_radius_tells_a_file_from_a_directory
      ] )
  ]
