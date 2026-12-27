open Test_verification_fixture

module V = Masc.Verification

module VS = Workspace_verification_store
module W = Workspace_core
module VP = Masc.Verification_protocol

let test_raw_workspace_submission_notifies_once () =
  with_eio_temp_dir (fun base_path ->
    Masc.Workspace_metric_hooks.install ();
    let previous_notification =
      Atomic.get Workspace_hooks.verification_notify_submit_fn
    in
    let notifications = ref [] in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set Workspace_hooks.verification_notify_submit_fn previous_notification)
      (fun () ->
        Atomic.set Workspace_hooks.verification_notify_submit_fn
          (fun _config ~task ~assignee ~verification_id ~claim ->
             notifications :=
               (task.id, assignee, verification_id, claim) :: !notifications);
        let config = W.default_config base_path in
        ignore (W.init config ~agent_name:(Some "raw-workspace-worker"));
        ignore
          (Masc_test_deps.add_task
             config
             ~title:"raw Workspace submission"
             ~priority:1
             ~description:"the raw Workspace boundary must publish one submit notification");
        (match
           W.claim_task_r
             config
             ~agent_name:"raw-workspace-worker"
             ~task_id:"task-001"
             ()
         with
         | Ok _ -> ()
         | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
        (match
           W.transition_task_r
             config
             ~agent_name:"raw-workspace-worker"
             ~task_id:"task-001"
             ~action:Masc_domain.Submit_for_verification
             ~notes:"note:raw-workspace-evidence"
             ()
         with
         | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
         | Ok _ -> ());
        Alcotest.(check int)
          "raw Workspace transition publishes exactly one submit notification"
          1
          (List.length !notifications);
        match !notifications with
        | [ task_id, assignee, verification_id, _claim ] ->
          Alcotest.(check string) "notification task" "task-001" task_id;
          Alcotest.(check string)
            "notification producer"
            "raw-workspace-worker"
            assignee;
          Alcotest.(check bool)
            "notification has the persisted verification id"
            true
            (String.length verification_id > 0)
        | _ -> Alcotest.fail "expected one raw Workspace submit notification"))

let with_scoped_hook hook replacement f =
  let previous = Atomic.exchange hook replacement in
  Fun.protect ~finally:(fun () -> Atomic.set hook previous) f

let receipt_task config =
  match W.get_tasks_raw config with
  | [task] -> task
  | _ -> Alcotest.fail "expected one submission task"

let receipt_submission (task : Masc_domain.task) =
  match task.task_status with
  | Masc_domain.AwaitingVerification { assignee; started_at; verification_id; _ } ->
      assignee, started_at, verification_id
  | _ -> Alcotest.fail "expected a persisted verification submission"

let receipt_submit config notes =
  W.transition_task_r config ~agent_name:"receipt-worker" ~task_id:"task-001"
    ~action:Masc_domain.Submit_for_verification ~notes ()

let real_prepare_request config ~task_id ~assignee ~verification_id ~claim =
  VP.prepare_submit_request ~config ~task_id ~assignee ~verification_id ~claim

let real_delete_request config ~verification_id =
  VP.delete_verification_request ~config ~verification_id

let with_pending_receipt_task f =
  with_eio_temp_dir @@ fun base_path ->
  with_scoped_hook Workspace_hooks.verification_prepare_request_fn real_prepare_request @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_delete_request_fn real_delete_request @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_submitted_fn
    (fun _ ~task:_ ~assignee:_ ~verification_id:_ -> ()) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_notify_submit_fn
    (fun _ ~task:_ ~assignee:_ ~verification_id:_ ~claim:_ -> ()) @@ fun () ->
  with_scoped_hook Workspace_hooks.observe_task_fn (fun _ _ -> ()) @@ fun () ->
  let config = W.default_config base_path in
  ignore (W.init config ~agent_name:(Some "receipt-worker"));
  ignore (Masc_test_deps.add_task config ~title:"Submission commit receipt" ~priority:1
    ~description:"Preserve persisted evidence across transition failures");
  let accepted = function
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error) in
  accepted (W.claim_task_r config ~agent_name:"receipt-worker" ~task_id:"task-001" ());
  accepted (W.transition_task_r config ~agent_name:"receipt-worker" ~task_id:"task-001"
    ~action:Masc_domain.Start ());
  accepted (receipt_submit config "note:first submission evidence");
  f config (receipt_task config)

let request_ids base_path =
  readable_requests_exn base_path
  |> List.map (fun (request : V.verification_request) -> request.id)
  |> List.sort String.compare

let test_resubmission_notifies_when_its_observer_fails () =
  with_pending_receipt_task @@ fun config original ->
  let assignee, started_at, old_id = receipt_submission original in
  let steps = ref [] in
  let notifications = ref [] in
  let injected = Failure "late transition observer failed" in
  with_scoped_hook Workspace_hooks.verification_submitted_fn
    (fun _ ~task:_ ~assignee:_ ~verification_id ->
      steps := ("scheduled", verification_id) :: !steps) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_delete_request_fn
    (fun config ~verification_id ->
      steps := ("deleted", verification_id) :: !steps;
      real_delete_request config ~verification_id) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_notify_submit_fn
    (fun config ~task ~assignee ~verification_id ~claim:_ ->
      steps := ("notified", verification_id) :: !steps;
      notifications :=
        (task.id, assignee, verification_id, receipt_submission (receipt_task config),
         request_ids config.W.base_path) :: !notifications) @@ fun () ->
  with_scoped_hook Workspace_hooks.observe_task_fn (fun _ _ -> raise injected) @@ fun () ->
  (match receipt_submit config "note:replacement evidence" with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
  let current_assignee, current_start, new_id = receipt_submission (receipt_task config) in
  Alcotest.(check bool) "resubmission commits a fresh identity" false (new_id = old_id);
  Alcotest.(check string) "owner survives the failed projection" assignee current_assignee;
  Alcotest.(check string) "original start survives resubmission" started_at current_start;
  Alcotest.(check (list (pair string string))) "schedule, supersede deletion, notification"
    ["scheduled", new_id; "deleted", old_id; "notified", new_id] (List.rev !steps);
  (match !notifications with
   | [(task_id, producer, notified_id, (stored_owner, stored_start, stored_id), requests)] ->
       Alcotest.(check string) "notification names the task" original.id task_id;
       Alcotest.(check string) "notification names the producer" assignee producer;
       Alcotest.(check string) "notification names the new request" new_id notified_id;
       Alcotest.(check string) "notification reads the committed request" new_id stored_id;
       Alcotest.(check string) "notification reads the committed owner" assignee stored_owner;
       Alcotest.(check string) "notification reads the original start" started_at stored_start;
       Alcotest.(check (list string)) "old request is deleted before the one notification"
         [new_id] requests
   | _ -> Alcotest.fail "expected exactly one notification despite the observer's failure");
  Alcotest.(check (list string)) "new request is retained without compensation"
    [new_id] (request_ids config.W.base_path);
  (match W.commit_verdict_r config ~task_id:original.id ~verification_id:old_id
      ~authority:(Masc_domain.System_llm_agent { agent_run_id = "receipt-authority" })
      ~verdict:Masc_domain.Verdict_approved () with
   | Error (Masc_domain.Task (Masc_domain.Task_error.VerificationSuperseded { requested; current; _ })) ->
       Alcotest.(check string) "stale verdict names the superseded request" old_id requested;
       Alcotest.(check string) "stale verdict sees the committed replacement" new_id current
   | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
   | Ok _ -> Alcotest.fail "superseded evidence must not approve the replacement")

let test_rejected_submission_captures_current_handoff_on_first_retry () =
  with_eio_temp_dir @@ fun base_path ->
  let producer = "snapshot-retry-worker" in
  let prepared = ref [] in
  let scheduled = ref [] in
  let notifications = ref [] in
  with_scoped_hook Workspace_hooks.verification_prepare_request_fn
    (fun config ~task_id ~assignee ~verification_id ~claim ->
      let open Result.Syntax in
      let* write_request =
        real_prepare_request config ~task_id ~assignee ~verification_id ~claim in
      Ok (fun ~task ->
        prepared := (verification_id, task) :: !prepared;
        write_request ~task)) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_delete_request_fn real_delete_request @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_submitted_fn
    (fun config ~task ~assignee:_ ~verification_id ->
      scheduled := (verification_id, task, receipt_task config) :: !scheduled) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_notify_submit_fn
    (fun config ~task ~assignee ~verification_id ~claim:_ ->
      let captured = List.assoc verification_id !prepared in
      Alcotest.(check bool) "capture and notification share one immutable Task"
        true (captured == task);
      Alcotest.(check bool) "committed Task includes that exact submission handoff"
        true (task = receipt_task config);
      Alcotest.(check string) "notification retains the submitting actor" producer assignee;
      notifications := verification_id :: !notifications) @@ fun () ->
  let config = W.default_config base_path in
  ignore (W.init config ~agent_name:(Some producer));
  ensure_keeper_meta config producer;
  ensure_producer_playground config producer;
  let producer_root = VS.producer_host_root
    ~base_path ~producer in
  let artifact = Filename.concat producer_root "workspace/acceptance.json" in
  Fs_compat.mkdir_p (Filename.dirname artifact);
  let original_body = "{\"alpha\":true,\"beta\":true,\"gamma\":true}\n" in
  let corrected_body = "{\"alpha\":true,\"beta\":false,\"gamma\":false}\n" in
  let reference = "artifact:workspace/acceptance.json" in
  let summary = "alpha-only artifact ready for inspection" in
  let handoff_context : Masc_domain.task_handoff_context =
    { summary; reason = None; next_step = None; failure_mode = None
    ; evidence_refs = [reference]
    ; updated_at = Some "2026-10-25T00:00:00Z"; updated_by = Some producer } in
  let contract : Masc_domain.task_contract =
    { completion_contract = [ "alpha is true"; "beta and gamma are false" ];
      required_evidence = [ "The three values in one JSON report" ];
      inspect_gate_evidence = []; verify_gate_evidence = [] }
  in
  let check_contract phase =
    let task = receipt_task config in
    Alcotest.(check bool) ("original requirements " ^ phase) true
      (task.contract = Some contract)
  in
  ignore (Masc_test_deps.add_task config ~contract ~title:"Independent artifact retry" ~priority:1
    ~description:"No Goal association is required for a Task submission");
  let accepted = function
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error) in
  accepted (W.claim_task_r config ~agent_name:producer ~task_id:"task-001" ());
  accepted (W.transition_task_r config ~agent_name:producer ~task_id:"task-001"
    ~action:Masc_domain.Start ());
  let submit tool_use_id =
    Runtime_response_identity_scope.with_scope ~actor:(Some producer)
      ~runtime_id:"retry-fixture-slot" ~provider_id:(Some "fixture-provider")
      (fun ~hooks ~wrap_tool ->
        let response : Agent_core.Types.api_response =
          { id = "response-" ^ tool_use_id; model = "reported-fixture-model"
          ; unreadable_tool_uses = []
          ; stop_reason = StopToolUse
          ; content = [ToolUse {id=tool_use_id; name="submit-fixture"; input=`Assoc []}]
          ; usage = None
          ; telemetry = Some { Llm_provider.Types.default_inference_telemetry with
              canonical_model_id = Some "requested-fixture-model"
            ; reported_model = Some (Provider_reported_model "reported-fixture-model") } } in
        ignore (Agent_core.Hooks.invoke_validated hooks.after_turn
          (Agent_core.Hooks.AfterTurn {turn=1; response; tool_source_map=Some
            {admitted_tool_sources=[{planned_index=0; source_tool_use_ordinal=0;
              name_resolution=Registered_name}]; source_tool_use_count=1}}));
        let tool = Agent_core.Tool.create ~name:"submit-fixture" ~description:"submit"
          ~parameters:[] (fun _ ->
            accepted (W.transition_task_r config ~agent_name:producer ~task_id:"task-001"
              ~action:Masc_domain.Submit_for_verification ~notes:summary ~handoff_context ());
            Ok {Agent_core.Types.content="submitted"; content_blocks=None; _meta=None})
          |> wrap_tool in
        let invocation = Agent_core.Tool_contract.Invocation.create ~tool_use_id ~turn:1
          ~schedule:{planned_index=0; batch_index=0; batch_size=1; execution_mode=Serial}
          ~completion:Continue_after_success in
        (match Agent_core.Tool.execute ~invocation tool (`Assoc []) with
         | Ok _ -> () | Error error -> Alcotest.fail error.message));
    let _, _, id = receipt_submission (receipt_task config) in
    let captured = List.assoc id !prepared in
    (match List.filter (fun (observed_id, _, _) -> observed_id = id) !scheduled with
     | [(_, scheduled_task, committed_task)] ->
       Alcotest.(check bool) "capture and authority scheduling share one immutable Task"
         true (captured == scheduled_task);
       Alcotest.(check bool) "scheduled Task includes the committed handoff"
         true (scheduled_task = committed_task)
     | _ -> Alcotest.fail "each submission must schedule exactly once");
    id in
  Fs_compat.save_file artifact original_body;
  let first_id = submit "first-submit" in
  check_contract "at the first submission";
  let authority = Masc_domain.Human_operator {operator_id="retry-operator"} in
  accepted (W.commit_verdict_r config ~task_id:"task-001" ~verification_id:first_id
    ~authority ~verdict:(Masc_domain.Verdict_rejected { reason="keep beta and gamma false"; flaws = None }) ());
  check_contract "after rejection";
  (match (receipt_task config).handoff_context with
   | Some (Masc_domain.Handoff_decoded handoff) -> Alcotest.(check (list string))
       "rejection correlation does not become an evidence reference" [] handoff.evidence_refs
   | Some (Masc_domain.Handoff_unreadable _) | None ->
     Alcotest.fail "rejection must retain its correction handoff");
  Fs_compat.save_file artifact corrected_body;
  let retry_id = submit "first-retry" in
  check_contract "after resubmission";
  Alcotest.(check bool) "the first retry has a fresh request" true (first_id <> retry_id);
  Alcotest.(check int) "no duplicate retry was needed" 2 (List.length !prepared);
  Alcotest.(check (list string)) "each committed snapshot notifies once"
    [first_id; retry_id] (List.rev !notifications);
  Alcotest.(check (list string)) "authority scheduling observes both committed snapshots"
    [first_id; retry_id]
    (List.rev_map (fun (id, _, _) -> id) !scheduled);
  let receipt = match VS.submission_receipt ~base_path ~request_id:retry_id
    ~task_id:"task-001" ~worker:producer with
    | Ok receipt -> receipt
    | Error reason -> Alcotest.fail (VS.evidence_access_failure_to_string ~request_id:retry_id reason) in
  Alcotest.(check (list string)) "first retry has no capture diagnostic" []
    Yojson.Safe.Util.(receipt |> member "diagnostics" |> to_list |> List.map Yojson.Safe.to_string);
  let request id = match V.load_request base_path id with
    | Ok request -> request | Error detail -> Alcotest.fail detail in
  let first = request first_id and retry = request retry_id in
  List.iter (fun (review : V.verification_request) ->
      Alcotest.(check (list string)) "both reviews use the author's criteria"
        contract.completion_contract review.criteria;
      Alcotest.(check (list string)) "submitted artifacts do not replace requested evidence"
        contract.required_evidence
        Yojson.Safe.Util.(review.output |> member "required_artifacts" |> to_list |> List.map to_string))
    [first; retry];
  Alcotest.(check string) "stored request retains its producer" producer retry.worker;
  let open Yojson.Safe.Util in
  Alcotest.(check int) "current claim has only artifact and current narrative" 2
    (retry.output |> member "submitted_evidence" |> to_list |> List.length);
  let artifact_snapshot request_id =
    match VS.inspect_submitted_evidence_for_authority ~base_path ~request_id
    ~task_id:"task-001" ~task_worker:producer ~authority with
   | VS.Evidence_available {items; _} ->
     (match List.filter_map (function
        | VS.Evidence_artifact item -> Some item.content
        | VS.Evidence_collaboration _ | VS.Evidence_check _ | VS.Evidence_note _
        | VS.Evidence_invalid_reference | VS.Evidence_artifact_unreadable _
        | VS.Evidence_artifact_body _ | VS.Evidence_artifact_binary _ -> None) items with
      | [body] -> body
      | _ -> Alcotest.fail "one current artifact must be available")
   | VS.Evidence_unavailable {reason; _} ->
     Alcotest.fail (VS.evidence_access_failure_to_string ~request_id reason) in
  Alcotest.(check string) "first capture reads the new artifact" corrected_body
    (artifact_snapshot retry_id);
  (match V.producer_execution retry with
   | Ok (Some identity) ->
     Alcotest.(check string) "host-owned actor survives retry" producer identity.actor;
     Alcotest.(check string) "exact retry Tool source survives" "first-retry" identity.tool_use_id;
     Alcotest.(check string) "reported model survives" "reported-fixture-model" identity.model_id
   | Ok None -> Alcotest.fail "native submitting response must remain observed"
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check string) "old rejected evidence remains immutable" original_body
    (artifact_snapshot first_id);
  (match W.commit_verdict_r config ~task_id:"task-001" ~verification_id:first_id
    ~authority ~verdict:Masc_domain.Verdict_approved () with
   | Error (Masc_domain.Task (Masc_domain.Task_error.VerificationSuperseded {requested; current; _})) ->
     Alcotest.(check string) "stale verdict names the old request" first_id requested;
     Alcotest.(check string) "stale verdict cannot approve the retry" retry_id current
   | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
   | Ok _ -> Alcotest.fail "old evidence must not approve the replacement")

let test_precommit_failure_compensates_only_new_request () =
  with_pending_receipt_task @@ fun config original ->
  let _, _, old_id = receipt_submission original in
  let backlog = W.read_backlog config in
  W.write_backlog config { backlog with version = max_int - 1 };
  let before = W.read_backlog config in
  Alcotest.(check int) "fixture reaches revision exhaustion" max_int before.version;
  let prepared = ref [] in
  let deleted = ref [] in
  let scheduled = ref [] in
  let notified = ref [] in
  with_scoped_hook Workspace_hooks.verification_prepare_request_fn
    (fun config ~task_id ~assignee ~verification_id ~claim ->
      let open Result.Syntax in
      let* write_request =
        real_prepare_request config ~task_id ~assignee ~verification_id ~claim in
      Ok (fun ~task ->
        let* () = write_request ~task in
        prepared := verification_id :: !prepared;
        Ok ())) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_delete_request_fn
    (fun config ~verification_id ->
      deleted := verification_id :: !deleted;
      real_delete_request config ~verification_id) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_submitted_fn
    (fun _ ~task:_ ~assignee:_ ~verification_id -> scheduled := verification_id :: !scheduled) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_notify_submit_fn
    (fun _ ~task:_ ~assignee:_ ~verification_id ~claim:_ -> notified := verification_id :: !notified) @@ fun () ->
  (match receipt_submit config "note:prepared but not committed" with
   | Error (Masc_domain.System (Masc_domain.System_error.IoError detail)) ->
       Alcotest.(check bool) "failure came from exhausted revision" true
         (String_util.contains_substring detail "revision exhausted")
   | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
   | Ok _ -> Alcotest.fail "revision exhaustion must refuse the backlog commit");
  (match !prepared with
   | [new_id] ->
       Alcotest.(check bool) "prepared request was distinct" false (new_id = old_id);
       Alcotest.(check (list string)) "only the prepared request is compensated" [new_id] !deleted
   | _ -> Alcotest.fail "expected one real request prepared before the failed commit");
  Alcotest.(check bool) "failed commit preserves the full authoritative backlog" true
    (W.read_backlog config = before);
  Alcotest.(check (list string)) "previous request remains readable" [old_id]
    (request_ids config.W.base_path);
  Alcotest.(check (list string)) "failed commit schedules no review" [] !scheduled;
  Alcotest.(check (list string)) "failed commit sends no notification" [] !notified

let test_a_saved_submission_is_finished_after_a_late_cancellation () =
  with_pending_receipt_task @@ fun config original ->
  let _, _, old_id = receipt_submission original in
  let deleted = ref [] in
  let scheduled = ref [] in
  let notified = ref [] in
  let cause = Failure "injected cancellation in a step after the commit" in
  with_scoped_hook Workspace_hooks.verification_delete_request_fn
    (fun config ~verification_id ->
      deleted := verification_id :: !deleted;
      real_delete_request config ~verification_id) @@ fun () ->
  with_scoped_hook Workspace_hooks.activity_emit_fn
    (fun _ ~actor:_ ?subject:_ ~kind:_ ~payload:_ ~tags:_ () ->
      raise (Eio.Cancel.Cancelled cause)) @@ fun () ->
  (* A failure of the authority's own does not take the place of the
     cancellation that the caller waits for. *)
  with_scoped_hook Workspace_hooks.verification_submitted_fn
    (fun _ ~task:_ ~assignee:_ ~verification_id ->
      scheduled := verification_id :: !scheduled;
      failwith "injected failure of the authority") @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_notify_submit_fn
    (fun _ ~task:_ ~assignee:_ ~verification_id ~claim:_ ->
      notified := verification_id :: !notified;
      raise (Eio.Cancel.Cancelled Not_found)) @@ fun () ->
  (* Deliberately raise the cancellation exception without cancelling the
     caller's Eio context, so persisted state can be inspected afterwards. *)
  (match receipt_submit config "note:committed before cancellation" with
   | exception Eio.Cancel.Cancelled actual ->
       Alcotest.(check bool) "cancellation preserves its cause" true (actual == cause)
   | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
   | Ok _ -> Alcotest.fail "late cancellation must escape the transition");
  let _, _, new_id = receipt_submission (receipt_task config) in
  Alcotest.(check bool) "backlog committed before cancellation" false (new_id = old_id);
  Alcotest.(check (list string)) "the saved submission still gets its review" [new_id] !scheduled;
  Alcotest.(check (list string)) "the request it replaced is deleted" [old_id] !deleted;
  Alcotest.(check (list string)) "the new request is told of" [new_id] !notified;
  Alcotest.(check (list string)) "and is the only one left" [new_id] (request_ids config.W.base_path)

let test_cancelled_deletion_still_announces_the_replacement () =
  with_pending_receipt_task @@ fun config original ->
  let _, _, old_id = receipt_submission original in
  let steps = ref [] in
  with_scoped_hook Workspace_hooks.verification_delete_request_fn
    (fun _ ~verification_id ->
      steps := ("delete", verification_id) :: !steps;
      raise (Eio.Cancel.Cancelled Exit)) @@ fun () ->
  with_scoped_hook Workspace_hooks.verification_notify_submit_fn
    (fun _ ~task:_ ~assignee:_ ~verification_id ~claim:_ ->
      steps := ("notify", verification_id) :: !steps;
      raise (Eio.Cancel.Cancelled Not_found)) @@ fun () ->
  (match receipt_submit config "note:replacement despite cancellation" with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
   | Ok _ -> Alcotest.fail "the first delivery cancellation must reach the caller");
  let _, _, new_id = receipt_submission (receipt_task config) in
  Alcotest.(check bool) "the replacement is committed" false (new_id = old_id);
  Alcotest.(check (list (pair string string))) "each delivery is tried once in order"
    ["delete", old_id; "notify", new_id] (List.rev !steps);
  Alcotest.(check (list string)) "a cancelled deletion leaves both requests on disk"
    (List.sort String.compare [old_id; new_id]) (request_ids config.W.base_path)

let suites =
  [ ( "workspace_boundary"
    , [ Alcotest.test_case "raw submit notifies once" `Quick
        test_raw_workspace_submission_notifies_once
      ; Alcotest.test_case "committed resubmission notifies when its observer fails" `Quick
        test_resubmission_notifies_when_its_observer_fails
      ; Alcotest.test_case "rejected submission captures current handoff on first retry" `Quick
        test_rejected_submission_captures_current_handoff_on_first_retry
      ; Alcotest.test_case "precommit failure compensates only the new request" `Quick
        test_precommit_failure_compensates_only_new_request
      ; Alcotest.test_case "a saved submission is finished after a late cancellation" `Quick
        test_a_saved_submission_is_finished_after_a_late_cancellation
      ; Alcotest.test_case "cancelled deletion still announces the replacement" `Quick
        test_cancelled_deletion_still_announces_the_replacement
      ] )
  ]
