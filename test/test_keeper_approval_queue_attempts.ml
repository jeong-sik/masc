open Test_keeper_approval_queue_fixture

module AQ = Masc.Keeper_approval_queue

module Rule_types = Keeper_approval_queue_rules_types

module Gate = Masc.Keeper_gate

let complete_exact identity summary =
  AQ.complete_summary_exact_attempt
    ~id:identity.approval_id_arg
    ~input_hash:identity.input_hash_arg
    ~sequence:identity.sequence_arg
    ~slot_id:identity.slot_id_arg
    ~call_id:identity.call_id_arg
    ~plan_fingerprint:identity.plan_fingerprint_arg
    ~request_body_sha256:identity.request_body_sha256_arg
    ~summary
;;

let quarantine_exact identity cause =
  AQ.quarantine_summary_exact_attempt
    ~id:identity.approval_id_arg
    ~input_hash:identity.input_hash_arg
    ~sequence:identity.sequence_arg
    ~slot_id:identity.slot_id_arg
    ~call_id:identity.call_id_arg
    ~plan_fingerprint:identity.plan_fingerprint_arg
    ~request_body_sha256:identity.request_body_sha256_arg
    ~cause
;;

let run_exact_transition_with_writer transition ~writer identity =
  transition
    ~save_file_atomic_strict_staged:writer
    ~id:identity.approval_id_arg
    ~input_hash:identity.input_hash_arg
    ~sequence:identity.sequence_arg
    ~slot_id:identity.slot_id_arg
    ~call_id:identity.call_id_arg
    ~plan_fingerprint:identity.plan_fingerprint_arg
    ~request_body_sha256:identity.request_body_sha256_arg
;;

let visible_after_rename_writer_with exception_ path body =
  match Fs_compat.save_file_atomic path body with
  | Error reason -> Alcotest.failf "visible writer could not replace %s: %s" path reason
  | Ok () ->
    Error
      { Fs_compat.path
      ; stage = Fs_compat.After_rename
      ; exception_
      ; backtrace = Printexc.get_raw_backtrace ()
      }
;;

let visible_after_rename_writer =
  visible_after_rename_writer_with (Failure "injected parent sync failure")
;;

let visible_after_rename_cancellation_writer =
  visible_after_rename_writer_with
    (Eio.Cancel.Cancelled (Failure "injected cancellation after rename"))
;;

let before_rename_writer path _body =
  Error
    { Fs_compat.path
    ; stage = Fs_compat.Before_rename
    ; exception_ = Failure "injected pre-rename failure"
    ; backtrace = Printexc.get_raw_backtrace ()
    }
;;

let before_rename_cancellation_writer ~payload ~backtrace path _body =
  Error
    { Fs_compat.path
    ; stage = Fs_compat.Before_rename
    ; exception_ = Eio.Cancel.Cancelled payload
    ; backtrace
    }
;;

let check_visible_update label expected = function
  | Ok
      { Masc.Keeper_approval_queue_result.changed
      ; write_outcome = Masc.Keeper_approval_queue_result.Visible_sync_unconfirmed detail
      } ->
    Alcotest.(check bool) (label ^ " changed") expected changed;
    Alcotest.(check bool) (label ^ " detail") true (String.trim detail <> "")
  | Ok { write_outcome = Masc.Keeper_approval_queue_result.Fsync_completed; _ } ->
    Alcotest.failf "%s unexpectedly reported durable" label
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
;;

let exact_summary ?(context_summary = "Exact attempt summary") model_run_id :
    Rule_types.hitl_context_summary
  =
  { summary_version = 2
  ; generated_at = Unix.gettimeofday ()
  ; model_run_id
  ; context_summary
  ; key_questions = []
  ; judgment = Rule_types.Approve
  ; rationale = "The exact durable attempt supports this judgment."
  }
;;

let test_exact_binding_codec_validates_entry_identity () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name:"queue-exact-codec"
           ~input:(`Assoc [ "request", `String "codec" ])
       in
       check_update "mark exact codec pending" true (AQ.mark_summary_pending ~id);
       let identity = exact_identity id in
       let invalid_hashes =
         [ "malformed", String.make 63 'a' ^ "g"
         ; "uppercase", String.make 64 'A'
         ; "non-64", String.make 63 'a'
         ]
       in
       List.iter
         (fun (label, request_body_sha256_arg) ->
            let invalid = { identity with request_body_sha256_arg } in
            match run_exact_transition AQ.bind_summary_exact_attempt invalid with
            | Error
                (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
                  (Masc.Keeper_approval_queue_result.Exact_attempt_invalid_identity "request_body_sha256")) ->
              ()
            | Error error ->
              Alcotest.failf
                "%s runtime hash returned the wrong error: %s"
                label
                (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
            | Ok _ ->
              Alcotest.failf "%s runtime hash was accepted" label)
         invalid_hashes;
       check_exact_update
         "bind valid exact identity"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt identity);
       let snapshot = read_pending_snapshot ~base_path in
       let open Yojson.Safe.Util in
       Alcotest.(check int) "v14 snapshot" 14 (snapshot |> member "version" |> to_int);
       let exact_json =
         snapshot
         |> member "pending"
         |> to_list
         |> List.hd
         |> member "exact_attempt"
       in
       (match Rule_types.exact_attempt_state_of_yojson_with_error exact_json with
        | Ok (Rule_types.Exact_bound binding) ->
          Alcotest.(check string)
            "codec approval identity"
            identity.approval_id_arg
            binding.approval_id;
          Alcotest.(check string)
            "codec input identity"
            identity.input_hash_arg
            binding.input_hash;
          Alcotest.(check int)
            "codec sequence identity"
            identity.sequence_arg
            binding.sequence
        | Ok _ -> Alcotest.fail "bound exact attempt decoded as another state"
        | Error reason -> Alcotest.fail reason);
       let replace_field field value = function
         | `Assoc fields ->
           `Assoc ((field, value) :: List.remove_assoc field fields)
         | _ -> Alcotest.fail "exact attempt object expected"
       in
       check_exact_update
         "quarantine exact codec fixture"
         true
         (quarantine_exact identity Rule_types.Exact_flow_execution_failed);
       let quarantined_exact_json =
         read_pending_snapshot ~base_path
         |> member "pending"
         |> to_list
         |> List.hd
         |> member "exact_attempt"
       in
       Alcotest.(check string)
         "flow execution failure is encoded"
         "flow_execution_failed"
         (quarantined_exact_json
          |> member "quarantine_cause"
          |> to_string);
       (match
          Rule_types.exact_attempt_state_of_yojson_with_error quarantined_exact_json
        with
        | Ok
            (Rule_types.Exact_bound
              { status =
                  Rule_types.Exact_quarantined
                    Rule_types.Exact_flow_execution_failed
              ; _
              }) ->
          ()
        | Ok _ ->
          Alcotest.fail
            "flow execution failure decoded as another exact state"
        | Error reason -> Alcotest.fail reason);
       List.iter
         (fun removed_cause ->
            match
              Rule_types.exact_attempt_state_of_yojson_with_error
                (replace_field
                   "quarantine_cause"
                   (`String removed_cause)
                   quarantined_exact_json)
            with
            | Error _ -> ()
            | Ok _ ->
              Alcotest.failf
                "removed quarantine cause %s was decoded"
                removed_cause)
         [ "post_dispatch_failure"
         ; "provenance_mismatch"
         ; "restart_uncertainty"
         ];
       (match
          Rule_types.exact_attempt_state_of_yojson_with_error
            (replace_field "call_id" (`String " ") exact_json)
        with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "blank exact call identity decoded");
       List.iter
         (fun (label, hash) ->
            match
              Rule_types.exact_attempt_state_of_yojson_with_error
                (replace_field
                   "request_body_sha256"
                   (`String hash)
                   exact_json)
            with
            | Error _ -> ()
            | Ok _ -> Alcotest.failf "%s codec hash was accepted" label)
         invalid_hashes;
       let mutate_snapshot field value =
         match snapshot with
         | `Assoc snapshot_fields ->
           let pending =
             match List.assoc_opt "pending" snapshot_fields with
             | Some (`List entries) ->
               `List
                 (List.map
                    (function
                      | `Assoc entry_fields ->
                        let exact_attempt =
                          List.assoc "exact_attempt" entry_fields
                          |> replace_field field value
                        in
                        `Assoc
                          (("exact_attempt", exact_attempt)
                           :: List.remove_assoc "exact_attempt" entry_fields)
                      | _ -> Alcotest.fail "pending entry object expected")
                    entries)
             | _ -> Alcotest.fail "pending list expected"
           in
           `Assoc
             (("pending", pending)
              :: List.remove_assoc "pending" snapshot_fields)
         | _ -> Alcotest.fail "snapshot object expected"
       in
       List.iter
         (fun (field, value) ->
            AQ.For_testing.reset_runtime_state ();
            write_pending_snapshot ~base_path (mutate_snapshot field value);
            match AQ.install_persistence ~base_path with
            | Error _ -> ()
            | Ok _ ->
              Alcotest.failf
                "current binding with mismatched %s installed"
                field)
         [ "approval_id", `String "different-approval"
         ; "input_hash", `String "different-input-hash"
         ; "sequence", `Int (identity.sequence_arg + 1)
         ])
;;

let test_exact_attempt_binding_release_and_conflicts () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name:"queue-exact-binding"
           ~input:(`Assoc [ "request", `String "bind" ])
       in
       check_update "mark exact binding pending" true (AQ.mark_summary_pending ~id);
       let first = exact_identity id in
       check_exact_update
         "first exact bind"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt first);
       check_exact_update
         "same exact bind is idempotent"
         false
         (run_exact_transition AQ.bind_summary_exact_attempt first);
       let conflicting = { first with call_id_arg = "call-conflicting" } in
       (match run_exact_transition AQ.bind_summary_exact_attempt conflicting with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_identity_conflict _)) ->
          ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "conflicting active exact identity was accepted");
       check_exact_update
         "release before dispatch"
         true
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            first);
       check_exact_update
         "same release is idempotent"
         false
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            first);
       (match run_exact_transition AQ.bind_summary_exact_attempt first with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_status_conflict _)) ->
          ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "released identity rebound as a new attempt");
       let replacement =
         { first with
           slot_id_arg = "slot-replacement"
         ; call_id_arg = "call-replacement"
         ; plan_fingerprint_arg = "plan-replacement"
         ; request_body_sha256_arg = String.make 64 'b'
         }
       in
       check_exact_update
         "new identity replaces released attempt"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt replacement);
       check_rearm
         "bound restart is not rearmed"
         false
         (reserve_retry_exact ~base_path (pending_entry_exn id));
       let quarantine_cause = Rule_types.Exact_domain_invalid_output in
       check_exact_update
         "quarantine replacement"
         true
         (quarantine_exact replacement quarantine_cause);
       (match pending_entry_exn id with
        | { summary_status = Rule_types.Summary_failed { reason }
          ; exact_attempt =
              Rule_types.Exact_bound
                { status =
                    Rule_types.Exact_quarantined
                      Rule_types.Exact_domain_invalid_output
                ; _
                }
          ; _
          } ->
          Alcotest.(check string)
            "quarantine summary reason"
            "Auto Judge exact attempt quarantined: domain_invalid_output"
            reason
        | _ -> Alcotest.fail "quarantine cause was not durably typed");
       check_exact_update
         "same quarantine cause is idempotent"
         false
         (quarantine_exact replacement quarantine_cause);
       (match quarantine_exact replacement Rule_types.Exact_cancellation with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_status_conflict _)) ->
          ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "different quarantine cause was accepted");
       (match
          run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            replacement
        with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_status_conflict _)) ->
          ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "quarantined exact attempt was released"))
;;

let test_restart_classifies_uncertain_and_released_recovery () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let prepare label =
         let id =
           submit
             ~base_path
             ~keeper_name:("queue-exact-restart-" ^ label)
             ~input:(`Assoc [ "request", `String label ])
         in
         check_update
           ("mark " ^ label ^ " pending")
           true
           (AQ.mark_summary_pending ~id);
         let identity = exact_identity id in
         check_exact_update
           ("bind " ^ label ^ " attempt")
           true
           (run_exact_transition AQ.bind_summary_exact_attempt identity);
         id, identity
       in
       let uncertain_id, uncertain_identity = prepare "uncertain" in
       let released_id, released_identity = prepare "released" in
       check_exact_update
         "release no-dispatch proof"
         true
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            released_identity);
       check_rearm
         "live released pending work does not enter restart-only recovery"
         false
         (reserve_retry_exact ~base_path (pending_entry_exn released_id));
       (match pending_entry_exn released_id with
        | { exact_attempt =
              Rule_types.Exact_bound
                { status = Rule_types.Exact_released_before_dispatch; _ }
          ; summary_status = Rule_types.Summary_pending
          ; _
          } ->
          ()
        | _ ->
          Alcotest.fail
            "live recovery attempt changed released no-dispatch proof");
       let assert_restart_states label =
         (match pending_entry_exn uncertain_id with
          | { exact_attempt =
                Rule_types.Exact_bound
                  { status = Rule_types.Exact_restart_quarantined
                  ; slot_id
                  ; call_id
                  ; _
                  }
            ; _
            } ->
            Alcotest.(check string)
              (label ^ " uncertain slot")
              uncertain_identity.slot_id_arg
              slot_id;
            Alcotest.(check string)
              (label ^ " uncertain call")
              uncertain_identity.call_id_arg
              call_id
          | _ ->
            Alcotest.fail
              (label ^ " did not quarantine dispatch-uncertain attempt"));
         match pending_entry_exn released_id with
         | { exact_attempt =
               Rule_types.Exact_bound
                 { status = Rule_types.Exact_released_recovery_required
                 ; slot_id
                 ; call_id
                 ; _
                 }
           ; _
           } ->
           Alcotest.(check string)
             (label ^ " released slot")
             released_identity.slot_id_arg
             slot_id;
           Alcotest.(check string)
             (label ^ " released call")
             released_identity.call_id_arg
             call_id
         | _ ->
           Alcotest.fail
             (label ^ " did not latch released operator recovery")
       in
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       assert_restart_states "first install";
       let first_snapshot = read_pending_snapshot_bytes ~base_path in
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       assert_restart_states "second install";
       let second_snapshot = read_pending_snapshot_bytes ~base_path in
       Alcotest.(check string)
         "second install does not rewrite stable exact states"
         first_snapshot
         second_snapshot;
       check_rearm
         "explicit operator recovery clears restart-only released binding"
         true
         (reserve_retry_exact ~base_path (pending_entry_exn released_id));
       (match pending_entry_exn released_id with
        | { summary_status = Rule_types.Summary_pending
          ; exact_attempt = Rule_types.Exact_unbound
          ; _
          } ->
          ()
        | _ ->
          Alcotest.fail
            "operator recovery did not restore one fresh unbound flow");
       let bulk_id, bulk_identity = prepare "released-bulk" in
       check_exact_update
         "release bulk recovery fixture"
         true
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            bulk_identity);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       check_rearm
         "operator recovery rearms the selected restart-classified release"
         true
         (reserve_retry_exact ~base_path (pending_entry_exn bulk_id));
       match pending_entry_exn bulk_id with
       | { summary_status = Rule_types.Summary_pending
         ; exact_attempt = Rule_types.Exact_unbound
         ; _
         } ->
         ()
       | _ ->
         Alcotest.fail
           "bulk operator recovery did not restore fresh unbound work")
;;

let test_exact_attempt_completion_is_atomic () =

  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name:"queue-exact-completion"
           ~input:(`Assoc [ "request", `String "complete" ])
       in
       check_update "mark exact completion pending" true (AQ.mark_summary_pending ~id);
       let identity = exact_identity id in
       check_exact_update
         "bind completion attempt"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt identity);
       let mismatched_summary = exact_summary "different-call-id" in
       (match complete_exact identity mismatched_summary with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_provenance_mismatch
                { approval_id; expected_call_id; actual_model_run_id })) ->
          Alcotest.(check string) "provenance approval" id approval_id;
          Alcotest.(check string)
            "provenance expected call"
            identity.call_id_arg
            expected_call_id;
          Alcotest.(check string)
            "provenance actual model run"
            mismatched_summary.model_run_id
            actual_model_run_id
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "mismatched completion provenance was accepted");
       (match pending_entry_exn id with
        | { summary_status = Rule_types.Summary_pending
          ; exact_attempt =
              Rule_types.Exact_bound { status = Rule_types.Exact_dispatch_uncertain; _ }
          ; _
          } ->
          ()
        | _ -> Alcotest.fail "provenance rejection mutated the exact attempt");
       let summary = exact_summary identity.call_id_arg in
       check_exact_update
         "complete exact attempt"
         true
         (complete_exact identity summary);
       (match pending_entry_exn id with
        | { summary_status = Rule_types.Summary_available durable_summary
          ; exact_attempt =
              Rule_types.Exact_bound { status = Rule_types.Exact_completed; _ }
          ; _
          } ->
          Alcotest.(check string)
            "summary and completion share one entry"
            summary.model_run_id
            durable_summary.model_run_id
        | _ -> Alcotest.fail "exact completion did not atomically store both fields");
       let open Yojson.Safe.Util in
       let persisted_entry =
         read_pending_snapshot ~base_path
         |> member "pending"
         |> to_list
         |> List.hd
       in
       Alcotest.(check string)
         "durable exact status"
         "completed"
         (persisted_entry
          |> member "exact_attempt"
          |> member "status"
          |> to_string);
       Alcotest.(check string)
         "durable summary from the same snapshot"
         summary.model_run_id
         (persisted_entry
          |> member "summary_status"
          |> member "summary"
          |> member "model_run_id"
          |> to_string);
       check_exact_update
         "same completion is idempotent"
         false
         (complete_exact identity summary);
       let conflicting =
         { summary with context_summary = "Conflicting exact summary" }
       in
       (match complete_exact identity conflicting with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_content_conflict actual)) ->
          Alcotest.(check string) "content conflict identity" id actual
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "conflicting exact completion was accepted"))
;;

let test_exact_attempt_bind_storage_failure_is_not_success () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name:"queue-exact-bind-storage-failure"
           ~input:(`Assoc [ "request", `String "bind" ])
       in
       check_update "mark storage failure pending" true (AQ.mark_summary_pending ~id);
       let identity = exact_identity id in
       let store_path = AQ.For_testing.pending_store_path ~base_path in
       Sys.remove store_path;
       Unix.mkdir store_path 0o755;
       let log_path = AQ.For_testing.pending_log_path ~base_path in
       (if Sys.file_exists log_path then Sys.remove log_path);
       Unix.mkdir log_path 0o755;
       (match run_exact_transition AQ.bind_summary_exact_attempt identity with
        | Error (Masc.Keeper_approval_queue_result.Exact_attempt_storage_error _) -> ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "failed exact binding persistence reported success");
       match pending_entry_exn id with
       | { exact_attempt = Rule_types.Exact_unbound; _ } -> ()
       | _ -> Alcotest.fail "failed exact binding persistence mutated memory")
;;

let test_exact_attempt_staged_durability_and_idempotent_rewrite () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let prepare label =
         let id =
           submit
             ~base_path
             ~keeper_name:("queue-exact-staged-" ^ label)
             ~input:(`Assoc [ "request", `String label ])
         in
         check_update
           ("mark " ^ label ^ " pending")
           true
           (AQ.mark_summary_pending ~id);
         id, exact_identity id
       in
       let assert_status label id expected =
         match pending_entry_exn id with
         | { exact_attempt = Rule_types.Exact_bound { status; _ }; _ } ->
           Alcotest.(check string)
             label
             expected
             (Rule_types.exact_attempt_status_to_string status)
         | _ -> Alcotest.failf "%s did not retain an exact binding" label
       in
       let resolved_id =
         submit
           ~base_path
           ~keeper_name:"queue-exact-staged-resolved"
           ~input:(`Assoc [ "request", `String "resolved" ])
       in
       (match
          AQ.resolve_with_policy
            ~base_path
            ~id:resolved_id
            ~decision:Rule_types.Decision.Approve
            ~source:Rule_types.Human_operator
            ()
        with
        | Ok _ -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let bind_id, bind_identity = prepare "bind" in
       check_visible_update
         "visible bind"
         true
         (run_exact_transition_with_writer
            AQ.For_testing.bind_summary_exact_attempt_with_writer
            ~writer:visible_after_rename_writer
            bind_identity);
       assert_status "visible bind memory" bind_id "dispatch_uncertain";
       check_exact_update
         "idempotent bind confirms durability"
         false
         (run_exact_transition AQ.bind_summary_exact_attempt bind_identity);
       let before_id, before_identity = prepare "before-rename" in
       let revision_before_failure =
         AQ.store_revision_for_workspace ~base_path
       in
       (match
          run_exact_transition_with_writer
            AQ.For_testing.bind_summary_exact_attempt_with_writer
            ~writer:before_rename_writer
            before_identity
        with
        | Error (Masc.Keeper_approval_queue_result.Exact_attempt_storage_error _) -> ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "pre-rename binding failure reported success");
         Alcotest.(check bool)
           "runtime write failure advances queue authority"
           true
           (AQ.store_revision_for_workspace ~base_path
            > revision_before_failure);
         (match AQ.list_pending_entries_for_workspace ~base_path with
          | Error _ -> ()
         | Ok _ ->
            Alcotest.fail
              "runtime write failure did not latch workspace unavailable");
         (match
            AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
              ~base_path
              ~keeper_name:"queue-exact-staged-before-rename"
              ~tool_name:"fs_write"
              ~call_summary:None
              ~input:(`Assoc [ "request", `String "before-rename" ])
              ()
          with
          | Error _ -> ()
          | Ok _ ->
            Alcotest.fail
              "unavailable queue reported a duplicate submission as success");
         (match
            AQ.resolve_with_policy
              ~base_path
              ~id:resolved_id
              ~decision:Rule_types.Decision.Approve
              ~source:Rule_types.Human_operator
              ()
          with
          | Error (AQ.Persistence_failed _) -> ()
          | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
          | Ok _ ->
            Alcotest.fail
              "unavailable queue delivered a stale resolution as success");
         AQ.For_testing.reset_runtime_state ();
         ignore (install_exn ~base_path);
         (match pending_entry_exn before_id with
          | { exact_attempt = Rule_types.Exact_unbound; _ } -> ()
          | _ -> Alcotest.fail "pre-rename failure mutated exact binding memory");
         let cancel_before_id, cancel_before_identity =
           prepare "cancel-before-rename"
         in
         let cancellation_payload =
           Failure ("injected cancellation before rename: " ^ cancel_before_id)
         in
         let cancellation_backtrace = Printexc.get_callstack 32 in
         (match
            run_exact_transition_with_writer
              AQ.For_testing.bind_summary_exact_attempt_with_writer
              ~writer:
                (before_rename_cancellation_writer
                   ~payload:cancellation_payload
                   ~backtrace:cancellation_backtrace)
              cancel_before_identity
          with
          | exception Eio.Cancel.Cancelled observed_payload ->
            let observed_backtrace = Printexc.get_raw_backtrace () in
            Alcotest.(check bool)
              "pre-rename cancellation payload preserved"
              true
              (observed_payload == cancellation_payload);
            let expected_backtrace =
              Printexc.raw_backtrace_to_string cancellation_backtrace
            in
            let observed_backtrace =
              Printexc.raw_backtrace_to_string observed_backtrace
            in
            Alcotest.(check bool)
              "pre-rename cancellation backtrace preserved"
              true
              (String.starts_with
                 ~prefix:expected_backtrace
                 observed_backtrace)
          | Error error ->
            Alcotest.failf
              "pre-rename cancellation became an exact error: %s"
              (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
          | Ok _ ->
            Alcotest.fail "pre-rename cancellation reported a write outcome");
         (match pending_entry_exn cancel_before_id with
          | { exact_attempt = Rule_types.Exact_unbound; _ } -> ()
          | _ -> Alcotest.fail "pre-rename cancellation mutated exact memory");
         let cancel_after_id, cancel_after_identity =
           prepare "cancel-after-rename"
         in
         check_visible_update
           "post-rename cancellation is visible"
           true
           (run_exact_transition_with_writer
              AQ.For_testing.bind_summary_exact_attempt_with_writer
              ~writer:visible_after_rename_cancellation_writer
              cancel_after_identity);
         assert_status
           "post-rename cancellation converges memory"
           cancel_after_id
           "dispatch_uncertain";
       let release_id, release_identity = prepare "release" in
       check_exact_update
         "bind release fixture"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt release_identity);
       check_visible_update
         "visible release"
         true
         (run_exact_transition_with_writer
            AQ.For_testing.release_summary_exact_attempt_before_dispatch_with_writer
            ~writer:visible_after_rename_writer
            release_identity);
       assert_status
         "visible release memory"
         release_id
         "released_before_dispatch";
       check_exact_update
         "idempotent release confirms durability"
         false
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            release_identity);
       check_exact_update
         "typed release uncertainty terminalization"
         true
         (quarantine_exact
            release_identity
            Rule_types.Exact_terminal_persistence_failure);
       assert_status "release terminal memory" release_id "quarantined";
       let terminalize_released label cause =
         let id, identity = prepare label in
         check_exact_update
           ("bind " ^ label)
           true
           (run_exact_transition
              AQ.bind_summary_exact_attempt
              identity);
         check_exact_update
           ("release " ^ label)
           true
           (run_exact_transition
              AQ.release_summary_exact_attempt_before_dispatch
              identity);
         check_exact_update
           ("quarantine " ^ label)
           true
           (quarantine_exact identity cause);
         match pending_entry_exn id with
         | { exact_attempt =
               Rule_types.Exact_bound
                 { status = Rule_types.Exact_quarantined actual; _ }
           ; _
           } when actual = cause ->
           ()
         | _ ->
           Alcotest.failf
             "%s did not retain its exact quarantine cause"
             label
       in
       terminalize_released
         "release-cancellation"
         Rule_types.Exact_cancellation;
       terminalize_released
         "release-flow-execution-failed"
         Rule_types.Exact_flow_execution_failed;
       terminalize_released
         "release-domain-invalid-output"
         Rule_types.Exact_domain_invalid_output;
       terminalize_released
         "release-attempt-replay"
         Rule_types.Exact_attempt_replay;
       let quarantine_id, quarantine_identity = prepare "quarantine" in
       check_exact_update
         "bind quarantine fixture"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt quarantine_identity);
       check_visible_update
         "visible quarantine"
         true
         (AQ.For_testing.quarantine_summary_exact_attempt_with_writer
            ~save_file_atomic_strict_staged:visible_after_rename_writer
            ~id:quarantine_identity.approval_id_arg
            ~input_hash:quarantine_identity.input_hash_arg
            ~sequence:quarantine_identity.sequence_arg
            ~slot_id:quarantine_identity.slot_id_arg
            ~call_id:quarantine_identity.call_id_arg
            ~plan_fingerprint:quarantine_identity.plan_fingerprint_arg
            ~request_body_sha256:quarantine_identity.request_body_sha256_arg
            ~cause:Rule_types.Exact_flow_execution_failed);
       assert_status
         "visible quarantine memory"
         quarantine_id
         "quarantined";
       check_exact_update
         "idempotent quarantine confirms durability"
         false
         (quarantine_exact
            quarantine_identity
            Rule_types.Exact_flow_execution_failed);
       let complete_id, complete_identity = prepare "complete" in
       check_exact_update
         "bind completion fixture"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt complete_identity);
       let summary = exact_summary complete_identity.call_id_arg in
       check_visible_update
         "visible completion"
         true
         (AQ.For_testing.complete_summary_exact_attempt_with_writer
            ~save_file_atomic_strict_staged:visible_after_rename_writer
            ~id:complete_identity.approval_id_arg
            ~input_hash:complete_identity.input_hash_arg
            ~sequence:complete_identity.sequence_arg
            ~slot_id:complete_identity.slot_id_arg
            ~call_id:complete_identity.call_id_arg
            ~plan_fingerprint:complete_identity.plan_fingerprint_arg
            ~request_body_sha256:complete_identity.request_body_sha256_arg
            ~summary);
       assert_status "visible completion memory" complete_id "completed";
       check_exact_update
         "idempotent completion confirms durability"
         false
         (complete_exact complete_identity summary))
;;

let test_exact_completed_restart_requires_fsync_confirmation () =
  let base_path = temp_dir () in
  let keeper_name = "queue-exact-restart-fsync" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "request", `String "restart-fsync" ])
       in
       check_update "mark exact restart pending" true (AQ.mark_summary_pending ~id);
       let identity = exact_identity id in
       check_exact_update
         "bind exact restart identity"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt identity);
       let summary = exact_summary identity.call_id_arg in
       check_exact_update
         "complete exact restart summary"
         true
         (complete_exact identity summary);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let observed_calls = ref 0 in
       let injected_completion write_outcome
             ~id:actual_id
             ~input_hash
             ~sequence
             ~slot_id
             ~call_id
             ~plan_fingerprint
             ~request_body_sha256
             ~summary:(actual_summary : Rule_types.hitl_context_summary)
         =
         incr observed_calls;
         Alcotest.(check string) "recovery approval identity" id actual_id;
         Alcotest.(check string)
           "recovery input identity"
           identity.input_hash_arg
           input_hash;
         Alcotest.(check int)
           "recovery sequence identity"
           identity.sequence_arg
           sequence;
         Alcotest.(check string)
           "recovery slot identity"
           identity.slot_id_arg
           slot_id;
         Alcotest.(check string)
           "recovery call identity"
           identity.call_id_arg
           call_id;
         Alcotest.(check string)
           "recovery plan identity"
           identity.plan_fingerprint_arg
           plan_fingerprint;
         Alcotest.(check string)
           "recovery body identity"
           identity.request_body_sha256_arg
           request_body_sha256;
         Alcotest.(check string)
           "recovery summary identity"
           summary.model_run_id
           actual_summary.model_run_id;
         Ok { Masc.Keeper_approval_queue_result.changed = false; write_outcome }
       in
       let deterministic_report =
         Gate.For_testing.resume_persisted_auto_judges_with_exact_completion
           ~complete_summary_exact_attempt:
             (fun
               ~id:_
               ~input_hash:_
               ~sequence:_
               ~slot_id:_
               ~call_id:_
               ~plan_fingerprint:_
               ~request_body_sha256:_
               ~summary:_ ->
              Error
                (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
                   (Masc.Keeper_approval_queue_result.Exact_attempt_content_conflict id)))
           ~base_path
       in
       (match deterministic_report.failures with
        | [ { Gate.code =
                Gate.Resume_completion_rejected
                  Gate.Completion_content_conflict
            ; _
            } ] ->
          ()
        | _ ->
          Alcotest.fail
            "deterministic completion rejection lost its typed recovery code");
       (match AQ.For_testing.get_pending_entry_unchecked ~id with
        | Some { summary_attempt_disposition = Rule_types.Summary_attempt_settled; _ } ->
          ()
        | _ ->
          Alcotest.fail
            "deterministic completion rejection changed durable disposition");
       let visible_report =
         Gate.For_testing.resume_persisted_auto_judges_with_exact_completion
           ~complete_summary_exact_attempt:
             (injected_completion
                (Masc.Keeper_approval_queue_result.Visible_sync_unconfirmed
                   "injected recovery parent sync failure"))
           ~base_path
       in
       Alcotest.(check int) "visible recovery candidate" 1 visible_report.requested;
       Alcotest.(check int)
         "visible recovery finalizes zero"
         0
         (List.length visible_report.finalized_ids);
       Alcotest.(check int)
         "visible recovery records failure"
         1
         (List.length visible_report.failures);
       Alcotest.(check bool) "visible recovery keeps pending" true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id));
       let error_report =
         Gate.For_testing.resume_persisted_auto_judges_with_exact_completion
           ~complete_summary_exact_attempt:
             (fun
               ~id:_
               ~input_hash:_
               ~sequence:_
               ~slot_id:_
               ~call_id:_
               ~plan_fingerprint:_
               ~request_body_sha256:_
               ~summary:_ ->
              Error
                (Masc.Keeper_approval_queue_result.Exact_attempt_storage_error
                   { path = "injected"; reason = "before rename" }))
           ~base_path
       in
       Alcotest.(check int)
         "error recovery finalizes zero"
         0
         (List.length error_report.finalized_ids);
       Alcotest.(check int)
         "error recovery records failure"
         1
         (List.length error_report.failures);
       Alcotest.(check bool) "error recovery keeps pending" true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id));
       let durable_report = Gate.resume_persisted_auto_judges ~base_path in
       Alcotest.(check (list string))
         "fsync-confirmed recovery finalizes once"
         [ id ]
         durable_report.finalized_ids;
       Alcotest.(check int)
         "fsync-confirmed recovery has no failure"
         0
         (List.length durable_report.failures);
       Alcotest.(check int)
         "injected exact identity confirmations"
         1
         !observed_calls;
       Alcotest.(check bool) "durable recovery removes pending" true
         (Option.is_none (AQ.For_testing.get_pending_entry_unchecked ~id));
       let resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id:id
         |> require_some "fsync-confirmed recovery did not finalize"
       in
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_current_snapshot_rejects_unbound_available_summary () =
  let base_path = temp_dir () in
  let keeper_name = "queue-recovered-exact-unbound" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "request", `String "recovered-unbound" ])
       in
       check_update
         "mark recovered-unbound summary pending"
         true
         (AQ.mark_summary_pending ~id);
       let entry = pending_entry_exn id in
       (match
          AQ.mark_summary_attempt_identity_unbound
            ~base_path
            ~id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
        with
        | Ok changed ->
          Alcotest.(check bool)
            "persist identity-unbound disposition"
            true
            changed
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let summary = exact_summary "recovered-unbound-call" in
       let snapshot =
         match read_pending_snapshot ~base_path with
         | `Assoc fields ->
           let pending =
             match List.assoc_opt "pending" fields with
             | Some (`List entries) ->
               List.map
                 (function
                   | `Assoc entry_fields as entry_json ->
                     if
                       List.assoc_opt "id" entry_fields
                       = Some (`String id)
                     then
                       `Assoc
                         (("summary_status",
                            Rule_types.summary_status_to_yojson
                              (Rule_types.Summary_available summary))
                          :: List.remove_assoc "summary_status" entry_fields)
                     else entry_json
                   | entry_json -> entry_json)
                 entries
             | _ -> Alcotest.fail "pending snapshot omitted its pending rows"
           in
           `Assoc
             (("pending", `List pending) :: List.remove_assoc "pending" fields)
         | _ -> Alcotest.fail "pending snapshot root was not an object"
       in
       write_pending_snapshot ~base_path snapshot;
       let original = read_pending_snapshot_bytes ~base_path in
       AQ.For_testing.reset_runtime_state ();
       (match AQ.install_persistence ~base_path with
        | Error (Masc.Keeper_approval_queue_result.Install_storage_failed _) -> ()
        | Ok _ ->
          Alcotest.fail
            "current snapshot installed Exact_unbound with an available summary");
       Alcotest.(check string)
         "rejected current snapshot is preserved"
         original
         (read_pending_snapshot_bytes ~base_path))
;;

let test_blocked_disposition_requires_operator_rearm_before_bind () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name:"queue-blocked-bind"
           ~input:(`String "blocked-bind")
       in
       check_update
         "mark blocked bind pending"
         true
         (AQ.mark_summary_pending ~id);
       let entry = pending_entry_exn id in
       (match
          AQ.mark_summary_attempt_identity_unbound
            ~base_path
            ~id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
        with
        | Ok true -> ()
        | Ok false -> Alcotest.fail "identity-unbound disposition was not stored"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let identity =
         exact_identity
           ~slot_id:"slot-blocked-bind"
           ~call_id:"call-blocked-bind"
           id
       in
       (match run_exact_transition AQ.bind_summary_exact_attempt identity with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
               (Masc.Keeper_approval_queue_result.Exact_attempt_disposition_conflict
                  { disposition = Rule_types.Summary_attempt_identity_unbound; _ })) ->
          ()
        | Error error ->
          Alcotest.fail
            ("blocked bind returned the wrong rejection: "
             ^ Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ ->
          Alcotest.fail "blocked disposition bound without operator rearm");
       let entry = pending_entry_exn id in
       (match
          AQ.reserve_summary_attempt_retry
            ~base_path
            ~id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
            ~expected_exact_attempt:entry.exact_attempt
            ~expected_disposition:entry.summary_attempt_disposition
            ~requested_by:"operator:test"
        with
        | Ok true -> ()
        | Ok false -> Alcotest.fail "operator rearm did not change blocked row"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let reserved_entry = pending_entry_exn id in
       check_rearm
         "in-flight start reservation cannot be reserved again"
         false
         (reserve_retry_exact ~base_path reserved_entry);
       (match
          AQ.mark_summary_attempt_identity_unbound
            ~base_path
            ~id
            ~input_hash:reserved_entry.input_hash
            ~sequence:reserved_entry.sequence
        with
        | Ok true -> ()
        | Ok false ->
          Alcotest.fail
            "pre-bind start reservation did not settle identity-unbound"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let retryable_entry = pending_entry_exn id in
       check_rearm
         "pre-bind terminal failure restores explicit retryability"
         true
         (reserve_retry_exact ~base_path retryable_entry);
       (match AQ.For_testing.get_pending_entry_unchecked ~id with
        | Some
            { summary_status = Rule_types.Summary_pending
            ; exact_attempt = Rule_types.Exact_unbound
            ; summary_attempt_disposition =
                Rule_types.Summary_attempt_pre_worker_unavailable
                  { reason_code = Rule_types.Summary_pre_worker_start_reserved
                  ; operator_detail
                  }
            ; _
            }
          when
            String.equal
              operator_detail
              Masc.Keeper_approval_queue_result.summary_attempt_start_reserved_operator_detail ->
          ()
        | Some _ ->
          Alcotest.fail
            "operator retry persisted an intermediate ready disposition"
        | None -> Alcotest.fail "operator retry removed the pending row");
       check_exact_update
         "rearmed disposition permits one exact bind"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt identity);
       reject_and_cleanup ~base_path id)
;;

let test_orphaned_start_reservation_reclaims_to_ready () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name:"queue-orphan-start"
           ~input:(`String "orphan-start")
       in
       check_update
         "mark orphan-start pending"
         true
         (AQ.mark_summary_pending ~id);
       let entry = pending_entry_exn id in
       (* Reserve the worker start exactly as [reserve_pre_worker_start] does, then
          treat a hard restart as leaving the durable row stranded: the in-memory
          settle to identity-unbound never ran. *)
       (match
          AQ.mark_summary_attempt_pre_worker_unavailable
            ~base_path
            ~id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
            ~reason_code:Rule_types.Summary_pre_worker_start_reserved
            ~operator_detail:Masc.Keeper_approval_queue_result.summary_attempt_start_reserved_operator_detail
        with
        | Ok true -> ()
        | Ok false -> Alcotest.fail "start reservation was not stored"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let reserved = pending_entry_exn id in
       (match
          AQ.release_orphaned_start_reservation
            ~base_path
            ~id
            ~input_hash:reserved.input_hash
            ~sequence:reserved.sequence
        with
        | Ok true -> ()
        | Ok false ->
          Alcotest.fail "orphaned start reservation was not reclaimed"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       (match AQ.For_testing.get_pending_entry_unchecked ~id with
        | Some
            { summary_status = Rule_types.Summary_pending
            ; exact_attempt = Rule_types.Exact_unbound
            ; summary_attempt_disposition = Rule_types.Summary_attempt_ready
            ; _
            } ->
          ()
        | Some _ ->
          Alcotest.fail "reclaim did not restore the ready disposition"
        | None -> Alcotest.fail "reclaim removed the pending row");
       (* A ready row is not a start reservation: a second reclaim is a no-op and
          never disturbs a row it should not own. *)
       let ready = pending_entry_exn id in
       (match
          AQ.release_orphaned_start_reservation
            ~base_path
            ~id
            ~input_hash:ready.input_hash
            ~sequence:ready.sequence
        with
        | Ok false -> ()
        | Ok true ->
          Alcotest.fail "reclaim touched a row that was not a start reservation"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       reject_and_cleanup ~base_path id)
;;

let test_operator_recovery_skips_terminal_exact_failure () =
  let base_path = temp_dir () in
  let keeper_name = "queue-summary-operator-recovery" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let quarantined_id =
         submit ~base_path ~keeper_name ~input:(`String "quarantined")
       in
       check_update
         "mark exact failure pending"
         true
         (AQ.mark_summary_pending ~id:quarantined_id);
       let quarantined_identity =
         exact_identity
           ~slot_id:"slot-quarantined"
           ~call_id:"call-quarantined"
           quarantined_id
       in
       check_exact_update
         "bind terminal exact failure"
         true
         (run_exact_transition
            AQ.bind_summary_exact_attempt
            quarantined_identity);
       check_exact_update
         "quarantine terminal exact failure"
         true
         (quarantine_exact
            quarantined_identity
            Rule_types.Exact_flow_execution_failed);
       check_rearm
         "explicit operator action cannot reopen exact quarantine"
         false
         (reserve_retry_exact ~base_path (pending_entry_exn quarantined_id));
       (match AQ.For_testing.get_pending_entry_unchecked ~id:quarantined_id with
        | Some
            { summary_status = Rule_types.Summary_failed _
            ; exact_attempt =
                Rule_types.Exact_bound
                  { status =
                      Rule_types.Exact_quarantined Rule_types.Exact_flow_execution_failed
                  ; _
                  }
            ; _
            } ->
          ()
        | Some _ | None ->
          Alcotest.fail "bulk recovery changed a terminal exact quarantine");
       reject_and_cleanup ~base_path quarantined_id)
;;

let test_summary_owner_retirement_is_atomic_and_owner_scoped () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let pending keeper_name value =
         let id =
           submit
             ~base_path
             ~keeper_name
             ~input:(`String value)
         in
         check_update
           "mark pending"
           true
           (AQ.mark_summary_pending ~id);
         id
       in
       let owner = "retirement-blocked" in
       let bound = pending owner "bound" in
       let sibling = pending owner "sibling" in
       let retirable = pending "retirement-unbound" "retire" in
       check_exact_update
         "bind blocker"
         true
         (run_exact_transition
            AQ.bind_summary_exact_attempt
            (exact_identity ~slot_id:"slot" ~call_id:"call" bound));
       (match
          AQ.retire_summary_owner
            ~base_path
            ~keeper_name:owner
            ~reason:"retired"
        with
        | Error
            (Masc.Keeper_approval_queue_result.Summary_owner_retirement_exact_attempt_unsettled _) ->
          ()
        | Error error ->
          Alcotest.fail
            (Masc.Keeper_approval_queue_result.summary_owner_retirement_error_to_string error)
        | Ok _ -> Alcotest.fail "bound owner retirement succeeded");
       (match AQ.For_testing.get_pending_entry_unchecked ~id:bound with
        | Some
            { summary_status = Rule_types.Summary_pending
            ; exact_attempt = Rule_types.Exact_bound binding
            ; _
            } ->
          Alcotest.(check string)
            "bound call unchanged"
            "call"
            binding.call_id
        | Some _ | None ->
          Alcotest.fail "bound entry changed on failed retirement");
       (match AQ.For_testing.get_pending_entry_unchecked ~id:sibling with
        | Some { summary_status = Rule_types.Summary_pending; _ } -> ()
        | Some _ | None ->
          Alcotest.fail "blocked retirement partially mutated");
       (match
          AQ.retire_summary_owner
            ~base_path
            ~keeper_name:"retirement-unbound"
            ~reason:"retired"
        with
        | Error error ->
          Alcotest.fail
            (Masc.Keeper_approval_queue_result.summary_owner_retirement_error_to_string error)
        | Ok ids ->
          Alcotest.(check (list string))
            "retired ids"
            [ retirable ]
            ids);
       match AQ.For_testing.get_pending_entry_unchecked ~id:retirable with
       | Some
           { summary_status = Rule_types.Summary_failed { reason = "retired" }
           ; _
           } ->
         ()
       | Some _ | None ->
         Alcotest.fail "pending summary was not terminalized")
;;

let suites =
  [ ( "exact attempts"
    , [ Alcotest.test_case
            "exact binding codec validates identity and current causes"
            `Quick
            test_exact_binding_codec_validates_entry_identity
      ; Alcotest.test_case
            "exact binding release and conflicts"
            `Quick
            test_exact_attempt_binding_release_and_conflicts
      ; Alcotest.test_case
            "restart classifies uncertain and released states stably"
            `Quick
            test_restart_classifies_uncertain_and_released_recovery
      ; Alcotest.test_case
            "exact completion is atomic"
            `Quick
            test_exact_attempt_completion_is_atomic
      ; Alcotest.test_case
              "exact bind storage failure is not success"
              `Quick
              test_exact_attempt_bind_storage_failure_is_not_success
      ; Alcotest.test_case
              "exact staged durability converges and rewrites"
              `Quick
              test_exact_attempt_staged_durability_and_idempotent_rewrite
      ; Alcotest.test_case
            "operator recovery skips terminal exact failures"
            `Quick
            test_operator_recovery_skips_terminal_exact_failure
      ; Alcotest.test_case
            "summary owner retirement is atomic and owner scoped"
            `Quick
            test_summary_owner_retirement_is_atomic_and_owner_scoped
      ; Alcotest.test_case
              "exact restart finalization requires fsync"
              `Quick
              test_exact_completed_restart_requires_fsync_confirmation
      ; Alcotest.test_case
            "current snapshot rejects unbound available summary"
            `Quick
            test_current_snapshot_rejects_unbound_available_summary
      ; Alcotest.test_case
            "blocked disposition requires operator rearm before bind"
            `Quick
            test_blocked_disposition_requires_operator_rearm_before_bind
      ; Alcotest.test_case
            "orphaned start reservation reclaims to ready"
            `Quick
            test_orphaned_start_reservation_reclaims_to_ready
      ] )
  ]
