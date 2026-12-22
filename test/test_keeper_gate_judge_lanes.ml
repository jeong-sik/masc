(* A Keeper's call into an outside service (Jira, Slack, GitHub through its
   identity) is decided under the external-services lane, whose default is
   Manual: a person decides it. The Auto Judge drains every pending row of a
   Keeper, and a row a person must decide is stored in the same shape as one
   the judge may take. These cases hold the external call for a person on the
   three paths that start a judge: a workspace request's drain, boot recovery,
   and the operator retry.

   No server root switch is installed here, so a judge that starts fails
   before its worker exists and marks its row. An external call row that is
   left alone keeps the shape it was submitted with. *)

module AQ = Masc.Keeper_approval_queue
module Gate = Masc.Keeper_gate
module Mode = Masc.Keeper_gate_mode
module Rule_types = Keeper_approval_queue_rules_types

let get show = function Ok value -> value | Error error -> Alcotest.fail (show error)
let storage_error = Masc.Keeper_approval_queue_result.storage_error_to_string
let install_error = Masc.Keeper_approval_queue_result.install_error_to_string

let with_workspace f =
  let base_path = Filename.temp_file "keeper-gate-judge-lanes-" "" in
  Unix.unlink base_path;
  Unix.mkdir base_path 0o700;
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Unix.unlink path
  in
  AQ.For_testing.reset_runtime_state ();
  Keeper_approval.Audit.For_testing.reset_store ();
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      Keeper_approval.Audit.For_testing.reset_store ();
      remove base_path)
    (fun () ->
      let config = Masc.Workspace.default_config base_path in
      let keeper_name = "judge-lanes-owner" in
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_name; "trace_id", `String "judge-lanes" ])
        |> get Fun.id
      in
      Masc.Keeper_meta_store.replace_snapshot config meta |> get Fun.id;
      ignore (AQ.install_persistence ~base_path |> get install_error);
      f config keeper_name)
;;

let request ~base_path ~keeper_name ~operation input : Gate.request =
  { keeper_name; base_path; operation; input
  ; call_summary = None; causal_context = None; task_id = None
  ; continuation_channel = None; sandbox_profile = None
  }
;;

let external_call ~base_path ~keeper_name =
  request ~base_path ~keeper_name ~operation:Gate.identity_call_gate_operation
    (`Assoc [ "service", `String "jira"; "action", `String "create_issue" ])
;;

let workspace_write ~base_path ~keeper_name =
  request ~base_path ~keeper_name ~operation:Gate.filesystem_write_gate_operation
    (`Assoc [ "path", `String "notes.txt"; "content", `String "drafted" ])
;;

let deferred_id label = function
  | Gate.Deferred { approval_id; _ } -> approval_id
  | Gate.Allow _ -> Alcotest.failf "%s was allowed without a decision" label
  | Gate.Unavailable reason -> Alcotest.fail (Gate.unavailable_reason_to_string reason)
;;

let pending ~base_path id =
  AQ.get_pending_entry_for_workspace ~base_path ~id |> get storage_error
  |> function
  | Some entry -> entry
  | None -> Alcotest.failf "pending approval %s is gone" id
;;

(* The shape [submit] gives a row: nothing has asked the judge for it. *)
let check_untouched label (entry : Rule_types.pending_approval) =
  match entry.summary_status, entry.exact_attempt, entry.summary_attempt_disposition with
  | Rule_types.Summary_not_requested, Rule_types.Exact_unbound, Rule_types.Summary_attempt_ready ->
    ()
  | _ ->
    Alcotest.failf "%s: the external call row was handed to the Auto Judge" label
;;

let check_waits_for_person ~base_path label entry =
  Alcotest.(check bool) label true (Masc.Keeper_gate_person.waits_for_person ~base_path entry)
;;

let test_workspace_drain_leaves_the_external_call () =
  with_workspace (fun config keeper_name ->
    let base_path = config.Masc.Workspace.base_path in
    let external_id =
      Gate.decide_external_service ~keeper_always_allow:false
        (external_call ~base_path ~keeper_name)
      |> deferred_id "external call"
    in
    (* A workspace request the judge is asked for drains the Keeper's queue. *)
    let workspace_id =
      Gate.decide ~intent:Masc.Keeper_tool_execute_typed_input.Request_effect
        ~keeper_always_allow:false (workspace_write ~base_path ~keeper_name)
      |> deferred_id "workspace write"
    in
    let external_row = pending ~base_path external_id in
    check_untouched "workspace drain" external_row;
    check_waits_for_person ~base_path "the external call waits for a person" external_row;
    (match (pending ~base_path workspace_id).summary_attempt_disposition with
     | Rule_types.Summary_attempt_pre_worker_unavailable _ -> ()
     | _ -> Alcotest.fail "the workspace request did not reach the judge");
    (* Opening the external lane to the judge hands the next drain the row. *)
    ignore (Mode.set_external config ~actor:"operator" Mode.Auto_judge |> get Fun.id);
    ignore
      (Gate.decide ~intent:Masc.Keeper_tool_execute_typed_input.Request_effect
         ~keeper_always_allow:false
         (request ~base_path ~keeper_name ~operation:Gate.filesystem_write_gate_operation
            (`Assoc [ "path", `String "later.txt"; "content", `String "drafted" ]))
       : Gate.decision);
    match (pending ~base_path external_id).summary_attempt_disposition with
    | Rule_types.Summary_attempt_pre_worker_unavailable _ -> ()
    | _ -> Alcotest.fail "an Auto Judge external lane did not reach the judge")
;;

let test_boot_recovery_leaves_the_external_call () =
  with_workspace (fun config keeper_name ->
    let base_path = config.Masc.Workspace.base_path in
    let external_id =
      Gate.decide_external_service ~keeper_always_allow:false
        (external_call ~base_path ~keeper_name)
      |> deferred_id "external call"
    in
    AQ.For_testing.reset_runtime_state ();
    ignore (AQ.install_persistence ~base_path |> get install_error);
    let report = Gate.resume_persisted_auto_judges ~base_path in
    Alcotest.(check bool) "queue was readable" true (Option.is_none report.queue_error);
    Alcotest.(check int) "recovery resumes no judge" 0 report.requested;
    check_untouched "boot recovery" (pending ~base_path external_id))
;;

let test_operator_retry_refuses_the_external_call () =
  with_workspace (fun config keeper_name ->
    let base_path = config.Masc.Workspace.base_path in
    (* A judge that could not start leaves the row blocked for a retry. *)
    ignore (Mode.set_external config ~actor:"operator" Mode.Auto_judge |> get Fun.id);
    let external_id =
      Gate.decide_external_service ~keeper_always_allow:false
        (external_call ~base_path ~keeper_name)
      |> deferred_id "external call"
    in
    ignore (Mode.set_external config ~actor:"operator" Mode.Manual |> get Fun.id);
    let entry = pending ~base_path external_id in
    (match entry.summary_attempt_disposition with
     | Rule_types.Summary_attempt_pre_worker_unavailable _ -> ()
     | _ -> Alcotest.fail "the external call did not reach the judge before the lane closed");
    match
      Gate.retry_blocked_auto_judge_typed ~base_path ~requested_by:"operator"
        ~expected_input_hash:entry.input_hash ~expected_sequence:entry.sequence
        ~expected_exact_attempt:entry.exact_attempt
        ~expected_disposition:entry.summary_attempt_disposition external_id
    with
    | Error (Gate.Retry_not_auto_judge owner) ->
      Alcotest.(check string) "retry names the owner" keeper_name owner;
      Alcotest.(check bool)
        "the row keeps its blocked shape" true
        ((pending ~base_path external_id).summary_attempt_disposition
         = entry.summary_attempt_disposition)
    | Error error ->
      Alcotest.failf "retry refused for another reason: %s"
        (Gate.auto_judge_retry_error_to_string error)
    | Ok () -> Alcotest.fail "the operator retry handed a Manual external call to the judge")
;;

let human_request config keeper_name =
  let base_path = config.Masc.Workspace.base_path in
  let input = `Assoc [ "call", `String "publish"; "writers", `List [ `String "first" ] ] in
  let route = Keeper_continuation_channel.dashboard ~thread_id:"original" |> get Fun.id in
  { (request ~base_path ~keeper_name ~operation:Gate.outside_text_gate_operation input) with
    continuation_channel = Some route }
;;

let ask (call : Gate.request) =
  let authorize ~reviewer:_ ~approved_input:_ = Alcotest.fail "there is no decision yet" in
  match Gate.decide_human ~authorize call with
  | Ok (Gate.Deferred { approval_id; reason = Gate.Human_requested; _ }) -> approval_id
  | Ok (Unavailable why) -> Alcotest.fail (Gate.unavailable_reason_to_string why)
  | Ok (Deferred _ | Allow _) | Error _ -> Alcotest.fail "a human decision was required"
;;

let human_grant (call : Gate.request) approval_id =
  let channel = Option.get call.continuation_channel in
  Gate.cycle_grant_of_resolution { approval_id; channel; decision = Hitl_approved }
  |> Option.get
;;

let resolve_human ~base_path id =
  ignore
    (AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
       ~source:Human_operator ~created_by:"reviewer" ()
     |> get AQ.resolve_error_to_string)
;;

let reload base_path =
  AQ.For_testing.reset_runtime_state ();
  ignore (AQ.install_persistence ~base_path |> get install_error)
;;

let test_human_scope_survives_modes_and_restart () =
  with_workspace (fun config keeper_name ->
    let call = human_request config keeper_name in
    let base_path = call.base_path in
    let ordinary = workspace_write ~base_path ~keeper_name in
    ignore (Mode.set config ~actor:"operator" Mode.Always_allow |> get Fun.id);
    (match Gate.decide_human ~authorize:(fun ~reviewer:_ ~approved_input:_ -> true) ordinary with
     | Error Gate.Wrong_operation -> ()
     | _ -> Alcotest.fail "ordinary work must keep its own policy");
    let refused = function
      | Gate.Unavailable Gate.Human_review_required -> ()
      | _ -> Alcotest.fail "the ordinary Gate cannot decide a scoped review"
    in
    refused (Gate.decide ~keeper_always_allow:true call);
    refused (Gate.decide_external_service ~keeper_always_allow:true call);
    (match Gate.standing ~keeper_always_allow:true call with
     | Gate.Would_be_unavailable Gate.Human_review_required -> ()
     | _ -> Alcotest.fail "no standing authority");
    (match Gate.decide ~keeper_always_allow:false ordinary with
     | Gate.Allow { source = Workspace_always_allow; _ } -> ()
     | _ -> Alcotest.fail "ordinary mode changed");
    let id = ask call in
    Alcotest.(check string) "same pending request" id (ask call);
    ignore (Mode.set config ~actor:"operator" Mode.Auto_judge |> get Fun.id);
    reload base_path;
    Alcotest.(check string) "same request after boot" id (ask call);
    let entry = pending ~base_path id in
    check_waits_for_person ~base_path "only a person may decide" entry;
    Alcotest.(check int) "no automatic selection" 0
      (List.length (Gate.For_testing.ready_auto_judges_for_owner ~base_path ~keeper_name [entry]));
    let report = Gate.resume_persisted_auto_judges ~base_path in
    Alcotest.(check int) "no automatic recovery" 0 report.requested;
    let invalid ?created_by ?(remember_rule = false) source =
      match AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
              ~source ?created_by ~remember_rule () with
      | Error (AQ.Human_resolution_required _) -> ()
      | Ok _ | Error _ -> Alcotest.fail "a decision outside human scope was accepted"
    in
    invalid ~created_by:"judge" Auto_judge;
    invalid ~created_by:"rule" Always_allowed;
    invalid Human_operator;
    invalid ~created_by:"reviewer" ~remember_rule:true Human_operator;
    check_untouched "still waiting" (pending ~base_path id);
    resolve_human ~base_path id;
    reload base_path;
    Alcotest.(check string) "unspent approval is not duplicated" id (ask call);
    let cycle_grant = human_grant call id in
    refused (Gate.decide ~keeper_always_allow:true ~cycle_grant call);
    (match Gate.carry_committed_cycle_grant cycle_grant ~base_path ~keeper_name
             ~operation:call.operation ~input:call.input () with
     | Error Gate.Carried_grant_not_matching -> ()
     | _ -> Alcotest.fail "a carried grant cannot bypass the review");
    let authorize ~reviewer ~approved_input =
      String.equal "reviewer" reviewer && Yojson.Safe.equal approved_input call.input
    in
    let live = { call with input = `Assoc [ "call", `String "publish"; "writers", `List [] ] } in
    (match Gate.decide_human ~authorize ~cycle_grant live with
     | Ok (Gate.Allow { source = One_shot_resolution receipt; _ }) ->
       Alcotest.(check string) "the committed resolution" id receipt
     | _ -> Alcotest.fail "the reviewed call did not run");
    let spent cycle_grant =
      match Gate.decide_human ~authorize ~cycle_grant live with
      | Error Gate.Approval_not_applicable -> ()
      | _ -> Alcotest.fail "a spent review cannot run or ask twice"
    in
    spent cycle_grant;
    spent (human_grant call id);
    Alcotest.(check int) "no fresh request on consumption" 0
      (List.length (AQ.list_pending_entries_for_workspace ~base_path |> get storage_error)))
;;

let test_human_scope_rechecks_before_release () =
  with_workspace (fun config keeper_name ->
    let call = human_request config keeper_name in
    let base_path = call.base_path in
    let id = ask call in
    resolve_human ~base_path id;
    let cycle_grant = human_grant call id in
    let changed =
      { call with continuation_channel =
          Some (Keeper_continuation_channel.dashboard ~thread_id:"other" |> get Fun.id) }
    in
    let never ~reviewer:_ ~approved_input:_ = Alcotest.fail "wrong route reached the reviewer" in
    let refused route cycle_grant =
      match Gate.decide_human ~authorize:never ~cycle_grant route with
      | Error Gate.Approval_not_applicable -> ()
      | _ -> Alcotest.fail "a changed route cannot use the original decision"
    in
    refused changed cycle_grant;
    refused changed (human_grant changed id);
    refused { call with keeper_name = "another" } cycle_grant;
    let denied authorize =
      match Gate.decide_human ~cycle_grant ~authorize call with
      | Error Gate.Authority_changed -> ()
      | _ -> Alcotest.fail "the caller no longer authorizes the review"
    in
    denied (fun ~reviewer:_ ~approved_input:_ -> false);
    (* A reentrant read proves that the policy does not hold the store
       lock. Revocation between durable consumption and release still wins. *)
    denied (fun ~reviewer:_ ~approved_input:_ ->
      match AQ.approved_resolution_state ~base_path ~id with
      | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed -> true
      | Ok Resolution_consumed -> false
      | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    refused call (human_grant call id))
;;

let test_human_duplicate_wake_during_review () =
  with_workspace (fun config keeper_name ->
    let call = { (human_request config keeper_name) with continuation_channel = None } in
    let base_path = call.base_path in
    let id = ask call in
    resolve_human ~base_path id;
    let resolution =
      Masc.Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
      |> get Fun.id
      |> Keeper_event_queue.to_list
      |> List.find_map (fun (stimulus : Keeper_event_queue.stimulus) ->
           match stimulus.payload with
           | Hitl_resolved value when String.equal value.approval_id id -> Some value
           | _ -> None)
      |> Option.get
    in
    let wake () =
      Gate.cycle_grant_of_resolution resolution |> Option.get
    in
    let matches ~reviewer ~approved_input =
      String.equal "reviewer" reviewer && Yojson.Safe.equal call.input approved_input
    in
    let executions = ref 0 in
    (* The first check yields while a second wake spends the approval. *)
    let authorize ~reviewer ~approved_input =
      match Gate.decide_human ~cycle_grant:(wake ()) ~authorize:matches call with
      | Ok (Gate.Allow { source = One_shot_resolution _; _ }) ->
        incr executions;
        matches ~reviewer ~approved_input
      | _ -> Alcotest.fail "the competing wake should spend this review"
    in
    match Gate.decide_human ~cycle_grant:(wake ()) ~authorize call with
    | Error Gate.Approval_not_applicable ->
      Alcotest.(check int) "the competing wake released one effect" 1 !executions
    | Error _ | Ok _ -> Alcotest.fail "one approval must not release two effects")
;;

let () =
  Alcotest.run "Gate judge lanes"
    [ ( "scoped human review"
      , [ Alcotest.test_case "one decision across modes and recovery" `Quick
            test_human_scope_survives_modes_and_restart
        ; Alcotest.test_case "bind the route and recheck before release" `Quick
            test_human_scope_rechecks_before_release
        ; Alcotest.test_case "two wakes can spend a review only once" `Quick
            test_human_duplicate_wake_during_review ] )
    ; ( "external services lane in Manual"
      , [ Alcotest.test_case "workspace drain" `Quick test_workspace_drain_leaves_the_external_call
        ; Alcotest.test_case "boot recovery" `Quick test_boot_recovery_leaves_the_external_call
        ; Alcotest.test_case "operator retry" `Quick test_operator_retry_refuses_the_external_call
        ] )
    ]
;;
