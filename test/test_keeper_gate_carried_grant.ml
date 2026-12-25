(* An approved background Execute is started on a worker after Gate replay
   returns, so replay consumes the approval first and hands the worker a
   grant that carries that consumption (RFC
   a-desk-runs-an-outside-runner-as-its-owner D6). These checks hold the
   carried grant to the one-shot contract: it exists only after a committed
   consumption, authorizes one decision for the same request, and never asks
   a second approval for it. *)

module AQ = Masc.Keeper_approval_queue
module AQR = Masc.Keeper_approval_queue_result
module Gate = Masc.Keeper_gate
module Mode = Masc.Keeper_gate_mode
module Rule_types = Keeper_approval_queue_rules_types

let get show = function Ok value -> value | Error error -> Alcotest.fail (show error)

let with_workspace f =
  let base_path = Filename.temp_file "keeper-gate-carried-" "" in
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
      let keeper_name = "gate-carried-owner" in
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_name; "trace_id", `String "carried-proof" ])
        |> get Fun.id
      in
      Masc.Keeper_meta_store.replace_snapshot config meta |> get Fun.id;
      ignore (AQ.install_persistence ~base_path |> get AQR.install_error_to_string);
      ignore (Mode.set config ~actor:"operator" Mode.Manual |> get Fun.id);
      f ~base_path ~keeper_name)
;;

let execute_input argv =
  Masc.Keeper_tool_execute_runtime.execute_gate_input
    ~stdin:None
    ~input:
      (`Assoc
         [ "argv", `List (List.map (fun arg -> `String arg) argv)
         ; "run_in_background", `Bool true
         ])
    ~cwd:"/repo"
    ~sandbox_profile:"docker"
    ~sandbox_target:"docker:fixture"
    ~ssh_endpoint:None
    ~network_mode:Keeper_types_profile_sandbox.Network_none
;;

let request ~base_path ~keeper_name ~input : Gate.request =
  { keeper_name
  ; base_path
  ; operation = Gate.tool_execute_gate_operation
  ; effect_kind = Outside_text_laws.Runs_code
  ; input
  ; call_summary = None
  ; causal_context = None
  ; task_id = None
  ; continuation_channel = None
  ; sandbox_profile = None
  }
;;

let pending_approval request =
  match Gate.decide ~keeper_always_allow:false request with
  | Gate.Deferred { approval_id; reason = Gate.Human_requested; _ } -> approval_id
  | Gate.Deferred _ | Gate.Allow _ | Gate.Refused _ | Gate.Unavailable _ ->
    Alcotest.fail "the Manual workspace did not ask for an approval"
;;

let approve ~base_path id =
  ignore
    (AQ.resolve_with_policy
       ~base_path
       ~id
       ~decision:Rule_types.Decision.Approve
       ~source:Rule_types.Human_operator
       ()
     |> get AQ.resolve_error_to_string)
;;

let approved_grant id =
  Gate.cycle_grant_of_resolution
    { Keeper_event_queue.approval_id = id
    ; decision = Keeper_event_queue.Hitl_approved
    ; channel = Keeper_continuation_channel.unrouted "carried grant test"
    }
  |> Option.get
;;

let carry ~base_path ~keeper_name ~input grant =
  Gate.carry_committed_cycle_grant
    grant
    ~base_path
    ~keeper_name
    ~operation:Gate.tool_execute_gate_operation
    ~input
    ()
;;

let unspent ~base_path id =
  AQ.approved_resolution_request ~base_path ~id
  |> get AQR.grant_error_to_string
  |> Option.is_some
;;

let audit_count ~base_path event =
  Keeper_approval.Audit.read_recent ~base_path ()
  |> get Keeper_approval.Audit.read_error_to_string
  |> List.filter (fun row -> Yojson.Safe.Util.member "event" row = `String event)
  |> List.length
;;

let pending_ids ~base_path =
  AQ.list_pending_entries_for_workspace ~base_path
  |> get AQR.storage_error_to_string
  |> List.map (fun (entry : Rule_types.pending_approval) -> entry.id)
;;

let expect_allow id = function
  | Gate.Allow { source = Gate.One_shot_resolution actual; _ } ->
    Alcotest.(check string) "the carried approval authorized the run" id actual
  | Gate.Allow _ | Gate.Deferred _ | Gate.Refused _ | Gate.Unavailable _ ->
    Alcotest.fail "the carried grant did not authorize its own request"
;;

let expect_new_approval what = function
  | Gate.Deferred { reason = Gate.Human_requested; _ } -> ()
  | Gate.Allow _ | Gate.Deferred _ | Gate.Refused _ | Gate.Unavailable _ -> Alcotest.fail what
;;

let test_carried_grant_authorizes_one_matching_decision () =
  with_workspace (fun ~base_path ~keeper_name ->
    let input = execute_input [ "./run-page"; "topic" ] in
    let req = request ~base_path ~keeper_name ~input in
    let id = pending_approval req in
    approve ~base_path id;
    let carried =
      carry ~base_path ~keeper_name ~input (approved_grant id)
      |> get Gate.carried_grant_refusal_to_string
    in
    Alcotest.(check bool) "the approval is consumed before the run is handed over" false
      (unspent ~base_path id);
    Alcotest.(check int) "consumption is audited once, at the carry" 1
      (audit_count ~base_path "grant_consumed");
    Alcotest.(check int) "nothing is allowed yet" 0 (audit_count ~base_path "gate_allowed");
    expect_allow id (Gate.decide ~cycle_grant:carried ~keeper_always_allow:false req);
    Alcotest.(check int) "the worker's decision writes one allow" 1
      (audit_count ~base_path "gate_allowed");
    Alcotest.(check int) "the worker does not consume again" 1
      (audit_count ~base_path "grant_consumed");
    Alcotest.(check (list string)) "no second approval was asked" [] (pending_ids ~base_path);
    expect_new_approval "a carried grant authorized a second run"
      (Gate.decide ~cycle_grant:carried ~keeper_always_allow:false req))
;;

let test_carried_grant_ignores_another_request () =
  with_workspace (fun ~base_path ~keeper_name ->
    let input = execute_input [ "./run-page"; "topic" ] in
    let req = request ~base_path ~keeper_name ~input in
    let id = pending_approval req in
    approve ~base_path id;
    let carried =
      carry ~base_path ~keeper_name ~input (approved_grant id)
      |> get Gate.carried_grant_refusal_to_string
    in
    let changed = { req with input = execute_input [ "./run-page"; "another" ] } in
    expect_new_approval "a changed input used the carried approval"
      (Gate.decide ~cycle_grant:carried ~keeper_always_allow:false changed);
    let other_keeper = { req with keeper_name = keeper_name ^ "-other" } in
    (match Gate.decide ~cycle_grant:carried ~keeper_always_allow:false other_keeper with
     | Gate.Allow { source = Gate.One_shot_resolution _; _ } ->
       Alcotest.fail "another Keeper used the carried approval"
     | Gate.Allow _ | Gate.Deferred _ | Gate.Refused _ | Gate.Unavailable _ -> ());
    expect_allow id (Gate.decide ~cycle_grant:carried ~keeper_always_allow:false req))
;;

let test_carry_refuses_a_mismatched_or_spent_approval () =
  with_workspace (fun ~base_path ~keeper_name ->
    let input = execute_input [ "./run-page"; "topic" ] in
    let id = pending_approval (request ~base_path ~keeper_name ~input) in
    approve ~base_path id;
    let grant = approved_grant id in
    (match carry ~base_path ~keeper_name ~input:(execute_input [ "./other" ]) grant with
     | Error Gate.Carried_grant_not_matching -> ()
     | Ok _ | Error _ -> Alcotest.fail "a different input was carried");
    Alcotest.(check bool) "a mismatch leaves the approval unconsumed" true (unspent ~base_path id);
    ignore (carry ~base_path ~keeper_name ~input grant |> get Gate.carried_grant_refusal_to_string);
    (match carry ~base_path ~keeper_name ~input grant with
     | Error Gate.Carried_grant_already_consumed -> ()
     | Ok _ | Error _ -> Alcotest.fail "a spent grant was carried twice");
    (match carry ~base_path ~keeper_name ~input (approved_grant id) with
     | Error Gate.Carried_grant_already_consumed -> ()
     | Ok _ | Error _ -> Alcotest.fail "an approval consumed in the store was carried again");
    Alcotest.(check int) "only the one committed consumption is audited" 1
      (audit_count ~base_path "grant_consumed"))
;;

let test_carry_refuses_an_unreadable_approval () =
  with_workspace (fun ~base_path ~keeper_name ->
    let input = execute_input [ "./run-page"; "topic" ] in
    let id = pending_approval (request ~base_path ~keeper_name ~input) in
    (match carry ~base_path ~keeper_name ~input (approved_grant id) with
     | Error (Gate.Carried_grant_unavailable _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "an approval that is still pending was carried");
    Alcotest.(check int) "the refusal is audited as decide audits it" 1
      (audit_count ~base_path "gate_grant_unavailable");
    Alcotest.(check (list string)) "the pending approval is left as it was" [ id ]
      (pending_ids ~base_path))
;;

let () =
  Alcotest.run
    "Gate carried grant"
    [ ( "carried grant"
      , [ Alcotest.test_case
            "one matching decision"
            `Quick
            test_carried_grant_authorizes_one_matching_decision
        ; Alcotest.test_case
            "another request does not take it"
            `Quick
            test_carried_grant_ignores_another_request
        ; Alcotest.test_case
            "mismatched or spent approval"
            `Quick
            test_carry_refuses_a_mismatched_or_spent_approval
        ; Alcotest.test_case
            "unreadable approval"
            `Quick
            test_carry_refuses_an_unreadable_approval
        ] )
    ]
;;
