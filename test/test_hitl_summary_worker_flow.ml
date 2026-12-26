open Alcotest
open Test_hitl_summary_worker_fixture

module EO = Agent_core.Exact_output
module F = Exact_output_fixture
module Gate = Masc.Keeper_gate
module Q = Masc.Keeper_approval_queue
module QT = Keeper_approval_queue_rules_types

module Worker = Masc.Hitl_summary_worker

let run_eio_without_context f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  f
    ~sw
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
;;

let visible_after_rename_writer path body =
  match Fs_compat.save_file_atomic path body with
  | Error reason -> failf "visible writer could not replace %s: %s" path reason
  | Ok () ->
    Error
      { Fs_compat.path
      ; stage = Fs_compat.After_rename
      ; exception_ = Failure "injected parent-directory sync failure"
      ; backtrace = Printexc.get_raw_backtrace ()
      }
;;

(* A full disk: the new bytes never reach the path. *)
let full_disk_writer path _body =
  Error
    { Fs_compat.path
    ; stage = Fs_compat.Before_rename
    ; exception_ = Unix.Unix_error (Unix.ENOSPC, "write", path)
    ; backtrace = Printexc.get_raw_backtrace ()
    }
;;

exception Judge_broke

exception Unknown_writer_failure

exception Cancel_after_request_arrived

let unknown_writer _path _body = raise Unknown_writer_failure

let[@inline never] raise_injected_cancellation expected_backtrace payload =
  try raise (Eio.Cancel.Cancelled payload) with
  | Eio.Cancel.Cancelled _ as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    expected_backtrace := Some backtrace;
    Printexc.raise_with_backtrace cancellation backtrace
;;

let check_backtrace_starts_at_origin label expected observed =
  let expected = Printexc.raw_backtrace_to_string expected in
  let observed = Printexc.raw_backtrace_to_string observed in
  check bool label true (Astring.String.is_prefix ~affix:expected observed)
;;

let select_auto_judge_mode base_path =
  match
    Masc.Keeper_gate_mode.set
      (Masc.Workspace.default_config base_path)
      ~actor:"test"
      Masc.Keeper_gate_mode.Auto_judge
  with
  | Ok _ -> ()
  | Error detail -> fail ("failed to select Auto Judge mode: " ^ detail)
;;

let with_hitl_concurrency n f = with_saved_int File_setting.judge_max_concurrent n f

let test_flow_order_completion_and_replay () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-flow" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let first =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       let second =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "deny")))
       in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-first"; base_url = first.base_url }
         ; { id = "hitl-second"; base_url = second.base_url }
         ]
       in
       let snapshot =
         F.resolver_snapshot ~source:"hitl-flow-order" fixtures
       in
       publish_lane [ "hitl-first"; "hitl-second" ] snapshot;
       let entry = pending_entry ~base_path () in
       let prepared = prepare_exn entry in
       check
         (list string)
         "immutable slot order"
         [ "hitl-first"; "hitl-second" ]
         (Worker.For_testing.slot_ids prepared);
       check int "preparing sends nothing" 0 (F.post_count first);
       let delivered = ref None in
       Worker.For_testing.execute_prepared_flow
         ~net
         ~clock
         ~on_summary:(fun summary -> delivered := Some summary)
         prepared
       |> require_executed;
       check int "first candidate posted once" 1 (F.post_count first);
       check int "second candidate not used" 0 (F.post_count second);
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
        | Some
            { exact_attempt =
                QT.Exact_bound
                  { slot_id = "hitl-first"; status = QT.Exact_completed; _ }
            ; summary_status = QT.Summary_available _
            ; _
            } ->
          ()
        | _ -> fail "successful flow did not durably complete its exact binding");
       check bool "validated summary delivered" true (Option.is_some !delivered);
       (* Each slot is its own flow (RFC exact-lane-walks-one-slot-list Q9),
          so a second walk of the same request starts afresh and the durable
          queue refuses its bind: the summary is no longer pending. *)
       (match
          Worker.For_testing.execute_prepared_flow
            ~net
            ~clock
            ~on_summary:(fun _ -> fail "replay delivered a second summary")
            prepared
        with
        | Worker.Exact_rejection_blocked
            (Masc.Keeper_approval_queue_result.Exact_attempt_summary_not_pending id) ->
          check string "the refusal names the judged approval" entry.id id
        | Worker.Exact_rejection_blocked _ | Worker.Executed | Worker.Identity_unbound_blocked ->
          fail "a replayed walk must be refused at its bind");
       check int "replay made no second POST" 1 (F.post_count first))
;;

let test_predispatch_failure_advances_only_to_agent_core_successor () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-flow-failover" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let successor =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "require_human")))
       in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-unreachable"; base_url = "http://127.0.0.1:1" }
         ; { id = "hitl-successor"; base_url = successor.base_url }
         ]
       in
       publish_lane
         [ "hitl-unreachable"; "hitl-successor" ]
         (F.resolver_snapshot ~source:"hitl-flow-failover" fixtures);
       let entry = pending_entry ~base_path () in
       let prepared = prepare_exn entry in
       let transitions = ref [] in
       let bind ~id ~input_hash ~sequence ~slot_id ~call_id ~plan_fingerprint
             ~request_body_sha256 =
         transitions := !transitions @ [ "bind " ^ slot_id ];
         Q.bind_summary_exact_attempt ~id ~input_hash ~sequence ~slot_id ~call_id
           ~plan_fingerprint ~request_body_sha256
       in
       let release_before_dispatch ~id ~input_hash ~sequence ~slot_id ~call_id
             ~plan_fingerprint ~request_body_sha256 =
         transitions := !transitions @ [ "release " ^ slot_id ];
         Q.release_summary_exact_attempt_before_dispatch ~id ~input_hash ~sequence
           ~slot_id ~call_id ~plan_fingerprint ~request_body_sha256
       in
       let capture = Masc.Exact_lane_slot_capture.create () in
       Masc.Exact_lane_slot_capture.with_capture capture (fun () ->
         Worker.For_testing.execute_prepared_flow_with_queue_ops
           ~queue_ops:(Worker.For_testing.make_exact_queue_ops ~bind ~release_before_dispatch ())
           ~net
           ~clock
           ~on_summary:(fun _ -> ())
           prepared)
       |> require_executed;
       check int "the next slot posted once" 1 (F.post_count successor);
       check
         (list string)
         "the failed slot is released before the next slot binds"
         [ "bind hitl-unreachable"; "release hitl-unreachable"; "bind hitl-successor" ]
         !transitions;
       (match Masc.Exact_lane_slot_capture.observations capture with
        | Some
            [ ({ slot_id = "hitl-unreachable"
               ; outcome = Masc.Exact_lane_slot_observation.Execution_failed failure
               ; _
               } : Masc.Exact_lane_slot_observation.t)
            ; { slot_id = "hitl-successor"
              ; outcome = Masc.Exact_lane_slot_observation.Accepted
              ; _
              }
            ] ->
          check bool
            "the failed slot keeps its typed transport failure"
            true
            (Masc.Keeper_exact_walk_failure.of_api_observation failure)
              .non_capacity_execution_failure
        | Some (_ : Masc.Exact_lane_slot_observation.t list) | None ->
          fail
            "the walk must record the failed slot as an execution failure, then \
             the successor's answer");
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id = "hitl-successor"; status = QT.Exact_completed; _ }
           ; _
           } ->
         ()
       | _ -> fail "pre-dispatch failover did not complete the predetermined successor")
;;

let test_cancellation_between_candidates_terminalizes_released_identity () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-between-candidate-cancellation" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let successor =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-cancel-between-unreachable"
           ; base_url = "http://127.0.0.1:1"
           }
         ; { id = "hitl-cancel-between-successor"
           ; base_url = successor.base_url
           }
         ]
       in
       publish_lane
         [ "hitl-cancel-between-unreachable"
         ; "hitl-cancel-between-successor"
         ]
         (F.resolver_snapshot
            ~source:"hitl-between-candidate-cancellation"
            fixtures);
       let entry = pending_entry ~base_path () in
       let bind_calls = ref 0 in
       let expected_backtrace = ref None in
       let payload =
         Failure "injected cancellation before successor bind"
       in
       let bind_writer path body =
         incr bind_calls;
         if !bind_calls = 2
         then raise_injected_cancellation expected_backtrace payload
         else Fs_compat.save_file_atomic_strict_staged path body
       in
       let observed_payload =
         match
           Worker.For_testing.execute_prepared_flow_with_queue_ops
             ~queue_ops:(exact_queue_ops ~bind_writer ())
             ~net
             ~clock
             ~on_summary:(fun _ ->
               fail "between-candidate cancellation delivered a summary")
             (prepare_exn entry)
         with
         | exception Eio.Cancel.Cancelled observed -> observed
         | Worker.Executed
         | Worker.Identity_unbound_blocked
         | Worker.Exact_rejection_blocked _ ->
           fail "between-candidate cancellation did not leave the flow"
       in
       check bool
         "between-candidate cancellation payload is preserved"
         true
         (observed_payload == payload);
       check int "successor bind was attempted exactly once" 2 !bind_calls;
       check int "cancelled successor made no POST" 0 (F.post_count successor);
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id = "hitl-cancel-between-unreachable"
                 ; status = QT.Exact_quarantined QT.Exact_cancellation
                 ; _
                 }
           ; summary_attempt_disposition = QT.Summary_attempt_settled
           ; _
           } ->
         ()
       | _ ->
         fail
           "between-candidate cancellation lost or misclassified the released identity")
;;

let prompt_only_snapshot base_url =
  let contents =
    Printf.sprintf
      "[[providers]]\n\
       capabilities_base = \"models_only\"\n\
       id = \"hitl-incapable-provider\"\n\
       kind = \"openai_compat\"\n\
       base_url = %S\n\
       request_path = \"/v1/chat/completions\"\n\
       auth = \"none\"\n\n\
       [[models]]\n\
       model_id = \"hitl-incapable-model\"\n\
       provider_name = \"hitl-incapable-provider\"\n\
       max_context_tokens = 8192\n\
       max_output_tokens = 1024\n\
       supports_response_format_json = false\n\
       supports_structured_output = false\n\n\
       [[targets]]\n\
       id = \"hitl-incapable\"\n\
       provider_ref = \"hitl-incapable-provider\"\n\
       model_id = \"hitl-incapable-model\"\n\
       connect_timeout_s = 30.0\n\
       body_timeout_s = %.6g\n"
      base_url
      F.fixture_post_body_timeout_seconds
  in

  match
    EO.load_resolver_snapshot
      ~catalog:(EO.Full_replacement { source = "hitl-incapable"; contents })
      ()
  with
  | Ok snapshot -> snapshot
  | Error _ -> fail "incapable resolver snapshot did not load"
;;

let test_json_syntax_candidate_is_admitted_without_structured_capability () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-prompt-only" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       publish_lane
         [ "hitl-incapable" ]
         (prompt_only_snapshot "http://127.0.0.1:1");
       let entry = pending_entry ~base_path () in
       let prepared = prepare_exn entry in
       check
         (list string)
         "prompt-only topology remains frozen"
         [ "hitl-incapable" ]
         (Worker.For_testing.slot_ids prepared);
       (match
          Worker.For_testing.execute_prepared_flow
            ~net
            ~clock
            ~on_summary:(fun _ -> fail "prompt-only candidate delivered a summary")
            prepared
        with
        | Worker.Executed -> ()
        | Worker.Identity_unbound_blocked ->
          fail "prompt-only candidate lost its exact-attempt identity"
        | Worker.Exact_rejection_blocked _ ->
          fail "prompt-only candidate was rejected before its attempt ran");
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id
                 ; status = QT.Exact_quarantined QT.Exact_flow_execution_failed
                 ; _
                 }
           ; summary_status = QT.Summary_failed _
           ; summary_attempt_disposition = QT.Summary_attempt_settled
           ; _
           } ->
         check string "execution bound the admitted candidate" "hitl-incapable" slot_id
       | _ -> fail "prompt-only execution did not settle its failed exact attempt")
;;

let test_visible_bind_blocks_dispatch () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-visible-bind" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-visible-bind" ]
         (F.resolver_snapshot
            ~source:"hitl-visible-bind"
            [ { id = "hitl-visible-bind"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:
           (exact_queue_ops ~bind_writer:visible_after_rename_writer ())
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "unconfirmed bind delivered a summary")
         (prepare_exn entry)
       |> require_executed;
       check int "unconfirmed bind forbids POST" 0 (F.post_count server);
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { status =
                     QT.Exact_quarantined QT.Exact_terminal_persistence_failure
                 ; _
                 }
           ; _
           } ->
         ()
       | _ -> fail "unconfirmed bind was not terminally quarantined")
;;

let test_visible_advance_blocks_successor () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-visible-advance" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let successor =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-advance-unreachable"; base_url = "http://127.0.0.1:1" }
         ; { id = "hitl-advance-successor"; base_url = successor.base_url }
         ]
       in
       publish_lane
         [ "hitl-advance-unreachable"; "hitl-advance-successor" ]
         (F.resolver_snapshot ~source:"hitl-visible-advance" fixtures);
       let entry = pending_entry ~base_path () in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:
           (exact_queue_ops ~release_writer:visible_after_rename_writer ())
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "unconfirmed release advanced the flow")
         (prepare_exn entry)
       |> require_executed;
       check int "unconfirmed release forbids successor POST" 0 (F.post_count successor);
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { status =
                     QT.Exact_quarantined QT.Exact_terminal_persistence_failure
                 ; _
                 }
           ; _
           } ->
         ()
       | _ -> fail "unconfirmed release was not terminally quarantined")
;;

let test_visible_completion_blocks_gate_delivery () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-visible-completion" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-visible-completion" ]
         (F.resolver_snapshot
            ~source:"hitl-visible-completion"
            [ { id = "hitl-visible-completion"; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let entry = pending_entry ~base_path () in
       let successor = pending_entry ~input_tag:"successor" ~base_path () in
       let delivered = ref false in
       (match
          Worker.For_testing.execute_prepared_flow_with_queue_ops
            ~queue_ops:
              (exact_queue_ops ~complete_writer:visible_after_rename_writer ())
            ~net
            ~clock
            ~on_summary:(fun _ -> delivered := true)
            (prepare_exn entry)
          |> require_executed
        with
        | exception Worker.Exact_terminalization_persistence_failed _ -> ()
        | () -> fail "visible completion did not signal persistence uncertainty");
       check int "provider completed once" 1 (F.post_count server);
       check bool "unconfirmed completion forbids Gate delivery" false !delivered;
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound { status = QT.Exact_completed; _ }
           ; summary_status = QT.Summary_available _
           ; _
           } ->
         ()
       | _ -> fail "visible completion did not retain recoverable completed state");
       install_queue base_path;
       let recovery = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "restart finalizes only the uncertain oldest entry"
         [ entry.id ]
         recovery.finalized_ids;
       check
         (list string)
         "restart does not cross the finalization barrier"
         []
         recovery.started_ids;
       check int "restart did not dispatch successor" 1 (F.post_count server);
       (match Q.For_testing.get_pending_entry_unchecked ~id:successor.id with
        | Some
            { exact_attempt = QT.Exact_unbound
            ; summary_status = QT.Summary_pending
            ; _
            } ->
          ()
        | _ -> fail "restart skipped the oldest finalization barrier"))
;;

let test_completion_identity_conflict_stays_deterministic () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-completion-identity-conflict" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-completion-identity-conflict" ]
         (F.resolver_snapshot
            ~source:"hitl-completion-identity-conflict"
            [ { id = "hitl-completion-identity-conflict"
              ; base_url = server.base_url
              }
            ]);
       let entry = pending_entry ~base_path () in
       let replacement_call_id = "replacement-call" in
       let replace_bound_identity () =
         match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
         | Some { exact_attempt = QT.Exact_bound binding; _ } ->
           let transition_exn operation = function
             | Ok { Masc.Keeper_approval_queue_result.write_outcome = Masc.Keeper_approval_queue_result.Fsync_completed; _ } -> ()
             | Ok { Masc.Keeper_approval_queue_result.write_outcome = Masc.Keeper_approval_queue_result.Visible_sync_unconfirmed detail; _ } ->
               failf "%s was not durable: %s" operation detail
             | Error error ->
               failf
                 "%s failed: %s"
                 operation
                 (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
           in
           Q.release_summary_exact_attempt_before_dispatch
             ~id:entry.id
             ~input_hash:entry.input_hash
             ~sequence:entry.sequence
             ~slot_id:binding.slot_id
             ~call_id:binding.call_id
             ~plan_fingerprint:binding.plan_fingerprint
             ~request_body_sha256:binding.request_body_sha256
           |> transition_exn "release original identity";
           Q.bind_summary_exact_attempt
             ~id:entry.id
             ~input_hash:entry.input_hash
             ~sequence:entry.sequence
             ~slot_id:"replacement-slot"
             ~call_id:replacement_call_id
             ~plan_fingerprint:(String.make 64 'a')
             ~request_body_sha256:(String.make 64 'b')
           |> transition_exn "bind replacement identity"
         | Some { exact_attempt = QT.Exact_unbound; _ } ->
           fail "after_bind observed an unbound exact attempt"
         | None -> fail "after_bind lost the pending approval"
       in
       let delivered = ref false in
       (match
          Worker.For_testing.execute_prepared_flow_with_queue_ops
            ~queue_ops:
              (exact_queue_ops ~after_bind:replace_bound_identity ())
            ~net
            ~clock
            ~on_summary:(fun _ -> delivered := true)
            (prepare_exn entry)
        with
        | Worker.Exact_rejection_blocked
            (Masc.Keeper_approval_queue_result.Exact_attempt_identity_conflict binding) ->
          check string
            "typed replacement identity survives"
            replacement_call_id
            binding.call_id
        | Worker.Exact_rejection_blocked rejection ->
          failf
            "wrong deterministic rejection: %s"
            (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string
               (Masc.Keeper_approval_queue_result.Exact_attempt_rejected rejection))
        | Worker.Executed ->
          fail "deterministic completion conflict reported success"
        | Worker.Identity_unbound_blocked ->
          fail "deterministic completion conflict lost its bound identity");
       check bool "rejected completion delivered no summary" false !delivered;
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound { call_id; status = QT.Exact_dispatch_uncertain; _ }
           ; summary_status = QT.Summary_pending
           ; summary_attempt_disposition = QT.Summary_attempt_in_flight
           ; _
           } ->
         check string
           "deterministic conflict retained replacement identity"
           replacement_call_id
           call_id
       | _ ->
         fail "deterministic completion conflict mutated durable uncertainty state")
;;

let test_flow_execution_failure_quarantines_and_allows_successor () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-flow-failure" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let failed = F.start_server ~sw ~net ~clock F.Abort_after_request in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-flow-failed"; base_url = failed.base_url } ]
       in
       publish_lane
         [ "hitl-flow-failed" ]
         (F.resolver_snapshot ~source:"hitl-flow-failure" fixtures);
       select_auto_judge_mode base_path;
       let entry = pending_entry ~input_tag:"failed" ~base_path () in
       let successor = pending_entry ~input_tag:"successor" ~base_path () in
       Worker.For_testing.execute_prepared_flow
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "flow execution failure delivered a summary")
         (prepare_exn entry)
       |> require_executed;
       check int "failed candidate dispatched once" 1 (F.post_count failed);
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
        | Some
            { input_hash
            ; sequence
            ; summary_status = QT.Summary_failed { reason }
            ; exact_attempt =
                QT.Exact_bound
                  { slot_id
                  ; call_id
                  ; plan_fingerprint
                  ; request_body_sha256
                  ; status = QT.Exact_quarantined QT.Exact_flow_execution_failed
                  ; _
                  }
            ; _
            } ->
          check
            string
            "terminal summary reason"
            "Auto Judge exact attempt quarantined: flow_execution_failed"
            reason;
          check string "quarantine input identity" entry.input_hash input_hash;
          check int "quarantine sequence identity" entry.sequence sequence;
          check string "quarantine opaque slot identity" "hitl-flow-failed" slot_id;
          check bool "quarantine call identity" true (String.length call_id > 0);
          check bool
            "quarantine plan identity"
            true
            (String.length plan_fingerprint > 0);
          check bool
            "quarantine request identity"
            true
            (String.length request_body_sha256 > 0)
        | _ -> fail "flow execution failure was not terminally quarantined");
       let successor_server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-flow-successor" ]
         (F.resolver_snapshot
            ~source:"hitl-flow-successor"
            [ { id = "hitl-flow-successor"
              ; base_url = successor_server.base_url
              }
            ]);
       let resumed = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "quarantined entry does not stall a later owner entry"
         [ successor.id ]
         resumed.started_ids;
       F.await_first_request successor_server;
       check int "failed entry dispatched once" 1 (F.post_count failed);
       check int
         "successor dispatches once"
         1
         (F.post_count successor_server))
;;

let test_manual_resolution_race_is_conclusive () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-manual-resolution-race" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let in_flight_entry : QT.pending_approval option ref = ref None in
       let server =
         F.start_server
           ~on_request_before_reply:(fun () ->
             match !in_flight_entry with
             | None -> fail "manual resolution raced before entry publication"
             | Some entry ->
               (match
                  Q.resolve_with_policy
                    ~base_path
                    ~id:entry.id
                    ~decision:(QT.Decision.Reject "manual operator resolution")
                    ~source:QT.Human_operator
                    ()
                with
                | Ok _ -> ()
                | Error error -> fail (Q.resolve_error_to_string error)))
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-manual-resolution-race" ]
         (F.resolver_snapshot
            ~source:"hitl-manual-resolution-race"
            [ { id = "hitl-manual-resolution-race"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       in_flight_entry := Some entry;
       let delivered = ref false in
       let finish_outcome = ref None in
       (match
          Worker.For_testing.spawn_with_queue_ops
            ~queue_ops:(exact_queue_ops ())
            ~sw
            ~entry
            ~on_summary:(fun _ -> delivered := true)
            ~on_finish:(fun outcome -> finish_outcome := Some outcome)
            ()
        with
        | Ok Worker.Worker_forked -> ()
        | Error detail -> fail detail);
       await_condition
         ~clock
         ~failure:"manual resolution race did not finish"
         (fun () -> Option.is_some !finish_outcome);
       check int "in-flight request dispatched exactly once" 1 (F.post_count server);
       check bool "late Auto Judge summary was not delivered" false !delivered;
       check bool
         "manual resolution is conclusive for owner cleanup"
         true
         (match !finish_outcome with
           | Some Worker.Conclusive_terminalization -> true
           | Some Worker.Terminalization_persistence_uncertain
           | Some Worker.Terminalization_identity_unbound
           | Some Worker.Terminalization_rejected
           | None -> false);
       check bool
         "manually resolved source left pending queue"
         true
         (Option.is_none (Q.For_testing.get_pending_entry_unchecked ~id:entry.id)))
;;

let test_cancellation_after_dispatch_is_terminal () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-cancellation" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Delay_then_reply
              (60.0, F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-cancelled" ]
         (F.resolver_snapshot
            ~source:"hitl-cancellation"
            [ { id = "hitl-cancelled"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       (match
          Eio.Fiber.first
            (fun () ->
               Worker.For_testing.execute_prepared_flow
                 ~net
                 ~clock
                 ~on_summary:(fun _ -> fail "cancelled flow delivered a summary")
                 (prepare_exn entry)
               |> require_executed)
            (fun () ->
               F.await_first_request server;
               raise Cancel_after_request_arrived)
        with
        | exception Cancel_after_request_arrived -> ()
        | () -> fail "cancellation trigger did not win");
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
        | Some
            { exact_attempt =
                QT.Exact_bound
                  { status = QT.Exact_quarantined QT.Exact_cancellation; _ }
            ; _
            } ->
          ()
        | _ -> fail "post-dispatch cancellation was not terminally quarantined");
       (* Boot recovery leaves this row alone. A cancelled judgment reached
          no verdict and nothing re-runs one: [reserve_summary_attempt_retry]
          has no arm for a bound quarantined row. The row stays pending and
          an operator decides it. *)
       install_queue base_path;
       let recovery = Gate.resume_persisted_auto_judges ~base_path in
       check int "boot recovery does not request the cancelled row" 0 recovery.requested;
       check (list string) "and starts no worker for it" [] recovery.started_ids;
       check bool
         "nor reports it skipped"
         false
         (List.mem entry.id recovery.skipped_ids);
       check int "and records no failure" 0 (List.length recovery.failures))
;;

let test_spawn_preserves_cancellation_origin_backtrace () =
  let previous_backtrace_status = Printexc.backtrace_status () in
  Fun.protect
    ~finally:(fun () -> Printexc.record_backtrace previous_backtrace_status)
    (fun () ->
       Printexc.record_backtrace true;
       run_eio @@ fun ~sw ~net ~clock ->
       with_temp_dir "hitl-cancellation-backtrace" @@ fun base_path ->
       Fun.protect
         ~finally:Q.For_testing.reset_runtime_state
         (fun () ->
            install_queue base_path;
            Prompt_registry.set_markdown_dir
              (Masc_test_deps.source_path "config/prompts");
            let server =
              F.start_server
                ~sw
                ~net
                ~clock
                (F.Reply (F.openai_response (judgment_json "approve")))
            in
            publish_lane
              [ "hitl-cancellation-backtrace" ]
              (F.resolver_snapshot
                 ~source:"hitl-cancellation-backtrace"
                 [ { id = "hitl-cancellation-backtrace"
                   ; base_url = server.base_url
                   }
                 ]);
            let entry = pending_entry ~base_path () in
            let expected_backtrace = ref None in
            let finish_outcome = ref None in
            let payload = Failure "injected HITL cancellation origin" in
            let bind_writer _path _body =
              raise_injected_cancellation expected_backtrace payload
            in
            let observed_payload, observed_backtrace =
              match
                Eio.Switch.run
                @@ fun worker_sw ->
                match
                  Worker.For_testing.spawn_with_queue_ops
                    ~queue_ops:(exact_queue_ops ~bind_writer ())
                    ~sw:worker_sw
                    ~entry
                    ~on_summary:(fun _ ->
                      fail "cancelled worker delivered a summary")
                    ~on_finish:(fun outcome -> finish_outcome := Some outcome)
                    ()
                with
                | Ok Worker.Worker_forked -> ()
                | Error detail -> fail detail
              with
              | exception Eio.Cancel.Cancelled observed_payload ->
                observed_payload, Printexc.get_raw_backtrace ()
              | () -> fail "injected cancellation did not leave the worker"
            in
            check bool
              "cancellation payload identity is preserved"
              true
              (observed_payload == payload);
            let expected_backtrace =
              match !expected_backtrace with
              | Some backtrace -> backtrace
              | None -> fail "injected cancellation origin was not captured"
            in
            check_backtrace_starts_at_origin
              "cancellation origin raw backtrace is preserved"
              expected_backtrace
              observed_backtrace;
            check bool
              "pre-bind cancellation reports identity-unbound"
               true
               (match !finish_outcome with
                | Some Worker.Terminalization_identity_unbound -> true
                | Some Worker.Conclusive_terminalization
                | Some Worker.Terminalization_persistence_uncertain
                | Some Worker.Terminalization_rejected
                | None -> false);
            check int
              "cancelled before-dispatch callback made no request"
              0
              (F.post_count server)))
;;

let test_prebind_cancellation_withholds_production_gate_drain () =
  let previous_backtrace_status = Printexc.backtrace_status () in
  Fun.protect
    ~finally:(fun () -> Printexc.record_backtrace previous_backtrace_status)
    (fun () ->
       Printexc.record_backtrace true;
       run_eio @@ fun ~sw ~net ~clock ->
       with_temp_dir "hitl-prebind-cancellation-gate" @@ fun base_path ->
       Fun.protect
         ~finally:Q.For_testing.reset_runtime_state
         (fun () ->
            install_queue base_path;
            Prompt_registry.set_markdown_dir
              (Masc_test_deps.source_path "config/prompts");
            let server =
              F.start_server
                ~sw
                ~net
                ~clock
                (F.Reply (F.openai_response (judgment_json "approve")))
            in
            publish_lane
              [ "hitl-prebind-cancellation-gate" ]
              (F.resolver_snapshot
                 ~source:"hitl-prebind-cancellation-gate"
                 [ { id = "hitl-prebind-cancellation-gate"
                   ; base_url = server.base_url
                   }
                 ]);
            select_auto_judge_mode base_path;
            let cancelled =
              pending_entry ~input_tag:"cancelled" ~base_path ()
            in
            let successor =
              pending_entry ~input_tag:"successor" ~base_path ()
            in
            let bind_calls = ref 0 in
            let expected_backtrace = ref None in
            let payload =
              Failure "injected Gate pre-bind cancellation origin"
            in
            let observed_payload, observed_backtrace =
              match
                Eio.Switch.run
                @@ fun worker_sw ->
                (* Keep the fixture's server root context alive for the
                   successor drain. Only the injected worker belongs to this
                   failing supervision scope; reinstalling the global context
                   also forks its dispatch daemon into that scope. *)
                match
                  Gate.For_testing.spawn_auto_judge_entry_with_worker
                    ~spawn_worker:
                      (fun ~sw:_ ~entry ~on_summary ~on_finish () ->
                         Worker.For_testing.spawn_with_queue_ops
                           ~queue_ops:
                             (exact_queue_ops
                                ~bind_writer:(fun _path _body ->
                                  incr bind_calls;
                                  raise_injected_cancellation
                                    expected_backtrace
                                    payload)
                                ())
                           ~sw:worker_sw
                           ~entry
                           ~on_summary
                           ~on_finish
                           ())
                    cancelled
                with
                | Ok true -> ()
                | Ok false -> fail "production Gate did not claim oldest work"
                | Error detail -> fail detail
              with
              | exception Eio.Cancel.Cancelled observed_payload ->
                observed_payload, Printexc.get_raw_backtrace ()
              | () -> fail "Gate worker cancellation did not reach its supervisor"
            in
            check bool
              "Gate cancellation payload identity is preserved"
              true
              (observed_payload == payload);
            let expected_backtrace =
              match !expected_backtrace with
              | Some backtrace -> backtrace
              | None -> fail "Gate cancellation origin was not captured"
            in
            check_backtrace_starts_at_origin
              "Gate cancellation raw backtrace is preserved"
              expected_backtrace
              observed_backtrace;
            check int "Gate invokes the cancelled bind exactly once" 1 !bind_calls;
            check int
              "pre-bind Gate cancellation performs no provider POST"
              0
              (F.post_count server);
            (match Q.For_testing.get_pending_entry_unchecked ~id:cancelled.id with
             | Some
                 { exact_attempt = QT.Exact_unbound
                 ; summary_status = QT.Summary_pending
                 ; summary_attempt_disposition =
                     QT.Summary_attempt_identity_unbound
                 ; _
                 } ->
               ()
             | _ -> fail "Gate drained or mutated the cancelled pending entry");
            match Q.For_testing.get_pending_entry_unchecked ~id:successor.id with
            | Some
                { exact_attempt = QT.Exact_unbound
                ; summary_status = QT.Summary_pending
                ; summary_attempt_disposition = QT.Summary_attempt_ready
                ; _
                } ->
              ()
            | _ -> fail "Gate drained or dispatched successor work"))
;;

let test_bound_cancellation_cleanup_uncertainty_preserves_origin () =
  let previous_backtrace_status = Printexc.backtrace_status () in
  Fun.protect
    ~finally:(fun () -> Printexc.record_backtrace previous_backtrace_status)
    (fun () ->
       Printexc.record_backtrace true;
       run_eio @@ fun ~sw ~net ~clock ->
       with_temp_dir "hitl-bound-cancellation-uncertain" @@ fun base_path ->
       Fun.protect
         ~finally:Q.For_testing.reset_runtime_state
         (fun () ->
            install_queue base_path;
            Prompt_registry.set_markdown_dir
              (Masc_test_deps.source_path "config/prompts");
            let server =
              F.start_server
                ~sw
                ~net
                ~clock
                (F.Reply (F.openai_response (judgment_json "approve")))
            in
            publish_lane
              [ "hitl-bound-cancellation-uncertain" ]
              (F.resolver_snapshot
                 ~source:"hitl-bound-cancellation-uncertain"
                 [ { id = "hitl-bound-cancellation-uncertain"
                   ; base_url = server.base_url
                   }
                 ]);
            let entry = pending_entry ~base_path () in
            let expected_backtrace = ref None in
            let finish_outcome = ref None in
            let payload =
              Failure "injected bound HITL cancellation origin"
            in
            let observed_payload, observed_backtrace =
              match
                Eio.Switch.run
                @@ fun worker_sw ->
                match
                  Worker.For_testing.spawn_with_queue_ops
                    ~queue_ops:
                      (exact_queue_ops
                         ~quarantine_writer:unknown_writer
                         ~after_bind:(fun () ->
                           raise_injected_cancellation
                             expected_backtrace
                             payload)
                         ())
                    ~sw:worker_sw
                    ~entry
                    ~on_summary:(fun _ ->
                      fail "cancelled worker delivered a summary")
                    ~on_finish:(fun outcome -> finish_outcome := Some outcome)
                    ()
                with
                | Ok Worker.Worker_forked -> ()
                | Error detail -> fail detail
              with
              | exception Eio.Cancel.Cancelled observed_payload ->
                observed_payload, Printexc.get_raw_backtrace ()
              | () -> fail "injected cancellation did not leave the worker"
            in
            check bool
              "bound cancellation payload identity is preserved"
              true
              (observed_payload == payload);
            let expected_backtrace =
              match !expected_backtrace with
              | Some backtrace -> backtrace
              | None -> fail "bound cancellation origin was not captured"
            in
            check_backtrace_starts_at_origin
              "bound cancellation raw backtrace is preserved"
              expected_backtrace
              observed_backtrace;
            check bool
              "failed bound cleanup reports persistence uncertainty"
              true
               (match !finish_outcome with
                | Some Worker.Terminalization_persistence_uncertain -> true
                | Some Worker.Conclusive_terminalization
                | Some Worker.Terminalization_identity_unbound
                | Some Worker.Terminalization_rejected
                | None -> false);
            check int
              "cancellation before dispatch performs no provider POST"
              0
              (F.post_count server);
            match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
            | Some
                { exact_attempt = QT.Exact_bound _
                ; summary_status = QT.Summary_pending
                ; _
                } ->
              ()
            | _ ->
              fail
                "failed cancellation cleanup did not preserve the durable binding"))
;;

let test_pre_worker_start_failure_preserves_unbound_pending () =
  run_eio @@ fun ~sw:_ ~net:_ ~clock:_ ->
  with_temp_dir "hitl-pre-worker-start-failure" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       select_auto_judge_mode base_path;
       let entry = pending_entry ~base_path () in
       (match
          Gate.For_testing.spawn_auto_judge_entry_with_worker
            ~spawn_worker:
              (fun ~sw:_ ~entry:_ ~on_summary:_ ~on_finish:_ () ->
                 Error "no usable exact-output lane slots")
            entry
        with
        | Error detail ->
          check
            string
            "pre-worker failure is returned"
            "no usable exact-output lane slots"
            detail
        | Ok _ -> fail "pre-worker failure was reported as a successful start");
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt = QT.Exact_unbound
           ; summary_status = QT.Summary_pending
           ; summary_attempt_disposition =
               QT.Summary_attempt_pre_worker_unavailable
                 { reason_code =
                     QT.Summary_pre_worker_auto_judge_unavailable
                 ; operator_detail = "no usable exact-output lane slots"
                 }
           ; _
           } ->
         ()
       | _ -> fail "pre-worker failure lost its durable typed reason");
       ())
;;

let test_detached_worker_start_survives_keeper_turn_stop () =
  run_eio @@ fun ~sw:_ ~net:_ ~clock:_ ->
  with_temp_dir "hitl-detached-worker-start" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       select_auto_judge_mode base_path;
       let entry = pending_entry ~base_path () in
       let worker_entered, resolve_worker_entered = Eio.Promise.create () in
       let allow_worker_finish, resolve_allow_worker_finish = Eio.Promise.create () in
       let worker_finished, resolve_worker_finished = Eio.Promise.create () in
       let keeper_turn_stopped =
         match
           Eio.Switch.run
           @@ fun turn_sw ->
           Eio_context.with_turn_switch turn_sw
           @@ fun () ->
           (match
              Gate.For_testing.spawn_auto_judge_entry_with_detached_worker
                ~spawn_worker:
                  (fun ~sw:_ ~entry:_ ~on_summary:_ ~on_finish () ->
                     Eio.Promise.resolve resolve_worker_entered ();
                     Eio.Promise.await allow_worker_finish;
                     on_finish Worker.Terminalization_identity_unbound;
                     Eio.Promise.resolve resolve_worker_finished ();
                     Ok Worker.Worker_forked)
                entry
            with
            | Ok true -> ()
            | Ok false -> fail "detached Gate worker did not acquire the entry"
            | Error detail -> fail detail);
           Eio.Switch.fail
             turn_sw
             Masc.Keeper_owner_signals.Stop_active_child
         with
         | exception Masc.Keeper_owner_signals.Stop_active_child -> true
         | exception
             Eio.Cancel.Cancelled Masc.Keeper_owner_signals.Stop_active_child ->
           true
         | () -> false
       in
       check bool "Keeper turn received its stop signal" true keeper_turn_stopped;
       Eio.Promise.await worker_entered;
       Eio.Promise.resolve resolve_allow_worker_finish ();
       Eio.Promise.await worker_finished;
       check
         (list string)
         "server-root worker released the owner after the stopped turn"
         []
         (Gate.For_testing.active_auto_judges_for_owner
            ~base_path
            ~keeper_name:entry.keeper_name))
;;

(* The judge runs in a fiber of the server's switch, here [judge_sw]. An
   exception that escapes the fiber ends that switch, and with it the server:
   [Eio.Switch.run] raises it here and the case fails. A judgment that is not
   saved ends with its own approval instead. The owner's next approval keeps
   waiting and the owner's claim is given back. [inspect] reads what the
   approval was left with. *)
let unsaved_judgment_ends_with_its_approval ~label ~queue_ops ~inspect =
  run_eio_without_context @@ fun ~sw ~net ~clock ~mono_clock ->
  with_temp_dir label @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       (* Keep one slot so the successor cannot legitimately start in
          parallel. *)
       with_hitl_concurrency 1 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ label ]
         (F.resolver_snapshot
            ~source:label
            [ { id = label; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let unsaved = pending_entry ~input_tag:"unsaved" ~base_path () in
       let successor = pending_entry ~input_tag:"successor" ~base_path () in
       let ended, resolve_ended = Eio.Promise.create () in
       Eio.Switch.run (fun judge_sw ->
         Eio_context.with_test_env ~net ~clock ~mono_clock ~sw:judge_sw
         @@ fun () ->
         (match
            Gate.For_testing.spawn_auto_judge_entry_with_worker
              ~spawn_worker:
                (fun ~sw ~entry ~on_summary ~on_finish () ->
                   Worker.For_testing.spawn_with_queue_ops
                     ~queue_ops
                     ~sw
                     ~entry
                     ~on_summary
                     ~on_finish:(fun outcome ->
                       on_finish outcome;
                       Eio.Promise.resolve resolve_ended outcome)
                     ())
              unsaved
          with
          | Ok true -> ()
          | Ok false -> fail "production Gate chain did not claim oldest work"
          | Error detail -> fail detail);
         match
           F.await_within_fixture_budget
             ~clock
             ~failure:"the judge did not end"
             ended
         with
         | Worker.Terminalization_persistence_uncertain -> ()
         | Worker.Conclusive_terminalization
         | Worker.Terminalization_identity_unbound
         | Worker.Terminalization_rejected ->
           fail "an unsaved judgment ended as another outcome");
       check int "only the unsaved entry dispatched" 1 (F.post_count server);
       (match Q.For_testing.get_pending_entry_unchecked ~id:successor.id with
        | Some
            { exact_attempt = QT.Exact_unbound
            ; summary_status = QT.Summary_pending
            ; _
            } ->
          ()
        | _ -> fail "an unsaved judgment started the owner's next approval");
       check bool
         "the owner's claim is given back"
         true
         (Gate.For_testing.claim_auto_judge successor);
       Gate.For_testing.release_auto_judge successor;
       inspect ~base_path ~id:unsaved.id)
;;

let test_visible_uncertainty_withholds_production_drain () =
  unsaved_judgment_ends_with_its_approval
    ~label:"hitl-uncertain-lifecycle"
    ~queue_ops:(exact_queue_ops ~complete_writer:visible_after_rename_writer ())
    ~inspect:(fun ~base_path:_ ~id ->
      match Q.For_testing.get_pending_entry_unchecked ~id with
      | Some
          { exact_attempt = QT.Exact_bound { status = QT.Exact_completed; _ }
          ; summary_status = QT.Summary_available _
          ; summary_attempt_disposition =
              QT.Summary_attempt_persistence_uncertain
          ; _
          } ->
        ()
      | _ -> fail "uncertain completion did not remain durably visible")
;;

(* The mark cannot be written either, and the store closes, as after any other
   write it refuses. The next start leaves the approval to a person. *)
let test_a_full_disk_leaves_the_approval_to_the_next_start () =
  unsaved_judgment_ends_with_its_approval
    ~label:"hitl-full-disk"
    ~queue_ops:(exact_queue_ops ~complete_writer:full_disk_writer ())
    ~inspect:(fun ~base_path ~id ->
      (match Q.list_pending_entries_for_workspace ~base_path with
       | Error _ -> ()
       | Ok _ -> fail "the approval store stayed open after a write it refused");
      install_queue base_path;
      match Q.For_testing.get_pending_entry_unchecked ~id with
      | Some
          { exact_attempt =
              QT.Exact_bound { status = QT.Exact_restart_quarantined; _ }
          ; summary_status = QT.Summary_pending
          ; summary_attempt_disposition =
              QT.Summary_attempt_persistence_uncertain
          ; _
          } ->
        ()
      | _ -> fail "the next start did not leave the approval to a person")
;;

(* The judge breaks when it saves its judgment and again when it cleans up. No
   start sorts the approval out while the server goes on, so it is marked. *)
let test_a_judge_that_raises_leaves_its_approval_marked () =
  let queue_ops =
    Worker.For_testing.make_exact_queue_ops
      ~complete:
        (fun ~id:_ ~input_hash:_ ~sequence:_ ~slot_id:_ ~call_id:_
             ~plan_fingerprint:_ ~request_body_sha256:_ ~summary:_ ->
           raise Judge_broke)
      ~quarantine:
        (fun ~id:_ ~input_hash:_ ~sequence:_ ~slot_id:_ ~call_id:_
             ~plan_fingerprint:_ ~request_body_sha256:_ ~cause:_ ->
           raise Judge_broke)
      ()
  in
  unsaved_judgment_ends_with_its_approval
    ~label:"hitl-raising-judge"
    ~queue_ops
    ~inspect:(fun ~base_path:_ ~id ->
      match Q.For_testing.get_pending_entry_unchecked ~id with
      | Some
          { exact_attempt =
              QT.Exact_bound { status = QT.Exact_dispatch_uncertain; _ }
          ; summary_attempt_disposition =
              QT.Summary_attempt_persistence_uncertain
          ; _
          } ->
        ()
      | _ -> fail "an approval without a judge says that it is being judged")
;;

let test_same_owner_workers_run_in_parallel_with_bound () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-owner-fifo-drain" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       with_hitl_concurrency 2 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let release_first, resolve_release_first = Eio.Promise.create () in
       let server =
         F.start_server
           ~on_request_before_reply:(fun () -> Eio.Promise.await release_first)
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-owner-fifo-drain" ]
         (F.resolver_snapshot
            ~source:"hitl-owner-fifo-drain"
            [ { id = "hitl-owner-fifo-drain"; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let first =
         pending_entry
           ~input_tag:"first"
           ~include_request_context:false
           ~base_path
           ()
       in
       let second = pending_entry ~input_tag:"second" ~base_path () in
       check
         (option yojson)
         "FIFO head reproduces absent causal context"
         None
         first.request_context;
       let initial = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "production recovery fills both same-owner worker slots in queue order"
         [ first.id; second.id ]
         initial.started_ids;
       F.await_first_request server;
       let concurrent = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "concurrent recovery cannot overfill the owner bound"
         []
         concurrent.started_ids;
       await_condition
         ~clock
         ~failure:"second same-owner worker did not reach the provider concurrently"
         (fun () -> F.post_count server = 2);
       check int
         "both same-owner requests arrive before the first response is released"
         2
         (F.post_count server);
       check
         (list string)
         "both worker identities remain independently claimed"
         (List.sort String.compare [ first.id; second.id ])
         (Gate.For_testing.active_auto_judges_for_owner
            ~base_path
            ~keeper_name:first.keeper_name);
       ignore (Eio.Promise.try_resolve resolve_release_first ());
       await_condition
         ~clock
         ~failure:"parallel same-owner workers did not complete"
         (fun () ->
            Option.is_none (Q.For_testing.get_pending_entry_unchecked ~id:first.id)
            && Option.is_none
                 (Q.For_testing.get_pending_entry_unchecked ~id:second.id));
       check int
         "each owner entry dispatches exactly once"
         2
         (F.post_count server))
;;

let test_concurrent_owner_recovery_drains_only_completed_owner () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-concurrent-owner-drain" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       with_hitl_concurrency 1 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let first_arrived, resolve_first_arrived = Eio.Promise.create () in
       let second_arrived, resolve_second_arrived = Eio.Promise.create () in
       let release_first, resolve_release_first = Eio.Promise.create () in
       let release_second, resolve_release_second = Eio.Promise.create () in
       let response = F.openai_response (judgment_json "approve") in
       let server =
         F.start_server ~sw ~net ~clock
           (F.Reply_with (fun index _body ->
              (match index with
               | 0 ->
                 Eio.Promise.resolve resolve_first_arrived ();
                 Eio.Promise.await release_first
               | 1 ->
                 Eio.Promise.resolve resolve_second_arrived ();
                 Eio.Promise.await release_second
               | _ -> ());
              `OK, response))
       in
       publish_lane
         [ "hitl-concurrent-owner-drain" ]
         (F.resolver_snapshot
            ~source:"hitl-concurrent-owner-drain"
            [ { id = "hitl-concurrent-owner-drain"; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let first_a =
         pending_entry ~keeper_name:"owner-a" ~input_tag:"a-first" ~base_path ()
       in
       let next_a =
         pending_entry ~keeper_name:"owner-a" ~input_tag:"a-next" ~base_path ()
       in
       let first_b =
         pending_entry ~keeper_name:"owner-b" ~input_tag:"b-first" ~base_path ()
       in
       let next_b =
         pending_entry ~keeper_name:"owner-b" ~input_tag:"b-next" ~base_path ()
       in
       let start_sweeps, resolve_start_sweeps = Eio.Promise.create () in
       let launch_sweep () =
         let ready, resolve_ready = Eio.Promise.create () in
         let finished, resolve_finished = Eio.Promise.create () in
         Eio.Fiber.fork ~sw (fun () ->
           Eio.Promise.resolve resolve_ready ();
           Eio.Promise.await start_sweeps;
           Eio.Promise.resolve resolve_finished
             (Gate.resume_persisted_auto_judges ~base_path));
         ready, finished
       in
       let ready_a, sweep_a = launch_sweep () in
       let ready_b, sweep_b = launch_sweep () in
       let await ~failure promise =
         F.await_within_fixture_budget ~clock ~failure promise
       in
       await ~failure:"first recovery fiber did not reach the start barrier" ready_a;
       await ~failure:"second recovery fiber did not reach the start barrier" ready_b;
       Eio.Promise.resolve resolve_start_sweeps ();
       let report_a = await ~failure:"first recovery sweep did not return" sweep_a in
       let report_b = await ~failure:"second recovery sweep did not return" sweep_b in
       check (list string)
         "overlapping production sweeps admit each owner's first entry exactly once"
         (List.sort String.compare [ first_a.id; first_b.id ])
         (List.sort String.compare (report_a.started_ids @ report_b.started_ids));
       check int "concurrent sweeps have no admission failures" 0
         (List.length report_a.failures + List.length report_b.failures);
       check bool "concurrent sweeps read the durable queue" true
         (Option.is_none report_a.queue_error && Option.is_none report_b.queue_error);
       await ~failure:"first owner did not dispatch" first_arrived;
       await ~failure:"second owner did not dispatch while first was held" second_arrived;
       let active (entry : QT.pending_approval) =
         Gate.For_testing.active_auto_judges_for_owner
           ~base_path ~keeper_name:entry.keeper_name
       in
       let pending (entry : QT.pending_approval) =
         Q.For_testing.get_pending_entry_unchecked ~id:entry.id
       in
       let check_waiting ~label entry =
         match pending entry with
         | Some { exact_attempt = QT.Exact_unbound
                ; summary_status = QT.Summary_pending; _ } -> ()
         | _ -> failf "%s was dispatched or removed before its owner slot was free" label
       in
       check (list string) "owner A has one live worker" [ first_a.id ] (active first_a);
       check (list string) "owner B has one live worker" [ first_b.id ] (active first_b);
       check_waiting ~label:"owner A successor" next_a;
       check_waiting ~label:"owner B successor" next_b;
       check int "both owners dispatched before either response is released" 2
         (F.post_count server);
       let while_held = Gate.resume_persisted_auto_judges ~base_path in
       check (list string) "a further sweep cannot duplicate either owner" []
         while_held.started_ids;
       (* The first HTTP request may belong to either owner. Observe which real
          completion wins rather than assuming a scheduler or owner order. *)
       Eio.Promise.resolve resolve_release_first ();
       let completed first next =
         Option.is_none (pending first) && Option.is_none (pending next)
         && active first = []
       in
       await_condition ~clock
         ~failure:"worker completion did not release its slot and drain its successor"
         (fun () -> completed first_a next_a || completed first_b next_b);
       let held_first, held_next =
         if completed first_a next_a then first_b, next_b else first_a, next_a
       in
       check (list string) "the other owner remains independently active"
         [ held_first.id ] (active held_first);
       check bool "the held owner's first approval is still pending" true
         (Option.is_some (pending held_first));
       check_waiting ~label:"held owner successor" held_next;
       check int "only the completed owner's successor dispatched" 3
         (F.post_count server);
       Eio.Promise.resolve resolve_release_second ();
       await_condition ~clock
         ~failure:"second owner did not release and drain after its response"
         (fun () -> completed first_a next_a && completed first_b next_b);
       check int "all four durable approvals dispatched exactly once" 4
         (F.post_count server);
       let after_completion = Gate.resume_persisted_auto_judges ~base_path in
       check (list string) "completed approvals do not redispatch" []
         after_completion.started_ids;
       check int "completed recovery leaves the provider request count unchanged" 4
         (F.post_count server))
;;

let test_require_human_head_does_not_stop_owner_drain () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-require-human-drain" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       with_hitl_concurrency 2 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Replies
              [ F.openai_response (judgment_json "require_human")
              ; F.openai_response (judgment_json "approve")
              ])
       in
       publish_lane
         [ "hitl-require-human-head" ]
         (F.resolver_snapshot
            ~source:"hitl-require-human-head"
            [ { id = "hitl-require-human-head"; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let head = pending_entry ~input_tag:"require-human-head" ~base_path () in
       let successor = pending_entry ~input_tag:"successor" ~base_path () in
       let recovery = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "recovery starts both owner entries"
         [ head.id; successor.id ]
         recovery.started_ids;
       await_condition
         ~clock
         ~failure:"same-owner judgments did not both reach the provider"
         (fun () -> F.post_count server = 2);
       await_condition
         ~clock
         ~failure:"successor did not complete after Require_human head"
         (fun () ->
            Option.is_none
              (Q.For_testing.get_pending_entry_unchecked ~id:successor.id));
       (match Q.For_testing.get_pending_entry_unchecked ~id:head.id with
        | Some
            { exact_attempt =
                QT.Exact_bound { status = QT.Exact_completed; _ }
            ; summary_status =
                QT.Summary_available { judgment = QT.Require_human; _ }
            ; summary_attempt_disposition = QT.Summary_attempt_settled
            ; _
            } ->
          ()
        | _ -> fail "Require_human head lost its durable operator-visible state");
       check int "both same-owner entries judged once" 2 (F.post_count server))
;;

let test_orphaned_start_reservation_recovers_a_worker () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-orphan-start-reservation" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       with_hitl_concurrency 1 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-orphan-start-reservation" ]
         (F.resolver_snapshot
            ~source:"hitl-orphan-start-reservation"
            [ { id = "hitl-orphan-start-reservation"
              ; base_url = server.base_url
              }
            ]);
       select_auto_judge_mode base_path;
       let entry = pending_entry ~input_tag:"orphan-start" ~base_path () in
       (* A hard restart strands the durable start reservation: reserve wrote it,
          but the in-memory admission and the settle-to-identity-unbound fiber
          both died with the process, so no live claim remains. *)
       (match
          Q.mark_summary_attempt_pre_worker_unavailable
            ~base_path
            ~id:entry.id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
            ~reason_code:QT.Summary_pre_worker_start_reserved
            ~operator_detail:Masc.Keeper_approval_queue_result.summary_attempt_start_reserved_operator_detail
        with
        | Ok true -> ()
        | Ok false -> fail "start reservation was not stored"
        | Error error -> fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
        | Some
            { summary_attempt_disposition =
                QT.Summary_attempt_pre_worker_unavailable
                  { reason_code = QT.Summary_pre_worker_start_reserved; _ }
            ; _
            } ->
          ()
        | _ -> fail "the orphan was not left in a start reservation");
       let resumed = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "boot recovery reclaims the orphaned reservation and starts a worker"
         [ entry.id ]
         resumed.started_ids;
       await_condition
         ~clock
         ~failure:"reclaimed reservation did not reach the provider"
         (fun () -> F.post_count server = 1);
       await_condition
         ~clock
         ~failure:"reclaimed reservation did not complete"
         (fun () ->
            Option.is_none
              (Q.For_testing.get_pending_entry_unchecked ~id:entry.id)))
;;

let suites =
  [ ( "production exact flow"
    , [ test_case
            "order completion and replay"
            `Quick
            test_flow_order_completion_and_replay
      ; test_case
            "pre-dispatch failure advances to AGENT_CORE successor"
            `Quick
            test_predispatch_failure_advances_only_to_agent_core_successor
      ; test_case
            "JSON-syntax candidate admits without structured capability"
            `Quick
            test_json_syntax_candidate_is_admitted_without_structured_capability
      ; test_case
            "between-candidate cancellation terminalizes released identity"
            `Quick
            test_cancellation_between_candidates_terminalizes_released_identity
      ; test_case
            "visible bind blocks dispatch"
            `Quick
            test_visible_bind_blocks_dispatch
      ; test_case
            "visible advance blocks successor"
            `Quick
            test_visible_advance_blocks_successor
      ; test_case
            "visible completion blocks Gate delivery"
            `Quick
            test_visible_completion_blocks_gate_delivery
      ; test_case
            "completion identity conflict stays deterministic"
            `Quick
            test_completion_identity_conflict_stays_deterministic
      ; test_case
            "flow execution failure quarantines and allows successor"
            `Quick
            test_flow_execution_failure_quarantines_and_allows_successor
      ; test_case
            "manual resolution race is conclusive"
            `Quick
            test_manual_resolution_race_is_conclusive
      ; test_case
            "post-dispatch cancellation is terminal"
            `Quick
            test_cancellation_after_dispatch_is_terminal
      ; test_case
            "spawn preserves cancellation origin backtrace"
            `Quick
            test_spawn_preserves_cancellation_origin_backtrace
      ; test_case
            "pre-bind cancellation withholds production Gate drain"
            `Quick
            test_prebind_cancellation_withholds_production_gate_drain
      ; test_case
            "bound cancellation cleanup uncertainty preserves origin"
            `Quick
            test_bound_cancellation_cleanup_uncertainty_preserves_origin
      ; test_case
            "pre-worker start failure preserves unbound pending"
            `Quick
            test_pre_worker_start_failure_preserves_unbound_pending
      ; test_case
            "worker start survives Keeper turn stop"
            `Quick
            test_detached_worker_start_survives_keeper_turn_stop
      ; test_case
            "visible uncertainty withholds production drain"
            `Quick
            test_visible_uncertainty_withholds_production_drain
      ; test_case
            "a full disk leaves the approval to the next start"
            `Quick
            test_a_full_disk_leaves_the_approval_to_the_next_start
      ; test_case
            "a judge that raises leaves its approval marked"
            `Quick
            test_a_judge_that_raises_leaves_its_approval_marked
      ; test_case
            "same-owner workers run in parallel within the bound"
            `Quick
            test_same_owner_workers_run_in_parallel_with_bound
      ; test_case
            "concurrent owner recovery drains only the completed owner"
            `Quick
            test_concurrent_owner_recovery_drains_only_completed_owner
      ; test_case
            "Require_human head does not stop owner drain"
            `Quick
            test_require_human_head_does_not_stop_owner_drain
      ; test_case
            "orphaned start reservation recovers a worker on restart"
            `Quick
            test_orphaned_start_reservation_recovers_a_worker
      ] )
  ]
