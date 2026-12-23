open Result.Syntax

(** Keeper_turn_driver — MASC named-runtime execution entry points.

    Public API for running AGENT_CORE agents through MASC-managed named runtime
    profiles ([run_named]), with optional MASC tool bridging variants.

    Owns one Keeper turn over the MASC runtime boundary. *)

(* Sub-module includes (God file decomposition).
   Each sub-module is self-contained; the facade re-exports everything
   so existing callers do not need qualification. *)
include Runtime_agent_core_runner
include Keeper_internal_error
include Keeper_turn_driver_helpers

type output_contract = Provider_default | Tool_verdict


type named_run_result =
  { run_result : Runtime_agent.run_result
  ; official_client_settlement : Keeper_official_client_session_store.t option
  ; selected_runtime_id : string
  ; selected_max_context : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; lane_attempt_index : int
  }

type runtime_attempt =
  { routing_run_id : string
  ; runtime_id : string
  ; lane_attempt_index : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; supports_request_only_context : bool
  ; retains_outside_in_history : bool
  ; tool_result_inline_ceiling_bytes : int
  ; tool_surface_enabled : bool
  ; usage_report : Runtime_execution.usage_report
  }

let selected_runtime_result ?official_client_settlement (runtime : Runtime_instance.t) ~lane_attempt_index result =
  Result.map
    (fun run_result ->
       { run_result
       ; official_client_settlement
       ; selected_runtime_id = runtime.id
       ; selected_max_context = Runtime_instance.max_context_of_runtime runtime
       ; checkpoint_owner = Runtime_execution.checkpoint_owner runtime.execution
       ; lane_attempt_index
       })
    result
;;

(* Only the returned provider-turn witness establishes that this candidate
   answered. A client count or a restored counter is not that observation. *)
let run_result_answered (run_result : Runtime_agent.run_result) =
  match run_result.Runtime_agent.stop_reason with
  | Runtime_agent.Completed _
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ -> true
  | Runtime_agent.InputRequired _ -> false
;;

(* A native-client HTTP failure may come with execution from its own
   terminal. Otherwise a complete prompt handoff permits reporting the gap,
   while a pre-transmission refusal has no execution observation. *)
let official_client_observation ~keeper_name ?turn_id ~runtime_id
    ~prompt_sent_at ?failed_execution ~execution_result result =
  let accept observation =
    let acceptance = match result with
      | Ok _ -> Runtime_observation.Accepted
      | Error error -> Runtime_observation.Rejected (Agent_core.Error.to_string error) in
    Runtime_observation.record_host_acceptance ~keeper_name ?turn_id observation acceptance
  in
  match execution_result with
  | Ok (execution : Runtime_agent.run_result) ->
    Option.map accept execution.runtime_observation
  | Error error ->
    (match failed_execution with
     | Some observation -> Some (accept observation)
     | None ->
       Option.map (fun _ -> Runtime_observation.observe_uncaptured_failure
         ~runtime_id ~keeper_name ?turn_id ~error:(Agent_core.Error.to_string error) ())
         prompt_sent_at)
;;

let apply_official_client_accept ~runtime_id ~accept ~terminal_effect_state
    (run_result : Runtime_agent.run_result) =
  match run_result.stop_reason, terminal_effect_state () with
  | ( Runtime_agent.Completed _
    , Keeper_tools_agent_core.Terminal_effect_completed _ ) ->
    Ok run_result
  | (Runtime_agent.Completed _, (Keeper_tools_agent_core.Terminal_effect_open | (Keeper_tools_agent_core.Deferred_tool_result | (Keeper_tools_agent_core.External_effect_deferred | Keeper_tools_agent_core.Terminal_effect_failed _))))
  | ((Runtime_agent_context.Yielded_to_durable_stimulus _ | Runtime_agent_context.Rolled_over _ | Runtime_agent_context.InputRequired _), _) -> Keeper_turn_driver_try_provider.apply_accept
      ~runtime_id
      ~accept
      run_result
;;

let settle_accepted_official_client_results ~pending_result_receipts result =
  Result.bind result (fun (accepted : Runtime_agent.run_result) ->
    let settled = match pending_result_receipts with
      | None -> Ok ()
      | Some consumption -> Keeper_client_tool_outbox.settle_consumption consumption
          ~stop_reason:accepted.stop_reason
          |> Result.map_error Keeper_official_client_host.internal_error in
    Result.map (fun () -> accepted) settled)
;;

(* An official-client Gate or checkpoint continuation resumes the vendor
   session of one runtime. Check the resolved execution again at the adapter
   boundary even after selecting its retained id from the lane (#38402). The
   continuation's runtime id resolving to a non-official execution is a
   changed definition of that runtime, which no other candidate repairs. *)
let official_continuation_admission ~continuation_runtime_id ~attempt_runtime_id
    ~checkpoint_owner =
  match continuation_runtime_id with
  | None -> Ok ()
  | Some expected_runtime_id when not (String.equal expected_runtime_id attempt_runtime_id) ->
    Error
      (Keeper_official_client_session_refusal.core_error
         Keeper_official_client_session_refusal.Continuation_on_other_runtime)
  | Some (_ : string) ->
    (match checkpoint_owner with
     | Runtime_execution.Official_client -> Ok ()
     | Runtime_execution.Masc_agent_core ->
       Error
         (Agent_core.Error.Internal
            "official-client continuation runtime no longer runs an official client"))
;;

type attempt_inference_policy =
  { attempt_enable_thinking : bool option
  ; attempt_preserve_thinking : bool option
  }

let attempt_inference_policy
    ~runtime_id
    ~fallback_enable_thinking
    ()
  =
  let runtime_seed = Runtime_inference.for_runtime ~name:runtime_id in
  let attempt_enable_thinking =
    match runtime_seed.thinking_enabled with
    | Some _ as enabled -> enabled
    | None -> fallback_enable_thinking
  in
  { attempt_enable_thinking; attempt_preserve_thinking = runtime_seed.preserve_thinking }

(* Whether any request of this attempt reached a provider. The pre-dispatch
   serialization observer fires just before a request leaves, after the
   pipeline's own checks, so when it never fired no provider saw the attempt.
   The shape then only says who refused it: the pipeline's route stage refuses
   a request it will not send with [Attempt_rejected] (no output ceiling, an
   invalid prepared request), [InputCapacity] (a serving constraint it can
   judge locally), [ContextOverflow] (a window it counted locally) or
   [InvalidConfig] (no or an invalid declared context limit), and the media
   store refuses one whose history media it cannot read or keep ([Media]: a
   local store, so no provider saw it). A provider gives
   the same capacity shapes only after a request went out, so they pair with a
   fired observer. Any other error with no request out, such as a failed
   token-count round trip, may have reached the provider and stays dispatched.
   One attempt can send several requests, so a refusal after an earlier one
   went out is dispatched too. *)
let provider_attempt_dispatch ~request_serialized result =
  match request_serialized, result with
  | ( false
    , Error
        ( Agent_core.Error.Api
            ( Llm_provider.Retry.InvalidRequest
                { reason = Llm_provider.Retry.Attempt_rejected; _ }
            | Llm_provider.Retry.InputCapacity _
            | Llm_provider.Retry.ContextOverflow _ )
        | Agent_core.Error.Config (Agent_core.Error.InvalidConfig _)
        | Agent_core.Error.Media _ ) ) ->
    Keeper_attempt_dispatch.Rejected_before_dispatch
  | ( (true | false)
    , ( Ok _
      | Error
          (Agent_core.Error.Api
             ( Llm_provider.Retry.RateLimited _
             | Llm_provider.Retry.Overloaded _
             | Llm_provider.Retry.ServerError _
             | Llm_provider.Retry.AuthError _
             | Llm_provider.Retry.AuthorizationError _
             | Llm_provider.Retry.PaymentRequired _
             | Llm_provider.Retry.NotFound _
             | Llm_provider.Retry.NetworkError _ | Llm_provider.Retry.Connect_failed _
             | Llm_provider.Retry.Timeout _ )) ) )
  | ( true
    , Error
        (Agent_core.Error.Api
           ( Llm_provider.Retry.InvalidRequest _
           | Llm_provider.Retry.InputCapacity _
           | Llm_provider.Retry.ContextOverflow _ )) )
  | ( false
    , Error
        (Agent_core.Error.Api
           (Llm_provider.Retry.InvalidRequest
              { reason =
                  ( Llm_provider.Retry.Json_parse_error
                  | Llm_provider.Retry.Request_body_refused_by_provider _
                  | Llm_provider.Retry.Refusal_body_not_received
                  | Llm_provider.Retry.Unknown_invalid_request
                  | Llm_provider.Retry.Unclassified_status _ )
              ; _
              })) )
  | ((true | false), Error (Agent_core.Error.Provider _))
  | ((true | false), Error (Agent_core.Error.Agent _))
  | ((true | false), Error (Agent_core.Error.Mcp _))
  | ( (true | false)
    , Error
        (Agent_core.Error.Config
           ( Agent_core.Error.MissingEnvVar _
           | Agent_core.Error.UnsupportedProvider _
           | Agent_core.Error.CredentialUnavailable _
           | Agent_core.Error.SensitiveValueInConfig _ )) )
  | (true, Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig _)))
  | ((true | false), Error (Agent_core.Error.Serialization _))
  | ((true | false), Error (Agent_core.Error.Io _))
  | ((true | false), Error (Agent_core.Error.Orchestration _))
  | (true, Error (Agent_core.Error.Media _))
  | ((true | false), Error (Agent_core.Error.Internal _))
  | ((true | false), Error (Agent_core.Error.Internal_carried _)) -> Keeper_attempt_dispatch.Dispatched

(* Where an official client's carried range begins when no seed or
   Librarian position is later (RFC keeper-context-window-in-tokens §13.4).
   Only a session trace names the last completed turn on this history, so a
   turn without one does not know where it began, and the carried-front
   model sends the newest atom alone for that
   ([Keeper_carried_front.Turn_boundary_unknown]) rather than everything: a
   short range costs one turn of context, the whole history costs the turn.
   [Turn_boundary { end_atom = 0 }] means a history with no completed turn,
   which is not what these turns know. *)
let official_client_turn_start ~session_id ~read_boundary =
  match session_id with
  | Some _ -> read_boundary ()
  | None ->
    Keeper_carried_front.Turn_boundary_unknown
      { reason = "no session trace names the last completed turn" }
;;

(* Native recovery evidence can close the retry boundary, but cannot erase an
   effect already observed by the selected runtime adapter. *)
let observe_native_attempt ?on_request_observation binding run ~on_model_retry ~idx ~runtime_id candidate =
  let observed = ref false in
  (* A single invocation journal includes all of its primary and retry
     requests. Keep its original owner and attribute each wire observation
     and ledger sample to the model active for that particular request. *)
  let active = ref runtime_id in
  let on_retry_runtime (runtime : Runtime_instance.t) =
    active := runtime.id;
    on_model_retry (Keeper_lane_walk.Resolved_runtime runtime)
  in
  let active_id () = !active in
  let on_request_evidence = Option.map (fun observe evidence ->
    observed := true;
    observe {Request_observation.runtime_profile=runtime_id;attempt=idx;evidence})
    on_request_observation in
  let provider_returned_at = ref None in
  let quota_reset_at = ref None in
  let result, checkpoint, effect_disposition, dispatch =
    run ?on_request_evidence ~provider_returned_at ~quota_reset_at ~on_retry_runtime ~active_id ~idx ~runtime_id candidate in
  (* NDT-OK: local paths with no provider return are timed here before
     synthesizing missing request evidence or emitting a manifest. *)
  let observed_at = match !provider_returned_at with
    | Some at -> at
    | None -> Unix.gettimeofday () in
  if not !observed then Option.iter (fun observe ->
    let checkpoint_owner = match candidate with
      | Keeper_lane_walk.Resolved_runtime runtime ->
        Some (Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution)
      | Keeper_lane_walk.Missing_runtime _ -> None in
    observe (Keeper_direct_native_continuation.unreported_request_evidence
      ~binding ~dispatch ~checkpoint_owner)) on_request_evidence;
  (* Only a failure asks what the attempt left behind: the next step rests on
     it, and the answer can take a read of the whole history. *)
  let effect_disposition = match result, binding, effect_disposition with
    | Error _, Some binding, Keeper_provider_attempt_effect.No_effect_observed ->
      Keeper_direct_native_continuation.binding_effect_observation ~binding
    | Ok _, _, _
    | Error _, None, _
    | Error _, Some _, (Keeper_provider_attempt_effect.Effect_attempted
              | Keeper_provider_attempt_effect.Observation_unavailable) -> effect_disposition in
  (result, checkpoint, effect_disposition, dispatch), observed_at, !quota_reset_at
;;

let read_provider_progress ~base_path ~keeper_name () =
  try
    match Keeper_registry.get ~base_path keeper_name with
    | Some { current_turn_observation = Some obs; _ } ->
      Some
        { Keeper_provider_stall.last_progress_at = obs.last_progress_at
        ; active_tool_count = obs.active_tool_count
          (* The approval registry owns this fact. Read it in the same probe
             call instead of maintaining another copy on the observation. *)
        ; awaiting_approval =
            List.exists
              (fun (p : Keeper_tool_approval_registry.pending) ->
                 String.equal p.keeper_name keeper_name)
              (Keeper_tool_approval_registry.pending
                 (Keeper_tool_approval_registry.shared ()))
        }
    | Some _ | None -> None
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Keeper.warn
      "progress probe read failed for %s: %s (deadline falls back to elapsed)"
      keeper_name
      (Printexc.to_string exn);
    None
;;

(* The speaker the turn's input message carries, kept with the canonical row
   a runtime that writes its own history records. A message without a
   readable speaker records none rather than a guessed one. *)
let canonical_input_speaker goal_metadata =
  match Keeper_input_speaker.classify goal_metadata with
  | Keeper_input_speaker.Present speaker -> Some speaker
  | Keeper_input_speaker.Absent | Keeper_input_speaker.Invalid _
  | Keeper_input_speaker.Duplicate -> None
;;

let run_named
    ?continuation_channel
    ~runtime_id
    ?(keeper_name = "")
    ~walk_owner
    ?pre_tool_rejects
    ~base_path
    ~media_store
    ?media_readers
    ~goal
    ?goal_blocks
    ?(goal_metadata = [])
    ~input_source
    ?keeper_turn_ref
    (* Required, not defaulted to "". Three of the runtimes this dispatches to
       -- Codex, Claude Code, Antigravity -- refuse a blank composition in
       [Keeper_official_client_host.prepare_turn], because a blank one runs the
       turn under the vendor's built-in instructions with masc's tool surface
       still attached (#33165). A default that part of the domain rejects is not
       a default: it left 34 cases red across the three official-client suites
       and #33165 fixed one of the five call sites, because an optional
       argument asks nobody. Callers that mean "no system prompt" now say so
       (#33862). *)
    ~system_prompt
    ?(masc_tools = Keeper_masc_tools.Full)
    ?(tools = [])
    ?(loading_plan = Keeper_official_client_host.All_on_demand)
    ~agent_core_tools
    ?project_for_runtime
    ?(tool_requirement = Keeper_required_tools.Optional)
    ?required_native_posture
    ?(initial_messages = [])
    ?(history_front = Keeper_turn_history.starts_whole)
    ?argument_demotion_seed
    ?(this_turn_opening = Keeper_turn_continuity.Opened_after_its_input)
    ?model_input_projection
    ?temperature
    ?(accept = fun (_ : Agent_core.Types.api_response) -> true)
    ?hooks
    ?approval_gate
    ~raw_trace
    ?live_stream_consumer
    ?on_event
    ?on_yield
    ?on_resume
    ?agent_ref
    ?checkpoint_sidecar
    ?(cache_system_prompt = false)
    ?checkpoint_sink
    ?saved_tool_boundary_is_current
    ?context_injector
    ?context
    ?(terminal_effect_state = fun () -> Keeper_tools_agent_core.Terminal_effect_open)
    ?enable_thinking
    ?cooperative_yield_probe
    ?agent_core_checkpoint
    ?native_binding
    ?(continue_from_checkpoint = false)
    ?trace_link
    ?event_bus
    ?on_runtime_observation
    ?on_request_wire_observation
    ?on_reply_request
    ?on_request_attribution
    ?official_client_continuation
    ?on_checkpoint_prepared
    ?official_task_reference
    ?direct_scope
    ?official_client_composed_context
    ?on_official_client_tool_boundary
    ?on_child_content_observation
    ?on_native_task_observation
    ?on_provider_retry
    ?on_native_tool_progress
    ?on_native_tool_completion
    ?on_tool_execution
    ?on_official_client_result_handoff
    ?on_official_client_native_action
    ?on_official_client_usage_report
    ?on_model_input_window_observation
    ?on_response_observed_model_input
    ?on_refused_model_input
    ?carried_front_seed
    ?runtime_manifest_context
    ?runtime_manifest_append
    ?model_choice
    ?deferred_runtime_lane
    ?on_memory_capacity_refusal
    ?fork_history
    ?on_runtime_attempt
    ?on_request_observation
    ?on_request_execution_ready
    ?runtime_retry_deferral
    ?checkpoint_progress
    ?attempt_continuation
    ?on_runtime_attempt_error
    ?on_runtime_lane_terminal_error
    ?on_deferred_runtime_consumed
    ?(output_contract = Provider_default)
    ?provider_config_transform
    ?sw
    ?net
    ()
  : (named_run_result, Agent_core.Error.t) result =
  match Keeper_walk_owner.walk_input_pairing walk_owner input_source with
  | Error e -> Error e
  | Ok () ->
  Runtime_response_identity_scope.without_identity (fun () ->
  (* [initial_messages] starts at this message of the stored history. *)
  let first_message = Keeper_turn_history.front_first_message history_front in
  let live_stream_consumer =
    match live_stream_consumer with
    | Some flag -> flag
    | None -> Option.is_some on_event
  in
  let required_native_posture =
    match walk_owner with
    | Keeper_walk_owner.Fork_walk _ | Keeper_walk_owner.Patch_walk _ -> Some Runtime_native_tools.Native_none
    | Keeper_walk_owner.Fleet_keeper_turn _ | Keeper_walk_owner.Person_keeper_turn _ | Keeper_walk_owner.Person_keeper_guest_turn _ | Keeper_walk_owner.One_shot_walk ->
      required_native_posture
  in
  let masc_tools_enabled = Keeper_walk_owner.delivers_masc_tools walk_owner masc_tools in
  let tools = if masc_tools_enabled then tools else [] in
  let agent_core_tools = if masc_tools_enabled then agent_core_tools else [] in
  let loading_plan =
    if masc_tools_enabled
    then loading_plan
    else Keeper_official_client_host.All_on_demand
  in
  let session_id = Keeper_request_source.trace_id input_source in
  (* A run that serves no chat execution has no owner among the receipts. *)
  let outbox_viewer = match direct_scope with
    | None -> Keeper_client_tool_outbox.Unowned_only
    | Some scope -> Keeper_client_tool_outbox.Owner_and_unowned scope in
  let tool_requirement = match output_contract with
    | Tool_verdict -> Keeper_required_tools.Required
    | Provider_default -> tool_requirement in
  if output_contract = Tool_verdict
     && (Option.is_none (Runtime.get_runtime_by_id runtime_id)
         || Option.is_some deferred_runtime_lane) then
    Error
      (Keeper_review_admission_error.core_error
         (Verifier_runtime_unsuitable
            { detail = "A verifier slot requires a direct runtime binding without a deferred lane" }))
  else
  if continue_from_checkpoint && Option.is_none agent_core_checkpoint then
    Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig
            { field = "continuation_checkpoint"
            ; detail = "An admitted-input continuation requires its persisted checkpoint"
            }))
  else
  match require_eio ?sw ?net () with
  | Error e -> Error (eio_context_error_to_core_error e)
  | Ok (sw, net) ->
	  (* Lane-aware dispatch: resolve a runtime id or ordered failover lane, then
	     attempt candidates sequentially with manifest evidence per attempt. *)
	  let runtime_id = String.trim runtime_id in
	  (* A front moved after a refusal is a position in this history, so it
	     holds for every Agent Core candidate of this turn. Kept here, at the
	     turn, because the lane walks candidates one by one: held inside a
	     candidate's own run it was lost at the walk's next step, and the
	     next candidate composed the whole history again (2026-09-18:
	     one Keeper shrank 16 MB to 3.7 MB on one candidate and sent 16 MB
	     to the next). *)
      (* Freeze the pair for the whole dispatch, including provider failover.
         The checkpoint remains the source of every atom index. *)
      (* The turn log and the Memory read end both count messages of the
         history the turn was seeded with; one set of openings turns either
         count into an atom. *)
      let initial_openings = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          Runtime_model_input_tail_window.openings_from ~first_message initial_messages)) in
      (* The end of the last completed turn on this history: where a request
         with no absorbed point starts (RFC keeper-context-window-in-tokens
         §13.4) and the boundary before which completed arguments bind. With
         it, where this turn began, which rules 7 and 8 read (RFC
         librarian-lifecycle §4.10). Both come from one read of the turn log,
         once per turn for every lane. *)
      let turn_starts = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        match session_id with
        | Some trace_id ->
          let openings = Eio.Lazy.force initial_openings in
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Keeper_turn_continuity.turn_starts
              ~config:(Workspace.default_config base_path) ~keeper_name ~trace_id
              ~openings)
        | None ->
          { Keeper_turn_continuity.boundary = Keeper_carried_front.Turn_boundary { end_atom = 0 }
          ; boundary_before_history = None
          ; this_turn = None
          ; continues = Keeper_turn_log_store.No_rolled_over_turn
          }) in
      let turn_boundary = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        (Eio.Lazy.force turn_starts).Keeper_turn_continuity.boundary) in
      let official_client_turn_boundary = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        official_client_turn_start ~session_id
          ~read_boundary:(fun () -> Eio.Lazy.force turn_boundary)) in
      let continuity = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        match input_source with
        | Keeper_request_source.Sessionless sessionless -> Keeper_turn_continuity.Sessionless sessionless
        | Keeper_request_source.Keeper_history { trace_id } ->
          (match walk_owner with
           | Keeper_walk_owner.Person_keeper_turn _ | Keeper_walk_owner.Person_keeper_guest_turn _ | Keeper_walk_owner.Fork_walk _ | Keeper_walk_owner.Patch_walk _ ->
             Keeper_turn_continuity.Keeper_history
               { trace_id; continuity = No_read_end }
           | Keeper_walk_owner.Fleet_keeper_turn _ | Keeper_walk_owner.One_shot_walk ->
             let openings = Eio.Lazy.force initial_openings in
             Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
               let continuity, note =
                 Keeper_turn_continuity.read_keeper_continuity
                   ~config:(Workspace.default_config base_path)
                   ~keeper_name ~trace_id ~openings
               in
               Option.iter
                 (Keeper_turn_continuity.log_continuity_note ~keeper_name)
                 note;
               Keeper_turn_continuity.Keeper_history { trace_id; continuity })))
      in
	  let refused_carried_front = ref None in
	  (* The same front the Agent Core branch reads, for the official-client
	     branches: they cut their start seed from this very history
	     ([Keeper_carried_front.Hands_over_its_own_list]), so a range the last
	     completed turn measured names the same atoms there. A front a refusal
	     moved is the turn's, not one candidate's, so it stands for these
	     candidates too. The ACP lane moves this seed further by its own
	     ledger's size signal; the other official lanes hold no ledger, so
	     this is their whole answer. *)
	  let official_client_carried_front_seed ~runtime_id ~openings : Keeper_carried_front.seed_read =
	    match !refused_carried_front with
	    | Some seed ->
	      (* The front this turn moved replaces the stored seed. A runtime's
	         own stored refusal still stands beside it: the moved front can
	         sit exactly where that runtime was refused. *)
	      let refused_start, dropped =
	        match carried_front_seed with
	        | Some read ->
	          let stored = read ~runtime_id ~openings in
	          ( stored.Keeper_carried_front.refused_start
	          , List.filter
	              (function
	                | Keeper_carried_front.Dropped_refused_start _ -> true
	                | Keeper_carried_front.Dropped_seed _ -> false)
	              stored.dropped )
	        | None -> None, []
	      in
	      { Keeper_carried_front.no_seed_read with seed = Some seed; refused_start; dropped }
	    | None ->
	      (match carried_front_seed with
	       | Some read -> read ~runtime_id ~openings
	       | None -> Keeper_carried_front.no_seed_read)
	  in
	  (* The official-client branches take the continuity the Agent Core branch
	     takes ([continuity] above): one read per turn for every lane, so the
	     writer's read end is the same point on both. What each lane weighs it
	     against differs: the Agent Core branch composes from the read end, or
	     from a later start the provider accepted past it ([choose_range_start]),
	     while these lanes cut their start seed themselves and keep a seed or a
	     lane cut that sits past it
	     ([Keeper_official_client_host.carried_start_range]). *)
	  let official_client_continuity () =
	    match Eio.Lazy.force continuity with
	    | Keeper_turn_continuity.Sessionless _ ->
	      Keeper_turn_continuity.No_read_end
	    | Keeper_turn_continuity.Keeper_history { continuity; trace_id = _ } ->
	      continuity
	  in
	  (* The same records the Agent Core branch writes before each request
	     ([pre_dispatch_serialization_observer] in
	     [Keeper_turn_driver_try_provider]), so the Memory screen shows what an
	     official-client request started from too, and where it starts in the
	     history (RFC librarian-call-only-proposes §11.3). The bytes are the
	     carried range in the canonical encoding, which is what these lanes
	     measure; the Agent Core record holds its serialized body. *)
	  let record_official_client_start front ~transmitted_bytes:_ ~sends_from =
	    (* Reached only for a range the lane sent: a Claude Code resume reports
	       no front, and composing a range logs nothing. *)
	    Keeper_official_client_host.warn_if_sent_on_unknown_start ~keeper_name front;
	    match session_id with
	    | None -> ()
	    | Some trace_id ->
	      let config = Workspace.default_config base_path in
	      Keeper_request_start.record ~config ~keeper_name
	        (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
	           Keeper_request_start.of_request ~config ~keeper_name ~trace_id ~sends_from))
	  in
	  (* Codex and Claude Code cut every start from the history. *)
	  let record_history_start front ~transmitted_bytes ~place =
	    record_official_client_start front ~transmitted_bytes
	      ~sends_from:(Keeper_request_start.From_message place)
	  in
	  (* Audit F8: removed dead routing knobs from the signature so callers cannot
	     pass values that would be silently ignored. *)
  let routing_run_id = Random_id.hex ~bytes:16 in
  let turn_start = Mtime_clock.now () in
  let seq_ref = ref 0 in
  (* What this dispatch's checkpoints recorded. The caller passes the value it
     marks from its own sink: only that sink knows whether a write reached the
     canonical checkpoint or was skipped as stale, and its [Ok ()] does not say
     which ([Keeper_agent_run], [Keeper_checkpoint_store.Stale_noop]). A caller
     that marks nothing gets no evidence of a saved tool/context checkpoint,
     so its lane ends a failed last candidate instead of resuming on it. *)
  let checkpoint_progress =
    match checkpoint_progress with
    | Some progress -> progress
    | None -> Keeper_checkpoint_progress.create ()
  in
  let emit_runtime_manifest ?status ?decision event =
    match runtime_manifest_context, runtime_manifest_append with
    | Some manifest_ctx, Some append ->
      let decision =
        match decision with
        | None -> Some (`Assoc [ "routing_run_id", `String routing_run_id ])
        | Some (`Assoc fields) ->
          Some (`Assoc (("routing_run_id", `String routing_run_id) :: fields))
        | Some other ->
          Some (`Assoc [ ("routing_run_id", `String routing_run_id); ("decision", other) ])
      in
      seq_ref := !seq_ref + 1;
      let elapsed_ms =
        let ns =
          Mtime.Span.to_uint64_ns
            (Mtime.span turn_start (Mtime_clock.now ()))
        in
        Some (Int64.to_int (Int64.div ns 1_000_000L))
      in
      let decision =
        let decision =
          match decision with
          | Some value -> value
          | None -> `Assoc []
        in
        Some
          (Keeper_runtime_manifest.with_clock_refs
             ~clock_refs:
               (Keeper_runtime_manifest.clock_refs_for_context manifest_ctx
                  ~event ?elapsed_ms ~logical_seq:!seq_ref ())
             decision)
      in
      Keeper_runtime_manifest.make_for_context manifest_ctx ~event
        ~runtime_id ?logical_seq:(Some !seq_ref) ?status ?decision ()
      |> append
    | _ -> ()
  in
  (* Lanes shadow runtimes: a lane id takes precedence over a runtime id so
     operators can route through explicit failover groups. The order is the
     declaration's; a resting or exhausted candidate is demoted behind its
     siblings, never remembered as a preference. *)
  (* Quota/backpressure demotion is ordering only — a candidate demoted by a
     rest MASC chose is still attempted when the lane has nothing else
     (RFC-0370 §3.3). Apply it while selecting a fresh lane walk. A resumed
     walk was already ordered before pre-dispatch shaping
     ([resumed_runtime_lane]), so re-ordering it here by wall-clock quota
     state could make the actual provider differ from the runtime used to
     shape the request. The walk itself still leaves a candidate uncalled
     before the time its provider stated ([attempt_runtime_candidates], K1):
     a time stated after the order was fixed moves the first call to the next
     candidate, as that candidate's refusal would have. *)
  let pre_tool_rejects =
    match pre_tool_rejects with
    | Some rejects -> rejects
    | None -> ref []
  in
  let fresh_walk = Keeper_walk_owner.fresh_walk_of walk_owner in
  let demote_quota_exhausted candidates =
    Keeper_walk_order.quota_ordered_runtime_ids
      (* NDT-OK: scheduling intentionally compares the stored expiry with
         wall clock; the ordering read receives one explicit [now]. *)
      ~now:(Unix.gettimeofday ())
      ~walk:fresh_walk
      candidates
  in
  let* native_runtime = match native_binding with
    | None -> Ok None
    | Some binding ->
      let* admission = Keeper_direct_native_continuation.load ~binding
        |> Result.map_error (fun detail -> Agent_core.Error.Internal detail) in
      (match admission with
       | Keeper_direct_native_continuation.No_pending -> Ok None
       | Resume resumed -> Ok (Some (Keeper_direct_native_continuation.runtime_id resumed))
       | Terminal_pending _ -> Error (Agent_core.Error.Internal
           "native terminal disposition awaits Owner settlement")) in
  let walk_keeper_name = Keeper_walk_owner.keeper_name_of_walk_owner walk_owner in
  let lane_walk lane =
    Runtime.lane_walk ?keeper_name:walk_keeper_name ~spill:(Keeper_walk_owner.spill_of_walk_owner walk_owner) lane
  in
  let assignment_walk assignment_id =
    match Runtime.resolve_assignment assignment_id with
    | `Lane lane -> Some (lane_walk lane)
    | `Missing | `Unavailable _ -> None
  in
  (* [walk_parts] tells own candidates from spare ones; an exact walk calls
     its one runtime and has neither. *)
  let* walk_parts, lane_candidate_ids =
    match native_runtime with
    | Some saved_runtime ->
      let walk_parts = assignment_walk runtime_id in
      let fallback = match walk_parts with
        | Some walk -> Runtime_lane.walk_ids walk |> demote_quota_exhausted
        | None -> [] in
      Ok
        ( walk_parts
        , saved_runtime :: List.filter (fun id -> not (String.equal id saved_runtime)) fallback )
    | None -> (match output_contract, deferred_runtime_lane with
    | Tool_verdict, _ -> Ok (None, [runtime_id])
    | Provider_default, Some hint -> Ok (assignment_walk hint.Keeper_walk_order.assignment_id, Keeper_walk_order.resumed_walk_ids hint)
    | Provider_default, None ->
      (match Runtime.resolve_assignment runtime_id with
       | `Missing -> Ok (None, [])
       | `Unavailable missing ->
         Error (Runtime_agent_core_runner.runtime_catalog_error_to_core_error
           ("Capability catalog entry unavailable: " ^ Runtime.missing_catalog_model_to_string missing))
       | `Lane lane ->
         let* lane = Keeper_model_choice.for_request ~keeper_name:walk_keeper_name model_choice lane in
         let walk = lane_walk lane in
         Ok (Some walk, Runtime_lane.walk_ids walk |> demote_quota_exhausted)))
  in
  (* A Gate or checkpoint can resume only its retained client. Intersect
     with the admitted lane before media routing, provider waits, and suffix
     deferral. A spare cannot take that session, and its own refusal would
     overwrite the failure of the one client that can. *)
  let continuation_runtime_id =
    Option.map
      (fun (checkpoint : Keeper_semantic_execution.official_client_checkpoint) ->
         checkpoint.runtime_id)
      official_client_continuation
  in
  let* lane_candidate_ids =
    match continuation_runtime_id with
    | None -> Ok lane_candidate_ids
    | Some id ->
      (match List.find_opt (String.equal id) lane_candidate_ids with
       | Some admitted -> Ok [admitted]
       | None ->
         Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
         Error (Keeper_official_client_session_refusal.core_error
                  Keeper_official_client_session_refusal.Continuation_on_other_runtime))
  in
  if lane_candidate_ids = []
  then
    Error
      (Agent_core.Error.Internal
         (Printf.sprintf
            "requested runtime or lane %S not found among configured runtimes"
            runtime_id))
  else
  (* RFC-0265: reroute when active input modality exceeds the first candidate's
     capabilities; later lane candidates remain in declared order. *)
  let current_goal_blocks =
    match goal_blocks with
    | Some blocks -> blocks
    | None ->
      []
  in
  let checkpoint_messages =
    match agent_core_checkpoint with
    | None -> []
    | Some (checkpoint : Agent_core.Checkpoint.t) -> checkpoint.messages
  in
  let first_candidate_id =
    match lane_candidate_ids with
    | first :: _ -> first
    | [] -> runtime_id
  in
  (* A reload between cycles can remove an id the resumed walk (or the
     fresh order) still names. Missing ids drop out of the walk instead of
     failing it: the walk rotates past them. Only when nothing resolves
     does the turn fail, with the head's own error. *)
  let resolve_opt id =
    match Keeper_lane_walk.resolve_runtime_candidate id with Ok r -> Some r | Error _ -> None
  in
  let resolved_lane = List.filter_map resolve_opt lane_candidate_ids in
  let* first_candidate =
    match resolved_lane with
    | first :: _ ->
      (match deferred_runtime_lane, lane_candidate_ids with
       | Some _, head_id :: _
         when not (String.equal first.Runtime_instance.id head_id) ->
         (* The head rotated past ids a reload removed; the hint is spent
            the way a missing head spent it. Consume is idempotent. *)
         Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed
       | _ -> ());
      Ok first
    | [] -> (
      match Keeper_lane_walk.resolve_runtime_candidate first_candidate_id with
      | Ok r -> Ok r
      | Error e ->
        (match deferred_runtime_lane with
         | Some _ ->
           Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed
         | None -> ());
        Error e)
  in
  let remaining_runtimes =
    match deferred_runtime_lane, resolved_lane with
    | Some _, _ -> []
    | None, _ :: rest -> rest
    | None, [] -> []
  in
  (* This decision is reported, not applied: the image walk already leads with
     the capable candidate a [Reroute] names. On a deferred lane the walk order
     was frozen before pre-dispatch shaping, so [modality_reroute_candidates]
     is [[]] and the decision can only be [No_reroute_needed] or
     [No_capable_runtime], and the image walk is empty. The media degrade
     itself is not decided here for any lane: every attempt projects the input
     against the runtime it dispatches to ([Keeper_turn_media.admit] inside
     [run_attempt] below), because the walk crosses runtimes with different
     input capabilities and one strip bound here was right for the head only
     (#33034 fixed the deferred head; the tail still received the head's view). *)
  let reroute_candidates =
    if Option.is_some native_runtime then [] else
    match output_contract with
    | Tool_verdict -> []
    | Provider_default -> Keeper_modality_reroute.modality_reroute_candidates
      (* NDT-OK: quota windows compare a stored expiry with wall clock; the
         ordering read receives one explicit [now], as the lane's does above. *)
      ~now:(Unix.gettimeofday ())
      ~walk:fresh_walk
      ~deferred_runtime_lane
      ~first_candidate
      ~remaining_runtimes
      (* While an own candidate stands ahead of the spare ones, an image turn
         does not go to a spare candidate first. *)
      |> List.filter (fun (runtime : Runtime_instance.t) ->
        match walk_parts with
        | Some walk ->
          Runtime_lane.may_lead_media_walk walk ~ordered:lane_candidate_ids runtime.id
        | None -> true)
  in
  let reroute_decision =
    Keeper_modality_reroute.lane_modality_reroute_decision
      ~checkpoint_messages
      ~initial_messages
      ~goal_blocks:current_goal_blocks
      ~first_candidate
      ~candidates:reroute_candidates
  in
  Keeper_modality_reroute.log_modality_reroute ~keeper_name ~assignment_id:runtime_id ~first_candidate_id
    reroute_decision;
  let attempt_runtimes =
    Keeper_modality_reroute.attempt_runtimes_for_turn
      ~media_walk:
        (Runtime_agent.media_walk
           ~candidates:reroute_candidates
           ~checkpoint_messages
           ~initial_messages
           current_goal_blocks)
      ~lane:(first_candidate :: remaining_runtimes)
  in
  let attempt_candidates =
    match deferred_runtime_lane with
    | None -> List.map (fun runtime -> Keeper_lane_walk.Resolved_runtime runtime) attempt_runtimes
    | Some hint ->
      List.map
        (fun runtime_id ->
           match Runtime.get_runtime_by_id runtime_id with
           | Some runtime -> Keeper_lane_walk.Resolved_runtime runtime
           | None -> Keeper_lane_walk.Missing_runtime runtime_id)
        lane_candidate_ids
  in
  (* What each candidate of the walk that resumes a hint is to the chain of
     turns the hint belongs to. Every candidate of any other walk is
     untried. *)
  let walk_member =
    match native_runtime, output_contract, deferred_runtime_lane with
    | None, Provider_default, Some hint -> Keeper_walk_order.resumed_member hint
    | Some _, (Provider_default | Tool_verdict), (Some _ | None)
    | None, Tool_verdict, (Some _ | None)
    | None, Provider_default, None -> fun (_ : string) -> Keeper_walk_order.Untried
  in
  (match reroute_decision with
   | Runtime_agent.Reroute { reason; _ } ->
     emit_runtime_manifest
       ~status:"rerouted"
       ~decision:
         (Keeper_runtime_manifest.with_payload_role
            ~payload_role:Keeper_runtime_manifest.Operator_evidence
            (`Assoc
              [
                ("routing_action", `String "modality_rerouted");
                ("routing_reason", `String reason);
              ]))
       Keeper_runtime_manifest.Runtime_routed
   | Runtime_agent.No_reroute_needed | Runtime_agent.No_capable_runtime _ -> ());
  (* The vision delegation must not spend candidates this walk has already
     tried (or the non-vision candidate currently executing). Excluding every
     declared lane candidate up front wrongly suppressed unattempted vision
     candidates sitting later in the lane tail when a non-vision head needed
     mid-turn vision delegation. Track only actually attempted runtime IDs (plus
     the current candidate) and build the attempt's projector against that
     prefix. *)
  let attempted_runtime_ids = ref [] in
  let make_attempt_project_images ~exclude_runtime_ids =
    let project =
      Keeper_vision_ingest.fallback_projector
        ~base_path
        ~media_store
        ~exclude_runtime_ids
        ~keeper_name
        ()
    in
    fun ~mode blocks ->
      (* Exact-lane admission also owns provider selection for image evidence:
         retain unread artifacts, but never dispatch an out-of-lane vision call. *)
      let mode =
        match output_contract with
        | Provider_default -> mode
        | Tool_verdict -> Keeper_vision_ingest.Store_only
      in
      project ~mode blocks
  in
  (* H5 readings belong to the walk. History projections and retained Text
     carriers share raw results, even when the
     selected runtime accepts native documents in other input positions. *)
  let media_projector =
    Keeper_media_reading.projector
      ~base_path
      ?source_reader:(Option.map
        (fun (readers : Keeper_media_reading.source_readers) -> readers.observe) media_readers)
      ~media_store
      ~keeper_name
      ~resolve:
        (Keeper_media_reading.production_readers
           ~base_path
           ~account_request:(Keeper_walk_owner.reading_account_request walk_owner ~keeper_name ~runtime_id))
      ()
  in
  let read_retained_media = Keeper_turn_media.retained_media_reader
      ?source_reader:(Option.map
        (fun (readers : Keeper_media_reading.source_readers) -> readers.read) media_readers)
      ~input_source media_projector in
  let current_has_remaining_candidates = ref false in
  let current_has_callable_fallback = ref false in
  (* Each walk attempt's last Keeper composition, by walk attempt index: the
     lane's terminal error names the request its candidate composed last
     (RFC-0521 §4.3). Only the Agent Core attempt below writes it. *)
  let composition_by_attempt : (int, Keeper_lane_walk.composed_request) Hashtbl.t = Hashtbl.create 4 in
  (* Sequential candidate attempt loop. On failure we record a manifest row and
     move to the next candidate; on success we record completion and return. *)
  Keeper_lane_walk.attempt_runtime_candidates
    ~pre_tool_rejects
    ~walk_owner
    ?retry_deferral:runtime_retry_deferral
    ~tool_results_saved:(fun () ->
      Keeper_checkpoint_progress.can_resume_after_tools checkpoint_progress)
    ?attempt_continuation
    ?on_attempt_error:on_runtime_attempt_error
    ?on_lane_terminal_error:on_runtime_lane_terminal_error
    ~composed_request_of:(fun ~attempt ->
      Option.value (Hashtbl.find_opt composition_by_attempt attempt) ~default:Keeper_lane_walk.Not_composed)
    ~on_attempt_context:(fun ~has_remaining_candidates ->
      current_has_remaining_candidates := has_remaining_candidates)
    ~on_callable_fallback:(fun ~has_callable_fallback ->
      current_has_callable_fallback := has_callable_fallback)
    ~allow_retry:(fun ~runtime_id:attempt_runtime_id ~attempt error ->
      let allowed =
        Keeper_checkpoint_progress.same_run_retry_allowed
          checkpoint_progress
      in
      if not allowed
      then
        Log.Keeper.info
          ~keeper_name:keeper_name
          "%s: runtime lane retry deferred after typed AGENT_CORE checkpoint stage \
           (runtime_id=%s attempt=%d error_kind=%s); the next keeper cycle \
           remains eligible"
          keeper_name
          attempt_runtime_id
          attempt
          Agent_core.Error.(category error |> category_label);
      allowed)
    ~runtime_id:
      (match deferred_runtime_lane with
       | Some hint -> hint.Keeper_walk_order.assignment_id
       | None -> runtime_id)
    ~runtime_id_of:(function
      | Keeper_lane_walk.Resolved_runtime runtime -> runtime.Runtime_instance.id
      | Keeper_lane_walk.Missing_runtime runtime_id -> runtime_id)
    ~quota_scope_of:(function
      | Keeper_lane_walk.Resolved_runtime runtime -> Some (Runtime_instance.quota_scope_of_runtime runtime)
      | Keeper_lane_walk.Missing_runtime _ -> None)
    ~candidate_backpressure_of:(function
      | Keeper_lane_walk.Resolved_runtime runtime -> Some runtime.Runtime_instance.candidate_backpressure
      | Keeper_lane_walk.Missing_runtime _ -> None)
    ~read_usage_after_account_refusal:(function
      | Keeper_lane_walk.Resolved_runtime runtime -> Keeper_lane_walk.read_runtime_usage_after_account_refusal runtime
      | Keeper_lane_walk.Missing_runtime _ -> ())
    ~candidate_dispatchable:(function
      (* A materialized snapshot stays dispatchable even if a runtime.toml
         reload removed its id from the current table; only a candidate that
         never resolved is a dead head. *)
      | Keeper_lane_walk.Resolved_runtime _ -> true
      | Keeper_lane_walk.Missing_runtime _ -> false)
    ~member_of:(function
      | Keeper_lane_walk.Resolved_runtime runtime -> walk_member runtime.Runtime_instance.id
      | Keeper_lane_walk.Missing_runtime runtime_id -> walk_member runtime_id)
    ~provider_answered:(fun (named : named_run_result) -> run_result_answered named.run_result)
    ~emit_runtime_manifest
    ~run_attempt:(observe_native_attempt ?on_request_observation native_binding
      (fun ?on_request_evidence ~provider_returned_at ~quota_reset_at ~on_retry_runtime ~active_id ~idx
           ~runtime_id:attempt_runtime_id candidate ->
      (match walk_parts with
       | Some walk when List.exists (String.equal attempt_runtime_id) walk.Runtime_lane.spare ->
         let entry =
           if List.exists (Runtime_lane.is_own walk) !attempted_runtime_ids
           then Keeper_lane_walk.Own_candidates_did_not_answer
           else Keeper_lane_walk.Own_candidates_behind
         in
         Log.Keeper.info ~keeper_name
           "%s: the walk calls spare candidate %s for assignment %s: %s"
           keeper_name attempt_runtime_id
           (match deferred_runtime_lane with
            | Some hint -> hint.Keeper_walk_order.assignment_id
            | None -> runtime_id)
           (Keeper_lane_walk.spare_entry_to_string entry)
       | Some _ | None -> ());
      if not (List.exists (String.equal attempt_runtime_id) !attempted_runtime_ids)
      then attempted_runtime_ids := attempt_runtime_id :: !attempted_runtime_ids;
      let project_images =
        make_attempt_project_images ~exclude_runtime_ids:!attempted_runtime_ids
      in
      let streamed_user_text = ref false in
      let attempt_on_event =
        match on_event with
        | None -> None
        | Some forward ->
          Some
            (fun (event : Agent_core.Types.sse_event) ->
               (if live_stream_consumer
                then
                  match event with
                  | Agent_core.Types.ContentBlockDelta
                      { delta =
                          ( Agent_core.Types.TextDelta text
                          | Agent_core.Types.TextSnapshot text )
                      ; _
                      } ->
                    if not (String.equal text "") then streamed_user_text := true
                  | Agent_core.Types.ContentBlockDelta
                      { delta =
                          ( Agent_core.Types.ThinkingDelta _
                          | Agent_core.Types.ThinkingSnapshot _
                          | Agent_core.Types.ThinkingSignatureDelta _
                          | Agent_core.Types.RedactedThinkingSnapshot _
                          | Agent_core.Types.ReasoningDetailsDelta _
                          | Agent_core.Types.InputJsonDelta _
                          | Agent_core.Types.InputJsonSnapshot _
                          | Agent_core.Types.MediaDelta _ )
                      ; _
                      }
                  | Agent_core.Types.MessageStart _
                  | Agent_core.Types.ContentBlockStart _
                  | Agent_core.Types.ContentBlockStop _
                  | Agent_core.Types.MessageDelta _
                  | Agent_core.Types.MessageStop
                  | Agent_core.Types.InlineContentReplay _
                  | Agent_core.Types.ResponsesOutputItems _ | Agent_core.Types.PromptProgress _
                  | Agent_core.Types.Ping
                  | Agent_core.Types.Connected
                  | Agent_core.Types.SSEError _
                  | Agent_core.Types.NDJSONError _
                  | Agent_core.Types.SSEParseFailed _
                  | Agent_core.Types.SSEUndeclaredReasoningMember _
                  | Agent_core.Types.NDJSONParseFailed _
                  | Agent_core.Types.SSEUnknownEventType _
                  | Agent_core.Types.SSEUnsupportedPart _
                  | Agent_core.Types.SSEUnsupportedResponse _
                  | Agent_core.Types.Timeout _
                  | Agent_core.Types.StreamIncomplete _ -> ());
               forward event)
      in
      let fence_if_streamed_user_text effect_disposition =
        if !streamed_user_text
        then
          match effect_disposition with
          | Keeper_provider_attempt_effect.No_effect_observed ->
            Keeper_provider_attempt_effect.Observation_unavailable
          | Keeper_provider_attempt_effect.Observation_unavailable
          | Keeper_provider_attempt_effect.Effect_attempted ->
            effect_disposition
        else effect_disposition
      in
      let native_admission = match native_binding with
        | None -> Ok None
        | Some binding ->
          let* admission = Keeper_direct_native_continuation.load ~binding
            |> Result.map_error (fun detail -> Agent_core.Error.Internal detail) in
          (match admission with
           | Keeper_direct_native_continuation.No_pending -> Ok None
           | Resume resumed -> Ok (Some (Keeper_direct_native_continuation.runtime_id resumed))
           | Terminal_pending (_, {Agent_core.Agent.recovery=Retire; _}) -> Ok None
           | Terminal_pending (_, {Agent_core.Agent.recovery=Operator_repair_required Effect_outcome_unknown; _}) ->
             Error (Agent_core.Error.Internal "native effect outcome requires reconciliation")) in
      match native_admission with
      | Error error -> Error error, None, Keeper_provider_attempt_effect.Observation_unavailable,
          Keeper_attempt_dispatch.Rejected_before_dispatch
      | Ok native_runtime ->
      match candidate with
      | Keeper_lane_walk.Missing_runtime runtime_id ->
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        ( Error (Keeper_lane_walk.runtime_candidate_missing_error runtime_id)
        , None
        , Keeper_provider_attempt_effect.No_effect_observed
        , Keeper_attempt_dispatch.Rejected_before_dispatch )
      | Keeper_lane_walk.Resolved_runtime runtime ->
      let accepts_image_input, tools, agent_core_tools, loading_plan, native_loader_present =
        match project_for_runtime with
        | Some (_ : Keeper_tools_agent_core.model_tool_projection)
          when not masc_tools_enabled ->
          ( Runtime_agent.runtime_accepts_image_input ~runtime
          , []
          , []
          , Keeper_official_client_host.All_on_demand
          , false )
        | Some (project : Keeper_tools_agent_core.model_tool_projection) ->
          let carried = match agent_ref with
            | None -> []
            | Some cell -> (match !cell with
                | None -> []
                | Some agent -> Agent_core.Tool_set.to_list (Agent_core.Agent.tools agent)) in
          let view = project ~runtime ~carried in
          let accepts_image_input = match view.image_admission with
            | Keeper_tools_agent_core.Image_input_admitted -> true
            | Image_input_unavailable -> false in
          let loader_present =
            match view.Keeper_tools_agent_core.listing with
            | Keeper_tools_agent_core.Listing _ -> true
            | Keeper_tools_agent_core.No_listing -> false
          in
          accepts_image_input, view.tools, view.agent_core_tools,
          Keeper_official_client_host.Declared {
            on_demand=view.on_demand_tool_names;result_bounds=view.result_bounds},
          loader_present
        | None ->
          let tools_on_wire = match runtime.Runtime_instance.execution, agent_ref with
            | Runtime_execution.Agent_core _, Some agent_cell ->
              Keeper_agent_tool_surface.on_the_wire ~agent_cell ~built:agent_core_tools
            | (Runtime_execution.Agent_core _, None)
            | ((Runtime_execution.Codex_app_server _
                | Claude_code _ | Acp _), _) -> agent_core_tools in
          Runtime_agent.runtime_accepts_image_input ~runtime, tools, tools_on_wire, loading_plan, false
      in
      (* Freeze admission with this selected candidate, including tools loaded
         later in the loop. A text-only attempt can recover through the explicit
         analysis tool without a provider error or a second implicit inference. *)
      let image_hooks =
        { Agent_core.Hooks.empty with pre_tool_use = Some
            (Keeper_image_read.admission_hook
               ~accepts_image_input) }
      in
      let hooks = Some (match hooks with
        | None -> image_hooks
        | Some hooks -> Agent_core.Hooks.compose ~outer:image_hooks ~inner:hooks)
      in
      let source_reader_ready =
        let native_ready = match native_runtime, runtime.Runtime_instance.execution with
          | None, _ -> true
          | Some saved, Runtime_execution.Agent_core _ -> String.equal saved attempt_runtime_id
          | Some _, (Runtime_execution.Codex_app_server _
                    | Claude_code _ | Acp _) -> false in
        let execution_owner_ready = match on_request_execution_ready,native_binding with
          | Some _, Some _ -> false
          | None, _ | Some _, None -> true in
        if not execution_owner_ready then Error (Agent_core.Error.Config
          (Agent_core.Error.InvalidConfig {field="on_request_execution_ready";
            detail="original-owned execution cannot replace a direct-native binding"}))
        else if not native_ready then Error (Agent_core.Error.Internal
          "native recovery requires its saved Agent Core runtime")
        else
          let open Result.Syntax in
          let* () =
            Keeper_native_posture.check_candidate
              ~allow_fallback:!current_has_callable_fallback
              ~base_path ~keeper_name
              ~request:(Keeper_walk_owner.account_request walk_owner ~runtime_id:attempt_runtime_id)
              ~required:required_native_posture ~runtime_id:attempt_runtime_id runtime.execution
          in
          official_continuation_admission
            ~continuation_runtime_id
            ~attempt_runtime_id
            ~checkpoint_owner:(Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution) in
      let has_tools, surface_enabled = match runtime.Runtime_instance.execution with
        | Runtime_execution.Agent_core _ -> agent_core_tools <> [], true
        | Runtime_execution.Codex_app_server _ -> tools <> [], true
        | Runtime_execution.Claude_code _
        | Runtime_execution.Acp _ -> tools <> [], runtime.model.tools_support in
      let complete_media () =
        match Runtime_agent.decide_modality_reroute_for_runtime_candidates
          ~assigned:runtime ~candidates:[] ~checkpoint_messages ~initial_messages
          current_goal_blocks with
        | Runtime_agent.No_reroute_needed -> Ok ()
        | Runtime_agent.Reroute _ | Runtime_agent.No_capable_runtime _ ->
          Error "The admitted verifier slot cannot consume the submitted media; use another admitted slot"
      in
      let verifier_ready =
        let admission = match input_source, output_contract with
          | Keeper_request_source.(Keeper_history _ | Sessionless (Fork_snapshot | Patch_walk)), Provider_default -> Ok ()
          | Keeper_request_source.(Sessionless Completion_review), Provider_default -> complete_media ()
          | Keeper_request_source.(Keeper_history _ | Sessionless (Completion_review | Fork_snapshot | Patch_walk)), Tool_verdict ->
            Result.bind (Runtime.verifier_runtime_admission runtime) complete_media
        in
        admission
        |> Result.map_error (fun detail ->
          Keeper_review_admission_error.core_error
            (Verifier_runtime_unsuitable { detail }))
      in
      let official_owner_bound = ref false in
      let bind_official_owner () =
        if !official_owner_bound
        then Ok ()
        else
          match runtime.Runtime_instance.execution, on_request_execution_ready with
          | Runtime_execution.Agent_core _, _
          | (Codex_app_server _ | Claude_code _ | Acp _), None ->
            official_owner_bound := true;
            Ok ()
          | (Codex_app_server _ | Claude_code _ | Acp _), Some ready ->
            ready ~runtime_id:attempt_runtime_id ~execution:Types_core.Official_session
            |> Result.map (fun () -> official_owner_bound := true)
            |> Result.map_error (fun detail ->
              Keeper_review_admission_error.core_error
                (Review_execution_owner_unavailable { detail }))
      in
      let admission =
        Result.bind verifier_ready (fun () ->
        Result.bind source_reader_ready (fun () ->
          Keeper_required_tools.check_surface tool_requirement
            ~runtime_id:attempt_runtime_id ~surface_enabled ~has_tools
            |> Result.map_error Keeper_required_tools.to_core_error)) in
      (match admission with
       | Error failure ->
         Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
         Error failure, None,
         Keeper_provider_attempt_effect.No_effect_observed,
         Keeper_attempt_dispatch.Rejected_before_dispatch
       | Ok () ->
      Keeper_walk_owner.with_walk_seat walk_owner ~runtime
        ~has_remaining_candidates:!current_has_remaining_candidates
        ~on_busy:(fun failure ->
          Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
          Error failure, None,
          Keeper_provider_attempt_effect.No_effect_observed,
          Keeper_attempt_dispatch.Rejected_before_dispatch)
      @@ fun () ->
      (* Native continuation already owns its input in the checkpoint. Official
         clients still need the explicit goal, including any media blocks. *)
      let goal_blocks =
        match continue_from_checkpoint, runtime.Runtime_instance.execution with
        | true, Runtime_execution.Agent_core _ -> None
        | (true, (Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _ | Runtime_execution.Acp _))
        | (false, _) -> goal_blocks
      in
      (* Current-goal image identities remain eligible for an eager reading
         after selection. Other history images stay store-only; a native
         continuation resumes without admitting an eager current goal. *)
      let eager_request_images = match native_runtime, goal_blocks with
        | None, Some blocks -> blocks
        | None, None | Some _, (Some _ | None) -> [] in
      (* Official clients admit their own view at entry. An API attempt
         must first learn whether it will send the full turn at all. *)
      let admit_input () =
        match native_runtime with
        | Some _ ->
          Keeper_turn_media.canonical ~goal_blocks ~initial_messages ~agent_core_checkpoint
        | None -> Keeper_turn_media.admit
          ~input_source
          ~project_media:(Keeper_media_reading.project media_projector)
          ~media_store
          ~project_images
          ~keeper_name
          ~emit_runtime_manifest
          ~goal_blocks
          ~goal_metadata
          ~initial_messages
          ~agent_core_checkpoint
          ~runtime_id:attempt_runtime_id
          runtime
      in
      Schema_observation.with_attempt
        ~routing_run_id ~lane_attempt_index:idx ~runtime_id:attempt_runtime_id
      @@ fun () ->
      Option.iter
        (fun observe ->
           observe
             { routing_run_id
             ; runtime_id = attempt_runtime_id
             ; lane_attempt_index = idx
             ; checkpoint_owner =
                 Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution
             ; supports_request_only_context =
                 Runtime_execution.supports_request_only_context runtime.Runtime_instance.execution
             ; retains_outside_in_history =
                 Runtime_execution.retains_outside_in_history runtime.Runtime_instance.execution
             ; tool_result_inline_ceiling_bytes =
                 Runtime_execution.tool_result_inline_ceiling_bytes runtime.Runtime_instance.execution
             ; tool_surface_enabled = surface_enabled
             ; usage_report = Runtime_execution.usage_report runtime.Runtime_instance.execution
             })
        on_runtime_attempt;
      let error_runtime_id = attempt_runtime_id in
      let official_prompt_sent_at = ref None in
      let keeper_turn_id =
        Option.bind runtime_manifest_context (fun context ->
          context.Keeper_runtime_manifest.manifest_keeper_turn_id)
      in
      let observe_official_result (attempt : Keeper_official_client_attempt.outcome) result =
        let observation = official_client_observation
          ~keeper_name
          ?turn_id:keeper_turn_id
          ~runtime_id:attempt_runtime_id
          ~prompt_sent_at:!official_prompt_sent_at ?failed_execution:attempt.failed_execution
          ~execution_result:attempt.result result in
        Option.iter (fun observe -> Option.iter observe observation) on_runtime_observation;
        Result.map (fun (run_result : Runtime_agent.run_result) ->
          { run_result with runtime_observation = observation }) result
      in
      let official_model_input_observation hooks =
        let attempted = ref None in
        let transmitted_observation = ref None in
        let on_observation =
          match
            on_model_input_window_observation,
            on_response_observed_model_input,
            on_refused_model_input
          with
          | None, None, None -> None
          | _ ->
            Some
              (fun observation ->
                 attempted := Some observation;
                 Option.iter
                   (fun observe ->
                      observe
                        ~measurement:Turn_record.Durable_shape
                        observation)
                   on_model_input_window_observation)
        in
        let on_transmitted_model_input transmitted =
          official_prompt_sent_at := Some (Time_compat.now ());
          match transmitted with
          | Keeper_official_client_host.Whole_input_transmitted _ ->
            transmitted_observation := !attempted
          | Keeper_official_client_host.Held_by_client_session ->
            transmitted_observation := None
        in
        (* A typed refusal answers the seed this attempt handed over. A
           resumed session sent none, so its refusal names no range
           (RFC-librarian-lifecycle §4.10). *)
        let record_refused_model_input refusal =
          let refused = !transmitted_observation in
          transmitted_observation := None;
          match on_refused_model_input, refused with
          | ( Some observe
            , Some (window : Runtime_model_input_tail_window.window_observation) ) ->
            observe
              { Turn_record.runtime_profile = attempt_runtime_id
              ; window =
                  { Turn_record.transmitted_atoms = window.transmitted_atoms
                  ; measurement = Turn_record.Durable_shape
                  ; model_input_front = window.model_input_front
                  }
              ; refusal
              }
          | Some _, None ->
            Log.Keeper.info
              ~keeper_name
              "model input refusal names no range runtime=%s: the request carried no \
               observed seed"
              attempt_runtime_id
          | None, (Some _ | None) -> ()
        in
        let hooks =
          match on_response_observed_model_input with
          | None -> hooks
          | Some observe ->
            let response_observation_hook =
              { Agent_core.Hooks.empty with
                after_turn =
                  Some
                    (function
                      | Agent_core.Hooks.AfterTurn _ ->
                        let observed = !transmitted_observation in
                        transmitted_observation := None;
                        Option.iter
                          (fun
                            (window :
                              Runtime_model_input_tail_window.window_observation) ->
                             observe
                               { Turn_record.runtime_profile =
                                   attempt_runtime_id
                               ; window =
                                   { Turn_record.transmitted_atoms =
                                       window.transmitted_atoms
                                   ; measurement = Turn_record.Durable_shape
                                   ; model_input_front = window.model_input_front
                                   }
                               })
                          observed;
                        Agent_core.Hooks.Continue
                      (* A restored turn sent no request, so it has no
                         transmitted model input to observe. *)
                      | Agent_core.Hooks.AfterRestoredTurn _
                      | Agent_core.Hooks.BeforeTurn _
                      | Agent_core.Hooks.BeforeTurnParams _
                      | Agent_core.Hooks.PreToolUse _
                      | Agent_core.Hooks.PostToolUse _
                      | Agent_core.Hooks.PostToolUseFailure _
                      | Agent_core.Hooks.OnStop _
                      | Agent_core.Hooks.OnError _
                      | Agent_core.Hooks.OnToolError _ ->
                        Agent_core.Hooks.Continue)
              }
            in
            Some
              (match hooks with
               | None -> response_observation_hook
               | Some hooks ->
                 Agent_core.Hooks.compose
                   ~outer:response_observation_hook
                   ~inner:hooks)
        in
        ( (fun () ->
            attempted := None;
            transmitted_observation := None;
            official_prompt_sent_at := None)
        , on_observation
        , on_transmitted_model_input
        , record_refused_model_input
        , hooks )
      in
      let inference_policy =
        attempt_inference_policy
          ~runtime_id:attempt_runtime_id
          ~fallback_enable_thinking:enable_thinking
          ()
      in
      let official_input () =
        let input = admit_input () in
        let argument_source =
          Keeper_official_client_host.create_argument_source
            ~base_path ~keeper_name ~seed:argument_demotion_seed
            ~replay_prefix:input.attempt_replay_prefix_projection
            ~turn_start:(Eio.Lazy.force official_client_turn_boundary)
        in
        Log.Keeper.info ~keeper_name
          "model input references runtime=%s context_owner=official_client argument_source_available=%b"
          attempt_runtime_id
          (Option.is_some argument_source);
        input.attempt_goal_blocks, input.attempt_initial_messages,
        input.attempt_agent_core_checkpoint, argument_source
      in
      let guidance_entry = ref false in
      let on_guidance_prepared () =
        let open Result.Syntax in
        let* () = match on_checkpoint_prepared with None -> Ok () | Some enter -> enter () in
        guidance_entry := true;
        Ok () in
      let guidance_result result =
        if !guidance_entry then Result.map_error Keeper_internal_error.without_guidance_preparation_authority result
        else result in
      match runtime.Runtime_instance.execution with
      | Runtime_execution.Codex_app_server config ->
        let goal_blocks, initial_messages, agent_core_checkpoint, official_argument_source =
          official_input ()
        in
        let ( reset_model_input_observation
            , on_model_input_window_observation
            , record_transmitted_model_input
            , record_refused_model_input
            , hooks ) =
          official_model_input_observation hooks
        in
        let run_codex ~initial_messages () =
          Keeper_turn_account.with_call_slot
            ~has_remaining_candidates:!current_has_remaining_candidates
            ~runtime
            ~on_busy:(fun error ->
              { Keeper_codex_runtime.outcome =
                  Keeper_official_client_attempt.refused_before_dispatch error
              ; successful_tool_completion =
                  Keeper_codex_runtime.No_successful_tool_completion
              })
            (fun () ->
          match
            Keeper_turn_account.authorize
              (Keeper_walk_owner.account_request walk_owner ~runtime_id:attempt_runtime_id) config.account_home
          with
          | Error error ->
            { Keeper_codex_runtime.outcome = Keeper_official_client_attempt.refused_before_dispatch error
            ; successful_tool_completion = Keeper_codex_runtime.No_successful_tool_completion
            }
          | Ok account ->
          reset_model_input_observation ();
          let on_transmitted_model_input transmitted =
            record_transmitted_model_input transmitted;
            Option.iter
              (fun observe ->
                 observe ~runtime_id:attempt_runtime_id ~tools ~transmitted)
              on_request_attribution
          in
          Keeper_codex_runtime.run ?continuation_channel ~on_guidance_prepared ~on_official_execution_ready:bind_official_owner ~input_source ~media_store ?on_native_tool_completion ?on_native_tool_progress
            ?argument_source:official_argument_source
            ?on_memory_capacity_refusal
            ?on_tool_execution
            ~context_window:(Some (Runtime_instance.max_context_of_runtime runtime))
            ~configured_reasoning_effort:runtime.model.reasoning_effort
            ?composed_context:official_client_composed_context
            ~accepts_image_input
            ?required_native_posture
            ~runtime_id:attempt_runtime_id
            ~keeper_name
            ?keeper_turn_id
            ~carried_front_seed:official_client_carried_front_seed
            ~librarian_front:(official_client_continuity ())
            ~on_carried_front:record_history_start
            ~turn_start:(Eio.Lazy.force official_client_turn_boundary) ~history_front
            ~pre_tool_rejects
            ~base_path
            ~outbox_viewer ~read_retained_media
            ~goal
            ~goal_blocks
            ~system_prompt
            ~tools
            ~loading_plan
            ~initial_messages
            ~model_input_projection
            ~on_transmitted_model_input
            (* Codex assembles the wire itself, so the shape masc can report
               is the list it handed over. Same reading the Agent Core path
               publishes; without it the turn record has no window. *)
            ?on_model_input_window_observation:
              on_model_input_window_observation
            ~hooks
            ~context_injector
            ~context
            ~terminal_effect_state
            ?official_client_continuation
            ?official_task_reference
            ?on_official_client_tool_boundary
            ~on_official_client_result_handoff:
              (fun ~invocation ~content ->
                 Option.iter
                   (fun observe ->
                      observe ~runtime_id:attempt_runtime_id ~invocation ~content)
                   on_official_client_result_handoff)
            ~on_native_action:
              (fun ~official_turn ~identity ~tool_name ->
                 Option.iter
                   (fun observe -> observe ~runtime_id:attempt_runtime_id ~official_turn ~identity ~tool_name)
                   on_official_client_native_action)
            ?on_usage_report:on_official_client_usage_report
            ~event_bus
            ~raw_trace
            ~on_event:attempt_on_event
            ~account
            ~config
            ())
        in
        let codex_attempt =
          match provider_config_transform, agent_core_checkpoint with
          | Some _, _ ->
            { Keeper_codex_runtime.outcome =
                Keeper_official_client_attempt.refused_before_dispatch
                  (Agent_core.Error.Config
                     (Agent_core.Error.InvalidConfig
                        { field = "provider_config_transform"
                        ; detail =
                            "provider config transforms cannot target a \
                             codex-app-server runtime"
                        }))
            ; successful_tool_completion =
                Keeper_codex_runtime.No_successful_tool_completion
            }
          | None, checkpoint ->
            (* The official-client session store is the start-or-resume
               authority ([Keeper_codex_runtime] reads the durable
               [previous_settlement]); the AGENT_CORE checkpoint payload is never
               replayed on this lane, but the representable canonical history
               is preserved instead of being erased with it (masc#27812). *)
            (match checkpoint with
             | Some _ ->
               Log.Keeper.info ~keeper_name
                 "%s: official-client runtime %s resolves start-or-resume from \
                  its durable session store; the AGENT_CORE checkpoint payload is not \
                  replayed"
                 keeper_name attempt_runtime_id;
               emit_runtime_manifest
                 ~status:"checkpoint_not_replayed"
                 ~decision:
                   (`Assoc
                     [ ( "routing_action"
                       , `String "official_client_checkpoint_not_replayed" )
                     ; ( "routing_reason"
                       , `String "official_client_session_store_owns_resume" )
                     ])
                 Keeper_runtime_manifest.Runtime_routed
             | None -> ());
            run_codex ~initial_messages ()
        in
        provider_returned_at := Some
          (Keeper_official_client_attempt.result_time ~now:Unix.gettimeofday codex_attempt.outcome);
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        let codex_result =
          Result.bind codex_attempt.outcome.result (fun run_result ->
            match codex_attempt.successful_tool_completion with
            | Keeper_codex_runtime.Successful_tool_completion ->
              (match
                 run_result.Runtime_agent.stop_reason,
                 run_result.response.content
               with
               | Runtime_agent.Completed _, [ Llm_provider.Types.Text text ]
                 when String.trim text = "" ->
                 Ok run_result
               | ( Runtime_agent.Completed _
                 | Runtime_agent.Yielded_to_durable_stimulus _
                 | Runtime_agent.Rolled_over _
                 | Runtime_agent.InputRequired _ ),
                 ([]
                 | Llm_provider.Types.Text _ :: _
                 | ( Llm_provider.Types.Thinking _
                   | Llm_provider.Types.ReasoningDetails _
                   | Llm_provider.Types.RedactedThinking _
                   | Llm_provider.Types.ToolUse _
                   | Llm_provider.Types.ToolResult _
                   | Llm_provider.Types.ToolReference _
                   | Llm_provider.Types.Image _
                   | Llm_provider.Types.Document _
                   | Llm_provider.Types.Audio _ )
                   :: _) ->
                 apply_official_client_accept
                   ~runtime_id:attempt_runtime_id
                   ~accept
                   ~terminal_effect_state
                   run_result)
            | Keeper_codex_runtime.No_successful_tool_completion ->
              apply_official_client_accept
                ~runtime_id:attempt_runtime_id
                ~accept
                ~terminal_effect_state
                run_result)
        in
        let codex_result = settle_accepted_official_client_results
          ~pending_result_receipts:codex_attempt.outcome.pending_result_receipts codex_result in
        let codex_result = observe_official_result
          codex_attempt.outcome codex_result in
        let codex_result = guidance_result codex_result in
        (match codex_result with
         | Error error when Keeper_context_overflow.is_size_refusal error ->
           record_refused_model_input Turn_record.Model_error_not_retryable
         | Ok _ | Error _ -> ());
        ( selected_runtime_result ?official_client_settlement:codex_attempt.outcome.settled_session runtime ~lane_attempt_index:idx codex_result
        , None
        , fence_if_streamed_user_text codex_attempt.outcome.effect_disposition
        , Keeper_official_client_attempt.dispatch_evidence codex_attempt.outcome ~finalized:codex_result )
      | Runtime_execution.Acp config ->
        let goal_blocks, initial_messages, agent_core_checkpoint, official_argument_source =
          official_input ()
        in
        let pending_history = ref None in
        let ( reset_model_input_observation
            , on_model_input_window_observation
            , record_transmitted_model_input
            , record_refused_model_input
            , hooks ) =
          official_model_input_observation hooks
        in
        let run_acp () =
          let request = Keeper_walk_owner.account_request walk_owner ~runtime_id:attempt_runtime_id in
          let admission =
            let* host =
              Keeper_turn_account.authorize_host request (Runtime_account_access.Acp_client config.driver)
            in
            let* () =
              Runtime_acp_admission.check_quota ~now:(Time_compat.now ()) runtime
            in
            Ok host
          in
          match
            ( admission
            , Keeper_turn_input_limit.input_limit_of_runtime (Some runtime) )
          with
          | Error error, (Some _ | None) ->
            Keeper_official_client_attempt.refused_before_dispatch error
          | Ok _, None ->
            (* Load rejects an ACP runtime without max-context
               (Runtime_config_validation.validate_runtime_max_context). *)
            Keeper_official_client_attempt.refused_before_dispatch
              (Keeper_official_client_host.config_error
                 ~field:Runtime_number_key.(name Max_context)
                 (Printf.sprintf "ACP runtime %s has no declared max-context" runtime.id))
          | Ok host, Some input_limit ->
            reset_model_input_observation ();
            let tools = if runtime.model.tools_support then tools else [] in
            let on_transmitted_model_input transmitted =
              record_transmitted_model_input transmitted;
              Option.iter
                (fun observe ->
                   observe ~runtime_id:attempt_runtime_id ~tools ~transmitted)
                on_request_attribution
            in
            Keeper_acp_runtime.run ?continuation_channel ~on_guidance_prepared ~on_official_execution_ready:bind_official_owner ~input_limit ~input_source ~media_store
              ~keeper_turn_ref
              ~input_speaker:(canonical_input_speaker goal_metadata)
              ~on_history_ready:(fun update -> pending_history := Some update)
              ?on_native_tool_completion
              ~host
              ~configured_reasoning_effort:runtime.model.reasoning_effort
              ?argument_source:official_argument_source
              ?on_memory_capacity_refusal
              ?fork_history
              ?on_tool_execution
              ?composed_context:official_client_composed_context
              ~accepts_image_input
              ?required_native_posture
              ~runtime_id:attempt_runtime_id
              ~keeper_name
              ?keeper_turn_id
              ~carried_front_seed:official_client_carried_front_seed
              ~librarian_front:(official_client_continuity ())
              ~on_carried_front:record_official_client_start
              ~turn_start:(Eio.Lazy.force official_client_turn_boundary) ~history_front
              ?on_model_input_window_observation
              ~pre_tool_rejects
              ~base_path
              ~outbox_viewer ~read_retained_media
              ~goal
              ~goal_blocks
              ~system_prompt
              ~tools
              ~loading_plan
              ~initial_messages
              ~model_input_projection
              ~on_transmitted_model_input
              ~hooks
              ~context_injector
              ~context
              ~terminal_effect_state
              ?official_client_continuation
              ?official_task_reference
              ?on_official_client_tool_boundary
              ~on_official_client_result_handoff:
                (fun ~invocation ~content ->
                   Option.iter
                     (fun observe ->
                        observe ~runtime_id:attempt_runtime_id ~invocation ~content)
                     on_official_client_result_handoff)
              ~on_native_action:
                (fun ~official_turn ~identity ~tool_name ->
                   Option.iter
                     (fun observe -> observe ~runtime_id:attempt_runtime_id ~official_turn ~identity ~tool_name)
                     on_official_client_native_action)
              ?on_usage_report:on_official_client_usage_report
              ~event_bus
              ~raw_trace
              ~on_event:attempt_on_event
              ~config
              ()
        in
        let acp_attempt =
          match provider_config_transform, agent_core_checkpoint with
          | Some _, _ ->
            Keeper_official_client_attempt.refused_before_dispatch
              (Agent_core.Error.Config
                 (Agent_core.Error.InvalidConfig
                    { field = "provider_config_transform"
                    ; detail = "provider config transforms cannot target an ACP runtime"
                    }))
          | None, Some _ ->
            Log.Keeper.info ~keeper_name
              "%s: official-client runtime %s resolves start-or-resume from \
               its durable session store; the Agent Core checkpoint payload is not \
               replayed"
              keeper_name
              attempt_runtime_id;
            emit_runtime_manifest
              ~status:"checkpoint_not_replayed"
              ~decision:
                (`Assoc
                  [ ( "routing_action"
                    , `String "official_client_checkpoint_not_replayed" )
                  ; ( "routing_reason"
                    , `String "official_client_session_store_owns_resume" )
                  ])
              Keeper_runtime_manifest.Runtime_routed;
            run_acp ()
          | None, None -> run_acp ()
        in
        provider_returned_at := Some
          (Keeper_official_client_attempt.result_time ~now:Unix.gettimeofday acp_attempt);
        quota_reset_at := acp_attempt.quota_reset_at;
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        let acp_result =
          Result.bind acp_attempt.result (fun run_result ->
            apply_official_client_accept
              ~runtime_id:attempt_runtime_id
              ~accept
              ~terminal_effect_state
              run_result)
        in
        let acp_result = settle_accepted_official_client_results
          ~pending_result_receipts:acp_attempt.pending_result_receipts acp_result in
        let acp_result = observe_official_result
          acp_attempt acp_result in
        let acp_result = guidance_result acp_result in
        Keeper_acp_runtime.publish_accepted_history ~update:!pending_history acp_result;
        (match acp_result with
         | Error error when Keeper_context_overflow.is_size_refusal error ->
           record_refused_model_input Turn_record.Model_error_not_retryable
         | Ok _ | Error _ -> ());
        ( selected_runtime_result ?official_client_settlement:acp_attempt.settled_session runtime ~lane_attempt_index:idx acp_result
        , None
        , fence_if_streamed_user_text acp_attempt.effect_disposition
        , Keeper_official_client_attempt.dispatch_evidence acp_attempt ~finalized:acp_result )
      | Runtime_execution.Claude_code config ->
        let goal_blocks, initial_messages, agent_core_checkpoint, official_argument_source =
          official_input ()
        in
        let ( reset_model_input_observation
            , on_model_input_window_observation
            , record_transmitted_model_input
            , record_refused_model_input
            , hooks ) =
          official_model_input_observation hooks
        in
        let run_claude ~initial_messages () =
          Keeper_turn_account.with_call_slot
            ~has_remaining_candidates:!current_has_remaining_candidates
            ~runtime
            ~on_busy:Keeper_official_client_attempt.refused_before_dispatch
            (fun () ->
          (* Runtime load refuses a declaration the client cannot take
             ([Runtime_config_validation.validate_runtime_max_context]), so an
             [Error] here is a runtime that skipped that load. *)
          match
            Runtime_claude_command.autocompact_window
              (Runtime_instance.max_context_of_runtime runtime)
          with
          | Error detail ->
            Keeper_official_client_attempt.refused_before_dispatch
              (Keeper_official_client_host.internal_error detail)
          | Ok autocompact_window ->
          match
            Keeper_turn_account.authorize
              (Keeper_walk_owner.account_request walk_owner ~runtime_id:attempt_runtime_id) config.account_home
          with
          | Error error -> Keeper_official_client_attempt.refused_before_dispatch error
          | Ok account ->
          reset_model_input_observation ();
          let tools = if runtime.model.tools_support then tools else [] in
          let on_transmitted_model_input transmitted =
            record_transmitted_model_input transmitted;
            Option.iter
              (fun observe ->
                 observe ~runtime_id:attempt_runtime_id ~tools ~transmitted)
              on_request_attribution
          in
          let native_attempt : Runtime_native_tasks.attempt =
            { routing_run_id; runtime_id = attempt_runtime_id; lane_attempt_index = idx } in
          Keeper_claude_code_runtime.run ?continuation_channel ~on_guidance_prepared ~on_official_execution_ready:bind_official_owner ~input_source ~media_store ?on_native_tool_progress ?on_native_tool_completion
            ~autocompact_window:(Some autocompact_window)
            ~configured_reasoning_effort:runtime.model.reasoning_effort
            ?argument_source:official_argument_source
            ?on_provider_retry:(Option.map
              (fun observe retry -> observe ~attempt:native_attempt retry)
              on_provider_retry)
            ?on_memory_capacity_refusal
            ?on_child_content_observation:(Option.map
              (fun observe observation -> observe ~attempt:native_attempt observation)
              on_child_content_observation)
            ?on_native_task_observation:(Option.map
              (fun observe bound -> observe ~attempt:native_attempt bound)
              on_native_task_observation)
            ?on_tool_execution
            ?composed_context:official_client_composed_context
            ~accepts_image_input
            ?required_native_posture
            ~runtime_id:attempt_runtime_id
            ~keeper_name
            ?keeper_turn_id
            ~carried_front_seed:official_client_carried_front_seed
            ~librarian_front:(official_client_continuity ())
            ~on_carried_front:record_history_start
            ~turn_start:(Eio.Lazy.force official_client_turn_boundary) ~history_front
            ~pre_tool_rejects
            ~base_path
            ~outbox_viewer ~read_retained_media
            ~goal
            ~goal_blocks
            ~system_prompt
            ~tools
            ~loading_plan
            ~initial_messages
            ~model_input_projection
            ~on_transmitted_model_input
            (* [Durable_shape] because that is what was measured: the official
               client assembles the wire itself, so masc can only report the
               list it handed over. The Agent Core path reports [Wire_shape]
               when its own serializer produced the bytes and falls back to
               this same shape when it could not. *)
            ?on_model_input_window_observation:
              on_model_input_window_observation
            ~hooks
            ~context_injector
            ~context
            ~terminal_effect_state
            ?official_client_continuation
            ?official_task_reference
            ?on_official_client_tool_boundary
            ~on_official_client_result_handoff:
              (fun ~invocation ~content ->
                 Option.iter
                   (fun observe ->
                      observe ~runtime_id:attempt_runtime_id ~invocation ~content)
                   on_official_client_result_handoff)
            ~on_native_action:
              (fun ~official_turn ~identity ~tool_name ->
                 Option.iter
                   (fun observe -> observe ~runtime_id:attempt_runtime_id ~official_turn ~identity ~tool_name)
                   on_official_client_native_action)
            ?on_usage_report:on_official_client_usage_report
            ~event_bus
            ~raw_trace
            ~live_stream_consumer
            ~on_event:attempt_on_event
            ~account
            ~config
            ())
        in
        let claude_attempt =
          match provider_config_transform, agent_core_checkpoint with
          | Some _, _ ->
            Keeper_official_client_attempt.refused_before_dispatch
              (Agent_core.Error.Config
                 (Agent_core.Error.InvalidConfig
                    { field = "provider_config_transform"
                    ; detail =
                        "provider config transforms cannot target a claude-code runtime"
                    }))
          | None, Some _ ->
            (* The durable official-client session store owns start-or-resume
               (Keeper_claude_code_runtime reads [previous_settlement]), so a
               present Agent Core checkpoint only means its payload is not
               replayed — it does not make the turn a fresh session. Same
               vocabulary as the codex-app-server arm (#27938, masc#27812). *)
            Log.Keeper.info ~keeper_name
              "%s: official-client runtime %s resolves start-or-resume from \
               its durable session store; the Agent Core checkpoint payload is not \
               replayed"
              keeper_name
              attempt_runtime_id;
            emit_runtime_manifest
              ~status:"checkpoint_not_replayed"
              ~decision:
                (`Assoc
                  [ ( "routing_action"
                    , `String "official_client_checkpoint_not_replayed" )
                  ; ( "routing_reason"
                    , `String "official_client_session_store_owns_resume" )
                  ])
              Keeper_runtime_manifest.Runtime_routed;
            run_claude ~initial_messages ()
          | None, None -> run_claude ~initial_messages ()
        in
        provider_returned_at := Some
          (Keeper_official_client_attempt.result_time ~now:Unix.gettimeofday claude_attempt);
        quota_reset_at := claude_attempt.quota_reset_at;
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        let claude_result =
          Result.bind claude_attempt.result (fun run_result ->
            apply_official_client_accept
              ~runtime_id:attempt_runtime_id
              ~accept
              ~terminal_effect_state
              run_result)
        in
        let claude_result = settle_accepted_official_client_results
          ~pending_result_receipts:claude_attempt.pending_result_receipts claude_result in
        let claude_result = observe_official_result
          claude_attempt claude_result in
        let claude_result = guidance_result claude_result in
        (match claude_result with
         | Error error when Keeper_context_overflow.is_size_refusal error ->
           record_refused_model_input Turn_record.Model_error_not_retryable
         | Ok _ | Error _ -> ());
        ( selected_runtime_result ?official_client_settlement:claude_attempt.settled_session runtime ~lane_attempt_index:idx claude_result
        , None
        , fence_if_streamed_user_text claude_attempt.effect_disposition
        , Keeper_official_client_attempt.dispatch_evidence claude_attempt ~finalized:claude_result )
      | Runtime_execution.Agent_core sealed ->
       Keeper_turn_account.with_call_slot
         ~has_remaining_candidates:!current_has_remaining_candidates
         ~runtime
         ~on_busy:(fun err ->
           Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
           ( Error err
           , None
           , Keeper_provider_attempt_effect.No_effect_observed
           , Keeper_attempt_dispatch.Rejected_before_dispatch ))
         (fun () ->
       (match
          match
            Keeper_turn_account.authorize_api
              (Keeper_walk_owner.account_request walk_owner ~runtime_id:attempt_runtime_id) sealed
          with
          | Error _ as refused -> refused
          | Ok runtime_provider_config ->
            (match provider_config_transform with
             | None -> Ok runtime_provider_config
             | Some transform -> transform runtime_provider_config)
        with
      | Error err ->
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        Error err, None, Keeper_provider_attempt_effect.No_effect_observed,
        Keeper_attempt_dispatch.Rejected_before_dispatch
      | Ok provider_config ->
        let provider_config =
          match provider_config.Llm_provider.Provider_config.output_media with
          | Some _ -> provider_config
          | None ->
            (match (Runtime_instance.effective_media_capabilities runtime).image_output with
             | Llm_provider.Capabilities.In_turn_openai_chat_modalities
             | Llm_provider.Capabilities.In_turn_gemini_modalities ->
               { provider_config with
                 output_media =
                   Some Llm_provider.Provider_config.default_image_generation_options
               }
             | Llm_provider.Capabilities.No_image_output
             | Llm_provider.Capabilities.In_turn_openai_responses_tool
             | Llm_provider.Capabilities.In_turn_codex_item
             | Llm_provider.Capabilities.In_turn_acp_chunk
             | Llm_provider.Capabilities.Endpoint_images_api _ -> provider_config)
        in
        let provider_config =
          match output_contract with
          | Provider_default -> provider_config
          | Tool_verdict ->
            Keeper_structured_output_schema.anti_rationalization_reviewer_provider_config
              provider_config
        in
        (match Keeper_required_tools.check_provider
            tool_requirement
            ~runtime_id:attempt_runtime_id provider_config with
         | Error failure ->
           Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
           Error (Keeper_required_tools.to_core_error failure), None,
           Keeper_provider_attempt_effect.No_effect_observed,
           Keeper_attempt_dispatch.Rejected_before_dispatch
         | Ok () ->
        (match
           Runtime_instance.validate_dispatch_credential ~provider_config runtime
         with
         | Error credential_error ->
           Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
           ( Error
               (Runtime_instance.dispatch_credential_error_to_core_error credential_error)
           , None
           , Keeper_provider_attempt_effect.No_effect_observed
           , Keeper_attempt_dispatch.Rejected_before_dispatch )
         | Ok () ->
          (
            let candidate = provider_config in
            (* Cached provider health is observation only. Every eligible runtime
               reaches the real provider boundary; only the resulting typed error
               may drive fallback. *)
            let name = Printf.sprintf "agent_core-%s" attempt_runtime_id in
          let request_serialized = ref false in
          let on_request_wire_observation =
            Some
              (fun ~runtime_id ~body_bytes ~serialized ~projected_messages ->
                 request_serialized := true;
                 Option.iter
                   (fun observe -> observe ~runtime_id ~body_bytes ~serialized ~projected_messages)
                   on_request_wire_observation)
          in
          let selected_retry_runtime = ref None in
          let selected_retry_provider = ref None in
          let pending = ref None in
          let on_model_retry_attempt () =
            Option.iter (fun (next : Runtime_instance.t) ->
              attempted_runtime_ids := next.id :: !attempted_runtime_ids;
              on_retry_runtime next) !pending
          in
          (* The run's own value is for a candidate that states none and whose
             model no card speaks for. *)
          let temperature_of candidate =
            match Runtime_instance.temperature_of_runtime candidate with
            | Some _ as own -> own
            | None -> temperature
          in
          let model_retry_failover : Agent_core.Agent.Advanced.model_retry_failover option =
            match saved_tool_boundary_is_current, provider_config_transform, output_contract with
            | Some _, None, Provider_default ->
              let rec portable = function
                | Llm_provider.Types.Text _ | ToolUse _ -> true
                | ToolResult { content_blocks; _ } ->
                  Option.fold ~none:true ~some:(List.for_all portable) content_blocks
                | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolReference _
                | Image _ | Audio _ | Document _ -> false
              in
              let next_provider ~(current : Llm_provider.Provider_config.t) ~messages ~tool_names =
                if Option.is_some !pending
                   || not (List.for_all
                       (fun (message : Llm_provider.Types.message) ->
                         List.for_all portable message.content)
                       messages)
                then None
                else
                  List.find_map (function
                    | Keeper_lane_walk.Missing_runtime _ -> None
                    | Keeper_lane_walk.Resolved_runtime next ->
                      if List.mem next.id !attempted_runtime_ids
                         || not (Keeper_lane_walk.model_retry_same_account runtime next)
                      then None
                      else
                        match Keeper_walk_rest.runtime_path_rest ~now:(Unix.gettimeofday ()) next, next.execution with
                        | Keeper_walk_rest.Path_serving, Runtime_execution.Agent_core next_sealed ->
                          (match Keeper_turn_account.authorize_api
                              (Keeper_walk_owner.account_request walk_owner ~runtime_id:next.id) next_sealed with
                           | Ok config when Keeper_lane_walk.model_retry_same_endpoint ~current config
                                            && (tool_names = []
                                                || Option.fold ~none:false
                                                   ~some:(fun (caps : Llm_provider.Capabilities.capabilities) ->
                                                     caps.supports_tools)
                                                   (Llm_provider.Provider_config.capabilities_for_config_model config))
                                            && Keeper_lane_walk.model_retry_candidate_admitted ~tool_requirement next config ->
                                pending := Some next;
                                Some { current with
                                  model_id = config.model_id;
                                  max_context = config.max_context;
                                  model_capabilities_override = config.model_capabilities_override;
                                  model_anthropic_thinking_control_override =
                                    config.model_anthropic_thinking_control_override;
                                  temperature = temperature_of next;
                                  api_key = config.api_key;
                                  auth_scheme = config.auth_scheme;
                                  credential_source = config.credential_source;
                                  headers = config.headers;
                                }
                           | Ok _ | Error _ -> None)
                        | Keeper_walk_rest.Path_resting _, _
                        | Keeper_walk_rest.Path_serving, (Runtime_execution.Codex_app_server _
                          | Runtime_execution.Claude_code _ | Runtime_execution.Acp _) -> None)
                    attempt_candidates
              in
              Some {
                active_provider = (fun () -> !selected_retry_provider);
                next_provider;
                select_provider = (fun provider ->
                  selected_retry_provider := Some provider;
                  selected_retry_runtime := !pending);
              }
            | (None, _, _ | Some _, Some _, _ | Some _, None, Tool_verdict) -> None
          in
          (* Check an unexplained refusal or an observed 402 without a reset
             before assembling this turn. Respect a provider wait learned
             during the check (RFC-provider-path-rest §6.1 K1). *)
          Keeper_scope_probe.around_attempt
            ~now:Unix.gettimeofday
            ~result_time:(fun () -> match !provider_returned_at with
              | Some at -> at
              | None -> Unix.gettimeofday ())
            ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
            ~candidate:runtime.candidate_backpressure
            ~waiting_error:(fun ~release_at ->
              Keeper_internal_error.core_error_of_masc_internal_error
                (Provider_paths_waiting { runtime_id = attempt_runtime_id; release_at }))
            ~probe:(fun () ->
              let outcome =
                Keeper_scope_probe.probe ~sw ~net ~provider:runtime.provider.id provider_config
              in
              provider_returned_at := Some (Unix.gettimeofday ());
              emit_runtime_manifest ~status:"probed"
                ~decision:
                  (`Assoc
                    [ "routing_action", `String "smallest_request_sent"
                    ; "runtime_id", `String attempt_runtime_id
                    ; "routing_reason", `String (Keeper_scope_probe.outcome_label outcome)
                    ])
                Keeper_runtime_manifest.Runtime_routed;
              outcome)
            ~error_of:(fun (result, _, _, _) ->
              match result with
              | Ok (_ : named_run_result) -> None
              | Error error -> Some error)
            ~skipped:(fun error ->
              Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
              (* The provider saw the probe. The native turn never began,
                 so it has no execution journal to read. A wait learned by
                 another attempt during the probe rejects this attempt before
                 dispatching the turn. *)
              Hashtbl.replace composition_by_attempt idx Keeper_lane_walk.Scope_probe_only;
              Option.iter (fun observe -> observe Request_observation.Not_dispatched)
                on_request_evidence;
              let dispatch =
                match Keeper_internal_error.carried_masc_internal_error error with
                | Some (Keeper_internal_error.Provider_paths_waiting _) ->
                  Keeper_attempt_dispatch.Rejected_before_dispatch
                | Some
                    ( Keeper_internal_error.Runtime_exhausted _
                    | Resumable_cli_session _
                    | Accept_rejected _
                    | Internal_unhandled_exception _
                    | Internal_bridge_exception _
                    | Internal_contract_rejected _
                    | Incomplete_tool_transcript _
                    | Terminal_effect_failed _
                    | Provider_attempt_effect_fenced _
                    | Tool_correction_lost _
                    | Host_stopped_turn _
                    | Runtime_connection_closed _
                    | Receipt_persistence_failed _
                    | Gate_replay_repair_required _ )
                | None -> Keeper_attempt_dispatch.Dispatched
              in
              ( Error error
              , None
              , Keeper_provider_attempt_effect.No_effect_observed
              , dispatch ))
            ~send:(fun () ->
          provider_returned_at := None;
          quota_reset_at := None;
          let { Keeper_turn_media.attempt_goal_blocks = goal_blocks
              ; attempt_initial_messages = initial_messages
              ; attempt_agent_core_checkpoint = agent_core_checkpoint
              ; attempt_replay_prefix_projection = replay_prefix_projection
              } = admit_input () in
          let request_input = Eio.Lazy.force continuity in
          let try_provider_ctx : Keeper_attempt_context.try_provider_ctx =
            { runtime_id = attempt_runtime_id
            ; request_runtime_id = active_id
            ; input_runtime = Some runtime
            ; error_runtime_id
            ; turn_boundary = Eio.Lazy.force turn_boundary
            ; this_turn_start =
                (match this_turn_opening with
                 | Keeper_turn_continuity.Opened_before_its_input ->
                   (Eio.Lazy.force turn_starts).Keeper_turn_continuity.this_turn
                 | Keeper_turn_continuity.Opened_after_its_input -> None)
            ; history_front
            ; argument_demotion_seed
            ; argument_replay_prefix = replay_prefix_projection
            ; prepare_request_media =
                Keeper_turn_media.prepare_request
                  ~eager_images:eager_request_images
                  ~on_prepared:(fun ~required ~projected ->
                    emit_runtime_manifest ~status:"prepared"
                      ~decision:(Keeper_runtime_manifest.with_payload_role
                        ~payload_role:Keeper_runtime_manifest.Operator_evidence
                        (`Assoc
                          [ "routing_action", `String "selected_request_media_prepared"
                          ; "runtime_id", `String attempt_runtime_id
                          ; "required_modalities", `List (List.map (fun kind -> `String kind) required) ]))
                      Keeper_runtime_manifest.Runtime_routed;
                    match projected with
                    | [] -> ()
                    | _ :: _ ->
                      emit_runtime_manifest ~status:"degraded"
                        ~decision:(Keeper_turn_media.degradation_decision
                          ~runtime_id:attempt_runtime_id (Keeper_turn_media.Projected projected))
                        Keeper_runtime_manifest.Runtime_routed)
                  ~prepare_media:(Keeper_media_reading.prepare
                    ?source_reader:(Option.map
                      (fun (readers : Keeper_media_reading.source_readers) -> readers.read)
                      media_readers)
                    media_projector)
                  ~project_images runtime
            ; request_input
            ; (* The range the newest response-observed turn record on this
                 history measured, whichever runtime ran it. Without a
                 Librarian point it is read only when the process holds no
                 ledger for this pair, so a restart or a lane's next
                 candidate resumes the range the last turn carried rather
                 than this turn's own boundary. With one it is the accepted
                 start the point yields to when it lies past the point (RFC
                 librarian-lifecycle §4.10). A caller that reads no records
                 leaves the first request to that boundary, or to the
                 point. *)
              carried_front_seed =
                (fun ~runtime_id ~openings ->
                   match carried_front_seed with
                   | Some read -> read ~runtime_id ~openings
                   | None -> Keeper_carried_front.no_seed_read)
            ; carried_front_after_refusal = (fun () -> !refused_carried_front)
            ; hold_carried_front = (fun seed -> refused_carried_front := Some seed)
            ; restore_carried_front = (fun prior -> refused_carried_front := prior)
            ; base_path
            ; outbox_viewer
            ; read_retained_media
            ; media_store
            ; keeper_name
            ; name
            ; goal
            ; goal_blocks
            ; goal_metadata
            ; system_prompt
            ; (* Only this lane can widen a running turn, so only this lane
                 is handed the listing. The official-client branches above
                 take [tools] whole. A caller that named no lane view is not
                 deferring anything, so this lane sends every tool too --
                 which is what every caller did before the listing existed. *)
              tools = agent_core_tools
            ; deferred_tools =
                Keeper_agent_tool_surface.deferred_for_native
                  ~supports:(Llm_provider.Provider_config.supports_deferred_tool_loading provider_config)
                  ~loader_present:native_loader_present
                  ~full_tools:tools
                  ~callable_tools:agent_core_tools
            ; (* Every tool the turn can run: a reader behind the listing is
                 one the model can load and call. *)
              image_reader = Keeper_model_input_image_handle.image_reader_of_tools tools
            ; initial_messages
            ; model_input_projection
            ; (* Keeper policy knobs, injected from the resolved layer like
                 [provider_call_deadline_sec] below rather than threaded through
                 run_named as optionals: every entry point that reaches this
                 closure -- the turn runner, the recovery worker, the metric
                 hooks, the test drivers -- gets the operator's value, or the
                 floor where one exists. [Keeper_turn_driver_try_provider]
                 builds the options AGENT_CORE reads. *)
              stream_idle_timeout_s =
                Keeper_runtime_resolved.stream_idle_timeout_sec ()
            ; first_event_timeout_s =
                Keeper_runtime_resolved.first_event_timeout_sec ()
            ; (* The operator's override, or none: the non-streaming body read
                 has no floor, the attempt watchdog bounds it. *)
              body_timeout_s = Keeper_runtime_resolved.body_timeout_override_sec ()
            ; provider_call_deadline_sec =
                Keeper_runtime_resolved.provider_call_deadline_sec ()
            ; (* #28417: the deadline is measured against the keeper's live
                 progress signal, and this probe is the only thing that
                 reads it. Injected here rather than imported inside
                 [Keeper_turn_driver_try_provider] so the stall decision over
                 there stays pure and unit-testable.

                 Contract: never raises. A failed registry read yields [None],
                 which degrades the deadline to its pre-#28417 elapsed
                 ceiling instead of cancelling the attempt being watched. *)
              provider_progress_probe =
                Some (read_provider_progress ~base_path ~keeper_name)
            ; temperature = temperature_of runtime
            ; accept
            ; hooks
            ; approval_gate
            ; raw_trace
            ; checkpoint_sidecar
            ; cache_system_prompt
            ; checkpoint_sink =
                Option.map
                  (Keeper_attempt_checkpoint.canonical_sink ~projection:replay_prefix_projection)
                  checkpoint_sink
            ; checkpoint_progress
            ; saved_tool_boundary_is_current
            ; model_retry_failover
            ; on_model_retry_attempt
            ; context_injector
            ; context
            ; enable_thinking = inference_policy.attempt_enable_thinking
            ; preserve_thinking = inference_policy.attempt_preserve_thinking
            ; cooperative_yield_probe
            ; past_input_limit = Keeper_lane_walk.past_input_limit_of_deferral runtime_retry_deferral
            ; continues = (Eio.Lazy.force turn_starts).Keeper_turn_continuity.continues
            ; agent_core_checkpoint
            ; provider_returned_at
            ; on_request_evidence
            ; on_request_execution_ready
            ; native_binding
            ; native_retired_history_cut = None
            ; trace_link
            ; sw
            ; net
            ; on_event = attempt_on_event
            ; on_yield
            ; on_resume
            ; agent_ref
            ; on_runtime_observation
            ; on_request_wire_observation
            ; on_reply_request =
                Option.map
                  (fun observe ~node_id ~provider_turn ~wire ->
                    observe ~runtime_id:(active_id ()) ~attempt:idx ~node_id ~provider_turn ~wire)
                  on_reply_request
            ; on_model_input_window_observation
            ; on_response_observed_model_input
            ; on_request_composed =
                (fun ~transmitted_bytes ->
                   Hashtbl.replace composition_by_attempt idx (Keeper_lane_walk.Composed { transmitted_bytes }))
            ; event_bus
            ; runtime_manifest_context
            ; runtime_manifest_append
            ; turn_start
            ; seq_ref
            }
          in
          (match on_guidance_prepared () with
           | Error error -> Error error, None, Keeper_provider_attempt_effect.No_effect_observed,
               Keeper_attempt_dispatch.Rejected_before_dispatch
           | Ok () ->
          Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
          let send ?on_reconnect_admission () =
            Keeper_turn_driver_try_provider.run_try_provider_with_truncation_recovery
              ?on_reconnect_admission ?on_memory_capacity_refusal
              ?continuation_checkpoint:
                (if continue_from_checkpoint then agent_core_checkpoint else None)
              try_provider_ctx candidate in
          let provider_result, checkpoint_after, _success_sample =
            match Keeper_request_source.before_fork_write input_source on_guidance_prepared with
            | None -> send ()
            | Some authorize ->
              Llm_provider.Http_client.with_post_guard authorize
                (send ~on_reconnect_admission:on_guidance_prepared)
          in
          let { Keeper_attempt_checkpoint.turn_result; checkpoint_after } =
            Keeper_attempt_checkpoint.project ?checkpoint_after
              ~projection:replay_prefix_projection provider_result in
          let turn_result =
            Keeper_turn_account.translate_api_result
              ~sealed
              ~provider:runtime.provider.id
              turn_result
          in
          let answered_runtime = Option.value !selected_retry_runtime ~default:runtime in
          ( selected_runtime_result answered_runtime ~lane_attempt_index:idx turn_result
          , checkpoint_after
          , fence_if_streamed_user_text Keeper_provider_attempt_effect.No_effect_observed
          , provider_attempt_dispatch ~request_serialized:!request_serialized
              turn_result )))))))
       ))))
    attempt_candidates)


let run_fork ~workspace ~recheck ~owner ~runtime_id ~system_prompt ~goal =
  let module Walk = Keeper_isolated_walk in
  (* Fall through a model outage, never an authority change. No later
     candidate may resurrect a snapshot refused by an earlier check. *)
  let on_checkpoint_prepared =
    Keeper_fork_runner.request_guard (fun () ->
      recheck () |> Result.map_error (fun detail ->
        Agent_core.Error.(Config (InvalidConfig {field="fork.authority";detail})))) in
  let base_path = Walk.canonical_walk_base workspace in
  let keeper_name = Walk.throwaway_keeper_name Fork (Walk.resolved_walk_base workspace) in
  Eio.Switch.run ~name:"keeper-fork" (fun sw ->
    run_named ~runtime_id ~keeper_name ~walk_owner:(Keeper_walk_owner.Fork_walk {Keeper_walk_owner.keeper_name=owner}) ~on_checkpoint_prepared
      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~goal ~input_source:Keeper_request_source.(Sessionless Fork_snapshot)
      ~system_prompt ~masc_tools:Keeper_masc_tools.No_tools ~agent_core_tools:[]
      ~required_native_posture:Runtime_native_tools.Native_none
      ~initial_messages:[] ~raw_trace:None ~sw ())
;;

type patch_walk_failure =
  { error : Agent_core.Error.t
  ; attempt_errors : Agent_core.Error.t list
  ; held : Keeper_runtime_walk_evidence.held list
  }

let run_patch_walk ~workspace ~patch_id ~walk_id ~host ~runtime_id ~system_prompt ~goal ~tools =
  let module Walk = Keeper_isolated_walk in
  (* A candidate that cannot carry the declared lookups is passed over: the
     walk never runs with them missing. *)
  let tool_requirement =
    match tools with
    | [] -> Keeper_required_tools.Optional
    | _ :: _ -> Keeper_required_tools.Required
  in
  let attempt_errors = ref [] in
  let held = ref [] in
  let base_path = Walk.canonical_walk_base workspace in
  let keeper_name = Walk.throwaway_keeper_name Patch (Walk.resolved_walk_base workspace) in
  Eio.Switch.run ~name:"patch-walk" (fun sw ->
    run_named ~runtime_id ~keeper_name ~walk_owner:(Keeper_walk_owner.Patch_walk { patch_id; walk_id; host })
      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~goal ~input_source:Keeper_request_source.(Sessionless Patch_walk)
      ~system_prompt ~cache_system_prompt:true ~tools ~agent_core_tools:tools ~tool_requirement
      (* An official client refuses tools that come without a context
         ([Keeper_official_client_host.dynamic_tools]). The walk's own is
         empty: it shares nothing with its host Keeper. *)
      ~context:(Agent_core.Context.create ())
      ~required_native_posture:Runtime_native_tools.Native_none
      ~on_runtime_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ error ->
        attempt_errors := error :: !attempt_errors)
      ~on_runtime_lane_terminal_error:(fun (terminal : Keeper_lane_walk.lane_terminal_error) -> held := terminal.Keeper_lane_walk.held)
      ~initial_messages:[] ~raw_trace:None ~sw ())
  |> Result.map_error (fun error ->
    { error; attempt_errors = List.rev !attempt_errors; held = !held })
;;

module For_testing = struct
  let model_retry_same_account = Keeper_lane_walk.model_retry_same_account
  let walk_input_pairing = Keeper_walk_owner.walk_input_pairing
  let patch_walk_owner ~patch_id ~walk_id ~host = Keeper_walk_owner.Patch_walk { patch_id; walk_id; host }
  let model_retry_same_endpoint = Keeper_lane_walk.model_retry_same_endpoint
  let model_retry_candidate_admitted = Keeper_lane_walk.model_retry_candidate_admitted

  let official_client_turn_start = official_client_turn_start

  let run_result_answered = run_result_answered

  let read_provider_progress = read_provider_progress

  let make_deferred_runtime_lane ~assignment_id ~failed_runtime_id
        ~next_runtime_id ~later_runtime_ids ~failure =
    Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id ~failed_runtime_id
      ~next_runtime_id ~later_runtime_ids ~failure
  ;;

  let resumed_member = Keeper_walk_order.resumed_member

  let checkpoint_after_attempt = checkpoint_after_attempt
  let apply_accept = Keeper_turn_driver_try_provider.For_testing.apply_accept
  let log_modality_reroute = Keeper_modality_reroute.log_modality_reroute

  let modality_reroute_candidates = Keeper_modality_reroute.modality_reroute_candidates
  let attempt_runtimes_for_turn = Keeper_modality_reroute.attempt_runtimes_for_turn
  let lane_modality_reroute_decision = Keeper_modality_reroute.lane_modality_reroute_decision
  let dedupe_runtimes_preserve_order = Keeper_modality_reroute.dedupe_runtimes_preserve_order
  let resolve_runtime_candidates = Keeper_lane_walk.resolve_runtime_candidates
  let resolve_runtime_candidate_for_attempt =
    Keeper_lane_walk.resolve_runtime_candidate_for_attempt

  let selected_runtime_result = selected_runtime_result
  let provider_attempt_dispatch = provider_attempt_dispatch
  let official_client_observation = official_client_observation
  let apply_official_client_accept = apply_official_client_accept

	  let attempt_inference_policy = attempt_inference_policy
  let attempt_runtime_candidates ~run_attempt =
    Keeper_lane_walk.attempt_runtime_candidates
      ~on_callable_fallback:(fun ~has_callable_fallback:_ -> ())
      ~run_attempt:(fun ~on_model_retry:_ ~idx ~runtime_id candidate ->
        let result = run_attempt ~idx ~runtime_id candidate in
        result, Unix.gettimeofday (), None)

  let accept_no_progress_should_try_next =
    Keeper_turn_driver_try_runtime.accept_no_progress_should_try_next

  let lane_should_retry = Keeper_lane_walk.lane_should_retry

  let official_continuation_admission = official_continuation_admission
  let past_input_limit_of_deferral = Keeper_lane_walk.past_input_limit_of_deferral
end
