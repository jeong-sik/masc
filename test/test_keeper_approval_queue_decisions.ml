open Test_keeper_approval_queue_fixture

module AQ = Masc.Keeper_approval_queue

module Rules = Masc.Keeper_approval_queue_rules
module Rule_types = Keeper_approval_queue_rules_types

module Gate = Masc.Keeper_gate

module Chat_store = Masc.Keeper_chat_store

let test_resolution_is_durable_and_origin_scoped () =
  let base_path = temp_dir () in
  let keeper_name = "queue-origin" in
  let unrelated_keeper = "queue-unrelated" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "document"; "body", `String "hello" ] in
       let id = submit ~base_path ~keeper_name ~input in
       let result =
         AQ.resolve_with_policy
           ~base_path
           ~id
           ~decision:Rule_types.Decision.Approve
           ~source:Rule_types.Human_operator
           ~remember_rule:true
           ~created_by:"operator"
           ()
       in
       let resolution_result =
         match result with
         | Ok result -> result
         | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
       in
       Alcotest.(check bool) "exact rule persisted" true
         (Option.is_some resolution_result.remembered_rule);
       Alcotest.(check bool) "pending removed" false
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id));
       (* Two rows: the request is recorded when the call is parked, the
          resolution when it is answered. *)
       (match Chat_store.load_all ~base_dir:base_path ~keeper_name with
        | [ { role = Chat_store.Role.System
            ; approval_lifecycle = Some requested
            ; _
            }
          ; { role = Chat_store.Role.System
            ; approval_lifecycle = Some lifecycle
            ; _
            } ] ->
          Alcotest.(check bool) "the parked call was recorded first" true
            (requested.phase = Keeper_approval_lifecycle.Approval_requested);
          Alcotest.(check string) "approved status carries approval id" id
            lifecycle.approval_id;
          Alcotest.(check bool) "approval is not yet effect-applied" true
            (lifecycle.phase = Keeper_approval_lifecycle.Approval_resolved_approved);
          Alcotest.(check bool) "nobody has decided a parked call" true
            (requested.decided_by = None);
          Alcotest.(check bool) "the row names who decided" true
            (lifecycle.decided_by = Some Rule_types.Human_operator)
        | rows ->
          Alcotest.failf
            "expected a request row and an approval status row, got %d"
            (List.length rows));
       let resolution =
         match durable_resolution_opt ~base_path ~keeper_name ~approval_id:id with
         | None -> Alcotest.fail "origin Keeper did not receive durable resolution"
         | Some resolution -> resolution
       in
       (match resolution.decision with
        | Keeper_event_queue.Hitl_approved -> ()
        | Keeper_event_queue.Hitl_rejected _ ->
          Alcotest.fail "expected approved resolution");
       (match AQ.approved_resolution_request ~base_path ~id with
        | Ok (Some request) ->
          Alcotest.(check string) "journal keeper" keeper_name request.keeper_name;
          Alcotest.(check string) "journal operation" "external-effect" request.tool_name;
          Alcotest.(check bool) "journal complete input" true
            (Yojson.Safe.equal input request.input)
        | Ok None -> Alcotest.fail "approved journal was consumed before Gate use"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Alcotest.(check bool) "unrelated Keeper receives no resolution" true
         (Option.is_none
            (durable_resolution_opt
               ~base_path
               ~keeper_name:unrelated_keeper
               ~approval_id:id));
       Alcotest.(check bool) "exact remembered request matches" true
         (match
            Rules.find_matching_rule
              ~base_path
              ~keeper_name
              ~tool_name:"external-effect"
              ~input
              ()
          with
          | Ok (Rule_types.Rule_match_active _) -> true
          | Ok (Rule_types.Rule_match_expired _ | Rule_types.Rule_match_absent) -> false
          | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error));
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input:(`Assoc [ "target", `String "other" ])
        with
        | Ok Masc.Keeper_approval_queue_result.Consumption_not_matching -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _ | Masc.Keeper_approval_queue_result.Consumption_already_committed) ->
          Alcotest.fail "changed input consumed the exact grant"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "exact request did not consume its grant"
       | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let replay_output = {|{"result":"durable replay"}|} in
       let replay_output_ref =
         store_replay_artifact ~base_path replay_output
       in
       let private_output = "private MCP original, including user-only content" in
       let private_ref = store_replay_artifact ~base_path private_output in
       let retained_artifacts = [ private_ref ] in
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                (replay_evidence ~retained_artifacts replay_output_ref))
        with
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded ->
          Alcotest.fail "first replay outcome write was already present"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                (replay_evidence ~retained_artifacts replay_output_ref))
        with
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded -> ()
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded ->
          Alcotest.fail "identical replay outcome was rewritten as new"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (match AQ.record_consumed_resolution_replay ~base_path ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                (replay_evidence replay_output_ref)) with
        | Error (Masc.Keeper_approval_queue_result.Grant_replay_outcome_conflict _) -> ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
        | Ok _ -> Alcotest.fail "same model projection cannot erase private retained roots");
       let different_ref =
         store_replay_artifact ~base_path "different outcome"
       in
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_failed (replay_evidence different_ref))
        with
        | Error (Masc.Keeper_approval_queue_result.Grant_replay_outcome_conflict actual_id) ->
          Alcotest.(check string) "conflict identifies approval" id actual_id
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
        | Ok _ -> Alcotest.fail "conflicting replay outcome replaced durable truth");
       let open Yojson.Safe.Util in
       let delivery_wire =
         read_pending_snapshot ~base_path
         |> member "deliveries"
         |> to_list
         |> List.find (fun delivery ->
           String.equal
             (delivery |> member "entry" |> member "id" |> to_string)
             id)
       in
       (match delivery_wire with
        | `Assoc fields ->
          Alcotest.(check bool)
            "authorization delivery has no derived replay field"
            true
            (Option.is_none (List.assoc_opt "replay_outcome" fields))
        | _ -> Alcotest.fail "delivery wire is not an object");
       let replay_results_path =
         AQ.For_testing.replay_results_store_path ~base_path
       in
       Alcotest.(check bool)
         "replay outcome is isolated in its derived projection"
         true
         (Sys.file_exists replay_results_path);
       let replay_results = Yojson.Safe.from_file replay_results_path in
       Alcotest.(check int)
         "replay sidecar v1"
         1
         (replay_results |> member "version" |> to_int);
       let replay_outcome_wire =
         replay_results
         |> member "outcomes"
         |> to_list
         |> List.hd
         |> member "outcome"
       in
       Alcotest.(check bool)
         "current sidecar uses a typed output reference"
         true
         (replay_outcome_wire |> member "output_ref" <> `Null);
       Alcotest.(check bool)
         "current sidecar carries no raw legacy output field"
         true
         (replay_outcome_wire |> member "output" = `Null);
       Alcotest.(check yojson) "private roots are separate and have no preview"
         (`List [ Tool_output.normalized_artifact_ref_to_json
                    (Tool_output.with_preview private_ref "") ])
         (replay_outcome_wire |> member "retained_artifacts");
       let fresh_replay_message =
         let input =
           Masc.Keeper_gate_replay.resolution_input
             ~resolution
             ~replay_delivery:
               (Some
                  ( id
                  , { Masc.Keeper_gate_replay.outcome = Masc.Keeper_gate_replay.Applied
                        { operation = "external-effect"
                        ; output_ref = replay_output_ref
                        ; journal = Masc.Keeper_gate_replay.Replay_journal_recorded
                        }
                    ; terminal_effect_receipt = None } ))
         in
         let input =
           match input with
           | Ok input -> input
           | Error error ->
             Alcotest.fail (Masc.Keeper_gate_replay.resolution_input_error_to_string error)
         in
         Masc.Keeper_gate_replay.compose_model_message
           ~base_path
           ~user_message:"continue"
           ~inputs:[ input ]
       in
       let fresh_replay_text =
         fresh_replay_message.Masc.Keeper_gate_replay.text
       in
       Alcotest.(check bool)
         "fresh replay replaces pre-replay one-shot authorization"
         false
         (String_util.contains_substring
            fresh_replay_text
            "The one-shot authorization belongs");
       Alcotest.(check bool)
         "fresh replay reference is model-visible"
         true
         (String_util.contains_substring
            fresh_replay_text
            "Host Gate replay completed");
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       (match AQ.approved_resolution_delivery ~base_path ~id with
        | Ok
            { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_applied
                { artifact_ref = output_ref; retained_artifacts })); _ } ->
          Alcotest.(check string)
            "replay output identity survives restart"
            (Agent_core_sha256.to_hex replay_output_ref.sha256)
            (Agent_core_sha256.to_hex output_ref.sha256);
          Alcotest.(check (list string)) "private roots survive restart"
            [ Agent_core_sha256.to_hex private_ref.sha256 ]
            (List.map (fun (reference : Tool_output.artifact_ref) ->
               Agent_core_sha256.to_hex reference.sha256)
               retained_artifacts);
          Alcotest.(check (list string)) "private previews stay empty after restart"
            [ "" ]
            (List.map (fun (reference : Tool_output.artifact_ref) -> reference.preview)
               retained_artifacts)
        | Ok _ -> Alcotest.fail "restart lost the consumed replay outcome"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (match AQ.record_consumed_resolution_replay ~base_path ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                (replay_evidence ~retained_artifacts replay_output_ref)) with
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded -> ()
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded ->
          Alcotest.fail "restart rewrote identical private replay roots"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let retry_message =
         Masc.Keeper_gate_replay.user_message_with_hitl_resolution
           ~base_path
           ~user_message:"continue"
           (Some resolution)
       in
       let retry_text = retry_message.Masc.Keeper_gate_replay.text in
       Alcotest.(check bool)
         "retry reads durable replay evidence without stale authorization"
         false
         (String_util.contains_substring
            retry_text
            "The one-shot authorization belongs");
       Alcotest.(check bool)
         "retry forbids replaying consumed operation"
         true
         (String_util.contains_substring
            retry_text
            "Do not request the approved operation again");
       let projected_blocks =
         match retry_message.replay_evidence with
         | [] | _ :: _ :: _ -> Alcotest.fail "retry requires one replay evidence projection"
         | [ evidence ] ->
           (match
              Masc.Keeper_gate_replay.project_model_input
                ~base_path
                evidence
                [ Agent_core.Types.user_msg retry_text ]
            with
            | Ok [ _canonical; projected ] ->
              projected.content
            | Ok _ ->
              Alcotest.fail "replay projection did not append exact evidence"
            | Error detail -> Alcotest.fail (Agent_core.Error.to_string detail))
       in
       let projected_text = Agent_core.Types.text_of_content projected_blocks in
       let replay_references =
         List.filter_map
           (function
             | Agent_core.Types.Text text ->
               (match Tool_output.decode_from_agent_core text with
                | Tool_output.Decoded reference -> Some reference
                | Tool_output.Not_marker -> None
                | Tool_output.Invalid_marker { detail } -> Alcotest.fail detail)
             | Agent_core.Types.Thinking _ | Agent_core.Types.ReasoningDetails _
             | Agent_core.Types.RedactedThinking _ | Agent_core.Types.ToolUse _
             | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
             | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> None)
           projected_blocks
       in
       let replay_reference =
         match replay_references with
         | [ reference ] -> reference
         | [] | _ :: _ :: _ ->
           Alcotest.fail "provider replay must carry exactly one artifact reference"
       in
       List.iter (fun private_value ->
         Alcotest.(check bool) "private roots and bytes never reach model replay"
           false (String_util.contains_substring projected_text private_value))
         [ Agent_core_sha256.to_hex private_ref.sha256; private_output ];
       Alcotest.(check yojson)
         "provider-only projection preserves the exact replay artifact identity"
         (Tool_output.normalized_artifact_ref_to_json
            (Tool_output.with_preview replay_output_ref ""))
         (Tool_output.normalized_artifact_ref_to_json replay_reference);
       Alcotest.(check string)
         "provider-only replay reference carries no payload preview"
         ""
         replay_reference.preview;
       (match
          Tool_blob_store.fetch (Tool_blob_store.create ~base_path)
            ~sha256:replay_reference.sha256
        with
        | Ok (Some bytes) ->
          Alcotest.(check string)
            "provider replay reference resolves to the exact retained result"
            replay_output bytes
        | Ok None -> Alcotest.fail "provider replay reference lost its retained body"
        | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error));
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_expired_rule_reapproval_reaches_gate_and_http_readback () =
  let base_path = temp_dir () in
  let keeper_name = "queue-rule-renewal" in
  AQ.For_testing.reset_runtime_state ();
  Keeper_approval.Audit.For_testing.reset_store ();
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ensure_keeper_exists ~base_path ~keeper_name;
       let config = Masc.Workspace.default_config base_path in
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok _ -> ()
        | Error reason -> Alcotest.fail reason);
       let input = `Assoc [ "target", `String "renewed-document" ] in
       let request : Gate.request =
         { keeper_name; operation = "external-effect"
         ; effect_kind = Outside_text_laws.Writes_outside; call_summary = None; input; base_path
         ; sandbox_profile = None; causal_context = None; task_id = None
         ; continuation_channel = None }
       in
       let deferred () =
         match Gate.decide ~keeper_always_allow:false request with
         | Gate.Deferred { approval_id; reason = Gate.Human_requested; _ } -> approval_id
         | Gate.Deferred _ -> Alcotest.fail "Manual request used a different reason"
         | Gate.Allow _ -> Alcotest.fail "expired or absent rule authorized the request"
         | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
         | Gate.Unavailable reason -> Alcotest.fail (Gate.unavailable_reason_to_string reason)
       in
       let approve ~created_by ~id expires_at =
         match Server_dashboard_http.dashboard_gate_resolve_http_json
           ~base_path ~reviewer:(dashboard_reviewer created_by)
           ~args:(`Assoc [ "id", `String id; "decision", `String "approve"
                        ; "remember_rule", `Bool true; "rule_expires_at", `Float expires_at ]) ()
         with
         | Ok json -> json
         | Error error ->
           Alcotest.fail (Server_dashboard_http.approval_resolve_http_error_to_string error)
       in
       let first_id = deferred () in
       let expired_at = Unix.gettimeofday () -. 60.0 in
       let first = approve ~created_by:"original-author" ~id:first_id expired_at in
       let open Yojson.Safe.Util in
       let rule_id = first |> member "rule_id" |> to_string in
       Alcotest.(check (float 0.0)) "creation echoes its requested expiry" expired_at
         (first |> member "rule_expires_at" |> to_float);
       (match AQ.consume_approved_resolution ~base_path ~id:first_id ~keeper_name
                ~tool_name:"external-effect" ~input with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed
             | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "first approval did not consume its exact grant"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let renewed_id = deferred () in
       Alcotest.(check bool) "expired rule produces a new approval" true
         (not (String.equal first_id renewed_id));
       (match Server_dashboard_http.dashboard_gate_resolve_http_json
          ~base_path ~reviewer:(dashboard_reviewer "renewing-operator")
          ~args:(`Assoc [ "id", `String renewed_id; "decision", `String "approve"
                       ; "remember_rule", `Bool true
                       ; "rule_expires_at", `String "tomorrow" ]) () with
        | Error (Server_dashboard_http.Bad_request _) -> ()
        | Error _ | Ok _ -> Alcotest.fail "malformed expiry must not become permanent");
       let renewed_until = Unix.gettimeofday () +. 600.0 in
       let response = approve ~created_by:"renewing-operator" ~id:renewed_id renewed_until in
       Alcotest.(check string) "HTTP keeps the rule identity" rule_id
         (response |> member "rule_id" |> to_string);
       Alcotest.(check (float 0.0)) "HTTP echoes committed expiry" renewed_until
         (response |> member "rule_expires_at" |> to_float);
       Alcotest.(check (list string)) "renewal has its own audit receipt"
         [ "rule_renewed"; "resolved" ]
         (response |> member "audit_receipts" |> to_list
          |> List.map (fun receipt -> receipt |> member "event" |> to_string));
       (match Rules.list_rules ~base_path () with
        | Ok [ rule ] ->
          Alcotest.(check (option (float 0.0))) "persisted renewed expiry"
            (Some renewed_until) rule.expires_at;
          Alcotest.(check (option string)) "creation author remains stable"
            (Some "original-author") rule.created_by
        | Ok _ -> Alcotest.fail "renewal duplicated or lost the exact rule"
        | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error));
       let audit =
         match Keeper_approval.Audit.read_recent ~base_path ~n:30 () with
         | Ok rows -> rows
         | Error error -> Alcotest.fail (Keeper_approval.Audit.read_error_to_string error)
       in
       let renewal = List.find (fun row -> row |> member "event" = `String "rule_renewed") audit in
       Alcotest.(check string) "renewal names the current actor" "renewing-operator"
         (renewal |> member "actor" |> to_string);
       Alcotest.(check string) "renewal names the current approval" renewed_id
         (renewal |> member "source_approval_id" |> to_string);
       Alcotest.(check (float 0.0)) "renewal records the replaced expiry" expired_at
         (renewal |> member "previous_expires_at" |> to_float);
       Alcotest.(check (float 0.0)) "renewal records the committed expiry" renewed_until
         (renewal |> member "expires_at" |> to_float);
       match Gate.decide ~keeper_always_allow:false request with
       | Gate.Allow { source = Gate.Exact_always_rule applied_id; _ } ->
         Alcotest.(check string) "Gate honors the renewed exact rule" rule_id applied_id
       | Gate.Allow _ -> Alcotest.fail "Gate used a broader authorization"
       | Gate.Deferred _ -> Alcotest.fail "renewed exact rule still deferred"
       | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
       | Gate.Unavailable reason -> Alcotest.fail (Gate.unavailable_reason_to_string reason))
;;

let test_retained_rule_deliveries_are_idempotent_after_restart_and_delete () =
  let base_path = temp_dir () in
  let keeper_name = "queue-rule-replay" in
  AQ.For_testing.reset_runtime_state ();
  Keeper_approval.Audit.For_testing.reset_store ();
  Fun.protect ~finally:(fun () ->
    AQ.For_testing.reset_runtime_state ();
    Keeper_approval.Audit.For_testing.reset_store ();
    cleanup_dir base_path) (fun () ->
    ignore (install_exn ~base_path);
    let input = `Assoc [ "target", `String "retained-rule-deliveries" ] in
    let submit_task task_id = submit_with_context ~base_path ~keeper_name ~input ~task_id () in
    let a = submit_task "older-A" in
    let b = submit_task "newer-B" in
    let c = submit_task "retry-C" in
    let d = submit_task "retry-D" in
    let e = submit_task "delayed-first-E" in
    let f = submit_task "later-committed-F" in
    let until = Unix.gettimeofday () +. 600.0 in
    let resolve_result id expires_at =
      Server_dashboard_http.dashboard_gate_resolve_http_json
        ~base_path ~reviewer:(dashboard_reviewer "same-operator")
        ~args:(`Assoc [ "id", `String id; "decision", `String "approve"
                     ; "remember_rule", `Bool true; "rule_expires_at", `Float expires_at ]) ()
    in
    let resolve id expires_at = match resolve_result id expires_at with
      | Ok json -> json
      | Error error -> Alcotest.fail (Server_dashboard_http.approval_resolve_http_error_to_string error)
    in
    let readback expected json =
      Alcotest.(check (float 0.0)) "HTTP returns the current committed expiry" expected
        Yojson.Safe.Util.(json |> member "rule_expires_at" |> to_float)
    in
    readback (until +. 100.0) (resolve b (until +. 100.0));
    (* A is older in submission order but this is its first real resolution. *)
    readback until (resolve a until);
    readback (until +. 200.0) (resolve c (until +. 200.0));
    let latest = resolve d (until +. 300.0) in
    readback (until +. 300.0) latest;
    readback (until +. 300.0) (resolve c (until +. 200.0));
    let rules_path = Rules.rules_path ~base_path () in
    let saved_rules_path = rules_path ^ ".held-by-test" in
    Sys.rename rules_path saved_rules_path;
    Unix.mkdir rules_path 0o700;
    (* E's decision commits, but its first rule effect cannot reach the store. *)
    (match resolve_result e (until +. 400.0) with
     | Error (Server_dashboard_http.Unavailable (AQ.Persistence_failed _)) -> ()
     | Error error -> Alcotest.fail (Server_dashboard_http.approval_resolve_http_error_to_string error)
     | Ok _ -> Alcotest.fail "unavailable rule store unexpectedly accepted E");
    Unix.rmdir rules_path;
    Sys.rename saved_rules_path rules_path;
    readback (until +. 500.0) (resolve f (until +. 500.0));
    readback (until +. 500.0) (resolve e (until +. 400.0));
    let rule_id = Yojson.Safe.Util.(latest |> member "rule_id" |> to_string) in
    AQ.For_testing.reset_runtime_state ();
    ignore (install_exn ~base_path);
    (match Rules.list_rules ~base_path () with
     | Ok [ rule ] -> Alcotest.(check (option (float 0.0)))
         "boot delivery replay preserves latest expiry" (Some (until +. 500.0)) rule.expires_at
     | Ok _ -> Alcotest.fail "boot replay duplicated or lost the rule"
     | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error));
    (* Exercise retained deliveries in reverse order after reopening their owner. *)
    readback (until +. 500.0) (resolve d (until +. 300.0));
    readback (until +. 500.0) (resolve c (until +. 200.0));
    (match Server_dashboard_http.dashboard_gate_rule_delete_http_json
      ~base_path ~deleted_by:"operator-deleting-rule"
      ~args:(`Assoc [ "id", `String rule_id ]) with
     | Ok _ -> ()
     | Error error -> Alcotest.fail error);
    let replay = resolve c (until +. 200.0) in
    Alcotest.(check yojson) "replayed deleted rule is not reported active" `Null
      Yojson.Safe.Util.(replay |> member "rule_id");
    Alcotest.(check yojson) "replayed deleted rule has no expiry claim" `Null
      Yojson.Safe.Util.(replay |> member "rule_expires_at");
    AQ.For_testing.reset_runtime_state ();
    ignore (install_exn ~base_path);
    match Rules.list_rules ~base_path () with
    | Ok [] -> ()
    | Ok _ -> Alcotest.fail "boot replay resurrected deleted permission"
    | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error))
;;

let test_remembered_rule_carries_requested_expiry () =
  let base_path = temp_dir () in
  let keeper_name = "queue-expiry-origin" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "document" ] in
       let id = submit ~base_path ~keeper_name ~input in
       let expires_at = Unix.gettimeofday () +. 600.0 in
       let result =
         AQ.resolve_with_policy
           ~base_path
           ~id
           ~decision:Rule_types.Decision.Approve
           ~source:Rule_types.Human_operator
           ~remember_rule:true
           ~rule_expires_at:expires_at
           ~created_by:"operator"
           ()
       in
       (match result with
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
        | Ok { remembered_rule = None } ->
          Alcotest.fail "approved remember_rule resolution must persist a rule"
        | Ok { remembered_rule = Some rule } ->
          Alcotest.(check (option (float 0.0)))
            "rule carries requested expiry"
            (Some expires_at)
            rule.expires_at);
       (* A same-request replay stays idempotent only when the expiry matches. *)
       (match
          AQ.resolve_with_policy
            ~base_path
            ~id
            ~decision:Rule_types.Decision.Approve
            ~source:Rule_types.Human_operator
            ~remember_rule:true
            ~rule_expires_at:expires_at
            ~created_by:"operator"
            ()
        with
        | Ok _ -> ()
        | Error error ->
          Alcotest.fail
            ("identical expiry re-resolution must be idempotent: "
             ^ AQ.resolve_error_to_string error));
       match Rules.list_rules ~base_path () with
       | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error)
       | Ok [ rule ] ->
         Alcotest.(check (option (float 0.0)))
           "persisted rule carries requested expiry"
           (Some expires_at)
           rule.expires_at
       | Ok rules ->
         Alcotest.failf "one remembered rule expected, got %d" (List.length rules))
;;

let test_cycle_grant_uses_exact_effect_and_is_consumed_once () =
  let base_path = temp_dir () in
  let keeper_name = "queue-one-shot-origin" in
  let input =
    `Assoc
      [ "target", `String "same-shape"
      ; "payload", `Assoc [ "value", `Int 1 ]
      ]
  in
  let continuation_channel =
    Keeper_continuation_channel.dashboard ~thread_id:"origin-thread"
    |> Result.get_ok
  in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let approval_id =
         submit_with_context
           ~turn_id:17
           ~task_id:"task-origin"
           ~continuation_channel
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         match
           durable_resolution_opt ~base_path ~keeper_name ~approval_id
         with
         | Some resolution -> resolution
         | None -> Alcotest.fail "approved resolution was not delivered"
       in
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "unconsumed grant restored" 1 report.replayed_deliveries;
       (match AQ.approved_resolution_request ~base_path ~id:approval_id with
        | Ok (Some _) -> ()
        | Ok None -> Alcotest.fail "restart lost the unconsumed grant"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let grant =
         match Gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None -> Alcotest.fail "approved resolution did not create a cycle grant"
       in
       (* The two lease-settlement assertions that used to sit here and below
          checked that a wake producing no cycle outcome requeued the lease
          instead of acknowledging it, so the grant's stimulus was not dropped.
          #25969 replaced claim/settle with peek/ack: nothing computes a
          settlement any more, and "no turn ran" is expressed by not calling
          [ack_pending] at all. That PR deleted the same class of assertion
          from test_keeper_event_queue_state_v2.ml but left these two, which is
          why this executable stopped compiling. The property now belongs to
          the peek/ack intake path rather than to this file; see #25980. *)
       let request ~input ~task_id ~goal_ids : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; effect_kind = Outside_text_laws.Writes_outside
         ; call_summary = None
         ; input
         ; base_path
         ; sandbox_profile = None
         ; causal_context =
             Some { Gate.turn_id = Some 99; origin = Keeper_approval_origin.unavailable; snapshot = (fun () -> `Assoc []) }
         ; task_id
         ; continuation_channel = None
         }
       in
       let source_of = function
         | Gate.Allow { source; _ } -> source
         | Gate.Deferred _ -> Alcotest.fail "keeper Always Allow unexpectedly deferred"
         | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
         | Gate.Unavailable reason ->
           Alcotest.fail (Gate.unavailable_reason_to_string reason)
       in
       (match
          Gate.decide
            ~cycle_grant:grant
            ~keeper_always_allow:true
            (request
               ~input:(`Assoc [ "target", `String "different" ])
               ~task_id:(Some "task-other")
               ~goal_ids:[ "goal-other" ])
          |> source_of
        with
        | Gate.Keeper_always_allow -> ()
        | Gate.One_shot_resolution _
        | Gate.Exact_always_rule _
        | Gate.Workspace_always_allow
        | Gate.Readonly_sandbox
        | Gate.Local_output
        | Gate.Observed_in_box _
        | Gate.Judged_by_cable _ ->
          Alcotest.fail "different exact input consumed the grant");
       (match
          Gate.decide
            ~cycle_grant:grant
            ~keeper_always_allow:true
            (request
               ~input
               ~task_id:(Some "task-other")
               ~goal_ids:[ "goal-other" ])
          |> source_of
        with
        | Gate.One_shot_resolution actual_id ->
          Alcotest.(check string) "exact approval id" approval_id actual_id
        | Gate.Exact_always_rule _
        | Gate.Keeper_always_allow
        | Gate.Workspace_always_allow
        | Gate.Readonly_sandbox
        | Gate.Local_output
        | Gate.Observed_in_box _
        | Gate.Judged_by_cable _ ->
          Alcotest.fail "exact effect did not consume its one-shot grant");
       (match
          Gate.decide
            ~cycle_grant:grant
            ~keeper_always_allow:true
            (request ~input ~task_id:None ~goal_ids:[])
          |> source_of
        with
        | Gate.Keeper_always_allow -> ()
        | Gate.One_shot_resolution _
        | Gate.Exact_always_rule _
        | Gate.Workspace_always_allow
        | Gate.Readonly_sandbox
        | Gate.Local_output
        | Gate.Observed_in_box _
        | Gate.Judged_by_cable _ ->
          Alcotest.fail "one-shot grant was consumed more than once");
       AQ.For_testing.reset_runtime_state ();
       let _ = install_exn ~base_path in
       (match AQ.approved_resolution_request ~base_path ~id:approval_id with
        | Ok None -> ()
        | Ok (Some _) ->
          Alcotest.fail "consumed grant reappeared after restart"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_dashboard_resolve_rejects_cross_workspace_approval () =
  let base_a = temp_dir () in
  let base_b = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_a;
      cleanup_dir base_b)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path:base_a);
       let approval_id =
         submit
           ~base_path:base_a
           ~keeper_name:"queue-resolve-base-a"
           ~input:(`Assoc [ "request", `String "base-a" ])
       in
       ignore (install_exn ~base_path:base_b);
       let resolve ~decision ~remember_rule =
         Server_dashboard_http.dashboard_gate_resolve_http_json
           ~base_path:base_b
           ~reviewer:(dashboard_reviewer "operator-b")
           ~args:
             (`Assoc
                 [ "id", `String approval_id
                 ; "decision", `String decision
                 ; "reason", `String "cross-workspace probe"
                 ; "remember_rule", `Bool remember_rule
                 ]) ()
       in
       List.iter
         (fun (decision, remember_rule) ->
            match resolve ~decision ~remember_rule with
            | Error
                (Server_dashboard_http.Gone
                   (AQ.Not_found missing_id)) ->
              Alcotest.(check string)
                "cross-workspace id is indistinguishable from missing"
                approval_id
                missing_id
            | Error error ->
              Alcotest.fail
                (Server_dashboard_http.approval_resolve_http_error_to_string error)
            | Ok _ -> Alcotest.fail "workspace B resolved workspace A approval")
         [ "approve", true; "reject", false ];
       Alcotest.(check bool)
         "source approval remains pending"
         true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:approval_id));
       List.iter
         (fun base_path ->
            Alcotest.(check bool)
              "cross-workspace resolve did not persist a rule"
              false
              (Sys.file_exists
                 (AQ.For_testing.always_allowed_store_path ~base_path)))
         [ base_a; base_b ];
       ignore (install_exn ~base_path:base_a);
       reject_and_cleanup ~base_path:base_a approval_id)
;;

let test_submit_surfaces_storage_failure () =
  let base_path = Filename.temp_file "queue-storage-error" "" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      try Sys.remove base_path with
      | Sys_error _ -> ())
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       match
         AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
           ~keeper_name:"queue-storage-error"
           ~tool_name:"external-effect"
           ~call_summary:None
           ~input:(`Assoc [ "target", `String "x" ])
           ~base_path
           ()
       with
       | Ok _ -> Alcotest.fail "submission must not succeed without durable storage"
       | Error _ ->
         (match AQ.list_pending_entries_for_workspace ~base_path with
          | Ok entries ->
            Alcotest.(check int) "memory not mutated" 0 (List.length entries)
          | Error error ->
            Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)))
;;

let test_default_auto_judge_defers_without_blocking () =
  let base_path = temp_dir () in
  let keeper_name = "queue-default-auto-judge" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; effect_kind = Outside_text_laws.Writes_outside
         ; call_summary = None
         ; input = `Assoc [ "target", `String "auto-judge" ]
         ; base_path
         ; sandbox_profile = None
         ; causal_context =
             Some { Gate.turn_id = Some 9; origin = Keeper_approval_origin.unavailable; snapshot = (fun () -> `Assoc []) }
         ; task_id = Some "task-auto-judge"
         ; continuation_channel = None
         }
       in
       match Gate.decide ~keeper_always_allow:false request with
       | Gate.Deferred
           { approval_id; reason = Gate.Auto_judge_unavailable detail; _ } ->
         Alcotest.(check bool) "unavailable reason is explicit" true
           (String.length detail > 0);
         (match AQ.For_testing.get_pending_entry_unchecked ~id:approval_id with
          | Some
              { summary_status = Rule_types.Summary_pending
              ; exact_attempt = Rule_types.Exact_unbound
              ; summary_attempt_disposition =
                  Rule_types.Summary_attempt_pre_worker_unavailable
                    { reason_code =
                        Rule_types.Summary_pre_worker_auto_judge_unavailable
                    ; operator_detail
                    }
              ; _
              } when String.equal operator_detail detail ->
            let blocked =
              match AQ.For_testing.get_pending_entry_unchecked ~id:approval_id with
              | Some entry -> entry
              | None -> Alcotest.fail "durable blocked row disappeared"
            in
            check_rearm
              "explicit operator retry reserves pre-worker start"
              true
              (reserve_retry_exact ~base_path blocked)
          | Some _ ->
            Alcotest.fail "Auto Judge pre-worker failure lost its durable reason"
          | None -> Alcotest.fail "Auto Judge request was not durably queued");
         reject_and_cleanup ~base_path approval_id
       | Gate.Deferred { reason = Gate.Judge_requested; _ } ->
         Alcotest.fail "test unexpectedly has a running server Auto Judge context"
       | Gate.Deferred
           { reason =
               ( Gate.Human_requested | Gate.Mode_state_invalid _ | Gate.Already_asked
               | Gate.Cable_handover _ )
           ; _
           } ->
         Alcotest.fail "default Gate mode did not select Auto Judge"
       | Gate.Allow _ -> Alcotest.fail "default Auto Judge allowed without a verdict"
       | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
       | Gate.Unavailable reason ->
         Alcotest.fail (Gate.unavailable_reason_to_string reason))
;;

let test_unavailable_cycle_grant_never_falls_through () =
  let base_path = temp_dir () in
  let keeper_name = "queue-stale-grant" in
  let input = `Assoc [ "target", `String "exact" ] in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id
         |> require_some "approved resolution was not delivered"
       in
       let grant =
         Gate.cycle_grant_of_resolution resolution
         |> require_some "approved resolution lacked grant"
       in
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; effect_kind = Outside_text_laws.Writes_outside
         ; call_summary = None
         ; input
         ; base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       AQ.For_testing.reset_runtime_state ();
       (match Gate.decide ~cycle_grant:grant ~keeper_always_allow:true request with
        | Gate.Unavailable (Gate.Approval_grant_unavailable _) -> ()
        | Gate.Allow _ ->
          Alcotest.fail "unconsumed grant failure fell through to Always Allow"
        | Gate.Deferred _ ->
          Alcotest.fail "unconsumed grant failure created a second approval"
        | Gate.Refused _ | Gate.Unavailable _ ->
          Alcotest.fail "unexpected unavailable reason for unreadable grant");
       ignore (install_exn ~base_path);
       (match Gate.decide ~cycle_grant:grant ~keeper_always_allow:false request with
        | Gate.Allow { source = Gate.One_shot_resolution actual; _ } ->
          Alcotest.(check string) "grant remains unconsumed" approval_id actual
        | Gate.Allow _ -> Alcotest.fail "restored exact grant used the wrong source"
        | Gate.Deferred _ -> Alcotest.fail "restored exact grant did not authorize"
        | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
        | Gate.Unavailable reason ->
          Alcotest.fail (Gate.unavailable_reason_to_string reason));
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_nonapproved_resolution_payload_is_delivered () =
  let base_path = temp_dir () in
  let keeper_name = "queue-resolution-payload" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let reject_id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "reject" ])
       in
       let rationale = "Use the project-scoped target." in
       (match
          aq_resolve
            ~base_path
            ~id:reject_id
            ~decision:(Rule_types.Decision.Reject rationale)
        with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let rejected =
         durable_resolution_opt
           ~base_path
           ~keeper_name
           ~approval_id:reject_id
         |> require_some "rejection resolution was not delivered"
       in
       (match rejected.decision with
        | Keeper_event_queue.Hitl_rejected actual ->
          Alcotest.(check string) "rejection rationale" rationale actual
        | _ -> Alcotest.fail "rejection resolution lost its typed decision");
       Alcotest.(check bool)
         "rejection is not a grant"
         true
         (Option.is_none (Gate.cycle_grant_of_resolution rejected));
       (match Chat_store.load_all ~base_dir:base_path ~keeper_name with
        | [ { role = Chat_store.Role.System
            ; approval_lifecycle = Some requested
            ; _
            }
          ; { role = Chat_store.Role.System
            ; approval_lifecycle = Some lifecycle
            ; _
            } ] ->
          Alcotest.(check bool) "the parked call was recorded first" true
            (requested.phase = Keeper_approval_lifecycle.Approval_requested);
          Alcotest.(check bool) "rejection status is durable" true
            (lifecycle.phase = Keeper_approval_lifecycle.Approval_resolved_rejected)
        | rows ->
          Alcotest.failf
            "expected a request row and a rejection status row, got %d"
            (List.length rows));
       drop_resolution ~base_path ~keeper_name rejected)
;;

(* #26126: resolution writes the judge evidence the entry carried onto the
   resolved audit event, so the decision remains explainable after the entry
   leaves the pending queue. *)
let test_resolved_audit_event_carries_judge_evidence () =
  let base_path = temp_dir () in
  let keeper_name = "queue-judge-evidence" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `String "doc" ])
       in
       (match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let history =
         Keeper_approval.Audit.list_recent_resolved
           ~base_path
           ~now_ts:(Unix.gettimeofday ())
           ~window_minutes:60
           ()
         |> resolved_history_exn
       in
       let open Yojson.Safe.Util in
       let row =
         List.find_opt
           (fun row -> String.equal (row |> member "id" |> to_string) id)
           history.resolved_rows
       in
       match row with
       | None -> Alcotest.fail "resolved decision missing from history"
       | Some row ->
         Alcotest.check yojson
           "summary_status recorded at resolution"
           (`String "not_requested")
           (row |> member "summary_status");
         Alcotest.check yojson
           "exact_attempt recorded at resolution"
           (Rule_types.exact_attempt_state_to_yojson Rule_types.Exact_unbound)
           (row |> member "exact_attempt"))
;;

let suites =
  [ ( "decisions, grants and rules"
    , [ Alcotest.test_case
            "resolution wakes only origin"
            `Quick
            test_resolution_is_durable_and_origin_scoped
      ; Alcotest.test_case
            "resolved audit event carries judge evidence"
            `Quick
            test_resolved_audit_event_carries_judge_evidence
      ; Alcotest.test_case
            "expired rule reapproval reaches Gate and HTTP readback"
            `Quick
            test_expired_rule_reapproval_reaches_gate_and_http_readback
      ; Alcotest.test_case
            "retained rule delivery retries survive restart and deletion"
            `Quick
            test_retained_rule_deliveries_are_idempotent_after_restart_and_delete
      ; Alcotest.test_case
            "remembered rule carries requested expiry"
            `Quick
            test_remembered_rule_carries_requested_expiry
      ; Alcotest.test_case
            "cycle grant binds origin and is consumed once"
            `Quick
            test_cycle_grant_uses_exact_effect_and_is_consumed_once
      ; Alcotest.test_case
            "dashboard resolve rejects cross-workspace approval"
            `Quick
            test_dashboard_resolve_rejects_cross_workspace_approval
      ; Alcotest.test_case
            "storage failure is returned"
            `Quick
            test_submit_surfaces_storage_failure
      ; Alcotest.test_case
            "default Auto Judge defers without blocking"
            `Quick
            test_default_auto_judge_defers_without_blocking
      ; Alcotest.test_case
            "unavailable grant never falls through"
            `Quick
            test_unavailable_cycle_grant_never_falls_through
      ; Alcotest.test_case
            "non-approved resolution payload is delivered"
            `Quick
            test_nonapproved_resolution_payload_is_delivered
      ] )
  ]
