type invocation =
  | Not_invoked
  | Client_invoked
  | Client_invoked_input_never_sent

type outcome =
  { invocation : invocation
  ; provider_returned_at : float option
  ; quota_reset_at : float option
  ; result : (Runtime_agent.run_result, Agent_core.Error.t) result
  ; failed_execution : Runtime_observation.runtime_observation option
  ; settled_session : Keeper_official_client_session_store.t option
  ; pending_result_receipts : Keeper_client_tool_outbox.consumption option
  ; effect_disposition : Keeper_provider_attempt_effect.t
  }

let result_time ~now t =
  match t.provider_returned_at with
  | Some at -> at
  | None -> now ()
;;

let refused_before_dispatch error =
  { invocation = Not_invoked
  ; provider_returned_at = None
  ; quota_reset_at = None
  ; result = Error error
  ; failed_execution = None
  ; settled_session = None
  ; pending_result_receipts = None
  ; effect_disposition = Keeper_provider_attempt_effect.No_effect_observed
  }
;;

let before_input ~input_started ~on_input_never_sent result =
  (match result with
   | Error _ when not input_started -> on_input_never_sent ()
   | Ok _ | Error _ -> ());
  result
;;

(* Whether an official client's attempt error says the binding sent nothing.
   [Attempt_rejected] is itself that witness: the binding refused the
   prepared request before sending it ([Retry.invalid_request_reason]). An
   official client returns it from its own pre-turn admission, such as a
   Claude Code auth probe that failed (#47787). Every other error keeps the
   conservative [Dispatched]. Constructors are listed so a new one has to be
   judged here. *)
let dispatch_of_error (error : Agent_core.Error.t) =
  match error with
  | Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; _ }) ->
    Keeper_attempt_dispatch.Rejected_before_dispatch
  | Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { reason =
             ( Llm_provider.Retry.Json_parse_error
             | Llm_provider.Retry.Request_body_refused_by_provider _
             | Llm_provider.Retry.Refusal_body_not_received
             | Llm_provider.Retry.Unknown_invalid_request
             | Llm_provider.Retry.Unclassified_status _ )
         ; _
         })
  | Agent_core.Error.Api
      ( Llm_provider.Retry.RateLimited _
      | Llm_provider.Retry.Overloaded _
      | Llm_provider.Retry.ServerError _
      | Llm_provider.Retry.AuthError _
      | Llm_provider.Retry.AuthorizationError _
      | Llm_provider.Retry.PaymentRequired _
      | Llm_provider.Retry.NotFound _
      | Llm_provider.Retry.ContextOverflow _
      | Llm_provider.Retry.InputCapacity _
      | Llm_provider.Retry.NetworkError _ | Llm_provider.Retry.Connect_failed _
      | Llm_provider.Retry.Timeout _ )
  | Agent_core.Error.Provider _
  | Agent_core.Error.Agent _
  | Agent_core.Error.Mcp _
  | Agent_core.Error.Config _
  | Agent_core.Error.Serialization _
  | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _
  | Agent_core.Error.Media _
  | Agent_core.Error.Internal _
  | Agent_core.Error.Internal_carried _ -> Keeper_attempt_dispatch.Dispatched

let dispatch_of_client_result = function
  | Ok _ -> Keeper_attempt_dispatch.Dispatched
  | Error error ->
    if Option.is_some (Keeper_internal_error.guidance_preparation_failure error)
    then Keeper_attempt_dispatch.Rejected_before_dispatch
    else dispatch_of_error error
;;

let dispatch_evidence outcome ~finalized =
  match outcome.invocation with
  | Not_invoked -> Keeper_attempt_dispatch.Rejected_before_dispatch
  | Client_invoked -> dispatch_of_client_result finalized
  | Client_invoked_input_never_sent ->
    (match finalized with
     | Ok _ -> dispatch_of_client_result finalized
     | Error _ -> Keeper_attempt_dispatch.Rejected_before_dispatch)
;;

module Effect_cell = struct
  type t = string Runtime_walk_laws.seen Atomic.t

  let create () = Atomic.make Runtime_walk_laws.nothing_yet

  let note cell report =
    Atomic_util.update cell (fun seen -> Runtime_walk_laws.note String.equal seen report)
  ;;

  let attempted cell = note cell Runtime_walk_laws.Reached_outside

  let own_call cell ~call_id =
    note cell
      (if String.equal call_id ""
       then Runtime_walk_laws.Reached_outside
       else Runtime_walk_laws.Own_call call_id)
  ;;

  let session_work cell ~call_id = note cell (Runtime_walk_laws.Own_session_work call_id)
  let unobserved cell = note cell Runtime_walk_laws.Out_of_sight
  let quiet cell = note cell Runtime_walk_laws.Nothing_ran
  let text_shown cell = note cell Runtime_walk_laws.Text_shown
  let read cell = Runtime_walk_laws.effect_of (Atomic.get cell)

  let watch_text cell forward (event : Agent_core.Types.sse_event) =
    (match event with
     | Agent_core.Types.ContentBlockDelta
         { delta = Agent_core.Types.TextDelta text | Agent_core.Types.TextSnapshot text; _ } ->
       if not (String.equal text "") then text_shown cell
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
     | Agent_core.Types.ResponsesOutputItems _
     | Agent_core.Types.PromptProgress _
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
    forward event
  ;;
end

let may_start_smaller ~input_source ~official_client_continuation effect_cell =
  Runtime_walk_laws.may_resend Runtime_walk_laws.Smaller_request
    { Runtime_walk_laws.callers_own_input =
        (match input_source with
         | Keeper_request_source.Sessionless _ -> true
         | Keeper_request_source.Keeper_history _ -> false)
    ; goes_on = Option.is_some official_client_continuation
      (* An official client saves no step of the turn in the Keeper's history. *)
    ; step_saved = false
    ; reading = Effect_cell.read effect_cell
    }
;;

let fence_effect_capable_call
      ~observe_effect_attempted
      (tool : Keeper_official_client_host.dynamic_tool)
  =
  { tool with
    call =
      (fun ~call_id input ->
        (match Agent_core.Tool.effect_of tool.call_effect input with
         | Agent_core.Tool.Read_only -> ()
         | Agent_core.Tool.Effect_possible ->
           (* The host asks the same question next, with no wait in between. *)
           ignore (Runtime_tool_withdrawal.start observe_effect_attempted : unit option));
        tool.call ~call_id input)
  }
;;

module Response_clock = struct
  type t = (float * float option) option Atomic.t
  let create () : t = Atomic.make None
  let restart t = Atomic.set t None
  let record ?quota_reset_at t at = Atomic.set t (Some (at, quota_reset_at))
  let read t = Option.map fst (Atomic.get t)
end

type recorder =
  { on_session_settled : Keeper_official_client_session_store.t -> unit
  ; on_results_ready : Keeper_client_tool_outbox.consumption option -> unit
  ; on_failed_execution : Runtime_observation.runtime_observation -> unit
  ; response_clock : Response_clock.t
  ; on_input_never_sent : unit -> unit
  }

let run ~event_bus ~keeper_name ~effect_cell attempt =
  let settled_session = Atomic.make None in
  let pending_result_receipts = Atomic.make None in
  let failed_execution = Atomic.make None in
  let input_never_sent = Atomic.make false in
  let recorder =
    { on_session_settled = (fun value -> Atomic.set settled_session (Some value))
    ; on_results_ready = (fun value -> Atomic.set pending_result_receipts value)
    ; on_failed_execution = (fun observation -> Atomic.set failed_execution (Some observation))
    ; response_clock = Response_clock.create ()
    ; on_input_never_sent = (fun () -> Atomic.set input_never_sent true)
    }
  in
  let result =
    Eio.Switch.run (fun result_scope ->
      Keeper_official_client_host.with_run_lifecycle_events ~event_bus ~keeper_name
        (fun () -> attempt ~result_scope recorder))
  in
  let response = Atomic.get recorder.response_clock in
  { invocation =
      (if Atomic.get input_never_sent
       then Client_invoked_input_never_sent
       else Client_invoked)
  ; provider_returned_at = Option.map fst response
  ; quota_reset_at = Option.bind response snd
  ; result
  ; failed_execution = (match result with Error _ -> Atomic.get failed_execution | Ok _ -> None)
  ; settled_session = Atomic.get settled_session
  ; pending_result_receipts =
      (match result with
       | Ok _ -> Atomic.get pending_result_receipts
       | Error _ -> None)
  ; effect_disposition = Effect_cell.read effect_cell
  }
;;
