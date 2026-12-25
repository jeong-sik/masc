open Test_keeper_approval_queue_fixture

module AQ = Masc.Keeper_approval_queue

module Rules = Masc.Keeper_approval_queue_rules
module Rule_types = Keeper_approval_queue_rules_types

module Gate = Masc.Keeper_gate

let check_failed_audit_receipt ~event_type ~stage receipt =
  Alcotest.(check bool)
    "audit event is exact"
    true
    (receipt.Keeper_approval.Audit.event_type = event_type);
  match receipt.write_result with
  | Ok () -> Alcotest.fail "audit failure was reported as recorded"
  | Error failure ->
    Alcotest.(check bool) "audit failure stage is exact" true (failure.stage = stage);
    Alcotest.(check bool)
      "audit failure detail is visible"
      true
      (String.trim failure.detail <> "")
;;

let check_append_failure event_type receipt =
  check_failed_audit_receipt
    ~event_type
    ~stage:Keeper_approval.Audit.Append
    receipt
;;

let test_audit_store_failure_keeps_defer_committed_and_visible () =
  let base_path = temp_dir () in
  let keeper_name = "queue-audit-store-failure" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       Keeper_approval.Audit.For_testing.set_store_create_probe
         (fun ~base_path:_ ->
           failwith
             "deterministic audit store failure /private/operator/.ssh/id_ed25519");
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; effect_kind = Outside_text_laws.Writes_outside
         ; call_summary = None
         ; input = `Assoc [ "target", `String "store-create" ]
         ; base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       match Gate.decide ~keeper_always_allow:false request with
       | Gate.Deferred { approval_id; audit_receipts = [ receipt ]; _ } ->
         check_failed_audit_receipt
           ~event_type:Keeper_approval.Audit.Pending
           ~stage:Keeper_approval.Audit.Store_create
           receipt;
         (match receipt.write_result with
          | Ok () -> Alcotest.fail "audit failure was reported as recorded"
          | Error failure ->
            Alcotest.(check bool)
              "audit receipt omits exception paths"
              false
              (String.contains failure.detail '/'));
         (match AQ.For_testing.get_pending_entry_unchecked ~id:approval_id with
          | Some _ -> ()
          | None ->
            Alcotest.fail
              "audit store failure rolled back the durable pending mutation")
       | Gate.Deferred _ -> Alcotest.fail "defer returned a non-canonical audit receipt set"
       | Gate.Allow _ -> Alcotest.fail "unapproved request bypassed Gate"
       | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
       | Gate.Unavailable reason ->
         Alcotest.fail (Gate.unavailable_reason_to_string reason))
;;

let test_audit_cleanup_failure_preserves_recorded_receipt () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
       Keeper_approval.Audit.For_testing.reset_store ();
       Keeper_approval.Audit.For_testing.set_append_jsonl_cleanup_failure
         "deterministic descriptor close failure";
       let receipt =
         Keeper_approval.Audit.record
           ~base_path
           ~event_type:Keeper_approval.Audit.Pending
           ~id:"cleanup-settlement"
           ~keeper_name:"queue-audit-cleanup-failure"
           ~tool_name:"external-effect"
           ()
       in
       (match receipt.write_result with
        | Ok () -> ()
        | Error _ ->
          Alcotest.fail
            "durably recorded append was collapsed into a failed receipt");
       (match receipt.cleanup_failure with
        | None -> Alcotest.fail "descriptor cleanup failure was hidden"
        | Some failure ->
          Alcotest.(check bool)
            "cleanup stage is exact"
            true
            (failure.stage = Keeper_approval.Audit.Append_cleanup));
       let open Yojson.Safe.Util in
       let wire = Keeper_approval.Audit.receipt_to_yojson receipt in
       Alcotest.(check bool)
         "wire keeps durable append recorded"
         true
         (wire |> member "recorded" |> to_bool);
       Alcotest.(check string)
         "cleanup warning stays typed"
         "append_cleanup"
         (wire |> member "cleanup_failure" |> member "stage" |> to_string))
;;

let test_audit_append_failure_keeps_resolution_rule_and_grant_committed () =
  let base_path = temp_dir () in
  let keeper_name = "queue-audit-append-failure" in
  let input = `Assoc [ "target", `String "append" ] in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       let approval_id = submit ~base_path ~keeper_name ~input in
       let open Yojson.Safe.Util in
       Keeper_approval.Audit.For_testing.set_append_jsonl
         (fun _path _json ->
            failwith "deterministic approval audit append failure");
       let resolution =
         match
           AQ.resolve_with_policy
             ~base_path
             ~id:approval_id
             ~decision:Rule_types.Decision.Approve
             ~source:Rule_types.Human_operator
             ~remember_rule:true
             ~created_by:"test-operator"
             ()
         with
         | Ok result -> result
         | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
       in
       (match resolution.audit_receipts with
        | [ rule_receipt; resolved_receipt ] ->
          check_append_failure Keeper_approval.Audit.Rule_created rule_receipt;
          check_append_failure Keeper_approval.Audit.Resolved resolved_receipt
        | _ -> Alcotest.fail "resolution did not return both mutation receipts");
       (match
          Rules.find_matching_rule
            ~base_path
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
            ()
        with
        | Ok (Rule_types.Rule_match_active _) -> ()
        | Ok (Rule_types.Rule_match_expired _ | Rule_types.Rule_match_absent) ->
          Alcotest.fail "audit append failure rolled back the remembered rule"
        | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error));
       Alcotest.(check int)
         "resolved request left pending queue"
         0
         (match AQ.list_pending_entries_for_workspace ~base_path with
          | Ok entries -> List.length entries
          | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error));
       let rows =
         Keeper_approval.Audit.read_recent ~base_path ~keeper_name ~n:128 ()
         |> function
         | Ok rows -> rows
         | Error error -> Alcotest.fail (Keeper_approval.Audit.read_error_to_string error)
       in
       Alcotest.(check bool) "historical pending audit remains after append failure"
         true
         (List.exists (fun row ->
              (row |> member "id") = `String approval_id
              && (row |> member "event") = `String "pending") rows);
       let durable_resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id
         |> require_some "approved resolution was not delivered"
       in
       let cycle_grant =
         Gate.cycle_grant_of_resolution durable_resolution
         |> require_some "approved resolution lacked its one-shot grant"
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
       let audit_frames = ref [] in
       let subscriber_id = "approval-audit-append-failure" in
       Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
         ~id:subscriber_id
         ~callback:(fun (event : Masc.Sse.external_event) ->
           audit_frames := event.Masc.Sse.ext_frame :: !audit_frames)
         ();
       Fun.protect
         ~finally:(fun () -> Masc.Sse.unsubscribe_external subscriber_id)
         (fun () ->
            (match Gate.decide ~cycle_grant ~keeper_always_allow:false request with
             | Gate.Allow
                 { source = Gate.One_shot_resolution actual
                 ; audit_receipts = [ consumed_receipt; allowed_receipt ]
                 } ->
               Alcotest.(check string) "exact grant id" approval_id actual;
               check_append_failure
                 Keeper_approval.Audit.Grant_consumed
                 consumed_receipt;
               check_append_failure
                 Keeper_approval.Audit.Gate_allowed
                 allowed_receipt
             | Gate.Allow _ ->
               Alcotest.fail "one-shot authorization receipts were incomplete"
             | Gate.Deferred _ -> Alcotest.fail "committed grant did not authorize"
             | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
             | Gate.Unavailable reason ->
               Alcotest.fail (Gate.unavailable_reason_to_string reason));
            let audit_events =
              !audit_frames
              |> List.rev
              |> List.filter_map (fun frame ->
                match Masc.Sse.data_payload_of_frame frame with
                | Error Masc.Sse.Missing_data_payload -> None
                | Ok payload ->
                  let json = Yojson.Safe.from_string payload in
                  let open Yojson.Safe.Util in
                  if json |> member "type" |> to_string_option = Some "approval:audit"
                  then Some json
                  else None)
            in
            Alcotest.(check int)
              "failed authorization audits are projected"
              2
              (List.length audit_events);
            let open Yojson.Safe.Util in
            Alcotest.(check (list string))
              "authorization audit event order"
              [ "grant_consumed"; "gate_allowed" ]
              (List.map
                 (fun event -> event |> member "payload" |> member "audit" |> member "event" |> to_string)
                 audit_events);
            List.iter
              (fun event ->
                 let payload = event |> member "payload" in
                 Alcotest.(check string)
                   "authorization audit subject"
                   approval_id
                   (payload |> member "id" |> to_string);
                 Alcotest.(check bool)
                   "authorization audit reports append failure"
                   false
                   (payload |> member "audit" |> member "recorded" |> to_bool))
              audit_events);
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id:approval_id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok Masc.Keeper_approval_queue_result.Consumption_already_committed -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _ | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "consumed grant became authorizable again"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       drop_resolution ~base_path ~keeper_name durable_resolution)
;;

let test_cancelled_audit_observation_preserves_committed_allow () =
  let base_path = temp_dir () in
  let keeper_name = "queue-audit-cancelled-observer" in
  let subscriber_id = "approval-audit-cancelled-observer" in
  Fun.protect
    ~finally:(fun () ->
      Masc.Sse.unsubscribe_external subscriber_id;
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       Keeper_approval.Audit.For_testing.set_append_jsonl
         (fun _path _json -> failwith "deterministic audit append failure");
       Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
         ~id:subscriber_id
         ~callback:(fun _ ->
           raise
             (Eio.Cancel.Cancelled
                (Failure "cancelled approval audit observation")))
         ();
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; effect_kind = Outside_text_laws.Writes_outside
         ; call_summary = None
         ; input = `Assoc [ "target", `String "cancelled-observer" ]
         ; base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       let authorization =
         match Gate.decide ~keeper_always_allow:true request with
         | Gate.Allow authorization -> authorization
         | Gate.Deferred _ -> Alcotest.fail "Always Allow unexpectedly deferred"
         | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
         | Gate.Unavailable reason ->
           Alcotest.fail (Gate.unavailable_reason_to_string reason)
       in
       (match authorization.audit_receipts with
        | [ receipt ] -> check_append_failure Keeper_approval.Audit.Gate_allowed receipt
        | _ -> Alcotest.fail "Always Allow did not retain its exact audit receipt");
       (* A completed effect carries the committed decision and its receipt;
          a failed one keeps them out of the metadata that becomes the model's
          failure text. *)
       let completed =
         Masc.Keeper_tool_execution.success "effect applied"
         |> Masc.Keeper_tool_execution.with_gate_authorization authorization
       in
       let metadata =
         completed.metadata
         |> require_some "completed tool execution discarded Gate authorization metadata"
       in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "completed tool result keeps the committed Gate decision"
         "allow"
         (metadata |> member "gate" |> member "decision" |> to_string);
       Alcotest.(check int)
         "completed tool result keeps the audit receipt"
         1
         (metadata |> member "gate" |> member "audit_receipts" |> to_list |> List.length);
       let failed =
         Masc.Keeper_tool_execution.failure
           ~class_:Tool_result.Runtime_failure
           "effect failed after authorization"
         |> Masc.Keeper_tool_execution.with_gate_authorization authorization
       in
       Alcotest.(check bool)
         "failed tool result carries no Gate audit into model-visible metadata"
         true
         (Option.is_none failed.metadata))
;;

let test_audit_lock_wait_cancellation_remains_cancellation () =
  let base_path = temp_dir () in
  let owner_entered = Atomic.make false in
  let release_owner = Atomic.make false in
  let holder =
    Domain.spawn (fun () ->
      Keeper_approval.Audit.For_testing.with_audit_io_lock (fun () ->
        Atomic.set owner_entered true;
        while not (Atomic.get release_owner) do
          Domain.cpu_relax ()
        done))
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set release_owner true;
      Domain.join holder;
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
       while not (Atomic.get owner_entered) do
         Domain.cpu_relax ()
       done;
       Eio_main.run @@ fun _environment ->
       Eio.Switch.run @@ fun sw ->
       let cancel_context, resolve_cancel_context = Eio.Promise.create () in
       let result, resolve_result = Eio.Promise.create () in
       Eio.Fiber.fork ~sw (fun () ->
         let outcome =
           try
             Eio.Cancel.sub (fun cancellation ->
               Eio.Promise.resolve resolve_cancel_context cancellation;
               `Receipt
                 (Keeper_approval.Audit.record
                    ~base_path
                    ~event_type:Keeper_approval.Audit.Gate_allowed
                    ~id:"audit-lock-cancellation"
                    ~keeper_name:"queue-audit-lock-cancellation"
                    ~tool_name:"external-effect"
                    ()))
           with
           | Eio.Cancel.Cancelled _ -> `Cancellation_escaped
         in
         Eio.Promise.resolve resolve_result outcome);
       let cancellation = Eio.Promise.await cancel_context in
       Eio.Cancel.cancel cancellation (Failure "cancel audit lock waiter");
       match Eio.Promise.await result with
       | `Receipt _ ->
         Alcotest.fail "audit lock cancellation was relabelled as a write failure"
       | `Cancellation_escaped -> ())
;;

let test_http_success_exposes_failed_resolution_and_rule_delete_audit () =
  let base_path = temp_dir () in
  let keeper_name = "queue-audit-http-failure" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       let approval_id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "http" ])
       in
       Keeper_approval.Audit.For_testing.set_append_jsonl
         (fun _path _json -> failwith "deterministic HTTP audit append failure");
       let response =
         match
           Server_dashboard_http.dashboard_gate_resolve_http_json
             ~base_path
             ~reviewer:(dashboard_reviewer "http-test-operator")
             ~args:
               (`Assoc
                  [ "id", `String approval_id
                  ; "decision", `String "approve"
                  ; "remember_rule", `Bool true
                  ]) ()
         with
         | Ok json -> json
         | Error error ->
           Alcotest.fail
             (Server_dashboard_http.approval_resolve_http_error_to_string error)
       in
       let open Yojson.Safe.Util in
       Alcotest.(check bool) "HTTP mutation stayed successful" true
         (response |> member "ok" |> to_bool);
       let rule_id = response |> member "rule_id" |> to_string in
       let receipts = response |> member "audit_receipts" |> to_list in
       Alcotest.(check int) "HTTP exposes rule and resolution receipts" 2
         (List.length receipts);
       List.iter
         (fun receipt ->
            Alcotest.(check bool) "HTTP receipt reports missing audit" false
              (receipt |> member "recorded" |> to_bool);
            Alcotest.(check string) "HTTP receipt carries exact append stage" "append"
              (receipt |> member "stage" |> to_string))
         receipts;
       let delete_response =
         match
           Server_dashboard_http.dashboard_gate_rule_delete_http_json
             ~base_path
             ~deleted_by:"http-test-operator"
             ~args:(`Assoc [ "id", `String rule_id ])
         with
         | Ok json -> json
         | Error error -> Alcotest.fail error
       in
       Alcotest.(check bool) "HTTP rule delete stayed successful" true
         (delete_response |> member "ok" |> to_bool);
       let delete_receipt = delete_response |> member "audit" in
       Alcotest.(check yojson) "delete receipt event"
         (`String "rule_deleted")
         (delete_receipt |> member "event");
       Alcotest.(check bool) "delete receipt reports missing audit" false
         (delete_receipt |> member "recorded" |> to_bool);
       Alcotest.(check string) "delete receipt carries exact append stage" "append"
         (delete_receipt |> member "stage" |> to_string))
;;

(* #38060: a rule's audit rows name who made it and who removed it. The
   creator is the principal whose remembered approval produced the rule; the
   deleter is the principal the delete route authenticated, a different
   person than the rule's author. *)
let test_rule_audit_rows_name_creator_and_deleter () =
  let base_path = temp_dir () in
  let keeper_name = "queue-rule-audit-actor" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       let approval_id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "rule-actor" ])
       in
       let open Yojson.Safe.Util in
       let rule_id =
         match
           Server_dashboard_http.dashboard_gate_resolve_http_json
             ~base_path
             ~reviewer:(dashboard_reviewer "rule-author")
             ~args:
               (`Assoc
                  [ "id", `String approval_id
                  ; "decision", `String "approve"
                  ; "remember_rule", `Bool true
                  ]) ()
         with
         | Ok json -> json |> member "rule_id" |> to_string
         | Error error ->
           Alcotest.fail
             (Server_dashboard_http.approval_resolve_http_error_to_string error)
       in
       (match
          Server_dashboard_http.dashboard_gate_rule_delete_http_json
            ~base_path
            ~deleted_by:"rule-remover"
            ~args:(`Assoc [ "id", `String rule_id ])
        with
        | Ok json ->
          Alcotest.(check bool) "rule delete succeeded" true
            (json |> member "ok" |> to_bool)
        | Error error -> Alcotest.fail error);
       let rows =
         match Keeper_approval.Audit.read_recent ~base_path ~n:50 () with
         | Ok rows -> rows
         | Error _ -> Alcotest.fail "audit rows unreadable"
       in
       let actor_of event =
         match
           List.find_opt
             (fun row ->
                String.equal (row |> member "event" |> to_string) event
                && String.equal (row |> member "id" |> to_string) rule_id)
             rows
         with
         | Some row -> row |> member "actor"
         | None -> Alcotest.fail ("no audit row for " ^ event)
       in
       Alcotest.(check yojson) "rule_created names the rule author"
         (`String "rule-author")
         (actor_of "rule_created");
       Alcotest.(check yojson) "rule_deleted names the authenticated deleter"
         (`String "rule-remover")
         (actor_of "rule_deleted"))
;;

let suites =
  [ ( "audit rows"
    , [ Alcotest.test_case
            "audit store failure keeps defer committed and visible"
            `Quick
            test_audit_store_failure_keeps_defer_committed_and_visible
      ; Alcotest.test_case
            "audit cleanup failure preserves recorded receipt"
            `Quick
            test_audit_cleanup_failure_preserves_recorded_receipt
      ; Alcotest.test_case
            "audit append failure keeps authority mutations committed"
            `Quick
            test_audit_append_failure_keeps_resolution_rule_and_grant_committed
      ; Alcotest.test_case
            "cancelled audit observation preserves committed Allow"
            `Quick
            test_cancelled_audit_observation_preserves_committed_allow
      ; Alcotest.test_case
            "audit lock wait cancellation remains cancellation"
            `Quick
            test_audit_lock_wait_cancellation_remains_cancellation
      ; Alcotest.test_case
            "HTTP success exposes failed resolution and rule audit"
            `Quick
            test_http_success_exposes_failed_resolution_and_rule_delete_audit
      ; Alcotest.test_case
            "rule audit rows name creator and deleter"
            `Quick
            test_rule_audit_rows_name_creator_and_deleter
      ] )
  ]
