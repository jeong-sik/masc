type outcome =
  { dispatch : Keeper_attempt_dispatch.t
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
  { dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch
  ; provider_returned_at = None
  ; quota_reset_at = None
  ; result = Error error
  ; failed_execution = None
  ; settled_session = None
  ; pending_result_receipts = None
  ; effect_disposition = Keeper_provider_attempt_effect.No_effect_observed
  }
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
  ; on_prompt_write_start : unit -> unit
  }

let run ~event_bus ~keeper_name ~effect_cell attempt =
  let settled_session = Atomic.make None in
  let pending_result_receipts = Atomic.make None in
  let failed_execution = Atomic.make None in
  (* Only a write of the turn prompt crosses this boundary. Neither client
     setup nor host acceptance can answer whether the input left. *)
  let dispatch = Atomic.make Keeper_attempt_dispatch.Rejected_before_dispatch in
  let recorder =
    { on_session_settled = (fun value -> Atomic.set settled_session (Some value))
    ; on_results_ready = (fun value -> Atomic.set pending_result_receipts value)
    ; on_failed_execution = (fun observation -> Atomic.set failed_execution (Some observation))
    ; response_clock = Response_clock.create ()
    ; on_prompt_write_start = (fun () -> Atomic.set dispatch Keeper_attempt_dispatch.Dispatched)
    }
  in
  let result =
    Eio.Switch.run (fun result_scope ->
      Keeper_official_client_host.with_run_lifecycle_events ~event_bus ~keeper_name
        (fun () -> attempt ~result_scope recorder))
  in
  let response = Atomic.get recorder.response_clock in
  { dispatch = Atomic.get dispatch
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
