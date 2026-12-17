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

let () =
  Alcotest.run "Gate judge lanes"
    [ ( "external services lane in Manual"
      , [ Alcotest.test_case "workspace drain" `Quick test_workspace_drain_leaves_the_external_call
        ; Alcotest.test_case "boot recovery" `Quick test_boot_recovery_leaves_the_external_call
        ; Alcotest.test_case "operator retry" `Quick test_operator_retry_refuses_the_external_call
        ] )
    ]
;;
