(** Orchestration of one Keeper turn.

    Prepares Keeper context, tools and hooks, then dispatches through
    [Keeper_turn_driver.run_named]. The selected [Runtime_execution.t]
    determines whether AGENT_CORE or an official client runs the model/tool loop.
    Re-exports [Keeper_agent_result] and [Keeper_agent_prompt_metrics] for
    existing callers. *)

include Keeper_agent_prompt_metrics
include Keeper_agent_tool_surface
include Keeper_agent_result
include Keeper_agent_error
module Contract_helpers = Keeper_agent_run_contract_helpers
module Turn_helpers = Keeper_agent_run_turn_helpers
module Request_evidence = Keeper_attempt_request_evidence

type native_continuation =
  { binding : Keeper_direct_native_continuation.binding
  ; resumed : Keeper_direct_native_continuation.resumed option
  }

type direct_continuation =
  | Checkpoint_continuation of Keeper_direct_checkpoint_continuation.admission
  | Runtime_continuation of Keeper_direct_runtime_continuation.admission
  | Gate_continuation of Keeper_direct_gate_continuation.admission

let direct_checkpoint = function
  | Checkpoint_continuation admission -> Keeper_direct_checkpoint_continuation.checkpoint admission
  | Runtime_continuation admission -> Some (Keeper_direct_runtime_continuation.checkpoint admission)
  | Gate_continuation admission -> Keeper_direct_gate_continuation.checkpoint admission

let progress_keeper_tool_names_for_contract =
  Contract_helpers.progress_keeper_tool_names_for_contract
;;

(* AGENT_CORE raw-trace sink for keeper turns: parsed Run_started / Assistant_block /
   Tool_execution / Run_finished records written to a fresh per-turn JSONL
   under [Keeper_types_support.keeper_raw_trace_dir]. Passing the sink into
   [Keeper_turn_driver.run_named] is what populates
   [run_result.trace_ref]/[run_validation] for unified observation consumers.

   Failure isolation: the trace store is observability state and must never
   gate keeper liveness. A fresh file per turn keeps [Raw_trace.create]
   (AGENT_CORE [create -> scan_next_seq -> read_all]) from parsing any previous
   turn's data, so a corrupt or oversized historical trace cannot wedge
   dispatch — and if sink creation still fails, the turn dispatches
   untraced with the typed [Sink_degraded] record emitted as a warn log
   plus the [Keeper_metrics.RawTraceSinkDegraded] counter. *)
type raw_trace_sink_outcome =
  | Sink_ready of Agent_core.Raw_trace.t
  | Sink_degraded of Agent_core.Error.t

(** Official tools stop the host loop only on an explicit terminal effect,
    which the host derives itself. Repetition observation failures stop the
    turn here; receipts alone never do. *)
let official_client_tool_boundary ~repetition_execution ~tool_name:_ =
  match Option.bind repetition_execution Keeper_repetition_scope.Execution.failure with
  | Some error ->
    Error (Agent_core.Error.Internal (Keeper_repetition_snapshot.error_to_string error))
  | None -> Ok None
;;

let keeper_raw_trace_sink
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
  : raw_trace_sink_outcome
  =
  (* Path derivation ensures [.masc/keepers/<name>/raw-traces/]; any
     filesystem refusal (unwritable parent, blocked path) must land in
     [Sink_degraded], not escape into the turn. *)
  let path_result =
    try Ok (Keeper_types_support.keeper_raw_trace_turn_path config meta.name)
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> Error (Agent_core.Error.Internal (Printexc.to_string exn))
  in
  match path_result with
  | Error err -> Sink_degraded err
  | Ok path ->
    (match
       Agent_core.Raw_trace.create
         ~session_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
         ~offload:
           { Agent_core.Offload.offload =
               (fun work -> Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ work)
           }
         ~path
         ()
     with
     | Ok sink -> Sink_ready sink
     | Error err -> Sink_degraded err)
;;

(* Dispatch adapter: a degraded sink means the turn runs untraced
   ([trace_ref]/[run_validation] stay [None] for that turn), never that
   the turn fails pre-dispatch. The degrade is typed and observable:
   warn log + [RawTraceSinkDegraded] counter labelled by keeper. *)
let raw_trace_for_dispatch
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
  : Agent_core.Raw_trace.t option
  =
  match keeper_raw_trace_sink ~config ~meta with
  | Sink_ready sink -> Some sink
  | Sink_degraded err ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string RawTraceSinkDegraded)
      ~labels:[ "keeper", meta.name ]
      ();
    Log.Keeper.warn ~keeper_name:meta.name
      "raw-trace sink degraded; dispatching turn untraced: %s"
      (Agent_core.Error.to_string err);
    None
;;

let prune_raw_traces_after_turn_record
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      (raw_trace : Agent_core.Raw_trace.t option)
  =
  match raw_trace with
  | None -> ()
  | Some _ ->
    (match Keeper_raw_trace_retention.prune ~config ~keeper_name:meta.name () with
     | Error error ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string RawTraceRetentionSkipped)
         ~labels:
           [ "keeper", meta.name
           ; "reason", Keeper_raw_trace_retention.error_kind error
           ]
         ();
       Log.Keeper.warn ~keeper_name:meta.name
         "raw-trace retention skipped after TurnRecord commit without gating the turn: %s"
         (Keeper_raw_trace_retention.error_to_string error)
     | Ok { removed; deletion_failures; _ } ->
       if removed > 0
       then
         Otel_metric_store.inc_counter
           Keeper_metrics.(to_string RawTraceRetentionDeleted)
           ~labels:[ "keeper", meta.name ]
           ~delta:(float_of_int removed)
           ();
       (match deletion_failures with
        | [] -> ()
        | first :: rest ->
          let failure_count = 1 + List.length rest in
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string RawTraceRetentionUnlinkFailed)
            ~labels:[ "keeper", meta.name ]
            ~delta:(float_of_int failure_count)
            ();
          Log.Keeper.warn ~keeper_name:meta.name
            "raw-trace retention completed with %d unlink failure(s); first=%s: %s"
            failure_count
            first.path
            first.detail))
;;

(* An open tool cycle at dispatch is not corruption. Checkpoint persistence
   stores one on purpose between [After_assistant_collected] and
   [After_tool_results_appended] so recovery knows which calls were in flight,
   and any turn that dies in that window leaves one behind — a provider timeout
   does it without the process ever dying, which boot recovery's "process
   death" premise did not cover. Measured 2026-08-22..25: one timeout latched
   one lane for 33 consecutive turns and two other lanes likewise, 555 turns
   on 2026-08-23 alone, each lane failing every turn until a restart.

   So the routine case is closed here with the same synthesized results boot
   recovery appends, and the turn proceeds on the closed history. A structural
   break still latches: a history that does not parse is genuine corruption and
   no result can repair it. *)
let provider_transcript_admission messages =
  let reject transcript_error =
    let reason, tool_use_ids =
      match transcript_error with
      | Keeper_transcript_unit.Invalid_transcript_structure _ ->
        Keeper_internal_error.Structurally_invalid, []
      | Keeper_transcript_unit.Unresolved_tool_results { tool_use_ids } ->
        Keeper_internal_error.Unresolved_tool_results, tool_use_ids
    in
    Error
      (Keeper_internal_error.core_error_of_masc_internal_error
         (Keeper_internal_error.Incomplete_tool_transcript
            { reason
            ; detail =
                Keeper_transcript_unit.show_provider_transcript_error transcript_error
            ; tool_use_ids
            }))
  in
  let close_with ~close ~transcript_error =
    match close messages with
    | Ok { Keeper_transcript_unit.messages; closed_tool_use_ids } ->
      Log.Keeper.info
        "closed %d in-flight tool call(s) an interrupted turn left open: %s"
        (List.length closed_tool_use_ids)
        (String.concat "," closed_tool_use_ids);
      Ok messages
    | Error _ ->
      (* Both closers pass a break they cannot answer through unchanged, and a
         history that does not parse is corruption no synthesized result can
         repair. *)
      reject transcript_error
  in
  match Keeper_transcript_unit.validate_provider_transcript messages with
  | Ok () -> Ok messages
  | Error
      (Keeper_transcript_unit.Invalid_transcript_structure
         (Keeper_transcript_unit.Overlapping_tool_cycle _) as transcript_error) ->
    (* The one structural error a result can answer.
       [Overlapping_tool_cycle] does not mean the history is unreadable; it
       means a request never got its results and a later request exposed it.
       That is the same missing result the tail case synthesizes, sitting
       mid-history because turns kept appending after the interruption.
       Rejecting it latched the keeper at a fixed [message_index] on every
       turn forever (#31595): one keeper went an hour without completing a
       turn on 2026-09-01, another logged 585 of these in a day. *)
    close_with ~close:Keeper_transcript_unit.close_open_cycles ~transcript_error
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Empty_tool_use_id _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Empty_tool_result_id _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Message_tool_call_id_mismatch _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Orphan_tool_result _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Duplicate_tool_result _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Unknown_tool_result _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Non_assistant_tool_use _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Duplicate_tool_use_id _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Tool_request_contains_result _) as transcript_error)
  | Error (Keeper_transcript_unit.Invalid_transcript_structure (Keeper_transcript_unit.Non_result_tool_role _) as transcript_error) ->
    (* Every other member stays fatal: an orphaned result has no request to
       attach to, and a request in a non-assistant role is not a missing
       result. *)
    reject transcript_error
  | Error (Keeper_transcript_unit.Unresolved_tool_results _ as transcript_error) ->
    close_with ~close:Keeper_transcript_unit.close_open_tail ~transcript_error
;;

(* [dispatch] receives the admitted history, which is the input list unless an
   interrupted turn's open cycle had to be closed first. *)
let dispatch_after_provider_transcript_admission ~messages ~checkpoint ~dispatch =
  match provider_transcript_admission messages with
  | Error _ as error -> error
  | Ok admitted ->
    (* Runtime_agent resumes from checkpoint.messages. Repairing only the
       initial history leaves that resume path replaying the unanswered calls
       that admission just closed. Preserve every other checkpoint field. *)
    let checkpoint =
      Option.map
        (fun (checkpoint : Agent_core.Checkpoint.t) ->
          { checkpoint with messages = admitted })
        checkpoint
    in
    dispatch ~checkpoint admitted
;;

(* [run_ref.agent_name] is the AGENT_CORE runtime identity, not the Keeper identity.
   The writer binds the reference to this turn's session; the autonomous-turn
   reader validates the recorded AGENT_CORE identity and session against every raw
   trace row before projecting the run. *)
let turn_record_raw_trace_run_ref
      ~expected_session_id
      (run_ref : Agent_core.Raw_trace.run_ref)
  : (Turn_record.raw_trace_run_ref, string) result
  =
  match run_ref.session_id with
  | None -> Error "missing session identity"
  | Some session_id when not (String.equal session_id expected_session_id) ->
    Error "session identity does not match the keeper trace"
  | Some session_id ->
    Ok
      { worker_run_id = run_ref.worker_run_id
      ; path = run_ref.path
      ; start_seq = run_ref.start_seq
      ; end_seq = run_ref.end_seq
      ; agent_name = run_ref.agent_name
      ; session_id
      }
;;

(* Retention deletes every trace no TurnRecord names, so this
   reference is what keeps a turn's trace on disk. [run_result] carries one
   only when the turn succeeded: a failed turn still writes and closes its run
   — [finish_raw_error] calls [Raw_trace.finish_run] — but the failure travels
   up as [Error] with no result to read the reference from, so the record
   named nothing and the next prune removed the one trace a failure
   investigation needs.

   The sink answers the same question for either outcome. A keeper sink is one
   file per turn, so [Raw_trace.last_run] names a run of this turn: the last
   one it closed. After a failover that is the last attempt that closed, and a
   tool result outside its lines reads as missing, not as another run's. It
   stays [None] when the turn failed before [start_run]; that file holds no run
   and deleting it is correct. The turn's own reference
   still wins when present, which leaves the succeeding path unchanged. *)
let raw_trace_reference_for_turn ~turn_trace_ref ~sink =
  match turn_trace_ref with
  | Some _ as reference -> reference
  | None -> Option.bind sink Agent_core.Raw_trace.last_run
;;

let terminal_effect_boundary_decision = Keeper_tool_terminal_boundary.decision

let prompt_context_presence_for_owner
      ~(checkpoint_owner : Runtime_execution.checkpoint_owner option)
      (assembly_opt : Keeper_context_assembly.t option)
  : Keeper_context_assembly.split_request_context_presence
  =
  match assembly_opt with
  | None ->
    { Keeper_context_assembly.system_context_present = false
    ; outside_context_present = false
    }
  | Some assembly ->
    (match checkpoint_owner with
     | Some Runtime_execution.Official_client ->
       (* All three official-client runtimes (Codex, Claude Code, ACP) run
          [Keeper_official_client_host.project_start_system] before
          [model_input_projection], moving [Completion_authority] and
          [Goals_awaiting_proof] out of the [System_context] carrier and into
          [start_context]/[turn_observation]. Match
          [record_transmitted_model_input] by checking
          [transmitted_carrier_receipt]: [None] when those were the carrier's
          only blocks. *)
       { Keeper_context_assembly.system_context_present =
           Option.is_some
             (Keeper_official_client_host.transmitted_carrier_receipt assembly)
       ; outside_context_present = false
       }
     | Some Runtime_execution.Masc_agent_core | None ->
       Keeper_context_assembly.split_request_context_presence assembly)
;;

let live_stream_consumer_for_turn ~(turn_kind : Turn_record.turn_kind) ~on_event =
  match turn_kind with
  | Turn_record.Direct -> Option.is_some on_event
  | Turn_record.Autonomous -> false
;;

(* A person reads the reply as it comes. A message another Keeper or an agent
   session sent is Keeper work like any other. *)
let caller_lane_of_speaker : Keeper_input_speaker.t -> Standalone_lane.caller_lane = function
  | Person (Owner | External _ | Guest _) -> Interactive_chat
  | Person (Keeper _ | Agent_session _)
  | Host_prompt (Autonomous_wake _ | Official_client_resume) -> Keeper_work
;;

(* A terminal tool that fails inside the provider loop ends the run with Agent
   Core's error, whose detail is the tool result's text and whose class is
   none of MASC's. The bundle recorded the same failure typed, so the run's
   error takes its class and detail. A terminal tool is the only call of its
   provider turn and its failure ends the run, so the two describe the same
   call. The effect disposition stays Agent Core's, from the tool's declared
   contract: this changes what the failure says, not whether its effect may
   run again. The original Agent error travels with that typed value so the
   terminal reason and redacted event projection keep their existing contract. *)
let terminal_effect_failure_error error terminal_effect_state =
  match error with
  | Agent_core.Error.Agent
      (Agent_core.Error.TerminalToolEffectFailed { effect_disposition; _ } as agent_error) ->
    (match terminal_effect_state with
     | Keeper_tools_agent_core.Terminal_effect_failed
         { failure_class; detail; effect_disposition = _ } ->
       let masc_error =
         Keeper_internal_error.Terminal_effect_failed
           { failure_class
           ; effect_disposition =
               Keeper_internal_error.failure_effect_disposition_of_core
                 effect_disposition
           ; detail
           }
       in
       Keeper_internal_error.core_error_of_masc_internal_error_with_agent
         ~agent_error masc_error
     | Keeper_tools_agent_core.Terminal_effect_open
     | Keeper_tools_agent_core.Deferred_tool_result
     | Keeper_tools_agent_core.External_effect_deferred
     | Keeper_tools_agent_core.Terminal_effect_completed _ -> error)
  | Agent_core.Error.Agent
      ( Agent_core.Error.UnrecognizedStopReason _
      | Agent_core.Error.ToolRoundLimitExceeded _
      | Agent_core.Error.HookExecutionFailed _
      | Agent_core.Error.TerminalToolDurabilityFailed _
      | Agent_core.Error.InputRequired _ )
  | Agent_core.Error.Internal_carried _ | Agent_core.Error.Internal _
  | Agent_core.Error.Api _ | Agent_core.Error.Provider _ | Agent_core.Error.Mcp _
  | Agent_core.Error.Config _ | Agent_core.Error.Serialization _ | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _ -> error
;;

let tool_boundary_state ~repetition_execution state =
  match terminal_effect_boundary_decision state with
  | Error _ as error -> error
  | Ok (Runtime_agent.Yield _ as decision) -> Ok decision
  | Ok Runtime_agent.Continue ->
    match Option.bind repetition_execution Keeper_repetition_scope.Execution.failure with
    | Some error ->
      Error (Agent_core.Error.Internal (Keeper_repetition_snapshot.error_to_string error))
    | None -> Ok Runtime_agent.Continue
;;

let finalize_turn_surface ~response_text ~stop_reason terminal_effect_state =
  match terminal_effect_state with
  | Keeper_tools_agent_core.Terminal_effect_failed
      { failure_class; effect_disposition; detail } ->
    (* A post may have acted before failing. Yield never turns that failure
       into success or permits a fallback to replay the effect. *)
    Error
      (Keeper_internal_error.core_error_of_masc_internal_error
         (Keeper_internal_error.Terminal_effect_failed
            { failure_class; effect_disposition; detail }))
  | Keeper_tools_agent_core.Terminal_effect_completed receipt ->
    let outcome =
      match Keeper_turn_outcome.of_result_surface ~response_text stop_reason with
      | Keeper_turn_outcome.Continuation_checkpoint ->
        (* Posting progress proves delivery, not completion of the operation
           whose settled conversation must still be retained for resumption. *)
        Keeper_turn_outcome.Continuation_checkpoint
      | Keeper_turn_outcome.Visible_reply | Keeper_turn_outcome.No_visible_reply
      | Keeper_turn_outcome.Input_restart
      | Keeper_turn_outcome.Terminal_effect_settled
      | Keeper_turn_outcome.Awaiting_gate_approval ->
        Keeper_turn_outcome.Terminal_effect_settled
    in
    Ok (outcome, Some receipt)
  | Keeper_tools_agent_core.Terminal_effect_open
  | Keeper_tools_agent_core.Deferred_tool_result
  | Keeper_tools_agent_core.External_effect_deferred ->
    Ok (Keeper_turn_outcome.of_result_surface ~response_text stop_reason, None)
;;

module For_testing = struct
  let finalize_turn_surface = finalize_turn_surface
  let tool_boundary_state = tool_boundary_state
  let official_client_tool_boundary = official_client_tool_boundary
  let registry_progress_on_event = Turn_helpers.registry_progress_on_event
  let progress_keeper_tool_names_for_contract =
    Contract_helpers.progress_keeper_tool_names_for_contract
  let keeper_raw_trace_sink = keeper_raw_trace_sink
  let raw_trace_for_dispatch = raw_trace_for_dispatch
  let prune_raw_traces_after_turn_record = prune_raw_traces_after_turn_record
  let dispatch_after_provider_transcript_admission =
    dispatch_after_provider_transcript_admission
  let turn_record_raw_trace_run_ref = turn_record_raw_trace_run_ref
  let raw_trace_reference_for_turn = raw_trace_reference_for_turn
  let live_stream_consumer_for_turn = live_stream_consumer_for_turn
end

let capture_skill_snapshot ~base_path =
  match Skill_catalog_snapshot_service.find_workspace_of_base_path ~base_path with
  | Error error ->
    Skill_catalog_snapshot.config_unreadable
      ~detail:
        (Config_dir_resolver.canonical_base_path_error_to_string error)
  | Ok None ->
    Skill_catalog_snapshot.config_unreadable
      ~detail:"Skill snapshot workspace is not initialized"
  | Ok (Some workspace) ->
    (match Skill_catalog_snapshot_service.current ~workspace with
     | Some snapshot -> snapshot
     | None ->
       Skill_catalog_snapshot.config_unreadable
         ~detail:"Skill snapshot workspace has no published revision")
;;

let refused_turn denial =
  Error
    (Keeper_turn_driver.account_refused
       (Runtime_account_access.Turn_refused (Authz_keeper_turn.Denied denial)))
;;

let refusal_of_reason = function
  | Slack_turn_admission_laws.Invocation_not_allowed -> Authz_decision.Invocation_not_allowed
  | Slack_turn_admission_laws.Authorization_uncertain -> Authz_decision.Authorization_uncertain
;;

(* Whom a person Keeper's turn is for, before the owner check: a person on
   a channel with a scope (none for the owner's autonomous wake), or a guest
   of the owner, who names no person. *)
type person_turn_start =
  | Owner_turn of
      { channel : Authz_types.Channel.t
      ; stored_scope : Authz_types.Authorization_scope.t
      ; caller : Authz_types.User_id.t option
      }
  | Guest_of_owner_turn

let resolve_turn_walk_owner
      ~keeper_name
      ~(turn_kind : Turn_record.turn_kind)
      ~(wake_reason : Keeper_registry.wake_reason option)
      ~(person_caller : Keeper_chat_operation_payload.person_caller option)
      ~(chat_writer : Keeper_chat_writer.t Lazy.t)
  : (Keeper_turn_driver.walk_owner, Agent_core.Error.t) result
  =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper ->
    (match person_caller, turn_kind with
     | Some _, (Turn_record.Direct | Turn_record.Autonomous) ->
       Error
         (Keeper_turn_driver.account_refused
            (Runtime_account_access.No_operator_keeper keeper_name))
     | None, Turn_record.Autonomous -> Ok (Keeper_turn_driver.Fleet_keeper_turn { keeper_name })
     (* A direct turn reads the writer the chat names, judged when the
        turn opened (RFC connector-requests-and-human-approval
        §3.4). A guest's turn is an operator turn too; only its speaker
        differs. *)
     | None, Turn_record.Direct ->
       (match Slack_turn_admission_laws.judge_operator (Lazy.force chat_writer) with
        | Slack_turn_admission_laws.Run () | Slack_turn_admission_laws.Run_guest_turn ->
          Ok (Keeper_turn_driver.Fleet_keeper_turn { keeper_name })
        | Slack_turn_admission_laws.Refuse reason -> refused_turn (refusal_of_reason reason)))
  | Runtime_account_access.Owner_disabled _ ->
    Error
      (Keeper_turn_driver.account_refused
         (Runtime_account_access.Turn_refused
            (Authz_keeper_turn.Denied (Authz_decision.Principal_inactive Authz_decision.Owner))))
  | Runtime_account_access.Unregistered_keeper ->
    Error
      (Keeper_turn_driver.account_refused
         (Runtime_account_access.No_operator_keeper keeper_name))
  | Runtime_account_access.Authz_uncertain ->
    Error
      (Keeper_turn_driver.account_refused
         (Runtime_account_access.Turn_refused
            (Authz_keeper_turn.Denied Authz_decision.Authorization_uncertain)))
  | Runtime_account_access.Active_person_keeper { owner; keeper_id; runtime_assigned = _ } ->
    let owner_turn channel stored_scope caller = Ok (Owner_turn { channel; stored_scope; caller }) in
    let turn_start =
      match turn_kind, wake_reason, person_caller with
      | Turn_record.Direct, (None | Some Keeper_registry.Chat_request), Some caller ->
        owner_turn Authz_types.Channel.Direct caller.stored_scope (Some caller.user_id)
      | Turn_record.Direct, (None | Some Keeper_registry.Chat_request), None ->
        (* No dashboard person: a chat route names an account, which the
           judgment read when the turn opened turns into a person. Its scope
           is that of a session turn, as [admit_person_caller] gives one
           without a token. The person is compared with the owner below, as
           every caller is. *)
        (match Slack_turn_admission_laws.judge_person (Lazy.force chat_writer) with
         | Slack_turn_admission_laws.Run person ->
           owner_turn Authz_types.Channel.Direct
             (Authz_types.Pat_binding.scope Authz_types.Pat_binding.Not_pat)
             (Some person)
         | Slack_turn_admission_laws.Run_guest_turn -> Ok Guest_of_owner_turn
         | Slack_turn_admission_laws.Refuse reason -> refused_turn (refusal_of_reason reason))
      | Turn_record.Direct, Some (Keeper_registry.Proactive_tick | Keeper_registry.Woken _), _ ->
        Error
          (Keeper_turn_driver.account_refused
             (Runtime_account_access.Turn_refused
                (Authz_keeper_turn.Denied
                   (Authz_decision.Channel_out_of_scope [ Authz_decision.Policy_scope ]))))
      | Turn_record.Autonomous, Some Keeper_registry.Proactive_tick, None ->
        (* The Keeper's own cadence, or a due schedule read beside an empty
           batch: the wake does not tell them apart, so a person's Keeper is
           kept from the second where the cycle is decided
           ([Keeper_world_observation.keeper_cycle_decision]). *)
        owner_turn Authz_types.Channel.Autonomous Authz_types.Authorization_scope.all None
      | Turn_record.Autonomous, Some (Keeper_registry.Woken (_ :: _ as stimuli)), None
        when List.for_all Keeper_person_wake.row_opens_a_turn stimuli ->
        owner_turn Authz_types.Channel.Autonomous Authz_types.Authorization_scope.all None
      | Turn_record.Autonomous, Some (Keeper_registry.Woken _), _
      | Turn_record.Autonomous, Some Keeper_registry.Proactive_tick, Some _
      | Turn_record.Autonomous, Some Keeper_registry.Chat_request, _
      | Turn_record.Autonomous, None, _ ->
        Error
          (Keeper_turn_driver.account_refused
             (Runtime_account_access.Turn_refused
                (Authz_keeper_turn.Denied
                   (Authz_decision.Channel_out_of_scope [ Authz_decision.Policy_scope ]))))
    in
    (match turn_start with
     | Error _ as err -> err
     | Ok Guest_of_owner_turn ->
       Ok
         (Keeper_turn_driver.Person_keeper_guest_turn
            { owner; keeper_id; engine_name = keeper_name })
     | Ok (Owner_turn { channel; stored_scope; caller = expected_owner }) ->
       (match expected_owner with
        | Some caller_id when not (Authz_types.User_id.equal owner caller_id) ->
          Error
            (Keeper_turn_driver.account_refused
               (Runtime_account_access.Turn_refused
                  (Authz_keeper_turn.Denied Authz_decision.Invocation_not_allowed)))
        | Some _ | None ->
          Ok
            (Keeper_turn_driver.Person_keeper_turn
               { owner
               ; keeper_id
               ; engine_name = keeper_name
               ; channel
               ; stored_scope
               ; pat = Authz_types.Pat_binding.Not_pat
               })))
;;

(** Run a single keeper turn via Agent_core.Agent.run().

    Loads checkpoint, creates working context with the base keeper system
    prompt, then calls [build_turn_prompt] with the base prompt and message
    history so the caller can layer skill routing, continuity context,
    policy guards, and turn-specific instructions on top.

    After the callback returns the final system prompt, appends the user
    message, builds AGENT_CORE tools + hooks, and delegates to
    [Keeper_turn_driver.run_named] which internally calls Agent.run().

    @param config Workspace configuration
    @param meta Keeper metadata
    @param base_dir Session base directory for checkpoints
    @param max_context Maximum context window tokens
     @param build_turn_prompt Callback: receives the base keeper system prompt
            and checkpoint message history, returns the final turn system prompt
     @param user_message The user's message to the keeper
    @param runtime_id Runtime profile name for model selection *)
let run_turn
      ?event_scope
      ?preview
      ?observation_token
      ~(keeper_turn_id : int)
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~(publication_recovery :
          Keeper_publication_recovery_availability.turn_context)
      ~(profile_defaults : Keeper_types_profile.keeper_profile_defaults)
      ~(turn_ctx_cell : Keeper_tool_call_log.turn_ctx_cell)
      ~(base_dir : string)
      ~(max_context : int)
      ~(build_turn_prompt :
         base_system_prompt:string -> messages:Agent_core.Types.message list -> turn_prompt)
      ~(user_message : string)
      ~(input_speaker : Keeper_input_speaker.t)
      ~(woken_by : Keeper_event_queue.stimulus list)
      ?wake_reason
      ?person_caller
      ?dashboard_sender
      ?resumes
      ~(turn_kind : Turn_record.turn_kind)
      ~(approval_admission : Keeper_approval_origin.admission)
      ~(skill_snapshot : Skill_catalog_snapshot.t)
      ~(tool_authority : Keeper_turn_tool_authority.t)
      ?user_blocks
      ~(runtime_id : string)
      ?world_observation
      ?(answered_ask_inputs = [])
      ?(history_user_source = Keeper_types_support.Direct_user)
      ?(user_turn_record = Keeper_run_prompt.Record_user_turn)
      ?(history_assistant_source = Keeper_types_support.Direct_assistant)
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?tool_result_commit_policy
      ?approval_gate
      ?(trajectory_acc : Trajectory.accumulator option)
      ?direct_resume
      ?native_continuation
      ?official_task_reference
      ?on_gate_evidence_admitted
      ?model_choice
      ?deferred_runtime_lane
      ?runtime_retry_deferral
      ?on_runtime_attempt_failed
      ?on_produced_checkpoint
      ?on_runtime_lane_terminal_error
      ?on_runtime_selected
      ?on_deferred_runtime_consumed
      ?shared_context
      ?repetition_execution
      ?event_bus
      ?trace_link
      ?continuation_channel
      ~(chat_writer : Keeper_chat_writer.t Lazy.t)
      ~release_post
      ?hitl_resolutions
      ?on_gate_inputs_prepared
      ?on_gate_deferred
      ?on_checkpoint_stage
      ()
  : Keeper_agent_result.turn_settlement
  =
  Keeper_turn_finish.with_run ~config ~keeper_name:meta.name
    ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id) ~keeper_turn_id
  @@ fun finish ->
  let walk_owner_result =
    match
      resolve_turn_walk_owner
        ~keeper_name:meta.name
        ~turn_kind
        ~wake_reason
        ~person_caller
        ~chat_writer
    with
    | Error _ as err -> err
    | Ok (Keeper_turn_driver.Fleet_keeper_turn _ as walk_owner) -> Ok walk_owner
    | Ok (Keeper_turn_driver.One_shot_walk as walk_owner) -> Ok walk_owner
    (* Only a direct chat turn is a guest's, which the judgment above
       gave. *)
    | Ok (Keeper_turn_driver.Person_keeper_guest_turn _ as walk_owner) -> Ok walk_owner
    (* A fork or patch walk never runs as a Keeper turn: a turn reads and
       writes its host's session, turn log and Memory. *)
    | Ok (Keeper_turn_driver.Fork_walk _)
    | Ok (Keeper_turn_driver.Patch_walk _) ->
      Error
        (Keeper_turn_driver.account_refused
           (Runtime_account_access.Turn_refused
              (Authz_keeper_turn.Denied
                 (Authz_decision.Channel_out_of_scope [ Authz_decision.Policy_scope ]))))
    | Ok (Keeper_turn_driver.Person_keeper_turn _ as walk_owner) ->
      (match turn_kind, wake_reason, woken_by with
       | Turn_record.Autonomous, Some Keeper_registry.Proactive_tick, _ :: _ ->
         Error
           (Keeper_turn_driver.account_refused
              (Runtime_account_access.Turn_refused
                 (Authz_keeper_turn.Denied
                   (Authz_decision.Channel_out_of_scope [ Authz_decision.Policy_scope ]))))
       | Turn_record.Autonomous, _, stimuli
         when not
                (List.for_all
                   (fun (stimulus : Keeper_event_queue.stimulus) ->
                      Keeper_person_wake.row_opens_a_turn stimulus.payload)
                   stimuli) ->
         Error
           (Keeper_turn_driver.account_refused
              (Runtime_account_access.Turn_refused
                 (Authz_keeper_turn.Denied
                   (Authz_decision.Channel_out_of_scope [ Authz_decision.Policy_scope ]))))
       | Turn_record.Autonomous, (None | Some (Keeper_registry.Proactive_tick | Keeper_registry.Woken _ | Keeper_registry.Chat_request)), _
       | Turn_record.Direct, (None | Some (Keeper_registry.Proactive_tick | Keeper_registry.Woken _ | Keeper_registry.Chat_request)), _ ->
         Ok walk_owner)
  in
  match walk_owner_result with
  | Error e -> Keeper_agent_result.not_dispatched e
  | Ok walk_owner ->
  let principal =
    Keeper_turn_principal.of_turn ~walk_owner
      ~turn_speaker:
        (match resumes with
         | Some resumed -> Keeper_turn_principal.Resumes resumed
         | None -> Keeper_turn_principal.Spoke input_speaker)
      ~dashboard_sender
      ~chat_writer
  in
  let native_binding, native_resume = match native_continuation with
    | None -> None, None
    | Some { binding; resumed } -> Some binding, resumed in
  let on_checkpoint_prepared = match direct_resume, native_binding with
    | Some (Checkpoint_continuation admission), Some binding ->
      let entered = ref false in
      Some (fun () ->
        if !entered then Ok ()
        else
          let result = match Keeper_direct_checkpoint_continuation.official_client admission with
            | Some _ ->
              Keeper_owner_registry.enter_direct_preparation ~base_path:binding.base_path ~keeper_name:binding.keeper_name
                ~operation_id:binding.operation_id ~execution_digest:binding.execution_digest
              |> Result.map_error Keeper_owner_registry.command_error_to_string
            | None -> Keeper_direct_checkpoint_continuation.consume
                ~base_path:binding.base_path ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id admission in
          Result.map (fun () -> entered := true) result
          |> Result.map_error (fun detail -> Agent_core.Error.Internal detail))
    | Some (Gate_continuation _ | Runtime_continuation _), _
    | None, _ | Some _, None -> None in
  (* Restore the whole native context before prompt/tool setup closes over
     it. The same object must reach Core so new load receipts, repetition
     observations and injector updates are persisted together. *)
  let shared_context = match native_resume with
    | Some resumed -> Some (Keeper_direct_native_continuation.restored_context resumed)
    | None -> shared_context in
  let preview = match preview with
    | Some _ as preview -> preview
    | None -> Some (Keeper_turn_preview.reset ~base_path:config.base_path ~keeper_name:meta.name
      ~execution_scope:(Option.map Keeper_repetition_scope.Execution.scope repetition_execution)
      ~turn_ref:None
      ~now:(Time_compat.now ())
      ~redaction:(Keeper_secret_redaction.snapshot ~base_path:config.base_path
                    ~keeper_name:meta.name)) in
  (* Section 1: Setup — sanitize input, build context, compose prompt. *)
  (* The speaker of the User message this turn creates. Stamped
     where that message is born and never changed afterwards. *)
  let input_metadata = Keeper_input_speaker.metadata input_speaker in
  let deferred_runtime_lane_ref = ref None in
  let runtime_failures_rev = ref [] in
  let runtime_terminal = ref Keeper_runtime_walk_evidence.Terminal_not_observed in
  let runtime_walk_observed = ref false in
  (* A produced checkpoint is reported as the turn's history, so a tail
     turn's keeps the base and read proof its reference is made from. *)
  let record_produced_checkpoint ~history_of ~runtime_id ~attempt checkpoint =
    Option.iter (fun callback -> callback ~runtime_id ~attempt (history_of checkpoint))
      on_produced_checkpoint in
  let record_runtime_lane_terminal_error ~history_of (error : Keeper_turn_driver.lane_terminal_error) =
    runtime_walk_observed := true;
    runtime_terminal := Keeper_runtime_walk_evidence.observe_terminal
      ~runtime_id:error.origin_runtime_id ~attempt:error.origin_attempt
      ~held:error.held ~checked_waits:error.checked_waits error.lane_error;
    Option.iter (record_produced_checkpoint ~history_of ~runtime_id:error.origin_runtime_id ~attempt:error.origin_attempt)
      error.checkpoint_after;
    Option.iter (fun callback -> callback error) on_runtime_lane_terminal_error in
  let runtime_retry_deferral =
    Option.map
      (fun { Keeper_turn_driver.continuation; on_deferred } ->
         { Keeper_turn_driver.continuation
         ; on_deferred =
             (fun hint ->
                deferred_runtime_lane_ref := Some hint;
                on_deferred hint)
         })
      runtime_retry_deferral
  in
  let user_message =
    Keeper_run_prompt.sanitize_user_message user_message
  in
  Masc_runtime_events.emit_turn_start ();
  (* Cancel-safe cleanup (#9747): [Eio_guard.protect] already uses
     [Eio.Switch.on_release], so cleanup runs under cooperative cancellation
     and does not mask the outer [Eio.Cancel.Cancelled]. The turn's durable
     record is the keeper turn-records store. *)
  let safe_emit_turn_end () = Turn_helpers.emit_turn_end_safely ~keeper_name:meta.name () in
  Eio_guard.protect ~finally:safe_emit_turn_end
  @@ fun () ->
  try
  (* Turn-scoped Eio.Switch.
     Resources opened during a turn (sandbox exec handles, retry
     sub-tasks via [Keeper_turn_driver_try_provider]) that read
     [Eio_context.get_switch_opt ()] now attach to [turn_sw], not the
     server root_sw. When this [Eio.Switch.run] closes (turn end, success
     or cancellation), those resources are released — bounding per-turn FD
     growth.

     Server/dashboard fibers that read [get_switch_opt] from *outside*
     this binding are unaffected: they have no
     [Eio.Fiber] binding for [sw_key], so [get_switch_opt] falls
     through to the global atomic = server root_sw.

     The [with_turn_switch] binding propagates with [Eio.Fiber.fork]
     children, so runtime attempts and tool invocations spawned inside
     the turn body all see [turn_sw] automatically. *)
  Eio.Switch.run @@ fun turn_sw ->
  Keeper_registry.set_turn_switch ~base_path:config.base_path meta.name (Some turn_sw);
  Eio.Switch.on_release turn_sw (fun () ->
    Keeper_registry.clear_turn_switch_if_current ~base_path:config.base_path meta.name turn_sw);
  Eio_context.with_turn_switch turn_sw
  @@ fun () ->
  let runtime_id_string = runtime_id in
  let admitted = match native_resume with
    | Some resumed ->
      Some
        { Keeper_turn_start.checkpoint = Keeper_direct_native_continuation.checkpoint resumed
        ; recorded_system =
            Some
              { runtime_id = Keeper_direct_native_continuation.runtime_id resumed
              ; text = Keeper_direct_native_continuation.system_prompt resumed
              }
        }
    | None ->
      Option.bind direct_resume direct_checkpoint
      |> Option.map (fun checkpoint -> { Keeper_turn_start.checkpoint; recorded_system = None })
  in
  (* Steps 0–4: inference params, session dir, checkpoint, base prompt,
     working context, checkpoint hygiene — all in Keeper_run_context. *)
  (* Not a [let*] bind. Result.bind put every later expression -- including the
     [match setup] a hundred and seventy lines down and the turn body under it
     -- in the result monad, so the settlement this function returns could not
     appear anywhere after this point. The failure is handled here instead.

     Context preparation failing means nothing dispatched and
     [Keeper_agent_run_receipt.finalize] never ran: no receipt, and neither
     degraded-retry lane settled. *)
  match
    Keeper_turn_preview.with_preparation_result ~writer:preview
      ~turn_ref:(Option.bind preview Keeper_turn_preview.original_turn_ref)
      ~phase:Keeper_turn_preview.Context_preparation (fun () ->
    Keeper_run_context.prepare_run_context
      ~config
      ~meta
      ~profile_defaults
      ~base_dir
      ~runtime_id
      ?model_choice
      ?shared_context
      ?admitted
      ())
    |> Result.map_error (
      let checkpoint_path () =
        Keeper_checkpoint_store.agent_core_checkpoint_path
          ~session_dir:(Filename.concat base_dir
            (Keeper_id.Trace_id.to_string meta.runtime.trace_id))
          ~session_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
      in
      function
      | Keeper_run_context.Checkpoint_unread error ->
        Agent_core.Error.Io
          (FileOpFailed
            { op = "load checkpoint"
            ; path = checkpoint_path ()
            ; detail = Keeper_checkpoint_store.checkpoint_load_error_to_string error
            })
      | Keeper_run_context.Turn_system_unreadable detail ->
        Agent_core.Error.Io
          (FileOpFailed { op = "read keeper turn system"; path = checkpoint_path (); detail })
      (* #38354: the turn is not sent without the world's articles. Nothing is
         recorded against the ledger, so the next turn reads it again and
         runs as soon as it is readable. *)
      | Keeper_run_context.Base_prompt_unavailable
          (Constitution_unreadable (World_constitution_store.Unreadable { path; detail })) ->
        Agent_core.Error.Io
          (FileOpFailed { op = "load constitution ledger"; path; detail })
      | Keeper_run_context.Base_prompt_unavailable (Workspace_unavailable detail) ->
        Agent_core.Error.Config
          (Agent_core.Error.InvalidConfig { field = "keeper.remote_endpoint"; detail })
      | Keeper_run_context.Prompt_unrenderable detail ->
        Agent_core.Error.Config
          (Agent_core.Error.InvalidConfig { field = "keeper.prompt"; detail }))
  with
  | Error e ->
    Keeper_agent_result.not_dispatched e
  | Ok ctx ->
  let ctx = match admitted with
    | None -> ctx
    | Some { Keeper_turn_start.checkpoint; recorded_system = _ } ->
      let history = Keeper_turn_history.Full checkpoint in
      { ctx with Keeper_run_context.ctx_work =
          Keeper_context_runtime.context_of_turn_history history
      ; history
      ; resume_agent_core_checkpoint = Some checkpoint
      ; saved_history = Keeper_run_context.Saved_history_loaded
      ; start_turn_count = checkpoint.turn_count }
  in
  let meta = ctx.meta in
  let temperature = Keeper_config.keeper_unified_temperature () in
  let context_injector = ctx.context_injector in
  let shared_context = ctx.shared_context in
  let session = ctx.session in
  let base_system_prompt = ctx.system.Keeper_turn_system.text in
  let resume_agent_core_checkpoint = ctx.resume_agent_core_checkpoint in
  let start_turn_count = ctx.start_turn_count in
  let receipt_started_at = ctx.receipt_started_at in
  let config_root = ctx.config_root in
  let runtime_config_path = ctx.runtime_config_path in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  (* The caller allocated this number with the Owner (#52839). *)
  let manifest_keeper_turn_id = keeper_turn_id in
  let event_scope = match event_scope with
    | Some scope -> scope
    | None ->
      Keeper_turn_scope.create ~keeper_turn_id:manifest_keeper_turn_id
        ~keeper_name:meta.name
  in
  let schema_execution_scope =
    if Schema_observation.enabled () then
      Option.map (fun execution ->
        Keeper_repetition_scope.Execution.scope execution
        |> Keeper_execution_scope_id.to_json |> Yojson.Safe.to_string) repetition_execution
    else None
  in
  Schema_observation.with_wake
    ~keeper:meta.name ~trace_id ~absolute_turn:manifest_keeper_turn_id
    ~execution_scope:schema_execution_scope
    ~cause:None @@ fun () ->
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:manifest_keeper_turn_id in
  let input_metadata =
    ( Keeper_canonical_turn_store.canonical_turn_id_metadata_key
    , `String (Ids.Turn_ref.to_string turn_ref) )
    :: List.filter
         (fun (k, _) ->
            not (String.equal k Keeper_canonical_turn_store.canonical_turn_id_metadata_key))
         input_metadata
  in
  (* From here to the end of the function is the turn the log names. Its
     [Opened] is written once the turn's context is prepared and before
     the turn dispatches, and its [Closed] on every way out of what
     follows. A turn whose context could not be prepared returned above
     and is in no line. *)
  Keeper_turn_log_turn.around
    ~place:
      { keepers_dir = Workspace.keepers_runtime_dir config
      ; base_path = config.base_path
      ; keeper_name = meta.name
      ; session_dir = session.session_dir
      ; session_id = trace_id
      }
    ~turn_ref
    ~runtime:runtime_id_string
    ~task:ctx.task_evidence
    ~stimuli:(List.map Keeper_turn_log_turn.stimulus woken_by)
    ~succeeded:(fun (settlement : Keeper_agent_result.turn_settlement) ->
      Turn_fsm_laws.Finish.succeeded settlement.result)
  @@ fun turn_log ->
  (* A chat operation can resume from its checkpoint, so the turn's end
     leaves what it saved open for the turn that resumes it. A lane that
     restarts its cycle starts a new turn, so its turn's end closes. *)
  (match runtime_retry_deferral with
   | Some
       { Keeper_turn_driver.continuation = Resume_operation_checkpoint _
       ; on_deferred = _
       } -> Keeper_turn_log_turn.note_resumable_operation turn_log
   | Some { Keeper_turn_driver.continuation = Restart_cycle; on_deferred = _ } | None -> ());
  let turn_start = Mtime_clock.now () in
  (match walk_owner with
   | Keeper_turn_driver.Fleet_keeper_turn _ -> Keeper_turn_log_turn.prepare_memory_read turn_log
   | Person_keeper_turn _ | Person_keeper_guest_turn _ | Fork_walk _ | Patch_walk _
   | One_shot_walk -> ());
  let seq_ref = Atomic.make 0 in
  let runtime_manifest_context =
    Turn_helpers.runtime_manifest_context
      ~keeper_name:meta.name
      ~trace_id
      ~keeper_turn_id:manifest_keeper_turn_id
  in
  let checkpoint_path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir:session.session_dir
      ~session_id:trace_id
  in
  let append_manifest =
    Turn_helpers.make_append_manifest
      ~config
      ~keeper_name:meta.name
      ~trace_id
      ~runtime_id:runtime_id_string
      ~turn_start
      ~seq_ref
  in
  let digest_message_texts_as_joined =
    Keeper_context_digest.message_texts_as_joined
  in
  append_manifest ~site:"checkpoint_loaded"
    ~keeper_turn_id:manifest_keeper_turn_id
    ~checkpoint_path
    ~decision:
      (Keeper_runtime_manifest.with_payload_role ~payload_role:Checkpoint
        (`Assoc
          [ "loaded_checkpoint_present"
          , `Bool (Keeper_run_context.loaded_checkpoint_present ctx)
          ]))
    Keeper_runtime_manifest.Checkpoint_loaded;
  (* Capture before prompt/Gate/provider admission can synthesize a missing
     ToolResult. Native journal recovery starts from its retained initial seed,
     not the latest checkpoint that may already contain replayed settlements. *)
  let argument_demotion_seed = match native_resume with
    | Some resumed -> Keeper_direct_native_continuation.initial_messages resumed
    | None -> Keeper_context_runtime.messages_of_context ctx.ctx_work
  in
  (* Steps 5-6: turn prompt, memory/temporal context, prompt metrics,
     and user message append — Keeper_run_prompt. *)
  let prompt_user_turn_record =
    if Option.is_some native_resume then Keeper_run_prompt.Skip_already_checkpointed_user_turn
    else match direct_resume,
      Option.fold ~none:[] ~some:Keeper_hitl_resolution_batch.resolutions hitl_resolutions with
    | Some _, _ | None, _ :: _ -> Keeper_run_prompt.Skip_already_checkpointed_user_turn
    | None, [] -> user_turn_record
  in
  let prompt_ctx =
    Keeper_turn_preview.with_preparation ~writer:preview ~turn_ref:(Some turn_ref)
      ~phase:Keeper_turn_preview.Prompt_preparation (fun () ->
    Keeper_run_prompt.build_turn_context
      ~ctx
      ~build_turn_prompt
      ~user_message
      ~input_metadata
      ~config
      ~meta
      ~turn_ref
      ~history_user_source
      ~user_turn_record:prompt_user_turn_record
      ~start_turn_count)
  in
  let turn_system = prompt_ctx.Keeper_run_prompt.turn_system in
  let turn_system_prompt = turn_system.Keeper_turn_system.text in
  let dynamic_context = prompt_ctx.Keeper_run_prompt.dynamic_context in
  let temporal_context = prompt_ctx.Keeper_run_prompt.temporal_context in
  let history_messages = prompt_ctx.Keeper_run_prompt.history_messages in
  let resume_agent_core_checkpoint =
    Option.map
      (fun (checkpoint : Agent_core.Checkpoint.t) ->
        { checkpoint with messages = history_messages })
      resume_agent_core_checkpoint
  in
  let ctx_work = prompt_ctx.Keeper_run_prompt.ctx_work in
  (* 7. Set up agent — delegated to Keeper_run_tools_setup *)
    let official_client_continuation = match direct_resume with
      | Some (Gate_continuation admission) -> Keeper_direct_gate_continuation.official_client admission
      | Some (Checkpoint_continuation admission) -> Keeper_direct_checkpoint_continuation.official_client admission
      | Some (Runtime_continuation _) | None -> None in
    let native_scope = match official_client_continuation, repetition_execution with
      | Some checkpoint, Some execution -> Keeper_repetition_scope.Execution.resume execution checkpoint.frame
        |> Result.map_error Keeper_repetition_snapshot.error_to_string
      | Some _, None -> Error "native Gate resume has no original direct execution"
      | None, _ -> Ok () in
  (* An execution that ended without committing -- a server stop, a Keeper
     stopped mid-turn -- left its readings as raw ledger rows only. They are
     settled under their own turn before this execution starts counting. The
     settlement carries what this returns to the commit, which hands it back
     when every row is in the file. *)
  let settled_start =
    Keeper_unsettled_spend.settle_before_execution
      ~masc_root:(Common.masc_dir_from_base_path ~base_path:config.base_path)
      ~agent_name:meta.name
      ~created_at:meta.created_at
  in
  let outside_text =
    Keeper_outside_text.create ~config ~config_root ~meta ~principal ~chat_writer
      ~asked_for:
        (Keeper_turn_principal.of_question ~keeper_name:meta.name ~walk_owner ~chat_writer ~principal
           ~read_operation:(fun operation_id ->
             Keeper_owner_registry.operation_of_draining_child ~base_path:config.base_path
               ~keeper_name:meta.name operation_id
             |> Result.map_error Keeper_owner_registry.command_error_to_string))
      ~continuation:continuation_channel
  in
  let setup = match native_scope with
    | Error detail -> Error (checkpoint_persistence_error ~keeper_name:meta.name ~detail)
    | Ok () -> Keeper_turn_preview.with_preparation_result
      ~writer:preview ~turn_ref:(Some turn_ref)
      ~phase:Keeper_turn_preview.Tool_preparation (fun () ->
      Keeper_run_tools_setup.prepare_agent_setup
      ~outside_text
      ~workspace_root:ctx.workspace_root
      ~approval_admission
      ~principal
      ~release_post
      ~answer_source_ids:(match world_observation with
        | None -> []
        | Some observation -> List.filter_map (fun (event : Keeper_world_observation.pending_board_event) ->
            match event.event_kind with
            | Keeper_world_observation.Ask_answered_row { answer_source_id; _ } -> answer_source_id
            | Board_post_created _ | Board_post_updated _ | Board_comment_added _
            | Board_reaction_changed _ | Board_vote_cast _
            | Delegate_completed _ | Composition_completed | Fork_completed _
            | Schedule_due _ | External_attention _ | Completion_authority_rejected _
            | Task_outcome _ | Task_cancelled _ | Work_event _ -> None)
            observation.Keeper_world_observation.pending_board_events)
      ?preview
      ?observation_token
      ?dynamic_context_for_tools:prompt_ctx.dynamic_context_for_tools
      ?repetition_execution
      ~config
      ~meta
      ~profile_defaults
      ~publication_recovery
      ?continuation_channel
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?tool_result_commit_policy
      ?hitl_resolutions
      ?on_gate_deferred
      ~turn_ctx_cell
      ~ctx_work
      ~session
      ~turn_system
      ~user_message
      ~dynamic_context
      ~history_messages
      ~shared_context
      ~accepted_receipt_waits:
        (match native_resume with
         | Some resumed -> Keeper_direct_native_continuation.accepted_receipt_waits resumed
         | None -> [])
      ~start_turn_count
      ~keeper_turn_id:manifest_keeper_turn_id
      ~turn_kind
      ~runtime_id
      ~config_root
      ~runtime_config_path
      ~skill_snapshot
      ~skill_names:profile_defaults.skill_names
      ~tool_authority
      ~trajectory_acc
      ~runtime_manifest_context
      ~runtime_manifest_append:
        (fun manifest ->
           Keeper_runtime_manifest.append_best_effort
             ~site:"context_injection_hook"
             config
             manifest)
      ())
  in
  (* Section 2: prepare runtime tools and hooks. *)
  match setup with
  (* Tool/hook setup failed, so nothing dispatched and
     [Keeper_agent_run_receipt.finalize] never ran: no receipt, and neither
     degraded-retry lane settled. This arm is checked before the one below and
     so fixes the match's type -- which is why an inferred return type let the
     compiler blame the block's last expression a thousand lines down. *)
  | Error e ->
    Keeper_agent_result.not_dispatched e
  | Ok s ->
    let approval_gate = Option.map
      (fun (gate : Keeper_tool_approval_gate.t) ->
        let gate =
          Keeper_tool_approval_gate.attach gate outside_text
            ~identity_tool_index:s.Keeper_run_tools_hooks.identity_tool_index
        in
        let pre_tool_use ~identity_tool_index event =
          let decision = gate.pre_tool_use ~identity_tool_index event in
          (match decision with
           | Agent_core.Hooks.Block _ ->
             (match event with
              | Agent_core.Hooks.PreToolUse { invocation; tool_name; _ } ->
                Keeper_turn_preview.note_tool_finished
                  ~writer:preview
                  ~now:(Time_compat.now ())
                  ~tool_use_id:
                    (Some (Agent_core.Tool_contract.Invocation.tool_use_id invocation))
                  ~tool_name
              | Agent_core.Hooks.BeforeTurn _
              | Agent_core.Hooks.BeforeTurnParams _
              | Agent_core.Hooks.AfterTurn _
              | Agent_core.Hooks.AfterRestoredTurn _
              | Agent_core.Hooks.PostToolUse _
              | Agent_core.Hooks.PostToolUseFailure _
              | Agent_core.Hooks.OnStop _
              | Agent_core.Hooks.OnError _
              | Agent_core.Hooks.OnToolError _ -> ())
           | Agent_core.Hooks.Continue
           | Agent_core.Hooks.AdjustParams _
           | Agent_core.Hooks.ElicitInput _
           | Agent_core.Hooks.ElicitToolApproval _
           | Agent_core.Hooks.Nudge _
           | Agent_core.Hooks.HookFailed _ -> ());
          decision
        in
        let tool_approval (request : Agent_core.Hooks.tool_approval_request) =
          let decision = gate.tool_approval request in
          let tool_use_id =
            Some (Agent_core.Tool_contract.Invocation.tool_use_id request.invocation)
          in
          (match decision with
           | Agent_core.Hooks.Approved ->
             Keeper_turn_preview.note_tool_started
               ~writer:preview
               ~now:(Time_compat.now ())
               ~tool_use_id
               ~tool_name:request.tool_name
               ~cohort:(Some (Agent_core.Tool_contract.Invocation.schedule request.invocation))
               ~reach:(s.Keeper_run_tools_hooks.tool_reach request.tool_name)
           | Agent_core.Hooks.Denied | Agent_core.Hooks.Timed_out ->
             Keeper_turn_preview.note_tool_finished
               ~writer:preview
               ~now:(Time_compat.now ())
               ~tool_use_id
               ~tool_name:request.tool_name);
          decision
        in
        { gate with pre_tool_use; tool_approval })
      approval_gate in
    let original_gate_message = user_message in
    let prepared_gate_input = s.Keeper_run_tools_hooks.model_message in
    Option.iter (fun observe ->
      try observe ~turn_ref prepared_gate_input with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Log.Keeper.warn ~keeper_name:meta.name
          "prepared Gate input observation failed turn_ref=%s: %s"
          (Ids.Turn_ref.to_string turn_ref) (Printexc.to_string exn))
      on_gate_inputs_prepared;
    let user_message = prepared_gate_input.text in
    let user_blocks =
      match user_blocks, prepared_gate_input.replay_evidence with
      | Some blocks, _ when Option.is_some official_client_continuation ->
        Some (blocks @ prepared_gate_input.resolution_blocks)
      | Some blocks, evidence ->
        Some
          (List.fold_left
             (fun blocks evidence ->
                Keeper_gate_replay.append_model_evidence_block evidence blocks)
             blocks evidence)
      | None, _ -> None
    in
    let admission =
      (* Explicit block inputs may carry new user media or instructions beyond
         the stored resolution. Preserve their existing input path until those
         blocks have their own durable admission identity. *)
      if Option.is_some official_client_continuation then Ok None else
      match prepared_gate_input.resolutions, prepared_gate_input.replay_evidence, user_blocks with
      | _ :: _, evidence :: remaining_evidence, blocks
        when Option.is_none blocks || (match direct_resume with
          | Some (Gate_continuation _) -> true
          | Some (Checkpoint_continuation _ | Runtime_continuation _) | None -> false) ->
        (match Keeper_gate_replay.approval_input evidence with
         | Error error -> Error (Keeper_approval_input_admission.error_to_string error)
         | Ok (identity, message) ->
           let checkpoint = Keeper_context_runtime.checkpoint_of_context ctx_work in
           let checkpoint = { checkpoint with Agent_core.Checkpoint.session_id = trace_id } in
           (* Each answered Ask is its own User message here, so it carries its
              answerer as the speaker. Stamped before admission so the admitted
              copy already carries it; the admission digest leaves the speaker
              out, so stamping does not change what was admitted. *)
           let co_inputs =
             List.fold_left
               (fun result evidence ->
                  Result.bind result (fun inputs_rev ->
                    Keeper_gate_replay.approval_input evidence
                    |> Result.map_error Keeper_approval_input_admission.error_to_string
                    |> Result.map (fun input -> input :: inputs_rev)))
               (Ok []) remaining_evidence
             |> Result.map List.rev
           in
           let co_inputs =
             List.fold_left
               (fun result
                    ({ Keeper_unified_prompt.ask_id
                     ; evidence_fingerprint
                     ; text
                     ; answered_by
                     }) ->
                 Result.bind result (fun inputs ->
                   let message =
                     Agent_core.Types.make_message
                       ~metadata:
                         (Keeper_input_speaker.metadata
                            (Keeper_input_speaker.Person answered_by))
                       ~role:Agent_core.Types.User
                       [ Agent_core.Types.Text text ]
                   in
                   Keeper_approval_input_admission.answered_ask_identity
                     ~ask_id
                     ~evidence_fingerprint
                   |> Result.map_error Keeper_approval_input_admission.error_to_string
                   |> Result.map (fun identity -> inputs @ [ identity, message ])))
               co_inputs
               answered_ask_inputs
           in
           Result.bind co_inputs (fun co_inputs ->
             Keeper_approval_input_checkpoint.admit ~co_inputs ~keeper_name:meta.name
               ~session_dir:session.session_dir ~identity ~message
               (Keeper_turn_history.with_checkpoint ctx.Keeper_run_context.history checkpoint)
             |> Result.map (fun checkpoint -> Some checkpoint)))
      | _ -> Ok None
    in
    match admission with
    (* Checkpoint admission failed, so the turn never dispatched. Same shape as
       the setup and context-preparation exits above: no receipt, no lanes. *)
    | Error detail ->
      Keeper_agent_result.not_dispatched
        (checkpoint_persistence_error ~keeper_name:meta.name ~detail)
    | Ok admitted_checkpoint ->
    let admitted_checkpoint = match native_resume with
      | Some resumed -> Some (Keeper_direct_native_continuation.checkpoint resumed)
      | None -> (match admitted_checkpoint, direct_resume with
      | Some checkpoint, _ -> Some checkpoint
      | None, Some admission -> direct_checkpoint admission
      | None, None -> None) in
    let evidence_admission = match on_gate_evidence_admitted, admitted_checkpoint with
      | None, _ -> Ok ()
      | Some callback, Some checkpoint -> callback checkpoint
      | Some _, None -> Error "direct Gate continuation has no admitted checkpoint" in
    match evidence_admission with
    | Error detail ->
      Keeper_agent_result.not_dispatched
        (checkpoint_persistence_error ~keeper_name:meta.name ~detail)
    | Ok () ->
    let continue_from_checkpoint = Option.is_some admitted_checkpoint in
    let ctx_work, history, history_messages, argument_demotion_seed, resume_agent_core_checkpoint,
        user_message, user_blocks =
      match admitted_checkpoint with
      | Some checkpoint ->
        let history = Keeper_turn_history.Full checkpoint in
        ( Keeper_context_runtime.context_of_turn_history history
        , history
        , checkpoint.Agent_core.Checkpoint.messages
        (* The seed is bound to the history by position, and this one is
           whole whatever part of it the turn read. *)
        , Keeper_turn_history.from_message_zero ctx.Keeper_run_context.history
            ~whole:checkpoint argument_demotion_seed
        , Some checkpoint
        (* Native continuation reads the persisted input without appending
           this goal. Official vendor sessions still require explicit current
           input; their resume API does not import this canonical history. *)
        , user_message
        , user_blocks )
      | None ->
        let ctx_work =
          match prepared_gate_input.resolutions with
          | [] -> ctx_work
          | _ :: _ ->
            Keeper_context_runtime.append ctx_work
              (Agent_core.Types.make_message ~metadata:input_metadata
                 ~role:Agent_core.Types.User [ Agent_core.Types.Text user_message ])
        in
        ( ctx_work
        , ctx.Keeper_run_context.history
        , history_messages
        , argument_demotion_seed
        , resume_agent_core_checkpoint
        , user_message
        , user_blocks )
    in
    let cleanup_agent_setup () =
      Turn_helpers.cleanup_agent_setup ~keeper_name:meta.name s
    in
    Turn_helpers.run_with_setup_cleanup ~cleanup:cleanup_agent_setup
    @@ fun () ->
    let history_messages_digest =
      digest_message_texts_as_joined history_messages
    in
    (* These fingerprints describe the prepared source. Late tool-aware
       projection is recorded by the actual request blocks and capture. *)
    let prompt_metrics, prompt_digests, context_digest =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        ( Keeper_agent_prompt_metrics.build_prompt_metrics
            ~system_prompt:turn_system_prompt
            ~dynamic_context
            ~user_message
        , List.map
            (fun (field, text) -> field, `String (Keeper_context_digest.text text))
            [ "base_system_prompt_digest", base_system_prompt
            ; "turn_system_prompt_digest", turn_system_prompt
            ; "dynamic_context_digest", dynamic_context
            ; "temporal_context_digest", temporal_context
            ]
        , Keeper_context_digest.text
            (base_system_prompt ^ turn_system_prompt ^ dynamic_context
             ^ temporal_context ^ user_message
             ^ history_messages_digest) ))
    in
    append_manifest
      ~site:"context_injected"
      ~keeper_turn_id:manifest_keeper_turn_id
      ?checkpoint_path:
        (if Keeper_run_context.loaded_checkpoint_present ctx
         then Some checkpoint_path
         else None)
      ~decision:
        (Keeper_runtime_manifest.with_payload_role
           ~payload_role:Model_input
           (`Assoc
              (prompt_digests
               @
              [ ( "dynamic_context_projection_pending"
                , `Bool (Option.is_some prompt_ctx.dynamic_context_for_tools) )
              ; ( "history_message_count"
                , `Int
                    (Keeper_turn_history.first_message history
                     + List.length history_messages) )
              ; "history_messages_digest", `String history_messages_digest
              ; "context_window", `Int max_context
              ; "context_digest", `String context_digest
              ; ( "skill_snapshot_revision"
                , `String
                    (Skill_catalog_snapshot.snapshot_revision skill_snapshot
                     |> Skill_catalog_snapshot.snapshot_revision_to_string) )
              ; ( "skill_catalog_revision"
                , `String
                    (Skill_catalog_snapshot.catalog_revision skill_snapshot
                     |> Skill_catalog_snapshot.catalog_revision_to_string) )
              ; ( "skill_config_revision"
                , match Skill_catalog_snapshot.config_revision skill_snapshot with
                  | Some revision ->
                    `String
                      (Skill_catalog_snapshot.config_revision_to_string revision)
                  | None -> `Null )
              ; ( "skill_rejection_count"
                , `Int
                    (List.length
                       (Skill_catalog_snapshot.rejections skill_snapshot)) )
              ; ( "skill_projection_diagnostic_count"
                , `Int (List.length s.skill_projection_diagnostics) )
              ; ( "skill_projection_diagnostics"
                , `List
                    (List.map
                       (fun
                         (diagnostic :
                           Keeper_skill_catalog.projection_diagnostic) ->
                          `Assoc
                            [ ( "identity"
                              , Skill_catalog_snapshot.identity_to_yojson
                                  diagnostic.identity )
                            ; ( "code"
                              , `String
                                  (Keeper_skill_catalog.error_code
                                     diagnostic.error) )
                            ])
                       s.skill_projection_diagnostics) )
              ])))
      Keeper_runtime_manifest.Context_injected;
    (* Named for what it is: the surface handed to the lanes that cannot defer.
       The Agent Core lane sends [agent_core_tools] and then widens it, so an
       observation point that reaches for a bare [tools] is reaching for the
       wrong list -- this name makes that a compile error rather than a silent
       one. *)
    let built_tools = s.Keeper_run_tools_hooks.tools in
    let agent_core_tools = s.Keeper_run_tools_hooks.agent_core_tools in
    Schema_observation.surface ~site:Built_surface
      (fun () -> List.map (fun (tool : Agent_core.Tool.t) -> tool.schema) built_tools);
    Schema_observation.surface ~site:Agent_core_surface
      (fun () -> List.map (fun (tool : Agent_core.Tool.t) -> tool.schema) agent_core_tools);
    let loading_plan =
      Keeper_official_client_host.declared_plan
        ~on_demand:s.Keeper_run_tools_hooks.on_demand_tool_names
        ~result_bounds:s.Keeper_run_tools_hooks.result_bounds
    in
    let hooks = s.Keeper_run_tools_hooks.hooks in
    let acc = s.Keeper_run_tools_hooks.acc in
    (* The same cell the turn's tools captured when they were built: an
       attached tool loaded mid-turn has to reach the agent that is running,
       and a second cell here would leave that one empty forever. *)
    let agent_ref = s.Keeper_run_tools_hooks.agent_cell in
    let receipt_agent_core_turn_count_ref = s.Keeper_run_tools_hooks.receipt_agent_core_turn_count_ref in
    let receipt_model_used_ref = s.Keeper_run_tools_hooks.receipt_model_used_ref in
    let receipt_stop_reason_ref = s.Keeper_run_tools_hooks.receipt_stop_reason_ref in
    let receipt_runtime_observation_ref =
      s.Keeper_run_tools_hooks.receipt_runtime_observation_ref
    in
    let receipt_lane_attempt_index_ref =
      s.Keeper_run_tools_hooks.receipt_lane_attempt_index_ref
    in
    let receipt_response_text_present_ref =
      s.Keeper_run_tools_hooks.receipt_response_text_present_ref
    in
    let request_evidence_ref = ref Request_evidence.empty in
    let reply_request_ref = ref None in
    let input_segments_cache = ref None in
    let compute_input_segments (attribution : Request_evidence.attribution) input_messages =
      match !input_segments_cache with
      | Some (previous, segments) when previous == attribution -> segments
      | Some _ | None ->
      let build () =
        Schema_observation.with_site Final_attribution_bytes
          (fun () -> Keeper_agent_prompt_metrics.build_ctx_segments
            ~prompt_blocks:attribution.prompt_blocks
            ~tools:attribution.tools
            ~input_messages)
      in
      (* Final input can contain a large retained-result carrier. *)
      let submit () =
        let work = Schema_observation.capture build in
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ work
      in
      let segments = match attribution.schema_observation_scope with
        | None -> submit ()
        | Some scope -> Schema_observation.with_scope scope submit in
      input_segments_cache := Some (attribution, segments);
      segments
    in
    (* What the next provider request of this keeper turn is compared against.
       Not cleared per runtime attempt: each row names its runtime profile, so
       a lane switch between two requests stays visible in the rows. *)
    let previous_request_projection_ref =
      ref Keeper_projection_change.No_request_yet
    in
    (* The message digests this keeper turn has computed. Kept apart from the
       comparison state above: a request left undigested breaks the pair the
       next row compares, not the digest of a message that did not change.
       Only this turn fiber writes it after an awaited CPU job succeeds. A
       cancelled await leaves that job with a private snapshot, so a later
       runtime attempt cannot overlap with a worker reading or writing this
       table. *)
    let request_digest_memo = Keeper_projection_change.create_digest_memo () in
    (* Kept apart from the evidence cells rather than folded into them: the
       window cut is observed before serialization, so a turn whose request was
       refused at the wire has a real cut and no wire observation. Sharing one
       cell would let the missing half erase the half that was measured. *)
    let request_observations_rev = ref [] in
    let model_input_window_ref = ref None in
    let response_observed_model_input_ref = ref None in
    let refused_model_input_ref = ref None in
    let source_model_input_projection =
      s.Keeper_run_tools_hooks.model_input_projection
    in
    (* The owner of the last candidate this turn dispatched. Lifted before
       [model_input_projection] so the projection expects the unsplit single
       [System_context] carrier for [Official_client] attempts and the split
       [System_context]/[Outside_context] carriers for [Masc_agent_core]
       attempts; the error path below also reads this when no [run_result]
       is returned. *)
    let last_attempt : Keeper_turn_driver.runtime_attempt option ref = ref None in
    let checkpoint_owner () =
      Option.map (fun (a : Keeper_turn_driver.runtime_attempt) -> a.checkpoint_owner) !last_attempt
    in
    let context_presence ~checkpoint_owner fleet_context =
      let presence = prompt_context_presence_for_owner ~checkpoint_owner
          acc.Keeper_run_tools_hook_accumulator.extra_system_context_assembly in
      match fleet_context with
      | None -> presence
      | Some projection ->
        { presence with outside_context_present = Keeper_fleet_context.outside_present projection }
    in
    let model_input_projection messages =
      (* [messages] is the current provider attempt's transmission view: the
         carried range [Keeper_request_composition.bounded_model_input_projection]
         composed, as the wire's reasoning projection leaves it.
         The closed source projection preserves retained messages and restores
         typed Gate references in resolution order around surviving evidence.
         Exact replay bytes remain in the artifact store. Since restoration
         can insert before a surviving reference, measure the resulting view
         by its typed carrier identity rather than assuming suffix-only edits.
         Durable state and checkpoints receive the unwindowed history. *)
      match source_model_input_projection messages with
      | Error _ as error ->
        request_evidence_ref :=
          Request_evidence.observe_projection Request_evidence.Unprojected
            !request_evidence_ref;
        error
      | Ok messages ->
        (* Recompute against each selected request. A narrower retry may
           have lost the only copy of the fleet list. The original issuer
           assembly remains available for that retry and for failover. *)
        let projected_messages, fleet_context =
          match !last_attempt, acc.extra_system_context_assembly with
          | Some attempt, Some assembly
            when attempt.checkpoint_owner = Masc_agent_core && attempt.retains_outside_in_history
                 && not (Keeper_context_assembly.has_connector_personal_memory assembly) ->
            Keeper_fleet_context.project ~assembly messages
          | _ -> messages, None
        in
        let { Keeper_context_assembly.system_context_present; outside_context_present } =
          context_presence ~checkpoint_owner:(checkpoint_owner ()) fleet_context
        in
        let provider_content =
          Keeper_agent_prompt_metrics.provider_content_of_transmitted
            ~outside_context_present
            ~prompt_context_present:system_context_present
            ~messages:projected_messages
        in
        (* The failure is kept, not only logged. A warn line tells an operator
           reading logs; the record has to tell a reader of the metrics why
           the turn carries no bytes. *)
        request_evidence_ref :=
          Request_evidence.observe_projection ?fleet_context
            (Request_evidence.Projected provider_content) !request_evidence_ref;
        (match provider_content with
         | Ok _ -> ()
         | Error failure ->
           Log.Keeper.warn
             "turn input composition unavailable: keeper=%s trace=%s reason=%s"
             meta.name trace_id
             (Keeper_agent_prompt_metrics.provenance_failure_summary failure));
        Ok projected_messages
    in
    (* Attribution recorded by an official-client lane, which windows the
       provider-bound history inside the runtime and hands the result to a
       client that assembles the wire itself.

       The receipt distinguishes retransmitted MASC input from history held
       by the client; it does not distinguish Start from Resume, as documented
       by Keeper_official_client_host.transmitted_model_input. Client-owned
       native history is not measured here.
       Held_by_client_session becomes an explicit attribution gap rather than
       zero bytes or an absent receipt, so it remains distinct from a turn
       that never dispatched. *)
    let record_transmitted_model_input ~runtime_id ~tools ~transmitted =
      let () = match direct_resume with
        | Some (Gate_continuation admission) ->
          (match Keeper_direct_gate_continuation.observe_native_input
             ~prepared:prepared_gate_input ?blocks:user_blocks ~config
             ~user_message:original_gate_message admission ~transmitted:user_message with
           | Ok () -> ()
           | Error detail -> failwith detail)
        | Some (Checkpoint_continuation _ | Runtime_continuation _) | None -> () in
      (* An official turn hands its client the issuer's carrier without the
         Completion Authority and Goals Awaiting Proof blocks, so a carrier
         that held only those is not among the messages it reports. *)
      let prompt_context_present =
        Option.is_some
          (Option.bind acc.Keeper_run_tools_hook_accumulator.extra_system_context_assembly
             Keeper_official_client_host.transmitted_carrier_receipt)
      in
      let provider_content =
        match transmitted with
        | Keeper_official_client_host.Held_by_client_session ->
          Error Keeper_agent_prompt_metrics.Client_session_holds_input
        | Keeper_official_client_host.Whole_input_transmitted messages ->
          Result.map_error
            (fun failure ->
               Keeper_agent_prompt_metrics.Input_provenance_unresolved failure)
            (Keeper_agent_prompt_metrics.provider_content_of_transmitted
               ~outside_context_present:false
               ~prompt_context_present
               ~messages)
      in
      let attribution : Request_evidence.attribution =
        { runtime_profile = runtime_id
        ; schema_observation_scope = Schema_observation.current_scope ()
        ; prompt_blocks = acc.prompt_blocks
        ; provider_content
        ; tools
        }
      in
      request_evidence_ref :=
        Request_evidence.observe_attribution attribution !request_evidence_ref
    in
    (* 8. Run Agent *)
    let live_stream_consumer =
      live_stream_consumer_for_turn ~turn_kind ~on_event
    in
    let record_turn_progress, on_yield, on_resume, on_event =
      Turn_helpers.turn_progress_callbacks
        ~preview
        ~observation_token
        ~config
        ~keeper_name:meta.name
        ~downstream:on_event
    in
    (* The turn record, assembled in one place for both ways a turn ends. A
       turn that returns passes what it settled and measured. A turn cut by an
       exception passes only what it observed before the cut
       ([write_cut_turn_record] below). What both carry -- above all the
       accepted start, [response_observed_model_input], which the next turn
       reads after a restart or a lane switch (RFC-librarian-lifecycle §4.10
       rule 2) -- is read here from the turn's own cells. *)
    let usage_unavailable : Turn_record.usage =
      { input_tokens = None
      ; output_tokens = None
      ; cache_creation_input_tokens = None
      ; cache_read_input_tokens = None
      ; scope = Runtime_usage_scope.Usage_scope_unavailable
      ; input_provenance = None
      }
    in
    (* [take_execution_ids] empties the accumulator's committed inline ids,
       so the first take is kept: a cut that lands after the returning path
       took them still writes the same list. *)
    let turn_record_execution_ids_taken = ref None in
    let turn_record_execution_ids () =
      match !turn_record_execution_ids_taken with
      | Some taken -> taken
      | None ->
        let trajectory_execution_ids =
          match trajectory_acc with
          | None -> []
          | Some tacc ->
            (* entries are prepended on record; rev restores call order *)
            List.rev
              (List.filter_map
                 (fun (e : Trajectory.tool_call_entry) ->
                    Option.map Ids.Execution_id.of_string e.execution_id)
                 tacc.Trajectory.entries)
        in
        let taken =
          Keeper_run_tools_hook_accumulator.take_execution_ids acc
            ~trajectory_execution_ids
        in
        turn_record_execution_ids_taken := Some taken;
        taken
    in
    let turn_record_blocks () =
      match Request_evidence.attribution !request_evidence_ref with
      | Some (attribution : Request_evidence.attribution) ->
        attribution.prompt_blocks
      | None -> acc.prompt_blocks
    in
    let write_turn_record
          ~runtime_profile
          ~selected_model
          ~finish_reason
          ~context_window
          ?provider_context_window
          ~request_latency_ms
          ~ttfrc_ms
          ~raw_trace_run_ref
          ~usage
          ~turn_output_tokens
          ~execution_ids
          ~blocks
          ~input_components
          ~tool_surface_ref
          ()
      =
      let tctx =
        Keeper_tool_call_log_context.get_turn_context_record
          ~cell:turn_ctx_cell ()
      in
      (* Ground ctx-window/cost in real runtime facts so the
         dashboard stops fabricating 200K / Claude $3·$15. [context_window]
         is the keeper-resolved effective budget ([max_context]); pricing
         comes from the runtime binding retained in the Runtime singleton
         ([Runtime.pricing_of_runtime_id] projects binding.price_input/output
         — both option, None when the operator left runtime.toml unset, in
         which case the dashboard renders absence rather than a default). *)
      let (price_input_per_million, price_output_per_million) =
        Runtime.pricing_of_runtime_id runtime_profile
      in
      Keeper_turn_record_writer.write
        ~config
        ~keeper_name:meta.name
        ~agent_name:meta.name
        ~turn_kind
        ~trace_id
        ~absolute_turn:manifest_keeper_turn_id
        ~runtime_profile
        ~selected_model
        ~finish_reason
        ~context_window
        ?provider_context_window
        ~price_input_per_million
        ~price_output_per_million
        ~request_latency_ms
        ~ttfrc_ms
        ~request_wire_observation:
          (Option.map
             (fun (evidence : Request_evidence.wire_evidence) ->
              evidence.wire_observation)
             (Request_evidence.wire_evidence !request_evidence_ref))
        ~model_input_window:
          (Option.map
             (fun
               ( (measurement : Turn_record.model_input_measurement)
               , (observation :
                   Runtime_model_input_tail_window.window_observation) )
             ->
                { Turn_record.transmitted_atoms =
                    observation
                      .Runtime_model_input_tail_window.transmitted_atoms
                ; measurement
                ; model_input_front =
                    observation.Runtime_model_input_tail_window.model_input_front
                })
             !model_input_window_ref)
        ~response_observed_model_input:
          !response_observed_model_input_ref
        ~refused_model_input:!refused_model_input_ref
        ~raw_trace_run_ref
        ~request_observations:(List.rev !request_observations_rev)
        ~sampling:
          { temperature =
              Some
                (Runtime_inference.resolve_temperature
                   ~runtime_id:runtime_profile
                   ~fallback:(fun () -> temperature))
          ; top_p = Runtime.top_p_of_runtime_id runtime_profile
          ; max_tokens = None
          ; enable_thinking = tctx.thinking_enabled
          }
        ~usage
        ~turn_output_tokens
        ~execution_ids
        ~blocks
        ~input_components
        ~tool_surface_ref
        ()
    in
    (* The run a turn record names, whichever way the turn ended. Retention
       keeps only the traces a record names, and a tool result's original is
       read from the named run. *)
    let named_raw_trace_run_ref ~turn_trace_ref ~sink =
      match raw_trace_reference_for_turn ~turn_trace_ref ~sink with
      | None -> None
      | Some run_ref ->
        (match turn_record_raw_trace_run_ref ~expected_session_id:trace_id run_ref with
         | Ok exact_ref -> Some exact_ref
         | Error detail ->
           Log.Keeper.warn ~keeper_name:meta.name
             "raw-trace run reference omitted from turn record: worker_run_id=%s: %s"
             run_ref.worker_run_id detail;
           None)
    in
    (* A turn cut by an exception -- an operator interrupt, a restart's stop,
       any other cancellation -- never reaches the write the returning path
       makes, yet the provider may already have accepted its request. Its
       record keeps what the turn observed and writes the absences the error
       path writes: no stop reason, usage, latency or context window. It names
       the requested lane, so it names no model: after a failover the model
       another lane served would not match it. It names the run its sink last
       closed, as the error path does: AGENT_CORE closes a run under
       [Eio.Cancel.protect] before the exception leaves it, so the tool results
       the cut turn already received stay readable and retention keeps them. A
       turn cut before its first run started names none; one cut between
       failover attempts names the attempt that closed last. No tool surface and no
       input components: they cost a blob write and a CPU pass a cut turn does
       not wait for. How the turn ended is the turn log's to say
       ([Keeper_turn_log_turn.around]); the record names no outcome. *)
    let write_cut_turn_record ~sink =
      write_turn_record
        ~runtime_profile:runtime_id_string
        ~selected_model:None
        ~finish_reason:None
        ~context_window:
          (Keeper_turn_record_writer.context_window_of_turn
             ~turn_budget:max_context `Errored)
        ~request_latency_ms:None
        ~ttfrc_ms:None
        ~raw_trace_run_ref:(named_raw_trace_run_ref ~turn_trace_ref:None ~sink)
        ~usage:usage_unavailable
        ~turn_output_tokens:None
        ~execution_ids:(turn_record_execution_ids ())
        ~blocks:(turn_record_blocks ())
        ~input_components:None
        ~tool_surface_ref:None
        ()
    in
    (* Set once the returning path has written its record, so a later
       exception in the turn's tail does not write a second one. *)
    let turn_record_written = ref false in
    (* The dispatch's sink, for the cut path: it is made inside the guarded
       section, so the handler cannot name it. *)
    let dispatch_raw_trace = ref None in
    ignore (Keeper_alerting_path.ensure_sandbox_bundle ~config ~meta);
    let keeper_visible_sandbox_root = ctx.workspace_root in
    (* Tool/path confinement stays owned by MASC dispatch. Each filesystem and
       shell operation resolves its concrete target through
       [Keeper_alerting_path] and [Keeper_sandbox_containment]; AGENT_CORE receives no
       ambient path capability.

       Every way out of the dispatch and the tail below leaves one turn
       record. The returning path writes its own; an exception that leaves
       before that write -- the dispatch cut, or the tail cut before the
       record was written -- writes the cut turn's record on its way out. *)
    (match
       (* Section 3: Dispatch — call Keeper_turn_driver.run_named / Agent.run. *)
       let raw_trace = raw_trace_for_dispatch ~config ~meta in
       dispatch_raw_trace := raw_trace;
       let turn_result =
         let on_official_client_tool_boundary ~tool_name =
           official_client_tool_boundary ~repetition_execution ~tool_name
         in
         let cooperative_yield_probe =
           Some
             (fun (_ : Agent_core.Agent.Advanced.tool_boundary) ->
                let decision =
                  try
                    (* AGENT_CORE invokes this probe after tool results and the
                       checkpoint have persisted. A descriptor-typed terminal
                       effect therefore either completes the turn or fails it;
                       neither state can re-enter the provider loop. *)
                    tool_boundary_state
                      ~repetition_execution
                      (s.terminal_effect_state ())
                  with
                  | Eio.Cancel.Cancelled _ as exn -> raise exn
                  | exn ->
                    Error
                      (Agent_core.Error.Internal
                         (Printf.sprintf
                            "keeper cooperative-yield probe failed: %s"
                            (Printexc.to_string exn)))
                in
                (match decision with
                 | Ok (Runtime_agent.Yield _) ->
                    (* The loop stops at this boundary. No model response or
                       turn text follows, so nothing else would close the
                       response that the last tool return opened. *)
                    Keeper_turn_preview.note_turn_over
                      ~writer:preview ~now:(Time_compat.now ())
                 | Ok Runtime_agent.Continue ->
                   (* A recovered, already-settled tool checkpoint reaches
                      this boundary without replaying the response hook. *)
                   s.observe_tool_round ()
                 | Error _ -> ());
                decision)
         in
         let checkpoint_sidecar = ctx_work.checkpoint.Agent_core.Checkpoint.working_context in
         let source = match native_binding with
           | Some _ -> Keeper_turn_checkpoint.Native_continuation
           | None -> Keeper_turn_checkpoint.Keeper_checkpoint resume_agent_core_checkpoint
         in
         let checkpoints =
           Keeper_turn_checkpoint.create ~base_path:config.base_path ~keeper_name:meta.name
             ~session_dir:session.session_dir ~trace_id:meta.runtime.trace_id
             ~turn_id:manifest_keeper_turn_id ~turn_log ~source ~history
             ~working_context:checkpoint_sidecar
             ?on_stage:on_checkpoint_stage ()
         in
         (* masc#28885: typed pre_tool_use rejects recorded by the
            official-client host during this turn. Flushed into the
            replay checkpoint only when the turn dies, so the model can
            repair the call next turn; a surviving turn already carries
            the round-trip through its own history. *)
         let pre_tool_rejects = ref [] in
         let hooks = Keeper_turn_checkpoint.observe_stop_reason checkpoints hooks in
         let call_run_named ~raw_trace ~initial_messages () =
                let dispatch_input ~dispatch = match native_resume with
                  | Some resumed ->
                    (* Core's journal owns completion of an interrupted tool
                       cycle. Do not synthesize results before settled effects
                       have been replayed into its exact retained checkpoint. *)
                    let checkpoint = Keeper_direct_native_continuation.checkpoint resumed in
                    dispatch ~checkpoint:(Some checkpoint) checkpoint.messages
                  | None -> dispatch_after_provider_transcript_admission
                      ~messages:initial_messages ~checkpoint:resume_agent_core_checkpoint ~dispatch in
                (* Keeper does not impose a cumulative turn, time, token, or cost
                   budget. Explicit cancellation and provider/tool progress
                   boundaries settle the lane, while usage remains observational. *)
                dispatch_input
                  ~dispatch:(fun ~checkpoint initial_messages ->
                    Keeper_turn_finish.enter_driver finish;
                    Keeper_turn_driver.run_named
                      ?continuation_channel
                      ~on_memory_capacity_refusal:s.Keeper_run_tools_hooks.on_memory_capacity_refusal
                      ~fork_history:s.fork_history
                      ~runtime_id:(match native_resume with
                        | None -> runtime_id_string
                        | Some _ -> Keeper_meta_contract.runtime_id_of_meta meta)
                      ~base_path:config.base_path
                      ~media_store:(Tool_blob_media_store.of_base_path ~base_path:config.base_path)
                      ~media_readers:s.Keeper_run_tools_hooks.media_readers
                      ~keeper_name:meta.name
                      ~walk_owner
                      ~pre_tool_rejects
                      ~continue_from_checkpoint
                      ?native_binding
                      ?direct_scope:
                        (Option.map Keeper_repetition_scope.Execution.scope
                           repetition_execution)
                      ~goal:user_message
                      ?goal_blocks:user_blocks
                      ~goal_metadata:input_metadata
                      ~keeper_turn_ref:turn_ref
                      ~input_source:(Keeper_request_source.Keeper_history
                        { trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id })
                      ~raw_trace
                      ~system_prompt:turn_system_prompt
                      ~masc_tools:(Keeper_meta_contract.masc_tools meta)
                      ~tools:built_tools
                      ~loading_plan
                      ~agent_core_tools
                      ~project_for_runtime:s.Keeper_run_tools_hooks.project_for_runtime
                      ~checkpoint_sink:(Keeper_turn_checkpoint.sink checkpoints)
                      ?saved_tool_boundary_is_current:(
                        match turn_kind with
                        | Turn_record.Autonomous ->
                          Some (Keeper_turn_checkpoint.saved_tool_boundary_is_current checkpoints)
                        | Turn_record.Direct -> None)
                      ~initial_messages
                      ~history_front:
                        (Keeper_turn_history.front ~session_dir:session.session_dir history)
                      ~argument_demotion_seed
                      ~this_turn_opening:
                        (Keeper_run_prompt.this_turn_opening prompt_user_turn_record)
                      ~model_input_projection
                      ~hooks
                      ?approval_gate
                      ~runtime_manifest_context
                      ~runtime_manifest_append:
                        (fun manifest ->
                           Keeper_runtime_manifest.append_best_effort
                             ~site:"runtime_runtime"
                             config
                             manifest)
                      ?model_choice
                      ?deferred_runtime_lane
                      ?runtime_retry_deferral
                      ~checkpoint_progress:(Keeper_turn_checkpoint.progress checkpoints)
                      ~on_runtime_lane_terminal_error:
                        (record_runtime_lane_terminal_error
                           ~history_of:(Keeper_turn_checkpoint.history_of checkpoints))
                      ?on_deferred_runtime_consumed
                      ~temperature
                      ~accept:Keeper_tooling.Response.accepts_response
                      ~live_stream_consumer
                      ~caller_lane:
                        (caller_lane_of_speaker (Option.value resumes ~default:input_speaker))
                      ?on_event
                      ~on_yield
                      ~on_resume
                      ~agent_ref
                      ?checkpoint_sidecar
                      ~cache_system_prompt:true
                      ~context_injector
                      ~context:shared_context
                      ~terminal_effect_state:s.terminal_effect_state
                      ?enable_thinking:(Keeper_config.keeper_enable_thinking ())
                      ?cooperative_yield_probe
                      ?official_client_continuation
                      ?on_checkpoint_prepared
                      ?official_task_reference
                      ~on_official_client_tool_boundary
                      ?agent_core_checkpoint:checkpoint
                      ?event_bus:
                        (Option.map
                           (Keeper_turn_scope.bus ~scope:event_scope)
                           event_bus)
                      ?trace_link
                      ~on_request_observation:(fun observation ->
                        request_observations_rev := observation :: !request_observations_rev)
                      ~on_runtime_attempt:
                        (fun attempt ->
                           runtime_walk_observed := true;
                           last_attempt := Some attempt;
                           Keeper_turn_finish.attempt finish ~runtime_id:attempt.runtime_id;
                           Keeper_turn_preview.note_attempt ~writer:preview
                             ~now:(Time_compat.now ()) ~runtime_id:attempt.runtime_id
                             ~checkpoint_owner:attempt.Keeper_turn_driver.checkpoint_owner;
                           (* Reset every attempt-local request observation
                              together. Turn-local windows and response facts
                              retain their last actual observation. *)
                           request_evidence_ref := Request_evidence.empty;
                           reply_request_ref := None;
                           acc.issued_ordinary_digest <- None;
                           acc.issued_world_recall <- None;
                           s.Keeper_run_tools_hooks.on_runtime_attempt attempt)
                      ~on_runtime_attempt_error:
                        (fun ~runtime_id ~attempt ~dispatch error ->
                           runtime_walk_observed := true;
                           runtime_failures_rev :=
                             Keeper_runtime_walk_evidence.observe_failure
                               ~runtime_id ~attempt ~dispatch error :: !runtime_failures_rev;
                           Keeper_turn_preview.note_failure ~writer:preview
                             ~now:(Time_compat.now ()) ~runtime_id
                             (Agent_core.Error.to_string error);
                           (* The candidate this error belongs to, and whether
                              the walk invoked it. The caller's decision
                              record has no other source for it: a failure
                              returns no [run_result], and the lane the turn
                              was budgeted under is not always the candidate
                              that dispatched. *)
                           Option.iter
                             (fun callback -> callback ~runtime_id ~dispatch ~error)
                             on_runtime_attempt_failed;
                           (* [on_runtime_attempt] observes only materialized
                              runtimes immediately before provider dispatch.
                              A candidate that disappeared from the runtime
                              catalog is still a routed lane attempt and emits
                              a typed attempt error without reaching that
                              callback. Preserve its index too, so total
                              failure cannot collapse the manifest's routed
                              candidates back to one. [max] makes the duplicate
                              observation of an ordinary failed provider
                              idempotent. *)
                           Keeper_run_tools_setup.record_lane_attempt_index
                             receipt_lane_attempt_index_ref
                             attempt)
                      ~on_runtime_observation:
                        (fun observation ->
                           receipt_runtime_observation_ref := Some observation)
                      ~on_model_input_window_observation:
                        (fun ~measurement observation ->
                           model_input_window_ref :=
                             Some (measurement, observation))
                      ~on_response_observed_model_input:
                        (fun observation ->
                           response_observed_model_input_ref :=
                             Some observation)
                      ~on_refused_model_input:
                        (fun refused -> refused_model_input_ref := Some refused)
                      ~carried_front_seed:(fun ~runtime_id ~openings ->
                        Keeper_carried_front.read_seed
                          ~config
                          ~keeper_name:meta.name
                          ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                          ~scope:(Keeper_carried_front.For_runtime runtime_id)
                          ~openings)
                      ~official_client_composed_context:(fun () ->
                        acc.Keeper_run_tools_hook_accumulator.extra_system_context_assembly)
                      ~on_request_attribution:
                        (fun ~runtime_id ~tools ~transmitted ->
                           (* Official-client lanes send their requests
                              through their own client and never reach the
                              wire observation below, so the next AGENT_CORE
                              request cannot be compared with the one before
                              this. *)
                           previous_request_projection_ref
                           := Keeper_projection_change.Request_not_digested;
                           record_transmitted_model_input
                             ~runtime_id
                             ~tools
                             ~transmitted)
                      ~on_reply_request:
                        (fun ~runtime_id ~attempt ~node_id ~provider_turn ~wire ->
                           reply_request_ref := Some (runtime_id, attempt, node_id, provider_turn, wire))
                      ~on_request_wire_observation:
                        (fun ~runtime_id ~body_bytes ~serialized ~projected_messages ->
                           let fleet_context = Request_evidence.fleet_context !request_evidence_ref in
                           let final_provider_content =
                             match Request_evidence.projection !request_evidence_ref,
                                   projected_messages with
                             | Request_evidence.Projected (Ok _), Some messages ->
                               let { Keeper_context_assembly.system_context_present
                                   ; outside_context_present
                                   } =
                                 context_presence ~checkpoint_owner:(Some Runtime_execution.Masc_agent_core)
                                   fleet_context
                               in
                               Some (Keeper_agent_prompt_metrics.provider_content_of_transmitted
                                 ~outside_context_present
                                 ~prompt_context_present:system_context_present
                                 ~messages)
                             | Request_evidence.Projected (Error _ as failure), _ -> Some failure
                             | Request_evidence.Unprojected, _
                             | Request_evidence.Projected (Ok _), None -> None
                           in
                           (match Request_evidence.projection !request_evidence_ref with
                            | Request_evidence.Projected (Ok provider_content) ->
                              s.Keeper_run_tools_hooks.stage_skill_delivery_on_wire
                                ~runtime_id
                                ~agent_core_turn:acc.current_turn
                                provider_content
                            | Request_evidence.Projected (Error _)
                            | Request_evidence.Unprojected -> ());
                           Keeper_request_wire_observation.record
                             ~keeper_name:meta.name
                             ~runtime_id
                             ~body_bytes;
                           let request_tools =
                             Keeper_agent_tool_surface.on_the_wire
                               ~agent_cell:agent_ref
                               ~built:built_tools
                           in
                           (match final_provider_content with
                            | None -> ()
                            | Some provider_content ->
                              let provider_content =
                                Result.map_error
                                  (fun failure ->
                                     Keeper_agent_prompt_metrics
                                     .Input_provenance_unresolved failure)
                                  provider_content
                              in
                              let attribution : Request_evidence.attribution =
                                { runtime_profile = runtime_id
                                ; schema_observation_scope = Schema_observation.current_scope ()
                                ; prompt_blocks =
                                    (match fleet_context with
                                     | None -> acc.prompt_blocks
                                     | Some projection ->
                                       Keeper_fleet_context.prompt_blocks projection acc.prompt_blocks)
                                ; provider_content
                                ; tools = request_tools
                                }
                              in
                              request_evidence_ref :=
                                Request_evidence.observe_attribution attribution !request_evidence_ref);
                           let retained_messages =
                             if Option.exists Keeper_context_assembly.has_connector_personal_memory
                                  acc.extra_system_context_assembly
                             then None
                             else projected_messages
                           in
                           let wire_ordinary_digest =
                             match acc.issued_ordinary_digest, retained_messages with
                             | Some (outside_text, proof), Some messages ->
                               Keeper_provider_input_snapshot.bind_ordinary_digest ?fleet_context
                                 ~outside_text proof messages
                             | None, _ | Some _, None -> None
                           in
                           let wire_world_recall =
                             match acc.issued_world_recall, retained_messages with
                             | Some (system_text, facts), Some messages ->
                               Keeper_provider_input_snapshot.bind_world_recall ~system_text facts messages
                             | None, _ | Some _, None -> None
                           in
                           let wire_evidence : Request_evidence.wire_evidence =
                             { wire_observation =
                                 { Turn_record.runtime_profile = runtime_id
                                 ; body_bytes
                                 }
                             ; wire_schema_observation_scope = Schema_observation.current_scope ()
                             ; serialized_observation = serialized
                             ; wire_projected_messages = retained_messages
                             ; wire_ordinary_digest
                             ; wire_world_recall
                             ; wire_system_prompt = Option.bind acc.extra_system_context_assembly
                                 (fun assembly -> Option.map (fun (issued : Keeper_context_assembly.system_prompt) ->
                                     issued.text) assembly.Keeper_context_assembly.system_prompt)
                             ; wire_tools = request_tools
                             }
                           in
                           request_evidence_ref :=
                             Request_evidence.observe_wire wire_evidence !request_evidence_ref;
                           (* Compare the inner conversation view. Per-request
                              context and retained-result carriers can sit at
                              the tail before later history is appended; using
                              the final list would report a false divergence. *)
                           previous_request_projection_ref
                           := (if not (Keeper_wire_capture.enabled ())
                               then Keeper_projection_change.Request_not_digested
                               else
                                 match Request_evidence.projection !request_evidence_ref with
                                 | Request_evidence.Projected (Ok provider_content) ->
                                   Keeper_wire_capture
                                   .capture_request_projection_change
                                     ~masc_root:(Workspace.masc_dir config)
                                     ~keeper_name:meta.name
                                     ~turn_id:manifest_keeper_turn_id
                                     ~agent_core_turn:acc.current_turn
                                     ~trace_id:meta.runtime.trace_id
                                     ~runtime_profile:runtime_id
                                     ~memo:request_digest_memo
                                     ~previous:!previous_request_projection_ref
                                     ~tools:request_tools
                                     ~messages:provider_content
                                 | Request_evidence.Projected (Error _)
                                 | Request_evidence.Unprojected ->
                                   Keeper_projection_change.Request_not_digested))
                      ?on_child_content_observation:
                        (Option.map
                           (fun observe ~attempt observation ->
                              observe (Keeper_hooks_agent_core.Child_content_observed
                                {attempt; observation}))
                           on_tool_stream_observation)
                      ?on_native_task_observation:
                        (Option.map
                           (fun observe ~attempt bound ->
                              observe (Keeper_hooks_agent_core.Native_task_observed
                                {attempt; bound}))
                           on_tool_stream_observation)
                      ?on_provider_retry:
                        (Option.map
                           (fun observe ~attempt retry ->
                              observe (Keeper_hooks_agent_core.Provider_retry_observed
                                {attempt; retry}))
                           on_tool_stream_observation)
                      ?on_native_tool_progress:
                        (Option.map
                           (fun observe ~block_index ~tool_call_id progress ->
                              observe (Keeper_hooks_agent_core.Native_tool_progress
                                {block_index; tool_call_id; progress}))
                           on_tool_stream_observation)
                      ?on_native_tool_completion:
                        (Option.map
                           (fun observe ~block_index ~tool_call_id completion ->
                              observe (Keeper_hooks_agent_core.Native_tool_completion
                                {block_index; tool_call_id; completion}))
                           on_tool_stream_observation)
                      ?on_tool_execution:
                        (Option.map
                           (fun observe ~block_index ~tool_call_id ~execution_id ->
                              observe (Keeper_hooks_agent_core.Official_tool_result
                                { block_index; tool_call_id; execution_id }))
                           on_tool_stream_observation)
                      ~on_official_client_result_handoff:
                        s.Keeper_run_tools_hooks.observe_official_client_result_handoff
                      ~on_official_client_native_action:
                        s.Keeper_run_tools_hooks.observe_official_client_native_action
                      ~on_official_client_usage_report:
                        s.Keeper_run_tools_hooks.observe_official_client_usage_report
                      ())
         in
         (* Trace-store failure isolation: [raw_trace_for_dispatch]
                 degrades to [None] (turn runs untraced, typed record
                 emitted) — sink trouble never fails the turn pre-dispatch. *)
         (match
              let run =
                Keeper_turn_checkpoint.with_dispatch checkpoints (fun () ->
                  call_run_named ~raw_trace ~initial_messages:history_messages ())
              in
              (* The run of this turn has returned, so nothing it began is
                 still open. A stream block whose end never came, such as a
                 native run with no result frame, would otherwise stay open
                 through the turn's tail. *)
              Keeper_turn_preview.note_turn_over ~writer:preview ~now:(Time_compat.now ());
              run
          with
               | Error e ->
                 (match
                    Keeper_official_client_host.persist_pre_tool_rejects
                      ~keeper_name:meta.name
                      ~session_dir:session.session_dir
                      ~session_id:
                        (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                      !pre_tool_rejects
                  with
                  | Ok 0 -> ()
                  | Ok persisted ->
                    Log.Keeper.info
                      "%s: persisted %d rejected tool round-trip(s) from the \
                       failed turn into the replay checkpoint (masc#28885)"
                      meta.name
                      persisted
                  | Error detail ->
                    Log.Keeper.warn
                      "%s: failed-turn reject round-trips could not be \
                       persisted: %s"
                      meta.name
                      detail);
                 Error (terminal_effect_failure_error e (s.terminal_effect_state ()))
               | Ok selected_run ->
                 Option.iter
                   (fun callback ->
                      callback ~runtime_id:selected_run.Keeper_turn_driver.selected_runtime_id)
                   on_runtime_selected;
                 let result = selected_run.Keeper_turn_driver.run_result in
                 Option.iter (record_produced_checkpoint
                   ~history_of:(Keeper_turn_checkpoint.history_of checkpoints)
                   ~runtime_id:selected_run.selected_runtime_id
                   ~attempt:selected_run.lane_attempt_index) result.checkpoint;
                 let selected_runtime_id = selected_run.selected_runtime_id in
                 let selected_max_context = selected_run.selected_max_context in
                 let checkpoint_owner = selected_run.checkpoint_owner in
                 let lane_attempt_index = selected_run.lane_attempt_index in
                 let post_turn_t0 = Keeper_timing.start () in
                 (* Section 4: Result processing — parse response, handle tool calls, validate contracts. *)
                (* RFC-MASC-004: AfterTurn hooks flush incrementally during
          Agent.run. Post-run episode creation requires an explicit
          flush_incremental call since AfterTurn already fired. *)
                 let text = Llm_provider.Types.text_of_content result.response.content in
                 let manifest_model_label =
                   Boundary_redaction.to_string
                     Boundary_redaction.runtime_model_label
                 in
                 receipt_agent_core_turn_count_ref := Some result.turns;
                 receipt_model_used_ref :=
                   Option.bind
                     result.runtime_observation
                     (fun observation -> observation.selected_model);
                 receipt_stop_reason_ref := Some result.stop_reason;
                 receipt_runtime_observation_ref := result.runtime_observation;
                 receipt_lane_attempt_index_ref := Some lane_attempt_index;
                 (* Thinking is now persisted per-turn inside the after_turn
                    hook (Keeper_hooks_agent_core), untruncated, for EVERY turn. The
                    old post-run single-shot capture here saved only the final
                    turn's reasoning and would double-write the terminal turn
                    now, so it was removed. *)
                 let actual_keeper_tool_names =
                   Keeper_agent_result.tool_names_of_calls (List.rev acc.tool_calls)
                 in
                 let progress_keeper_tool_names =
                   progress_keeper_tool_names_for_contract
                     ~actual_keeper_tool_names
                     ~tool_calls:acc.tool_calls
                 in
                 let usage = Inference_utils.usage_of_response result.response in
                 let ctx_composition
                   : Keeper_agent_prompt_metrics.ctx_composition_metrics
                   =
                   let input_tokens, input_provenance =
                     match result.runtime_observation with
                     | Some { request_context = Some context; _ } ->
                       Some context.Runtime_observation.input_tokens, Some context.provenance
                     | Some { usage_scope = Runtime_usage_scope.Per_request; _ }
                       when usage.input_tokens > 0 ->
                       (* This is the completed provider request's own response,
                          not an official client's context estimate. *)
                       Some usage.input_tokens, Some Turn_input_provenance.Measured_request
                     | Some
                         { usage_scope =
                             ( Runtime_usage_scope.Per_request
                             | Runtime_usage_scope.Turn_total
                             | Runtime_usage_scope.Conversation_cumulative
                             | Runtime_usage_scope.Usage_scope_unavailable )
                         ; _
                         }
                     | None -> None, None
                   in
                   (* Absent evidence and unresolved provenance are recorded
                      as what they are. Writing a zero here is what let a
                      reader conclude the largest tool surfaces in the fleet
                      cost nothing (masc#32995). *)
                   let attribution =
                     match Request_evidence.attribution !request_evidence_ref with
                     | None ->
                       Keeper_agent_prompt_metrics.Not_measured
                         Keeper_agent_prompt_metrics.Dispatch_not_reached
                     | Some (attribution : Request_evidence.attribution) ->
                       (match attribution.provider_content with
                        | Error gap ->
                          Keeper_agent_prompt_metrics.Not_measured gap
                        | Ok input_messages ->
                          Keeper_agent_prompt_metrics.Attributed
                            { runtime_profile = attribution.runtime_profile
                            ; segments = compute_input_segments attribution input_messages
                            })
                   in
                   { Keeper_agent_prompt_metrics.input_tokens
                   ; input_provenance
                   ; attribution
                   }
                 in
                 let completion_observation ()
                     : Keeper_execution_receipt.completion_contract_result =
                   Contract_helpers.observed_completion_evidence
                     ~actual_keeper_tool_names:progress_keeper_tool_names
                     ~stop_reason:result.stop_reason
                     ~response_text_present:(String.trim text <> "")
                 in
                 let completion_observation = completion_observation () in
                 acc.receipt_completion_contract_result <- completion_observation;
                 (* Root B (#22710): capture the world-observation actionable
                    signal alongside the contract status so the receipt carries
                    the real "is there anything to do" signal. [operator_disposition]
                    uses it to replace the [goal_ids = []] proxy. [None] when no
                    observation was threaded (disposition stays broadcast-required;
                    conservative). *)
                 acc.receipt_actionable_signal <-
                   Option.map
                     (fun obs ->
                       Keeper_contract_classifier.classify_actionable_signal
                         (Keeper_contract_classifier.of_keeper_world_observation obs))
                     world_observation;
                     (let response_text =
                        Keeper_turn_response_contract.normalize_response_text_for_finalization
                          ~run_result:result
                          ~text
                      in
                        let terminal_effect_state = s.terminal_effect_state () in
                        let turn_outcome =
                          finalize_turn_surface ~response_text
                            ~stop_reason:result.stop_reason terminal_effect_state
                        in
                        let final_agent_core_turn_ordinal =
                          Runtime_agent.final_provider_turn_ordinal result.stop_reason
                        in
                        (match turn_outcome with
                         | Error e -> Error e
                         | Ok (turn_outcome, terminal_effect_receipt) ->
                           Keeper_agent_run_finalize_response.finalize
                             ~config ~meta ~turn_ref
                             ~session ~append_manifest
                             ~model:manifest_model_label
                             ~acc
                             ~result
                             ~last_persisted_checkpoint:(Keeper_turn_checkpoint.last_persisted checkpoints)
                             ~save_closing_checkpoint:(Keeper_turn_checkpoint.save_closing checkpoints)
                             ~history_as_saved:(Keeper_turn_checkpoint.history_as_saved checkpoints)
                             ~final_agent_core_turn_ordinal
                             ~checkpoint_persistence_error
                             ~turn_log
                             ~post_turn_t0
                             ~runtime_id_string:selected_runtime_id
                             ~max_context:selected_max_context
                             ~checkpoint_owner
                             ~official_client_settlement:selected_run.official_client_settlement
                             ~history_messages
                             ~prompt_metrics ~ctx_composition ~usage
                             ~receipt_response_text_present_ref
                             ~history_assistant_source
                             ~raw_response_text:response_text
                             ~turn_outcome
                             ~terminal_effect_receipt
                             ~user_message
                             ~input_speaker
                             ~capture_replay_response:
                               (fun ~response_text ->
                                 (* Phase O observability: capture the exact
                                    assistant text persisted for next-turn replay,
                                    after response finalization has applied
                                    suppression and internal-markup stripping. The
                                    capture is best-effort and gated by
                                    [wire_capture] enabled. *)
                                 Keeper_wire_capture.capture_response
                                   ~base_path:config.base_path
                                   ~keeper_name:meta.name
                                   ~turn_id:manifest_keeper_turn_id
                                   ~agent_core_turn:result.turns
                                   ~trace_id:meta.runtime.trace_id
                                   ~response_text
                                   ())
                             )))
               in
       (* An official-client turn that fails never reaches [finalize], yet its
          input is already a fragment and its tools may already have acted.
          Persist its tool observations and client-turn ledger line here. *)
       (match turn_result, checkpoint_owner () with
        | Error _, Some Runtime_execution.Official_client ->
          Keeper_agent_run_finalize_response.record_errored_official_turn
            ~config
            ~meta
            ~turn_ref
            ~session
            ~tool_observations:(List.rev acc.tool_calls)
        | Error _, (Some Runtime_execution.Masc_agent_core | None) | Ok _, _ -> ());
       (* The lane this turn leaves behind, and the lane an earlier turn left
          for this one. They used to be merged into one runtime slot with the
          new deferral winning, so a receipt could read "retry applied"
          against a runtime this turn had only queued. Both travel now, and
          [Keeper_agent_run_receipt.degraded_retry_taken_up] says whether the
          turn got far enough to run the lane it was handed. *)
       let degraded_retry_deferred =
         Option.map
           Keeper_error_classify.degraded_retry_of_deferred_lane
           !deferred_runtime_lane_ref
       in
       let degraded_retry_hint =
         Option.map
           Keeper_error_classify.degraded_retry_of_deferred_lane
           deferred_runtime_lane
       in
       let settled_runtime_id =
         match turn_result with
         | Ok result -> result.runtime_id
         | Error _ -> runtime_id_string
       in
       let settled_context_window =
         Keeper_turn_record_writer.context_window_of_turn
           ~turn_budget:max_context
           (match turn_result with Ok _ -> `Produced_result | Error _ -> `Errored)
       in
       let receipt_result =
         Keeper_agent_run_receipt.finalize ~finish
           ~execution_scope:(Option.map Keeper_repetition_scope.Execution.scope repetition_execution)
           ~config
           ~meta
           ~manifest_keeper_turn_id
           ~runtime_id:settled_runtime_id
           ~keeper_visible_sandbox_root
           ~receipt_started_at
           ~runtime_manifest_context
           ~acc
           ~degraded_retry_hint
           ~degraded_retry_deferred
           ~turn_result
           ~receipt_agent_core_turn_count_ref
           ~receipt_stop_reason_ref
           ~receipt_runtime_observation_ref
           ~receipt_lane_attempt_index_ref
           ~runtime_lane_evidence:
             (if !runtime_walk_observed then
                Some {Keeper_runtime_walk_evidence.failures=List.rev !runtime_failures_rev;
                      terminal= !runtime_terminal}
              else None)
           ~receipt_response_text_present_ref
           ~spend:(s.Keeper_run_tools_hooks.spend_attempts ())
           ~settled_start
           ()
       in
       (* TurnRecord — same per-keeper-turn cadence as the
          receipt above. Trajectory IDs cover direct calls; committed inline
          child rows contribute their own canonical IDs from this run's scoped
          collector. Sampling reads the last agent-core turn's effective values
          from the turn context cell. *)
       let reply_capture =
        let execution_ids = turn_record_execution_ids () in
        let usage : Turn_record.usage =
          match turn_result with
          | Ok
              { runtime_observation =
                  Some { request_context = Some (context : Runtime_observation.request_context); _ }
              ; _
              } ->
            (* A runtime that reports its newest request apart from the
               turn's spend records that request here: this record's readers
               ask what one request carried. Its output is there when the
               runtime reports that request's final count; the turn's output
               goes to [turn_output_tokens] below, under its own scope. After
               a compaction Codex reports an estimate of the whole new
               history instead, and [input_provenance] says so: the number
               stays but no longer claims a request was dispatched at that
               size. *)
            { input_tokens = Some context.input_tokens
            ; output_tokens = context.output_tokens
            ; cache_creation_input_tokens =
                Option.bind context.cache (fun cache -> cache.cache_creation_input_tokens)
            ; cache_read_input_tokens =
                Option.bind context.cache (fun cache -> cache.cache_read_input_tokens)
            ; scope = Runtime_usage_scope.Per_request
            ; input_provenance = Some context.provenance
            }
          | Ok result when result.usage_reported ->
            (* Cache counts travel with the turn rather than being dropped: a large
               input_tokens on a cache-heavy turn and one on a genuinely large prompt
               read identically without them, and the ctx-fill denominator below is the
               conversation ceiling, so the difference is what an operator acts on. *)
            Turn_record.usage_of_reported_counts
              ~scope:result.usage_scope
              ~usage:result.usage
              ~telemetry:result.inference_telemetry
          | Ok _ | Error _ -> usage_unavailable
        in
        (* The turn's output rides apart from [usage] only when [usage] is
           the newest request's: then the spend is a client-turn total and
           its output is the turn's, not that request's. *)
        let turn_output_tokens =
          match turn_result with
          | Ok
              ({ runtime_observation = Some { request_context = Some _; _ }
               ; usage_reported = true
               ; usage_scope = Runtime_usage_scope.Turn_total
               ; _
               } as result) ->
            Some result.usage.output_tokens
          | Ok
              { usage_scope =
                  ( Runtime_usage_scope.Per_request
                  | Runtime_usage_scope.Turn_total
                  | Runtime_usage_scope.Conversation_cumulative
                  | Runtime_usage_scope.Usage_scope_unavailable )
              ; _
              }
          | Error (Agent_core.Error.Api _) | Error (Agent_core.Error.Provider _)
          | Error (Agent_core.Error.Agent _) | Error (Agent_core.Error.Mcp _)
          | Error (Agent_core.Error.Config _) | Error (Agent_core.Error.Serialization _)
          | Error (Agent_core.Error.Io _) | Error (Agent_core.Error.Orchestration _)
          | Error (Agent_core.Error.Media _)
          | Error (Agent_core.Error.Internal _) | Error (Agent_core.Error.Internal_carried _) -> None
        in
        let request_latency_ms : int option =
          (* Wall-clock duration of the provider call in
             milliseconds, sourced from AGENT_CORE
             [inference_telemetry.request_latency_ms]. The AGENT_CORE transport
             layer ([complete_common.patch_telemetry] non-streaming,
             [complete_stream] streaming) synthesizes it whenever a response
             is produced. Both [inference_telemetry] and the field itself are
             [option] (the transport layer may not synthesize a latency for
             every code path), so [Option.bind] flattens the two layers
             rather than nesting option-of-option; on the error path the
             dashboard renders absence for the generation phase rather than a
             fabricated duration. *)
          match turn_result with
          | Ok result ->
              Option.bind result.inference_telemetry (fun t ->
                t.request_latency_ms)
          | Error _ -> None
        in
        let ttfrc_ms : float option =
          (* Time-to-first-response-chunk (wall-clock, ms),
             sourced from AGENT_CORE [inference_telemetry.ttfrc_ms]. The streaming
             transport ([complete_stream]) fills it for every provider on the
             first SSE chunk, so it is populated across the streaming keeper
             fleet; non-streaming turns and the error path leave it [None].
             Both [inference_telemetry] and the field are [option], so
             [Option.bind] flattens (same pattern as [request_latency_ms]
             above). The decode (post-first-chunk) duration is NOT derived
             from request_latency_ms - ttfrc_ms. *)
          match turn_result with
          | Ok result ->
              Option.bind result.inference_telemetry (fun t -> t.ttfrc_ms)
          | Error _ -> None
        in
        (* Views derive, no view-side repair: ground the
           inspector's [selected_model] and [finish_reason] in the same refs
           the execution receipt already records this turn. [selected_model]
           is the successful attempt's observed model; [finish_reason] is
           the keeper stop reason serialized through the receipt SSOT
           ([Keeper_execution_receipt.stop_reason_to_string]). Both are
           [None] on the error path (receipt refs unset), never a
           fabricated value. *)
        (* The names and schema sizes of the surface this request carried.
           [input_components] records what the schemas cost; without this the
           byte total can never be resolved back into which tools it was.

           Stored as a content-addressed blob and referenced by its canonical
           marker: the surface repeats almost unchanged from turn to turn, so
           inlining it would repeat in every record what one blob holds once.
           The maintenance scan already walks the keepers root these records
           live under and recognises the marker, so the blob stays reachable
           for as long as the record does.

           [None] when the turn recorded no request evidence, or when the put
           failed -- an unwritable blob is an absent reference, never a marker
           pointing at bytes that are not there. *)
        let tool_surface_ref =
          match Request_evidence.attribution !request_evidence_ref with
          | None -> None
          | Some (attribution : Request_evidence.attribution) ->
            let request_tools = attribution.tools in
            let payload =
              Yojson.Safe.to_string
                (Turn_record.tool_surface_to_json
                   (List.map
                      (fun (tool : Agent_core.Tool.t) ->
                         (* Record the exact provider wire schema; storage-only
                            derived parameters are excluded. *)
                         { Turn_record.name = tool.Agent_core.Tool.schema.name
                         ; schema_bytes =
                             let count () =
                               Schema_observation.measure
                                 ~site:Final_attribution_bytes ~schema:tool.Agent_core.Tool.schema
                                 (fun () -> Agent_core.Base.Tool.wire_bytes_of_schema
                                   tool.Agent_core.Tool.schema)
                             in
                             (match attribution.schema_observation_scope with
                              | None -> count ()
                              | Some scope ->
                                Schema_observation.with_scope scope count)
                         })
                      request_tools))
            in
            let store = Tool_blob_store.create ~base_path:config.base_path in
            (match
               Tool_blob_store.put_durable
                 store
                 ~bytes:payload
                 ~mime:"application/json"
             with
             | reference ->
               Some
                 (Tool_output.encode_for_agent_core
                    (Tool_output.Stored reference))
             | exception (Sys_error _ | Unix.Unix_error _ | Eio.Io _ as exn) ->
               Log.Keeper.warn ~keeper_name:meta.name
                 "tool surface blob omitted from turn record: %s"
                 (Printexc.to_string exn);
               None)
        in
        let input_components =
          match Request_evidence.attribution !request_evidence_ref with
          | None -> None
          | Some (attribution : Request_evidence.attribution) ->
            (match attribution.provider_content with
             | Error _ -> None
             | Ok input_messages ->
               let segments = compute_input_segments attribution input_messages in
               Some
                 (List.map
                    (fun
                      (component,
                       (segment :
                         Keeper_agent_prompt_metrics.prompt_segment_metrics)) ->
                       { Turn_record.component = component
                       ; bytes = segment.bytes
                       })
                    segments))
        in
        let blocks = turn_record_blocks () in
        let raw_trace_run_ref =
          let turn_trace_ref =
            match turn_result with
            | Ok { trace_ref; _ } -> trace_ref
            | Error _ -> None
          in
          named_raw_trace_run_ref ~turn_trace_ref ~sink:raw_trace
        in
        let provider_context =
          match turn_result with
          | Ok result -> result.runtime_observation
          | Error _ -> None
        in
        let availability =
          match Request_evidence.wire_evidence !request_evidence_ref with
         | Some
             { serialized_observation = Some wire
             ; wire_projected_messages = Some messages
             ; wire_ordinary_digest
             ; wire_world_recall
             ; wire_system_prompt = Some system_prompt
             ; wire_tools = tools
             ; wire_schema_observation_scope
             ; wire_observation = { runtime_profile = wire_runtime_profile; _ }
             ; _
             } ->
           let reply_request_node_id =
             match receipt_result.Keeper_agent_result.result, !reply_request_ref with
             | Ok { runtime_id; turn_outcome; stop_reason; _ },
               Some (observed_runtime, attempt, node_id, provider_turn, observed_wire) ->
               (match stop_reason with
                | Runtime_agent.Completed { provider_turn_ordinal } ->
                  if Keeper_turn_outcome.equal turn_outcome Keeper_turn_outcome.Visible_reply
                     && String.equal runtime_id observed_runtime
                     && Some attempt = !receipt_lane_attempt_index_ref
                     && provider_turn = provider_turn_ordinal
                     && observed_wire == wire
                  then
                    (* Both consumers received the same serialization observation.
                       Equal bytes on a different request do not bind this capture. *)
                    Some node_id
                  else None
                | Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _ -> None)
             | Ok _, _ | Error _, _ -> None in
           let write () = Keeper_provider_input_snapshot.write_best_effort
             ~config
             ~keeper:meta.name
             ~trace_id
             ~absolute_turn:manifest_keeper_turn_id
             ~runtime_profile:wire_runtime_profile
             ~wire
             ~reply_request_node_id
             ~automatic_memory_digest:wire_ordinary_digest
             ~automatic_world_recall:wire_world_recall
             ~system_prompt
             ~messages
             ~tools
           in
           let archived =
             match wire_schema_observation_scope with
             | None -> write ()
             | Some scope -> Schema_observation.with_scope scope write
           in
           (match reply_request_node_id, archived with
            | Some _, Some id -> Keeper_reply_capture.Captured id
            | Some _, None -> Keeper_reply_capture.Storage_failed
            | None, _ -> Keeper_reply_capture.Unobserved)
         | Some { serialized_observation = None; _ }
         | Some { wire_projected_messages = None; _ }
         | Some { wire_system_prompt = None; _ }
         | None -> Keeper_reply_capture.Unobserved
        in
        write_turn_record
          ~runtime_profile:settled_runtime_id
          ~selected_model:!receipt_model_used_ref
          ~finish_reason:
            (Option.map
               Keeper_execution_receipt.stop_reason_to_string
               !receipt_stop_reason_ref)
          ~context_window:settled_context_window
          ?provider_context_window:
            (Option.bind provider_context
               (fun observation -> observation.reported_context_window))
          ~request_latency_ms
          ~ttfrc_ms
          ~raw_trace_run_ref
          ~usage
          ~turn_output_tokens
          ~execution_ids
          ~blocks
          ~input_components
          ~tool_surface_ref
          ();
        turn_record_written := true;
        prune_raw_traces_after_turn_record ~config ~meta raw_trace;
        Keeper_agent_run_receipt.retire_delivered ~keeper_name:meta.name
          ~turn_result ~settled:receipt_result.Keeper_agent_result.result
          acc.Keeper_run_tools_hook_accumulator.delivered_source_invalidations;
        (* Project the same record onto the ambient
           turn span. Both turn drivers (unified "invoke_agent <keeper>"
           and direct "keeper_turn") keep their span open across this
           tail on the same fiber, so one add_attrs covers both. The
           OTel value type has no array — blocks serialize through the
           Turn_record codec (single encoding SSOT), execution ids join
           with commas. *)
        Otel_spans.add_attrs
          ~attrs:
            [ ( Otel_genai.Attr_key.masc_turn_blocks
              , `String
                  (Yojson.Safe.to_string
                     (`List
                        (List.map Turn_record.prompt_block_to_json blocks))) )
            ; ( Otel_genai.Attr_key.masc_turn_profile
              , `String settled_runtime_id )
            ; ( Otel_genai.Attr_key.masc_turn_execution_ids
              , `String
                  (String.concat ","
                     (List.map Ids.Execution_id.to_string execution_ids)) )
            ]
          ();
        match receipt_result.Keeper_agent_result.result with
        | Ok { turn_outcome = Visible_reply; _ } ->
          Some { Keeper_reply_capture.turn_ref; availability }
        | Ok { turn_outcome =
                 (Terminal_effect_settled | Continuation_checkpoint
                 | Input_restart | Awaiting_gate_approval
                 | No_visible_reply); _ }
        | Error _ -> None
       in
       { receipt_result with reply_capture }
     with
     | settlement -> settlement
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       (* Protected: a cancelled fiber cannot write a file, and this record is
          what the cut keeps. Nothing raised here replaces [exn]: a failed
          write is logged, and the turn's own exception -- its cancellation
          included -- is raised again below. *)
       if not !turn_record_written then
         Eio.Cancel.protect (fun () ->
           match write_cut_turn_record ~sink:!dispatch_raw_trace with
           | () -> ()
           | exception write_exn ->
             Log.Keeper.warn ~keeper_name:meta.name
               "turn record of a cut turn not written: trace=%s turn=%d err=%s"
               trace_id manifest_keeper_turn_id (Printexc.to_string write_exn));
       Printexc.raise_with_backtrace exn backtrace)
with
| exn when Keeper_registry_types.is_operator_interrupt exn ->
  (* Every delivery shape — bare at the [Switch.run] boundary,
     [Cancelled]-wrapped inside the switch, [Finally_raised]/[Multiple]
     combinations — records the same failure reason and re-raises
     unchanged (#28810, #28868 review). *)
  Keeper_registry.set_failure_reason
    ~base_path:config.base_path meta.name (Some Keeper_registry.Operator_interrupt);
  raise exn
| Eio.Cancel.Cancelled _ as ce ->
  raise ce
