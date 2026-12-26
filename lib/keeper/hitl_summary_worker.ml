open Keeper_approval_queue_result
open Keeper_approval_queue_rules_types

include Hitl_summary_flow_outcome
include Hitl_summary_flow_prepare
include Hitl_summary_exact_queue
include Hitl_summary_exact_settlement
include Hitl_summary_flow_terminalization

module Exact_output = Agent_core.Exact_output

open Result.Syntax

type execution_boundary =
  | Executed
  | Identity_unbound_blocked
  | Exact_rejection_blocked of exact_attempt_rejection

(* The slot a run record names (RFC exact-lane-walks-one-slot-list 3.7): the
   one that answered or the one the walk stopped at. A walk that ran out of
   slots, or whose approval was answered while it waited for a seat, names
   the last slot it called. [passed] is newest first. *)
let rec last_called = function
  | [] -> None
  | Exact_lane_walk.Ruled_out (Failed { slot; failure = (_ : walk_failure) }) :: _ ->
    Some (Exact_lane_slots.id slot)
  | Exact_lane_walk.(Ruled_out (Held _) | Seats_full _) :: earlier -> last_called earlier
;;

let execute_prepared_flow_with_queue_ops_current
      ~queue_ops
      ?cli_runner
      ~net
      ~clock
      ~on_summary
      ?on_usage
      ?on_selected_slot
      (prepared : prepared_flow)
  =
  let entry = prepared.entry in
  let report_selected_slot slot =
    match on_selected_slot with
    | Some report -> report slot
    | None -> ()
  in
  let prompt = cli_prompt ~context_bundle:prepared.context_bundle in
  let prompt_sha256 = Agent_core_sha256.hex prompt in
  (* What the queue holds for this walk. A visit binds before its slot is
     called. A visit that failed while slots remain is released at once: the
     walk may then wait for a seat without a limit, and a row with no call in
     flight waits for a person. Their answer takes the approval out of the
     queue and ends the wait, so this judge gives its place to the Keeper's
     next approval. *)
  let binding = ref Nothing_bound in
  let bind identity =
    let* () = bind_visit ~queue_ops entry identity in
    binding := Bound identity;
    queue_ops.after_bind ();
    Ok ()
  in
  let release () =
    match !binding with
    | Nothing_bound | Released _ -> Ok ()
    | Bound identity ->
      let* () = release_visit ~queue_ops entry identity in
      binding := Released identity;
      Ok ()
  in
  (* The walk binds a CLI visit before it runs the client, so an answer
     arrives with its identity bound. One without has no provenance to
     complete. *)
  let validate_cli json =
    match !binding with
    | Bound identity -> validate_cli_answer prepared ~call_id:identity.call_id json
    | Nothing_bound | Released _ -> Error Semantic_provenance_mismatch
  in
  try
    match
      Exact_lane_slots.walk
        ?runner:cli_runner
        ~await_stop:(fun () -> Keeper_approval_queue.await_resolved ~id:entry.id)
        ~net
        ~clock
        ~base_dir:entry.audit_base_path
        ~admission_class:(Standalone_lane.admission_class Hitl_auto_judge)
        ~messages:
          (messages_for_summary
             ~system_prompt:prepared.system_prompt
             ~context_bundle:prepared.context_bundle)
        ~requirement:output_requirement
        ~cli_request:(Some { Exact_lane_slots.system_prompt = prepared.system_prompt; prompt })
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate -> bind (exact_identity_of_candidate candidate))
        ~validate_http:(validate_success prepared)
        ~validate_cli
        ~before_cli_visit:(fun ~runtime_id ->
          bind
            (exact_identity_of_cli_visit
               ~runtime_id
               ~call_id:(Random_id.prefixed ~prefix:"cli-hitl-" ~bytes:16)
               ~prompt_sha256))
        ~on_failed:(fun ~failed:_ -> release ())
        ~on_advance:(fun ~failed:_ ~next:_ -> Ok ())
        prepared.slots
    with
    | Exact_lane_walk.Answered
        { slot; value = Exact_lane_slots.Http_answered { slot_id = _; success }; passed = _ } ->
      report_selected_slot (Some (Exact_lane_slots.id slot));
      (match on_usage with
       | Some observe -> observe (Exact_output.flow_success_output success.transport_success).usage
       | None -> ());
      handle_validated_success
        ~queue_ops
        prepared
        ~on_summary
        success.transport_success
        success.accepted;
      Executed
    | Exact_lane_walk.Answered
        { slot; value = Exact_lane_slots.Cli_answered { runtime_id; accepted }; passed = _ } ->
      report_selected_slot (Some (Exact_lane_slots.id slot));
      commit_summary
        ~queue_ops
        prepared
        ~on_summary
        ~answered_by:Exact_lane_walk.Cli
        (exact_identity_of_cli_visit
           ~runtime_id
           ~call_id:accepted.model_run_id
           ~prompt_sha256)
        accepted;
      Executed
    | Exact_lane_walk.Exhausted { passed; standing } ->
      report_selected_slot
        (last_called (List.rev_map (fun entry -> Exact_lane_walk.Ruled_out entry) passed));
      handle_exhausted ~queue_ops prepared ~binding:!binding ~standing passed;
      Executed
    | Exact_lane_walk.Stopped { slot; stop; passed } ->
      report_selected_slot
        (match stop with
         | Exact_lane_slots.Wait_ended () -> last_called (List.rev passed)
         | Exact_lane_slots.Http_unstartable _
         | Exact_lane_slots.Http_stopped _
         | Exact_lane_slots.Record_failed _ -> Some (Exact_lane_slots.id slot));
      handle_stopped ~queue_ops prepared stop;
      Executed
  with
  | Eio.Cancel.Cancelled _ as cancellation ->
    let cancellation_backtrace = Printexc.get_raw_backtrace () in
    let cancelled_uncertain detail =
      (match
         Eio.Cancel.protect (fun () -> mark_persistence_uncertain prepared.entry)
       with
       | Ok _ -> ()
       | Error marker_error ->
         log_exact_error
           prepared.entry
           "cancellation uncertainty observation"
           (Keeper_approval_queue_result.exact_attempt_error_to_string marker_error));
      raise
        (Cancelled_uncertain
           (cancellation, cancellation_backtrace, detail))
    in
    let settlement =
      try
        Eio.Cancel.protect
        @@ fun () ->
        record_outcome Cancellation;
        (match
           settle_current
             ~queue_ops
             prepared.entry
             ~reason:"HITL exact-output flow was cancelled"
             ~cause:Exact_cancellation
         with
        | Ok () ->
          Cancellation_settled
        | Error error ->
          Cancellation_exact_settlement_failed error)
      with
      | exn -> (* cancel-guard-ok: the body is Eio.Cancel.protect *)
        Cancellation_settlement_raised
          ("cancellation settlement raised: " ^ Printexc.to_string exn)
    in
    (match settlement with
     | Cancellation_settled ->
       Printexc.raise_with_backtrace cancellation cancellation_backtrace
     | Cancellation_exact_settlement_failed
         (Exact_settlement_identity_unbound _) ->
       (match
          Eio.Cancel.protect (fun () -> persist_identity_unbound prepared.entry)
        with
        | Ok () ->
          raise
            (Cancelled_identity_unbound
               (cancellation, cancellation_backtrace))
        | Error `Transition_not_applied ->
          raise
            (Cancelled_identity_unbound
               (cancellation, cancellation_backtrace))
        | Error (`Rejected rejection) ->
          raise
            (Cancelled_exact_rejected
               (cancellation, cancellation_backtrace, rejection))
        | Error (`Storage_failed marker_detail) ->
          cancelled_uncertain marker_detail)
     | Cancellation_exact_settlement_failed
         (Exact_settlement_persistence_failed detail)
     | Cancellation_settlement_raised detail ->
       record_outcome Cancellation_settlement_failed;
       log_exact_error
         prepared.entry
         "cancellation terminalization persistence"
         detail;
       cancelled_uncertain detail
     | Cancellation_exact_settlement_failed
         (Exact_settlement_rejected rejection) ->
       raise
         (Cancelled_exact_rejected
            (cancellation, cancellation_backtrace, rejection)))
  | Exact_terminalization_persistence_failed _ as persistence_failure ->
    raise persistence_failure
  | Exact_terminalization_rejected rejection ->
    record_outcome Terminal_rejected;
    log_exact_error
      prepared.entry
      "terminalization rejected"
      (Keeper_approval_queue_result.exact_attempt_error_to_string
         (Exact_attempt_rejected rejection));
    Exact_rejection_blocked rejection
  | Exact_terminalization_identity_unbound _ ->
    Identity_unbound_blocked
  | exn ->
    let detail = Printexc.to_string exn in
    record_outcome Crashed;
    log_exact_error prepared.entry "worker crash" detail;
    let settlement =
      Eio.Cancel.protect
      @@ fun () ->
      settle_current
        ~queue_ops
        prepared.entry
        ~reason:("HITL exact-output worker crashed: " ^ detail)
        ~cause:Exact_terminal_persistence_failure
    in
    (match settlement with
     | Ok () -> Executed
     | Error (Exact_settlement_identity_unbound detail) ->
       (match persist_identity_unbound prepared.entry with
        | Ok () ->
          record_outcome Identity_unbound;
          log_exact_error prepared.entry "terminalization blocked" detail;
          Identity_unbound_blocked
        | Error `Transition_not_applied ->
          Identity_unbound_blocked
        | Error (`Rejected rejection) ->
          raise (Exact_terminalization_rejected rejection)
        | Error (`Storage_failed marker_detail) ->
          signal_terminalization_persistence_failure
            prepared.entry
            "identity-unbound observation"
            marker_detail)
     | Error (Exact_settlement_persistence_failed detail) ->
       signal_terminalization_persistence_failure
         prepared.entry
         "crash terminalization persistence"
         detail
     | Error (Exact_settlement_rejected rejection) ->
       raise (Exact_terminalization_rejected rejection))
;;

let execute_prepared_flow_with_queue_ops
      ~queue_ops
      ?cli_runner
      ~net
      ~clock
      ~on_summary
      ?on_usage
      ?on_selected_slot
      (prepared : prepared_flow)
  =
  execute_prepared_flow_with_queue_ops_current
    ~queue_ops
    ?cli_runner
    ~net
    ~clock
    ~on_summary
    ?on_usage
    ?on_selected_slot
    prepared
;;

let execute_prepared_flow ~net ~clock ~on_summary prepared =
  execute_prepared_flow_with_queue_ops
    ~queue_ops:production_exact_queue_ops
    ~net
    ~clock
    ~on_summary
    prepared
;;

type finish_outcome =
  | Conclusive_terminalization
  | Terminalization_persistence_uncertain
  | Terminalization_identity_unbound
  | Terminalization_rejected

type spawn_outcome =
  | Worker_forked

let spawn_with
      ~queue_ops
      ?cli_runner
      ~prepare_flow
      ~sw
      ~(entry : pending_approval)
      ~on_summary
      ~on_finish
      ()
  =
  let* net =
    Eio_context.get_net_opt ()
    |> Option.to_result
         ~none:"HITL exact-output flow: Eio net is unavailable"
  in
  let* clock =
    Eio_context.get_clock_opt ()
    |> Option.to_result
         ~none:"HITL exact-output flow: Eio clock is unavailable"
  in
  match prepare_flow ~entry with
  | Error detail -> Error detail
  | Ok prepared ->
    let registry = Exact_lane_run_registry.global () in
    let run_id = Random_id.prefixed ~prefix:"exact-hitl-judge-" ~bytes:16 in
    let started_at = Time_compat.now () in
    let started_mono = Mtime_clock.now () in
    let observed_summary = ref None in
    let observed_outcome = ref None in
    let selected_slot = ref None in
    let on_summary summary =
      observed_summary := Some summary;
      on_summary summary
    in
    Exact_lane_run_registry.register_running
      registry
      ~run_id
      ~lane:Exact_lane_run_registry.Hitl_auto_judge
      ~actor:entry.keeper_name
      ~started_at
      ~input:
        (Exact_lane_run_registry.Exact_input
           (`Assoc
           [ "tool_name", `String entry.tool_name
           ; "tool_input", entry.input
           ; ( "request_context"
             , Hitl_summary_request.request_context_told prepared.context_bundle
               |> Option.value ~default:`Null )
           ; "turn_id", Json_encode.int_opt entry.turn_id
           ; "task_id", Json_encode.string_opt entry.task_id
           ; "goal_id", Json_encode.string_opt entry.goal_id
           ; "partial_context", `Bool (Option.is_none entry.request_context)
             (* The row keeps no copy, and the file can change. *)
           ; ( Hitl_summary_request.instructions_key
             , Hitl_summary_request.instructions_told prepared.context_bundle
               |> Option.value ~default:`Null )
           ; ( "observation"
             , match entry.observation with
               | Some refusal ->
                 Keeper_approval_queue_rules_types.observed_refusal_to_yojson refusal
               | None -> `Null )
           ]));
    let observed_usage = ref None in
    let slot_capture = Exact_lane_slot_capture.create ~owner:(Runtime_schema.Builtin Standalone_lane.Hitl_auto_judge) () in
    let complete ?usage outcome output =
      let elapsed_s =
        Mtime.Span.to_float_ns (Mtime.span started_mono (Mtime_clock.now ())) /. 1e9
      in
      match
        Exact_lane_run_registry.mark_completed
          registry
          ~run_id
          ~outcome
          ~elapsed_s
          ~selected_slot:!selected_slot
          ?usage
          ?slot_observations:(Exact_lane_slot_capture.observations slot_capture)
          ~output
          ()
      with
      | Ok () -> ()
      | Error error ->
        Log.Keeper.error
          ~keeper_name:entry.keeper_name
          "HITL exact-run observation completion failed run_id=%s: %s"
          run_id
          (Exact_lane_run_registry.completion_error_to_string error)
    in
    let finish_run ?usage ~finish_outcome outcome output =
      Eio.Cancel.protect (fun () ->
        Fun.protect
          ~finally:(fun () -> on_finish finish_outcome)
          (fun () -> complete ?usage outcome output))
    in
    let finish_uncertain uncertainty =
      finish_run
        ~finish_outcome:Terminalization_persistence_uncertain
        (Exact_lane_run_registry.Failed
           { code = "terminalization_persistence_uncertain"
           ; detail = Printexc.to_string uncertainty
           })
        `Null
    in
    let run_judge () =
    let execution_outcome =
      with_outcome_sink observed_outcome
      @@ fun () ->
      Exact_lane_slot_capture.with_capture slot_capture
      @@ fun () ->
      try
        match
          execute_prepared_flow_with_queue_ops
            ~queue_ops
            ?cli_runner
            ~net
            ~clock
            ~on_summary
            ~on_usage:(fun usage ->
               observed_usage := usage)
            ~on_selected_slot:(fun slot -> selected_slot := slot)
            prepared
        with
        | Executed -> `Completed
        | Identity_unbound_blocked -> `Identity_unbound
        | Exact_rejection_blocked rejection -> `Rejected rejection
      with
      | Cancelled_identity_unbound
          (cancellation, cancellation_backtrace) ->
        `Cancelled_identity_unbound
          (cancellation, cancellation_backtrace)
      | Cancelled_exact_rejected
          (cancellation, cancellation_backtrace, rejection) ->
        `Cancelled_rejected
          (cancellation, cancellation_backtrace, rejection)
      | Cancelled_uncertain (cancellation, cancellation_backtrace, detail) ->
        `Cancelled_uncertain
          (cancellation, cancellation_backtrace, detail)
      | Eio.Cancel.Cancelled _ as cancellation ->
        `Cancelled (cancellation, Printexc.get_raw_backtrace ())
      | Exact_terminalization_persistence_failed _ as uncertainty ->
        `Uncertain uncertainty
      | Exact_terminalization_rejected rejection ->
        `Rejected rejection
      | exn -> `Raised exn
    in
    match execution_outcome with
    | `Completed ->
      (* The flow can reach here without ever producing a summary: when no
         slot answers, [handle_exhausted] quarantines the last slot's
         identity and the walk returns [Executed] like a judged run. Recording [Succeeded] with a
         synthesised output made a run that judged nothing indistinguishable
         from one that did, and the .mli already says a summary reaches
         [on_summary] only after validation, provenance and fsync. So the
         absence of one is a failure except when only the source resolved,
         and the outcome type has a variant for that ending.

         [on_finish] is unchanged: whether an exhausted flow should still
         permit draining later owner work is a separate contract question. *)
      let outcome, output = run_outcome_of_observed_summary
          ~last_outcome:!observed_outcome
          !observed_summary in
      finish_run ?usage:!observed_usage ~finish_outcome:Conclusive_terminalization outcome output
    | `Cancelled (cancellation, cancellation_backtrace) ->
      finish_run
        ~finish_outcome:Terminalization_persistence_uncertain
        Exact_lane_run_registry.Cancelled
        `Null;
      Printexc.raise_with_backtrace cancellation cancellation_backtrace
    | `Cancelled_uncertain
        (cancellation, cancellation_backtrace, _detail) ->
      finish_run
        ~finish_outcome:Terminalization_persistence_uncertain
        Exact_lane_run_registry.Cancelled
        `Null;
      Printexc.raise_with_backtrace cancellation cancellation_backtrace
    | `Cancelled_identity_unbound
        (cancellation, cancellation_backtrace) ->
      finish_run
        ~finish_outcome:Terminalization_identity_unbound
        Exact_lane_run_registry.Cancelled
        `Null;
      Printexc.raise_with_backtrace cancellation cancellation_backtrace
    | `Cancelled_rejected
        (cancellation, cancellation_backtrace, _rejection) ->
      finish_run
        ~finish_outcome:Terminalization_rejected
        Exact_lane_run_registry.Cancelled
        `Null;
      Printexc.raise_with_backtrace cancellation cancellation_backtrace
    | `Identity_unbound ->
      finish_run
        ~finish_outcome:Terminalization_identity_unbound
        (Exact_lane_run_registry.Failed
           { code = "terminalization_identity_unbound"
           ; detail = "exact attempt identity was not durably bound"
           })
        `Null
    | `Rejected rejection ->
      let detail =
        Keeper_approval_queue_result.exact_attempt_error_to_string
          (Exact_attempt_rejected rejection)
      in
      finish_run
        ~finish_outcome:Terminalization_rejected
        (Exact_lane_run_registry.Failed
           { code = "terminalization_rejected"; detail })
        `Null
    | `Uncertain uncertainty ->
      finish_uncertain uncertainty;
      raise uncertainty
    | `Raised exn ->
      (* The server goes on without this judge. Unless it is marked, the
         approval says until the next start that it is being judged. *)
      Fun.protect
        ~finally:(fun () -> finish_uncertain exn)
        (fun () ->
           Eio.Cancel.protect (fun () -> observe_persistence_uncertainty entry));
      raise exn
    in
    (* The judge runs on the server's switch, where an exception that escapes
       its fiber ends the server. It ends this judgment instead. Only a
       reserved one, such as a cancellation, goes on. *)
    Eio.Fiber.fork ~sw (fun () ->
      try run_judge () with
      | exn ->
        Llm_provider.Reserved_exn.reraise_if_reserved exn;
        log_exact_error entry "worker" (Printexc.to_string exn));
    Ok Worker_forked
;;

let spawn ~sw ~entry ~on_summary ~on_finish () =
  (* Eta-expanded so the cli-runner injection stays a test-surface knob:
     production always spawns the real official client. *)
  spawn_with
    ~queue_ops:production_exact_queue_ops
    ~prepare_flow
    ~sw
    ~entry
    ~on_summary
    ~on_finish
    ()
;;

module For_testing = struct
  let with_outcome_sink = with_outcome_sink
  let next_observed_outcome = next_observed_outcome
  let run_outcome_of_observed_summary = run_outcome_of_observed_summary

  type nonrec prepared_flow = prepared_flow
  type nonrec exact_transition = exact_transition
  type nonrec exact_completion_transition = exact_completion_transition
  type nonrec exact_quarantine_transition = exact_quarantine_transition
  type nonrec exact_queue_ops = exact_queue_ops

  let prepare_flow = prepare_flow
  let execute_prepared_flow = execute_prepared_flow

  let make_exact_queue_ops
        ?(bind = production_exact_queue_ops.bind)
        ?(release_before_dispatch =
          production_exact_queue_ops.release_before_dispatch)
        ?(complete = production_exact_queue_ops.complete)
        ?(quarantine = production_exact_queue_ops.quarantine)
        ?(after_bind = production_exact_queue_ops.after_bind)
        ()
    =
    create_exact_queue_ops
      ~bind
      ~release_before_dispatch
      ~complete
      ~quarantine
      ~after_bind
  ;;

  let execute_prepared_flow_with_queue_ops
        ~queue_ops
        ?cli_runner
        ~net
        ~clock
        ~on_summary
        prepared
    =
    execute_prepared_flow_with_queue_ops
      ~queue_ops
      ?cli_runner
      ~net
      ~clock
      ~on_summary
      prepared
  ;;

  let spawn_with_queue_ops
        ~queue_ops
        ?cli_runner
        ~sw
        ~entry
        ~on_summary
        ~on_finish
        ()
    =
    spawn_with
      ~queue_ops
      ?cli_runner
      ~prepare_flow
      ~sw
      ~entry
      ~on_summary
      ~on_finish
      ()
  ;;

  let slot_ids prepared = List.map Exact_lane_slots.id prepared.slots
  let system_prompt = system_prompt
  let lane_id = lane_id
end
;;
