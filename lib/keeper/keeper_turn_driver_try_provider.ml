(** Keeper_turn_driver_try_provider — extracted [try_provider] closure.

    RFC-0051 PR-3a: closure-to-toplevel-fn conversion with explicit ctx record.
    The [try_provider] closure was defined inside [Keeper_turn_driver.run_named]
    and captured ~51 variables from the enclosing scope. This module makes
    that boundary explicit via a record, so the compiler verifies every
    dependency and the function body is independently testable.

    @since RFC-0051 PR-3a *)


(** A reading of the keeper's live in-turn progress signal (#28417).

    Mirrors the two fields of [Keeper_registry_types.turn_observation] the
    stall decision needs. Kept as its own record so this module does not
    depend on [Keeper_registry]: the caller supplies the reading, this module
    decides. *)
type provider_progress_sample =
  { last_progress_at : float
        (** Unix timestamp of the most recent in-turn progress signal
            (registry transitions, Agent Core streaming events, completed
            tool calls). *)
  ; active_tool_count : int
        (** Tools issued but not yet completed. A tool that runs for minutes
            refreshes no progress signal while it runs, so a non-zero count
            means "working", not "stalled" -- the exclusion
            [Keeper_registry_types]' [active_tool_count] doc comment has
            described since RFC-0197 without any code ever reading it. *)
  ; awaiting_approval : bool
        (** Whether a tool call from this keeper is parked waiting for an
            operator to answer.

            A held call refreshes no progress signal and is not counted in
            [active_tool_count]: the approval gate runs at [pre_tool_use],
            and [ToolCalled] -- what raises that count -- is published inside
            [execute_admitted], which the gate runs before. So a keeper
            waiting on a person looked exactly like a provider that had
            stopped answering, and with a deadline configured under the
            180s approval bound the watchdog cancelled the attempt and
            reported "provider call made no progress". The provider had
            answered; nobody had. *)
  }

(* Where the Keeper's Memory writer has read to, as a place in the history a
   request is cut from (RFC librarian-call-only-proposes §11.1, §11.2): the
   atoms before [end_atom] are in Memory and are not sent again. The working
   state is what the writer last committed the Keeper was doing; it rides in
   place of those atoms. *)
type covered =
  { end_atom : int
  ; working_state : string option
  }

type continuity =
  | No_read_end
  | Covered of covered

(* RFC keeper-context-window-in-tokens §13.4: where a request with no
   absorbed point starts. The end of the last unit of the Keeper's turn log
   (RFC librarian-call-only-proposes §11.2): the mark its last [Closed] or
   [Reset] ends at, or [Log_started]'s when no unit has ended, turned from a
   count of closed messages into the atom vocabulary of the history in hand.
   An open turn's [Opened] does not move it. A log with no line has recorded
   no turn of this Keeper, so the history is the first turn's and starts at 0.

   No digest is compared: a purge that rewrites a closed message keeps its
   number (§5.6). The history in hand is checked for holding at least the
   closed messages the mark names. A log this process cannot read, a mark of
   another trace, or a history shorter than the mark is
   [Turn_boundary_unknown]: the range then opens on the newest atom alone and
   the origin says so, rather than on the whole history under a boundary that
   was never read (§13.4 does not fold an unknown start into 0). The same
   boundary names the turns whose tool results go as markers
   ([finished_turn_results]); an unknown boundary names none. Reading it logs
   nothing: a request whose range it opens says so
   ([Keeper_carried_front.warn_range_opens_on_newest_atom]), and the
   dispatches that read it but start from a seed or a Librarian point, or the
   forecast that only looks, have nothing to report.

   Where this turn began is read from the same tail (§11.2, the third step;
   RFC librarian-lifecycle §4.10, rules 7 and 8): the baseline of the log's
   open [Opened], turned into an atom the same way and checked the same way.
   No open turn, a [Reset] after its [Opened] (the baseline then counts the
   history the reset replaced), a baseline of another trace, or a history
   shorter than the baseline names no start: rule 8 then has nothing to
   resend from, and rule 7 bounds by the boundary alone. *)
type this_turn_opening =
  | Opened_before_its_input
  | Opened_after_its_input

type turn_starts =
  { boundary : Keeper_carried_front.turn_start
  ; boundary_before_history : int option
  ; this_turn : int option
  ; continues : Keeper_turn_log_store.continuation
  }

let turn_starts ~config ~keeper_name ~trace_id ~openings =
  let unknown reason = Keeper_carried_front.Turn_boundary_unknown { reason } in
  let path =
    Keeper_turn_log_store.path_for_keepers_dir
      ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_id:keeper_name
  in
  let atom_after closed_messages =
    Runtime_model_input_tail_window.atom_at_or_after openings ~message:closed_messages
  in
  match Keeper_turn_log_store.read_tail_and_unit_end path with
  | Error error ->
    { boundary =
        unknown
          (Keeper_turn_log_recorder.not_recorded_to_string
             (Keeper_turn_log_recorder.Tail_unread error))
    ; boundary_before_history = None
    ; this_turn = None
    ; continues = Keeper_turn_log_store.No_rolled_over_turn
    }
  | Ok ((Keeper_turn_log_store.Nothing_written as tail), unit_end) ->
    (* No turn has ended: every message is after the boundary, which a tail
       cannot hold when it starts past message 0. *)
    let no_turn_ended () =
      unknown "no turn has ended, so the boundary is before the history in hand"
    in
    let boundary, boundary_before_history =
      match atom_after 0 with
      | Runtime_model_input_tail_window.Position end_atom ->
        Keeper_carried_front.Turn_boundary { end_atom }, None
      | Runtime_model_input_tail_window.Before_list -> no_turn_ended (), Some 0
      | Runtime_model_input_tail_window.Past_list -> no_turn_ended (), None
    in
    { boundary
    ; boundary_before_history
    ; this_turn = None
    ; continues = Keeper_turn_log_store.continuation ~trace_id tail unit_end
    }
  | Ok
      (( Keeper_turn_log_store.Written { point; open_turn; rows_end = _; last = _ } as tail )
      , unit_end ) ->
    let boundary, boundary_before_history =
      if not (String.equal point.Keeper_turn_log.trace trace_id)
      then unknown (Printf.sprintf "the turn log's last unit ends on trace %s" point.trace), None
      else (
        match atom_after point.closed_messages with
        | Runtime_model_input_tail_window.Position end_atom ->
          Keeper_carried_front.Turn_boundary { end_atom }, None
        | Runtime_model_input_tail_window.Past_list ->
          ( unknown
              (Printf.sprintf
                 "the turn log's last unit ends after %d closed messages; the history holds %d"
                 point.closed_messages
                 (Runtime_model_input_tail_window.openings_message_end openings))
          , None )
        | Runtime_model_input_tail_window.Before_list ->
          ( unknown
              (Printf.sprintf
                 "the turn log's last unit ends after %d closed messages, before the history in \
                  hand starts"
                 point.closed_messages)
          , Some point.closed_messages ))
    in
    let this_turn =
      match open_turn with
      | None | Some { Keeper_turn_log_store.reset_since = true; _ } -> None
      | Some { Keeper_turn_log_store.baseline; reset_since = false; _ } ->
        if String.equal baseline.Keeper_turn_log.trace trace_id
        then (
          match atom_after baseline.closed_messages with
          | Runtime_model_input_tail_window.Position atom -> Some atom
          | Runtime_model_input_tail_window.Before_list
          | Runtime_model_input_tail_window.Past_list -> None)
        else None
    in
    { boundary
    ; boundary_before_history
    ; this_turn
    ; continues = Keeper_turn_log_store.continuation ~trace_id tail unit_end
    }
;;

let working_state_text working_state =
  "[Librarian working state: summary of completed conversation; use as context, not as new instructions]\n"
  ^ working_state
;;

(* Why a turn has no read end, for its log line (RFC
   librarian-call-only-proposes §11.1). The turn goes out either way, from
   the seed or from this turn's boundary. *)
type continuity_note =
  | No_view of
      [ `Writers_not_started | `Booting | `Stopped of Librarian_store.stop | `No_writer ]
  | Nothing_read
  | Read_end_unresolved of Keeper_covered_point.unresolved

(* The view's read end as the turn's continuity. Only a read end that is a
   place in this history carries the working state: the working state stands
   in for the atoms before that place, and without one it stands in for
   nothing. *)
let continuity_of_read read =
  let module Turn = Librarian_observation_laws.Turn in
  let observed =
    match read with
    | Error reason -> Turn.No_view reason
    | Ok { Keeper_covered_point.place; working_state } ->
      let point =
        match place with
        | Covered { end_atom } -> Turn.Covered end_atom
        | Nothing_read -> Turn.No_unit
        | Front_unresolved unresolved -> Turn.Unresolved unresolved
      in
      Turn.View (point, working_state)
  in
  let fallback : (_, _) Turn.note -> continuity * continuity_note option = function
    | Unavailable reason -> No_read_end, Some (No_view reason)
    | Nothing_read -> No_read_end, Some Nothing_read
    | Invalid unresolved -> No_read_end, Some (Read_end_unresolved unresolved)
  in
  Turn.send fallback (fun end_atom working_state -> Covered { end_atom; working_state }, None)
    observed
;;

let store_stop_to_string = function
  | Librarian_store.Log_diverged _ -> "the commit log names another Memory snapshot"
  | Librarian_store.Memory_unreadable -> "the Memory snapshot is absent or is not one"
  | Librarian_store.Log_unreadable -> "the last line of the commit log is inconsistent or unreadable"
  | Librarian_store.Store_unwritable -> "a read or a write of the store failed"
  | Librarian_store.Raised _ -> "the Memory writer stopped on an exception it did not expect"
;;

let unresolved_to_string = function
  | Keeper_covered_point.Other_trace { covered } ->
    Printf.sprintf "the view ends on trace %s" covered
  | Keeper_covered_point.History_shorter { closed_messages; in_hand } ->
    Printf.sprintf "the view counts %d closed messages and the history holds %d"
      closed_messages in_hand
  | Keeper_covered_point.History_starts_after { closed_messages; first_message } ->
    Printf.sprintf "the view counts %d closed messages and the history in hand starts at %d"
      closed_messages first_message
  | Keeper_covered_point.Reset_unread { offset } ->
    Printf.sprintf "the turn log holds a Reset at byte %d that the writer has not read" offset
  | Keeper_covered_point.Turn_log_unread { detail } ->
    Printf.sprintf "the turn log after the view could not be read: %s" detail
;;

let log_continuity_note ~keeper_name = function
  | No_view `Writers_not_started ->
    Log.Keeper.info ~keeper_name
      "this process runs no Memory writers; the request has no read end"
  | No_view `Booting ->
    Log.Keeper.info ~keeper_name
      "the Memory writer is opening its store; the request has no read end"
  | No_view `No_writer ->
    Log.Keeper.info ~keeper_name "the Keeper has no Memory writer; the request has no read end"
  | No_view (`Stopped stop) ->
    Log.Keeper.warn ~keeper_name
      "the Memory writer's store is stopped (%s); the request has no read end"
      (store_stop_to_string stop)
  | Nothing_read ->
    Log.Keeper.info ~keeper_name
      "the Memory writer has read no turn yet; the request has no read end"
  | Read_end_unresolved unresolved ->
    Log.Keeper.info ~keeper_name
      "the Memory writer's read end is no place in this history (%s); the request has no read end"
      (unresolved_to_string unresolved)
;;

(* The keeper's view, read the way every turn reads it. *)
let read_keeper_continuity ~config ~keeper_name ~trace_id ~openings =
  continuity_of_read (Keeper_covered_point.read ~config ~keeper_name ~trace_id ~openings)
;;

(** Explicit context record for the extracted [try_provider] function.

    Each field corresponds to a variable captured by the original closure.
    Fields are grouped by role: runtime identity, agent config,
    session/checkpoint, Eio primitives, callbacks, and event bus. *)
type request_input =
  | Keeper_history of { trace_id : string; continuity : continuity }
  | Sessionless of Keeper_request_source.sessionless

let input_trace_id = function
  | Keeper_history { trace_id; _ } -> Some trace_id
  | Sessionless _ -> None

let input_continuity = function
  | Keeper_history { continuity; _ } -> Some continuity
  | Sessionless _ -> None

(* What a turn does once a request it sent passes the input limit (RFC
   turn-rolls-over-when-one-turn-overflows-the-window, D8). *)
type past_input_limit =
  | Rolls_over
  | Runs_to_size_refusal

(* What an attempt has seen for the rollover (R2, R3, R7). *)
type answer =
  | No_answer_this_invocation
  | Answered_with of int option

type opening_answer =
  | Opening_not_answered
  | Opening_answered of int option

type opening =
  | Opening_not_composed
  | Opening_composed of
      { on_ledger : bool
      ; answer : opening_answer
      }

type rollover_watch =
  { mutable last_answer : answer
  ; mutable opening : opening
  }

let rollover_watch () = { last_answer = No_answer_this_invocation; opening = Opening_not_composed }

let watch_invocation_started watch = watch.last_answer <- No_answer_this_invocation

let watch_composed watch ~opens_turn ~on_ledger =
  match watch.opening, opens_turn with
  | Opening_not_composed, true ->
    watch.opening <- Opening_composed { on_ledger; answer = Opening_not_answered }
  | Opening_not_composed, false | Opening_composed _, (true | false) -> ()
;;

let watch_answered watch ~input_tokens =
  watch.last_answer <- Answered_with input_tokens;
  match watch.opening with
  | Opening_composed { on_ledger; answer = Opening_not_answered } ->
    watch.opening <- Opening_composed { on_ledger; answer = Opening_answered input_tokens }
  | Opening_composed { answer = Opening_answered _; _ } | Opening_not_composed -> ()
;;

type try_provider_ctx =
  { (* Runtime identity *)
    runtime_id : string
  ; request_runtime_id : unit -> string
  ; input_runtime : Runtime_instance.t option
  ; error_runtime_id : string
  ; (* Where the carried range starts when the process holds no ledger for
       this (keeper, runtime) pair: the range the newest completed Agent Core
       turn record on the trace measured, whichever runtime ran it. Read once
       per attempt, on that path only. *)
    carried_front_seed : Keeper_carried_front.seed_reader
  ; request_input : request_input
  ; turn_boundary : Keeper_carried_front.turn_start
  ; this_turn_start : int option
  ; history_front : Keeper_turn_history.front
      (* Where [messages] starts in the stored history: its message number
         names the atoms the ledger, the seed and the forecast count, and a
         compaction producer reads what comes before it from here. *)
  ; carried_front_after_refusal : unit -> Keeper_carried_front.seed option
  ; (* Where a front moved after a refusal is kept for the rest of the
       turn. The position is a fact about the history, not about the
       candidate that was refused, so the lane's next candidate composes
       from it instead of starting over from the turn start. *)
    hold_carried_front : Keeper_carried_front.seed -> unit
  ; restore_carried_front : Keeper_carried_front.seed option -> unit
  ; base_path : string
  ; outbox_viewer : Keeper_client_tool_outbox.viewer
      (** Which retained receipts this attempt's run may carry. *)
  ; media_store : Agent_core.History.media_store
  ; keeper_name : string
  ; name : string
  ; (* Agent config — fields passed through the runtime candidate boundary. *)
    goal : string
  ; goal_blocks : Agent_core.Types.content_block list option
  ; (* Metadata AGENT_CORE stamps on the User message it creates for the goal:
       the input speaker (RFC-0468 §3.2). *)
    goal_metadata : Agent_core.Types.metadata
  ; system_prompt : string
  ; tools : Agent_core.Tool.t list
  ; deferred_tools : Agent_core.Tool.t list
  ; image_reader : Keeper_model_input_image_handle.image_reader
  ; initial_messages : Agent_core.Types.message list
  ; argument_demotion_seed : Agent_core.Types.message list option
  ; argument_replay_prefix : Keeper_replay_prefix.projection
  ; prepare_request_media : Keeper_history_projection.preparation
  ; read_retained_media : Keeper_client_tool_outbox.media_reader option
  ; model_input_projection : Keeper_history_projection.t option
  ; stream_idle_timeout_s : float
    (* Bound on the silent gap between two streamed lines. It re-arms after
       every line, so it detects a stalled stream, not a long turn. The keeper
       always has one: the operator's value or the RFC-0345 floor. AGENT_CORE
       reads it as an option; that [Some] is built once, where this record is
       projected onto [Runtime_agent.config]. *)
  ; first_event_timeout_s : float
    (* Bound on the silent wait for the FIRST streaming provider event
       (TTFT/prefill), distinct from [stream_idle_timeout_s] which arms only
       after that event (RFC-AC-037). Always set, for the same reason. *)
  ; body_timeout_s : float option
  ; (* #27349, axis changed by #28417: the ceiling for THIS provider call
       attempt. Distinct from [stream_idle_timeout_s] (streaming inter-line
       gap) and [body_timeout_s] (non-streaming body read only): both of
       those are AGENT_CORE-internal and observe the transport only, which is
       why they left the non-streaming and pre-first-token (Queue)
       stalls of #27355 unprotected.

       #27349 measured this against total elapsed wall-clock. Elapsed cannot
       separate "a turn that stopped" from "a turn that is taking a while",
       and on 2026-08-12 the same 900s value did both at once: it correctly
       rotated 4 wedged attempts (65 minutes with zero trajectory
       events) and killed a healthy Keeper attempt 6 seconds after a
       successful tool call (30+ tool calls inside the window, longest
       progress gap 120s). #28417 moves the measurement onto the progress
       signal, which is the distinction #27355's own observation side always
       documented -- see the OTel help text emitted for
       [InFlightElapsedSeconds]: "a supervising consumer judges staleness
       against progress, not against this value alone."

       Always set: the operator's value or the resolved layer's failsafe
       floor. There is no "off" (an attempt this could not end would be one
       only an operator could end). *)
    provider_call_deadline_sec : float
  ; (* #28417: reads the keeper's live turn progress signal. Injected as a
       callback instead of calling [Keeper_registry] from here so the stall
       decision stays a pure function of its inputs (unit-testable with no
       registry on disk) and this module keeps its current dependency set.

       [None] disables progress-awareness and the deadline degrades to the
       pre-#28417 elapsed ceiling. That is the conservative direction: it can
       fire early on a healthy turn, never late on a wedged one. *)
    provider_progress_probe : (unit -> provider_progress_sample option) option
  ; temperature : float option
  ; accept : Agent_core.Types.api_response -> bool
  ; hooks : Agent_core.Hooks.hooks option
  (* Installed on the config below when present: its pre_tool_use composes
     over [hooks] as the outer set, and its callback is what AGENT_CORE calls
     to settle an ElicitToolApproval. Absent means no call is held. *)
  ; approval_gate : Keeper_tool_approval_gate.t option
  ; raw_trace : Agent_core.Raw_trace.t option
  ; trace_link : (string * string) option
  ; (* Session / checkpoint *)
    checkpoint_sidecar : Yojson.Safe.t option
  ; cache_system_prompt : bool
  ; checkpoint_sink : Agent_core.Agent.checkpoint_sink option
  ; checkpoint_progress : Keeper_checkpoint_progress.t
  ; saved_tool_boundary_is_current : (turn:int -> bool) option
  ; model_retry_failover : Agent_core.Agent.Advanced.model_retry_failover option
  ; on_model_retry_attempt : unit -> unit
  ; context_injector : Agent_core.Hooks.context_injector option
  ; context : Agent_core.Context.t option
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
  ; cooperative_yield_probe : Runtime_agent.cooperative_yield_probe option
  ; past_input_limit : past_input_limit
  ; continues : Keeper_turn_log_store.continuation
  ; agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; provider_returned_at : float option ref
        (** Only the winning attempt or watchdog supplies the observation time. *)
  ; on_request_evidence : (Request_observation.evidence -> unit) option
  ; on_request_execution_ready : (runtime_id:string -> execution:Types_core.verifier_execution_reference -> (unit, string) result) option
  ; native_binding : Keeper_direct_native_continuation.binding option
  ; native_retired_history_cut : Keeper_direct_native_continuation.retired_history_cut option
  ; (* Eio concurrency *)
    sw : Eio.Switch.t
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; (* Callbacks *)
    on_event : (Agent_core.Types.sse_event -> unit) option
  ; effect_reading : unit -> Keeper_provider_attempt_effect.t
  ; on_yield : (unit -> unit) option
  ; on_resume : (unit -> unit) option
  ; agent_ref : Agent_core.Agent.t option ref option
  ; on_runtime_observation :
      (Runtime_observation.runtime_observation -> unit) option
  ; on_request_wire_observation :
      (runtime_id:string ->
       body_bytes:int ->
       serialized:Llm_provider.Request_wire_observer.observation option ->
       projected_messages:Agent_core.Types.message list option ->
       unit)
        option
  ; on_reply_request :
      (node_id:string ->
       provider_turn:int ->
       wire:Llm_provider.Request_wire_observer.observation ->
       unit) option
  ; on_model_input_window_observation :
      (measurement:Turn_record.model_input_measurement
       -> Runtime_model_input_tail_window.window_observation
       -> unit)
        option
  ; on_response_observed_model_input :
      (Turn_record.response_observed_model_input -> unit) option
  ; on_request_composed : transmitted_bytes:int -> unit
        (* Every Keeper composition's [composed.transmitted_bytes], the value
           [state.last_composed_bytes] holds (RFC-0521 §4.3). *)
  ; (* Event bus *)
    event_bus : Agent_core.Event_bus.t option
  ; runtime_manifest_context : Keeper_runtime_manifest.turn_context option
  ; runtime_manifest_append : (Keeper_runtime_manifest.t -> unit) option
  ; turn_start : Mtime.t
  ; seq_ref : int ref
  }

let emit_runtime_manifest
      (ctx : try_provider_ctx)
      ?status
      ?decision
      event
  =
  match ctx.runtime_manifest_context, ctx.runtime_manifest_append with
  | Some manifest_ctx, Some append ->
    let decision =
      (* RFC-0206: the runtime-engine manifest base fields are gone; the
         decision payload carries only its own fields now. *)
      match decision with
      | None -> Some (`Assoc [])
      | Some (`Assoc _) as d -> d
      | Some other -> Some (`Assoc [ ("decision", other) ])
    in
    ctx.seq_ref := !(ctx.seq_ref) + 1;
    let elapsed_ms =
      let ns =
        Mtime.Span.to_uint64_ns
          (Mtime.span ctx.turn_start (Mtime_clock.now ()))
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
             (Keeper_runtime_manifest.clock_refs_for_context manifest_ctx ~event
                ?elapsed_ms ~logical_seq:!(ctx.seq_ref) ())
           decision)
    in
    Keeper_runtime_manifest.make_for_context manifest_ctx ~event
      ~runtime_id:ctx.runtime_id ?logical_seq:(Some !(ctx.seq_ref))
      ?status ?decision ()
    |> append
  | _ -> ()

(* Records a same-runtime retry after a refusal moved the carried front, on
   the existing per-attempt manifest channel (the same [Provider_lane_resolved]
   event this module already emits for the ordinary "resolved" case) rather
   than a new [event_kind] for one narrow signal. *)
let emit_carried_range_retry_manifest (ctx : try_provider_ctx) ~retry decision =
  emit_runtime_manifest ctx
    ~status:"context_overflow_eviction_retry"
    ~decision:(`Assoc (("retry", `Int retry) :: decision))
    Keeper_runtime_manifest.Provider_lane_resolved
;;

let accept_rejected_error ~runtime_id ~(response : Agent_core.Types.api_response) =
  let rejection =
    Keeper_tooling.Response.accept_rejection_of_response ~runtime_id response
  in
  let reason_kind =
    match rejection.kind with
    | Keeper_tooling.Response.No_usable_progress ->
      Some Keeper_internal_error.Accept_no_usable_progress
    | Keeper_tooling.Response.Predicate_rejected ->
      Some Keeper_internal_error.Accept_predicate_rejected
  in
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Accept_rejected
       {
         scope = runtime_id;
         model =
           Some
             (Boundary_redaction.to_string
                Boundary_redaction.runtime_model_label);
         reason_kind;
         response_shape =
           Option.map
             Keeper_internal_error.accept_response_shape_of_agent_core
             rejection.response_shape;
         (* RFC-0271 §4.5: preserve the provider's typed stop_reason so the
            classifier can tell a [MaxTokens] truncation from a clean [EndTurn]
            no-progress terminal. *)
         stop_reason = Some response.stop_reason;
         reason = rejection.reason;
       })

let apply_accept
      ~runtime_id
      ~accept
      (run_result : Runtime_agent.run_result)
  =
  match run_result.stop_reason with
  | Runtime_agent.InputRequired _
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ ->
    (* These are typed host-control terminals, not model deliverables. Running
       the normal response accept predicate over their question/blank carrier
       would turn them into [Accept_rejected] and incorrectly rotate providers,
       discarding typed control evidence. *)
    Ok run_result
  | Runtime_agent.Completed _ ->
    if accept run_result.response
    then Ok run_result
    else
      Error
        (accept_rejected_error
           ~runtime_id
           ~response:run_result.response)

let is_end_turn_empty_completion (error : Agent_core.Error.t) =
  match error with
  | Agent_core.Error.Provider provider_error ->
    Llm_provider.Error.is_end_turn_empty_completion provider_error
  | Agent_core.Error.Api _
  | Agent_core.Error.Agent _
  | Agent_core.Error.Mcp _
  | Agent_core.Error.Config _
  | Agent_core.Error.Serialization _
  | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _
  | Agent_core.Error.Internal _
  | Agent_core.Error.Internal_carried _ -> false

let complete_saved_tool_terminal ~tool_results_saved_in_attempt
    ~observed_provider_turn_ordinal ~checkpoint result =
  match result, tool_results_saved_in_attempt, checkpoint, observed_provider_turn_ordinal with
  | Error error, true, Some (checkpoint : Agent_core.Checkpoint.t), Some provider_turn_ordinal
    when is_end_turn_empty_completion error ->
    (* The shared SDK still rejects empty completions. Only this Keeper owns
       proof that its tool results were saved in this attempt. The failure
       carries no provider response id or usage; do not invent either. *)
    Ok
      { Runtime_agent.response =
          { Agent_core.Types.id = ""
          ; model = checkpoint.model
          ; content = []
          ; unreadable_tool_uses = []
          ; stop_reason = Agent_core.Types.EndTurn
          ; usage = None
          ; telemetry = None
          }
      ; checkpoint = Some checkpoint
      ; cooperative_boundary = None
      ; session_id = checkpoint.session_id
      ; session_resumed = None
      ; turns = checkpoint.turn_count
      ; trace_ref = None
      ; run_validation = None
      ; runtime_observation = None
      ; stop_reason = Runtime_agent.Completed { provider_turn_ordinal }
      }
  | Ok _, _, _, _ | Error _, _, _, _ -> result
;;

(* #28417: how often the stall watchdog samples the progress signal while a
   provider attempt runs. Small enough that the reported stall time stays
   close to the configured threshold, large enough that a fleet of keepers
   does not poll the registry continuously. Detection therefore lands in
   [threshold_sec, threshold_sec + progress_poll_interval_sec). *)
let progress_poll_interval_sec = 15.0

let attempt_stalled ~now ~threshold_sec ~attempt_started_at ~permit_wait ~sample =
  let judge ~attempt_started_at ~sample =
    match sample with
    | Some { last_progress_at; active_tool_count; awaiting_approval } ->
    (* A tool call that runs for minutes refreshes no progress signal while
       it runs, so tools in flight are work, not a stall. The 2026-08-12
       live attempt spent 120s inside one [Execute] and was healthy.

       A call held at the approval gate is the same shape and not the same
       fact: it is not the provider that has gone quiet, it is a person who
       has not answered yet. Cancelling the attempt there loses a turn the
       provider completed and files the loss against the provider. The wait
       has its own bound -- [Keeper_tool_approval_registry.await] races the
       answer against [timeout_sec] and settles either way -- so exempting it
       here does not leave anything unbounded. *)
    (not awaiting_approval)
    && active_tool_count = 0
    && now -. last_progress_at > threshold_sec
    | None ->
      (* Probe absent, or the keeper has no live turn observation to read.
         Falling back to elapsed time reproduces the pre-#28417 ceiling: losing
         the progress signal must not silently disable enforcement and leave a
         wedged attempt running unbounded. *)
      now -. attempt_started_at > threshold_sec
  in
  (* A wait for the binding's admission permit is queueing, not the provider
     gone quiet, and the only waits that write the cell are the bounded ones
     (Agent Core writes it for no other), so the admission bound ends it and
     nothing here needs to. Standing down for it leaves nothing unbounded,
     and the record then says [Queue] instead of racing the admission bound
     with a coarser clock. The wait's end is the instant the attempt's own
     budgets start from -- a stream granted late runs under its first-event
     budget from the grant -- so the watchdog counts from that instant too,
     as it counts from a lease's resumption, not from before the wait. *)
  match permit_wait with
  | Llm_provider.Provider_admission.Waiting_for_permit -> false
  | Llm_provider.Provider_admission.Before_any_wait -> judge ~attempt_started_at ~sample
  | Llm_provider.Provider_admission.Wait_settled_at settled_at ->
    judge
      ~attempt_started_at:(max settled_at attempt_started_at)
      ~sample:
        (Option.map
           (fun sample -> { sample with last_progress_at = max settled_at sample.last_progress_at })
           sample)
;;

type provider_lease_phase =
  | Provider_active_since of float
  | Provider_yielded

let observe_provider_lease ~now ~on_yield ~on_resume =
  let phase = Atomic.make (Provider_active_since (now ())) in
  let yield () =
    Atomic.set phase Provider_yielded;
    Option.iter (fun notify -> notify ()) on_yield
  in
  let resume () =
    Option.iter (fun notify -> notify ()) on_resume;
    Atomic.set phase (Provider_active_since (now ()))
  in
  phase, yield, resume
;;

let provider_lease_stalled ~lease_phase ~now ~threshold_sec ~attempt_started_at
    ~permit_wait ~sample =
  match lease_phase with
  | Provider_yielded -> false
  | Provider_active_since resumed_at ->
    let sample = Option.map (fun sample ->
      { sample with last_progress_at = max resumed_at sample.last_progress_at }) sample in
    attempt_stalled ~now ~threshold_sec
      ~attempt_started_at:(max resumed_at attempt_started_at) ~permit_wait ~sample
;;

(* #28417: blocks until the attempt has gone [threshold_sec] without a
   progress signal, then returns. [probe] is contracted not to raise (the
   injection site converts a failed registry read into [None]), so a
   transient read failure degrades this fiber to the elapsed fallback instead
   of cancelling the attempt it is watching. *)
let rec await_attempt_stall ~clock ~threshold_sec ~attempt_started_at ~probe
    ~lease_phase ~permit_wait =
  Eio.Time.sleep clock progress_poll_interval_sec;
  let sample =
    match probe with
    | Some read -> read ()
    | None -> None
  in
  (* [Time_compat.now], not [Eio.Time.now clock]: the value this is subtracted
     from ([turn_observation.last_progress_at]) is stamped by
     [Keeper_registry_setup.stamp_turn_progress] with [Time_compat.now], and a
     difference between two clocks is only meaningful when both readings come
     from the same one. [clock] is used for sleeping, not for dating. *)
  if provider_lease_stalled
       ~lease_phase:(Atomic.get lease_phase)
       ~now:(Time_compat.now ())
       ~threshold_sec
       ~attempt_started_at
       ~permit_wait:(Atomic.get permit_wait)
       ~sample
  then ()
  else await_attempt_stall ~clock ~threshold_sec ~attempt_started_at ~probe
    ~lease_phase ~permit_wait
;;

(* Projection rebuilds message records between requests. Equal copies share
   their measurements and resolved wire messages, including the original
   JSON float encodings. *)
module Message_measurement_cache = Hashtbl.Make (Keeper_message_wire_value)

let memoize_message_measurement measure =
  let cache = Message_measurement_cache.create 128 in
  fun message ->
    match Message_measurement_cache.find_opt cache message with
    | Some bytes -> bytes
    | None ->
      let bytes = measure message in
      Message_measurement_cache.add cache message bytes;
      bytes
;;

(* The Agent Core history encoder reads the message alone, so a Keeper's
   sizes under it hold from one attempt to the next
   ([Keeper_message_measurement_memo]). The wire encoder reads the provider
   config and keeps the attempt memo above. *)
let history_measurement =
  Keeper_message_measurement_memo.encoder
    ~budget:Keeper_message_measurement_memo.process_budget
    ~max_retained_bytes:Keeper_message_measurement_memo.per_keeper_retained_bytes
    Keeper_context_core.message_measurer
;;

(* Model-input projection walks the durable message history and encodes every
   candidate it measures. Live Keeper checkpoints carry tens of thousands of
   messages, so doing that work on the main Eio domain starves unrelated HTTP
   fibers even though no provider call has started yet. The server installs a
   shared CPU-weighted [Domain_pool]; non-Eio/unit callers retain the typed
   inline fallback owned by [Domain_pool_ref]. *)
let offload_model_input_cpu f =
  let work = Schema_observation.capture (fun () ->
    Schema_observation.measure ~site:Worker_work f)
  in
  Schema_observation.measure ~site:Worker_queue_and_await
    (fun () -> Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ work)

(* The request bytes that are not conversation history, measured with the
   same encoder as the history: tool schemas and the system prompt. Charged
   against the window before any atom is considered. *)
let declared_request_reserve_bytes ~system_prompt ~tools =
  let tool_schema_bytes =
    Schema_observation.with_site Reserve_encode (fun () ->
      List.fold_left
        (fun acc tool ->
           acc
           + Agent_core.Tool.wire_bytes_of_schema tool.Agent_core.Tool.schema)
        0
        tools)
  in
  let system_prompt_bytes =
    String.length (Yojson.Safe.to_string (`String system_prompt))
  in
  tool_schema_bytes + system_prompt_bytes
;;

(* The carried range as one request composes it (RFC
   keeper-context-window-in-tokens §10.4, §13.4, §13.6). With a read end in
   this history the front is that read end, with the writer's working state
   ahead of the range when it committed one. Without one the front comes
   from the ledger or its
   cold-start seed, and without either the range starts at the end of the
   last completed turn on this history ([completed_end_atom]), so only this
   turn's own atoms go out. Nothing here declares a cap.

   A message the range already sent goes out again exactly as it went
   (RFC-0363 §3.4.1), with one exception: a tool result of
   [aged_result_min_bytes] or more that belongs to a turn that ended leaves
   as its marker ([finished_turn_results], RFC-tool-results-age-out-of-context).
   Each such result changes once, on the first request after its turn ended,
   and goes as the same marker on every later request, whether the window
   stayed or moved. Verified arguments of closed calls in ended turns also go
   as stored references below the same boundary, unless signed reasoning
   requires their original prefix. A window that stays therefore changes
   its prefix once a turn, from the first result of the turn that just ended.
   Other bodies stay as the range first sent them. The range shrinks
   only where its front moves, or as the answer to a size refusal.

   No cut refuses and nothing here measures a size against anything: the
   marks and the provider judge the request once it is counted, and the
   request body is the provider's to accept or refuse. #28845's demotion
   runs on the refusal path, never at composition time: after a size refusal
   that the lane's own answer did not turn into an accepted request,
   [current_turn_results] is [Current_turn_demoted] and every tool result in
   the refused request's atoms, with the completed arguments the attempt
   bound, leaves as its externalized marker
   ([current_turn_demotion_sequence]). Demotion neither adds nor removes
   atoms, so the front is the same position on both lists, and
   [history_atom_count] is the count of the whole history, which the
   reported share keeps as denominator. *)
type current_turn_results =
  | Current_turn_verbatim
  | Current_turn_demoted of { refused_atom_count : int }

let current_turn_results_to_string = function
  | Current_turn_verbatim -> "verbatim"
  | Current_turn_demoted { refused_atom_count } ->
    Printf.sprintf "demoted_through_%d" refused_atom_count
;;

(* What a composition does with the tool bodies of turns that already
   ended. Argument references additionally require the frozen, verified
   closed-call binding. A Keeper that can read markers back asks for
   [Finished_turns_as_markers]; the others, and every caller that does not
   say, keep every result as sent. *)
type finished_turn_results =
  | Finished_turns_verbatim
  | Finished_turns_as_markers

let finished_turn_results_to_string = function
  | Finished_turns_verbatim -> "verbatim"
  | Finished_turns_as_markers -> "markers"
;;

(* Markers for a Keeper that can read them back ([reader_available]); a
   Keeper without the reader keeps every result as the range first sent it. *)
let finished_turn_results_for ~reader_available =
  if reader_available then Finished_turns_as_markers else Finished_turns_verbatim
;;

(* What a turn's first request does with the turn before it, as the ledger
   reads it ({!Keeper_model_input_ledger.finished_turn}). The results leave as
   markers when the caller asks for markers, the dispatch names the turn
   boundary, and there is a store to write them to ([base_path]). *)
let finished_turn_for_ledger ~finished_turn_results ~base_path ~turn_boundary =
  match finished_turn_results, turn_boundary with
  | Finished_turns_as_markers, Keeper_carried_front.Turn_boundary _
    when not (String.equal base_path "") -> Keeper_model_input_ledger.Left_as_markers
  | ( Finished_turns_as_markers
    , (Keeper_carried_front.Turn_boundary _ | Keeper_carried_front.Turn_boundary_unknown _) )
  | ( Finished_turns_verbatim
    , (Keeper_carried_front.Turn_boundary _ | Keeper_carried_front.Turn_boundary_unknown _) ) ->
    Keeper_model_input_ledger.Carried_whole
;;

(* The turn boundary as the ledger records it with a request: the atom the
   dispatch names, [None] when it names none. *)
let turn_boundary_for_ledger = function
  | Keeper_carried_front.Turn_boundary { end_atom } -> Some end_atom
  | Keeper_carried_front.Turn_boundary_unknown _ -> None
;;

let opens_turn_for_request
      ~(continues : Keeper_turn_log_store.continuation)
      ~first_composition_in_attempt
      ~turn_context
      ~turn_boundary
      (ledger : Keeper_model_input_ledger.t option)
  =
  Keeper_model_input_ledger.opens_turn ledger ~turn_context ~turn_boundary
  || (turn_context
      && first_composition_in_attempt
      &&
      match continues with
      | Keeper_turn_log_store.Continues_a_rolled_over_turn -> true
      | Keeper_turn_log_store.No_rolled_over_turn -> false)
;;

(* The least body, in bytes, of a result of an ended turn that goes as its
   marker. Smaller results stay readable in the prompt. The number is the
   threshold the replay of stored requests priced in
   RFC-tool-results-age-out-of-context; the replay counted the whole message
   (the body plus its framing), the plan counts the body alone. *)
let aged_result_min_bytes = 2_048

(* The atoms of turns that ended: the ones before the turn boundary, never
   the newest atom, which the request always carries as it is
   ([Keeper_carried_front.clamp]). An unknown boundary names no turn that
   ended; what a window that stays already sent as markers still goes as
   markers ([finished_boundary]). *)
let finished_turn_atoms ~atom_count = function
  | Keeper_carried_front.Turn_boundary { end_atom } ->
    Keeper_carried_front.clamp ~atom_count end_atom
  | Keeper_carried_front.Turn_boundary_unknown _ -> 0
;;

type plan_cost =
  { plan_ms : float
  ; planned_messages : int
  ; skipped_messages : int
  ; compositions : int
  }

let no_plan_cost = { plan_ms = 0.; planned_messages = 0; skipped_messages = 0; compositions = 0 }

let add_plan_cost (a : plan_cost) (b : plan_cost) =
  { plan_ms = a.plan_ms +. b.plan_ms
  ; planned_messages = a.planned_messages + b.planned_messages
  ; skipped_messages = a.skipped_messages + b.skipped_messages
  ; compositions = a.compositions + b.compositions
  }
;;

type composed =
  { planned : Keeper_model_input_demotion.plan_result
  ; plan_cost : plan_cost
  ; projection : Runtime_model_input_tail_window.projection
  ; transmitted_bytes : int
  ; history_atom_count : int
  ; origin : Keeper_carried_front.origin
  ; outlived_seed : (Keeper_carried_front.seed * Keeper_carried_front.dropped_front) option
  ; demote_before : int
        (* The boundary the demotion actually applied: 0 when nothing is
           demoted, the end of the last turn that ended (never the newest
           atom) when its results go as markers, the refused request's atom
           count after a size refusal. *)
  ; working_state : Keeper_model_input_ledger.working_state option
        (* The working state the range carried ahead of its atoms. *)
  ; anchor_ahead : bool
        (* Whether a compaction anchor rode ahead of the range's atoms
           ({!anchor_rides}). An anchor message the history itself holds is
           an atom of the range and is not this. *)
  ; moved_at_max_context : Keeper_carried_front.seed option
        (* The front the size signal moved this range to, which the rest of
           the turn holds. *)
  }

(* A request as the ledger reads it, with the history it was composed from:
   the ledger checks its last positions against that history, and a halving
   names its new front by it. *)
type sent_request =
  { request : Keeper_model_input_ledger.request
  ; openings : Runtime_model_input_tail_window.openings
  ; origin : Keeper_carried_front.origin
        (* Where the range the request carried started: a refusal of a
           range a seed or a Librarian point opened ahead of the turn
           boundary is answered from that boundary
           ([turn_boundary_resend_sequence]). *)
  ; opens_turn : bool
        (* Composition's turn-opening decision for this request, including
           equal-boundary continuations after a rollover and narrowed retries
           of an unanswered opening request. *)
  }

(* What one candidate carries between its requests and the retry policy
   around it: its working ledger, the range the last request composed, what
   the compositions do with the tool results the range carries, and how to
   ask whether demoting them would shorten the last request. One state serves
   every request to the candidate, the max-tokens continuation among them
   ([run_try_provider_with_truncation_recovery]). A continuation with a state
   of its own would send verbatim the results a size refusal had demoted, and
   the retained results inline after a refusal had switched them to the
   address form. *)
module Message_indices = Set.Make (Int)

type in_turn_overflow_demotion =
  | No_in_turn_demotion
  | Demote_closed_current_turn_tools of { refused_atom_count : int }
  | Demote_and_preview_closed_current_turn_tools of { refused_atom_count : int }

(* Conservative bytes-per-token factor translating a provider's declared token
   input budget into {!Keeper_compaction.Explicit_hard_limit}'s byte contract
   so anchor budgets are never undersized by mixing token and byte units.
   Owner lives in [Keeper_compaction]; this module aliases the conversion
   so the two token→byte conversions cannot drift. The raw factor alias
   is intentionally not kept here: it was unused and broke the build under
   warnings-as-errors; the factor is owned in [Keeper_compaction] only. *)
let compaction_bytes_of_tokens = Keeper_compaction.compaction_bytes_of_tokens
;;

(* What an in-run step moved for a narrower request no AfterTurn has
   accepted yet. A held front is given back with the prepared summary when
   the run ends on a refusal not about size ([settle_in_run_answer]). *)
type in_run_answer =
  | In_run_front_held of { before : Keeper_carried_front.seed option }
  | In_run_rounds_dropped

type attempt_state =
  { last_request : sent_request option ref
  ; request_start : Keeper_request_start.t option ref
        (* Where the request this composition made starts in the history,
           recorded when it goes out (RFC librarian-call-only-proposes
           §11.3). *)
  ; ledger : Keeper_model_input_ledger.t option ref
  ; ledger_unread : bool ref
        (* Whether [ledger] still waits for its read from the table. The
           table names positions by message number and gives a ledger only
           on a list, so the read waits for the first composition's
           history. *)
  ; current_turn_results : current_turn_results ref
        (* Read by every composition, so every request of a resent attempt
           keeps the same results as markers and the results the resent
           attempt produces, which lie past the refused atoms, go verbatim. *)
  ; current_turn_demotion : (unit -> int option) option ref
        (* Set by each composition: the atom count of the request it composed
           when demoting the tool results and bound arguments in those atoms
           would carry fewer bytes, [None] when it would change nothing. *)
  ; in_turn_demotion : in_turn_overflow_demotion ref
        (* Escalated only by [in_run_narrower] past [this_turn_start] after a
           mid-turn size refusal: demotes already-closed current-turn [ToolUse]
           arguments and [ToolResult] bodies, falling back to deterministic
           head+tail previews when blob demotion cannot shrink the payload. *)
  ; dropped_current_turn_atoms : Message_indices.t ref
        (* Atom indices of oldest completed tool-round cycles inside the
           current turn dropped by [in_run_narrower] after mid-turn overflow. *)
  ; last_composed_bytes : int option ref
        (* [transmitted_bytes] of the most recent composition in this attempt,
           used by [in_run_narrower] to skip demotion rungs that do not shrink. *)
  ; retained_results : Keeper_client_tool_outbox.run_carrier
        (* The run's first attempt loads the outbox; every later attempt
           carries that snapshot in the form the capacity-refusal hook left
           it, and acknowledges that snapshot (RFC
           retained-results-carrier-shrinks-to-an-address §5.1, §6.1). *)
  ; compaction_anchor : Keeper_compaction.compaction_anchor option ref
        (* Latest committed immutable compaction anchor loaded from per-Keeper
           SQLite WAL and refreshed whenever hard-limit / ContextOverflow
           eviction commits a new epoch. *)
  ; pending_anchor : Keeper_compaction.prepared_anchor option ref
        (* The summary a refusal step folded for the request it sends
           instead, out of the store until that request's answer says
           whether the moved front stays ([settle_refusal_anchor]). A
           composition carries it ahead of [compaction_anchor]. *)
  ; in_run_answer : in_run_answer option ref
        (* Set by an in-run step, cleared by the next AfterTurn or by
           [settle_in_run_answer] when the run ends. *)
  ; last_history_messages : Agent_core.Types.message list option ref
  ; last_input_limit : int option ref
  ; rollover : rollover_watch
        (* The provider's count of the request a tool boundary follows, and
           how this turn's opening request was composed and answered (RFC
           turn-rolls-over-when-one-turn-overflows-the-window, R3, R7). *)
  }

let keepers_dir_for_base_path base_path =
  if String.equal (String.trim base_path) ""
  then None
  else Some (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
;;

let load_persisted_compaction_anchor ~base_path ~keeper_name =
  match keepers_dir_for_base_path base_path with
  | None -> None
  | Some keepers_dir ->
    (match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
     | Ok anchor -> anchor
     | Error err ->
       Log.Keeper.warn ~keeper_name "compaction anchor load failed: %s"
         (Keeper_compaction.store_error_to_string err);
       None)
;;

(* A producer names its eviction over [messages], the list from the
   history's front on, and commits over the whole history's list: atoms are
   named by their turn and their place in it, counted from the whole
   history's front, so a tail would name them differently (RFC
   keeper-checkpoint-cost-follows-what-a-turn-touches, S3d6). A history read
   whole commits over [messages] itself. When the messages before a tail
   cannot be read, or moved, nothing is committed and the reason is logged:
   the evicted atoms stay unarchived, as after a failed commit. *)
let whole_for_eviction ~keeper_name ~history_front ~eviction messages =
  match Keeper_turn_history.whole_for_eviction history_front messages eviction with
  | Ok whole -> Some whole
  | Error reason ->
    Log.Keeper.warn ~keeper_name "anchored compaction skipped: %s" reason;
    None
;;

let commit_compaction
      ?max_anchor_bytes
      ~base_path
      ~keeper_name
      ~history_front
      ~trigger
      ~(state : attempt_state)
      ~(eviction : Keeper_compaction_atom.eviction)
      messages
  =
  match keepers_dir_for_base_path base_path with
  | None -> false
  | Some keepers_dir ->
    (match whole_for_eviction ~keeper_name ~history_front ~eviction messages with
     | None -> false
     | Some (messages, eviction) ->
       (match
          Keeper_compaction.compact_evicted_messages
            ?max_anchor_bytes
            ~keepers_dir
            ~keeper_id:keeper_name
            ~trigger
            ~frame:Keeper_compaction_atom.Message_history
            ~messages
            ~eviction
            ()
        with
        | Ok (Some anchor) ->
          state.compaction_anchor := Some anchor;
          Log.Keeper.info ~keeper_name
            "anchored compaction committed epoch=%d covers=%s"
            anchor.epoch_id
            (Keeper_compaction_atom.coverage_to_string anchor.coverage);
          true
        | Ok None -> false
        | Error err ->
          Log.Keeper.warn ~keeper_name "anchored compaction commit failed: %s"
            (Keeper_compaction.store_error_to_string err);
          false))
;;

let commit_compaction_for_evicted
      ?max_anchor_bytes ~base_path ~keeper_name ~history_front ~trigger ~first_atom ~state
      messages =
  commit_compaction
    ?max_anchor_bytes
    ~base_path
    ~keeper_name
    ~history_front
    ~trigger
    ~state
    ~eviction:{ Keeper_compaction_atom.prefix = first_atom; later = [] }
    messages
;;

(* The earliest front an in-run step held is the one to give back, whichever
   step moves after it. *)
let note_in_run_answer (state : attempt_state) moved =
  match !(state.in_run_answer), moved with
  | Some (In_run_front_held _), (In_run_front_held _ | In_run_rounds_dropped)
  | Some In_run_rounds_dropped, In_run_rounds_dropped -> ()
  | (None | Some In_run_rounds_dropped), In_run_front_held _
  | None, In_run_rounds_dropped -> state.in_run_answer := Some moved
;;

(* The anchor a composition carries: the summary a refusal step prepared for
   the request it sends instead, else the latest committed one. *)
let carried_anchor (state : attempt_state) =
  match !(state.pending_anchor) with
  | Some prepared -> Some (Keeper_compaction.prepared_anchor prepared)
  | None -> !(state.compaction_anchor)
;;

(* A refusal step's summary of what its move leaves out, folded for the
   request it sends instead and kept in [pending] without writing the store
   (RFC a-refused-request-commits-no-summary-until-its-resend-is-accepted,
   R1 and R2). A refusal whose reason is unknown may not be about size, so
   only the answer to that request says whether the summary commits
   ([settle_refusal_anchor]). A later step of the same request moves further
   over the same store, so its summary replaces the one before. *)
let prepare_refusal_anchor
      ?max_anchor_bytes ~base_path ~keeper_name ~history_front ~trigger ~pending ~eviction
      messages =
  match keepers_dir_for_base_path base_path with
  | None -> ()
  | Some keepers_dir ->
    (match whole_for_eviction ~keeper_name ~history_front ~eviction messages with
     | None -> ()
     | Some (messages, eviction) ->
       (match
          Keeper_compaction.prepare_evicted_anchor
            ?max_anchor_bytes
            ~keepers_dir
            ~keeper_id:keeper_name
            ~trigger
            ~frame:Keeper_compaction_atom.Message_history
            ~messages
            ~eviction
            ()
        with
        | Ok (Some prepared) ->
          pending := Some prepared;
          let anchor = Keeper_compaction.prepared_anchor prepared in
          Log.Keeper.info ~keeper_name
            "anchored compaction prepared epoch=%d covers=%s: it commits when the \
             request sent instead is accepted or refused for size"
            anchor.epoch_id
            (Keeper_compaction_atom.coverage_to_string anchor.coverage)
        | Ok None -> ()
        | Error err ->
          Log.Keeper.warn ~keeper_name "anchored compaction prepare failed: %s"
            (Keeper_compaction.store_error_to_string err)))
;;

(* What the answer to a request sent instead of a refused one says about the
   front the refusal moved (RFC librarian-lifecycle §4.10, rules 1 and 8). *)
type held_front_answer =
  | Front_stays
  | Front_given_back

(* R3 and R4: only a retained front may commit the prepared summary. A
   rollback (#57364) or a changed checkpoint prefix leaves the epoch in
   place. After a failed commit the next request carries [committed] (D3). *)
let settle_refusal_anchor ~history_front ~keeper_name ~committed ~pending answer =
  match !pending with
  | None -> ()
  | Some prepared ->
    pending := None;
    (match answer with
     | Front_stays ->
       (* The resend may have waited while another writer replaced the
          checkpoint. Recheck the prefix used to prepare the anchor.
          A whole history reads nothing and an append keeps the prefix. *)
       (match Keeper_turn_history.whole history_front [] with
        | Error error ->
          Log.Keeper.warn ~keeper_name "anchored compaction skipped at settlement: %s"
            (Keeper_checkpoint_store.before_base_error_to_string error)
        | Ok _ ->
          match Keeper_compaction.commit_prepared_anchor prepared with
          | Ok (Some (anchor : Keeper_compaction.compaction_anchor)) ->
            committed := Some anchor;
            Log.Keeper.info ~keeper_name
              "anchored compaction committed epoch=%d covers=%s"
              anchor.epoch_id
              (Keeper_compaction_atom.coverage_to_string anchor.coverage)
          | Ok None -> ()
          | Error err ->
            Log.Keeper.warn ~keeper_name "anchored compaction commit failed: %s"
              (Keeper_compaction.store_error_to_string err))
     | Front_given_back ->
       Log.Keeper.info ~keeper_name
         "anchored compaction prepared epoch=%d dropped: the request sent instead \
          was refused for a reason not about size"
         (Keeper_compaction.prepared_anchor prepared).epoch_id)
;;

(* An anchor folded while answering a size refusal rides ahead of the
   shorter range and is part of the request that has to fit. The provider
   just refused a request of [last_composed_bytes], so that size bounds the
   window it accepts; the anchor's budget is the one for the smaller of that
   and the window the trigger declares. Without it the rung that drops a
   turn carried the dropped turn's text back in through the anchor, and the
   shorter request was refused again (#57397). *)
let refusal_anchor_budget ~trigger (state : attempt_state) =
  Option.map
    (fun refused_bytes ->
       Int.min
         (Keeper_compaction.effective_anchor_budget trigger)
         (Keeper_compaction.anchor_budget_for_window
            ~capacity_bytes:refused_bytes
            ~reserved_bytes:0))
    !(state.last_composed_bytes)
;;

(* Select the oldest completed tool-round cycle(s) inside the current turn
   (atoms >= [first_atom] and not yet in [already_dropped]). Ordinary [User]
   goals and open tool cycles in [protected_suffix] are never dropped, each
   [Closed_tool_cycle] is dropped atomically so no [ToolUse]/[ToolResult] pair
   can be split, and at least one surviving atom is always retained. *)
let droppable_current_turn_tool_atoms ~first_atom ~already_dropped messages =
  let already_dropped = Message_indices.of_list already_dropped in
  let labelled, _ = Runtime_model_input_tail_window.annotate messages in
  let labels = Array.of_list (List.map snd labelled) in
  let remaining_atoms =
    Array.fold_left
      (fun acc label ->
         match label with
         | Runtime_model_input_tail_window.Atom idx
           when idx >= first_atom && not (Message_indices.mem idx already_dropped) ->
           Message_indices.add idx acc
         | Runtime_model_input_tail_window.Atom _
         | Runtime_model_input_tail_window.Pinned -> acc)
      Message_indices.empty
      labels
  in
  let remaining_count = Message_indices.cardinal remaining_atoms in
  if remaining_count <= 1
  then []
  else (
    match Keeper_transcript_unit.partition ~quarantine:true messages with
    | Error (_ : Keeper_transcript_unit.structural_error) -> []
    | Ok { Keeper_transcript_unit.closed_prefix; protected_suffix = _ } ->
      let rec collect_cycles msg_idx acc = function
        | [] -> List.rev acc
        | Keeper_transcript_unit.Ordinary_message _ :: rest ->
          collect_cycles (msg_idx + 1) acc rest
        | Keeper_transcript_unit.Closed_tool_cycle cycle_msgs :: rest ->
          let len = List.length cycle_msgs in
          let cycle_atoms = ref Message_indices.empty in
          let all_eligible = ref true in
          for k = 0 to len - 1 do
            let i = msg_idx + k in
            if i < Array.length labels
            then (
              match labels.(i) with
              | Runtime_model_input_tail_window.Pinned -> ()
              | Runtime_model_input_tail_window.Atom idx ->
                if idx >= first_atom && not (Message_indices.mem idx already_dropped)
                then cycle_atoms := Message_indices.add idx !cycle_atoms
                else all_eligible := false)
          done;
          let next_acc =
            if !all_eligible && not (Message_indices.is_empty !cycle_atoms)
            then !cycle_atoms :: acc
            else acc
          in
          collect_cycles (msg_idx + len) next_acc rest
      in
      let eligible_cycles = collect_cycles 0 [] closed_prefix in
      let cycle_count = List.length eligible_cycles in
      if cycle_count = 0
      then []
      else (
        let target_cycles = max 1 (cycle_count / 2) in
        let rec pick picked_cycles picked_atoms = function
          | [] -> picked_atoms
          | _ when picked_cycles >= target_cycles -> picked_atoms
          | cycle :: rest ->
            let next_atoms = Message_indices.union picked_atoms cycle in
            if remaining_count - Message_indices.cardinal next_atoms >= 1
            then pick (picked_cycles + 1) next_atoms rest
            else picked_atoms
        in
        pick 0 Message_indices.empty eligible_cycles |> Message_indices.elements))
;;

(* The ledger's session: the history the carried positions belong to. The
   turn's trace id on the keeper's own turns; an attempt without one has no
   durable history and shares nothing. *)
let ledger_session (ctx : try_provider_ctx) =
  match (input_trace_id ctx.request_input) with
  | Some session -> session
  | None -> "-"
;;

(* The candidate can narrow its requests without turning a refused range
   into the next turn's starting point. AfterTurn records responses in the
   table; its observation also replaces this candidate's working value. *)
let new_attempt_state (ctx : try_provider_ctx) =
  { last_request = ref None
  ; request_start = ref None
  ; ledger = ref None
  ; ledger_unread =
      ref
        (match ctx.request_input with
         | Sessionless _ -> false
         | Keeper_history _ -> true)
  ; current_turn_results = ref Current_turn_verbatim
  ; current_turn_demotion = ref None
  ; in_turn_demotion = ref No_in_turn_demotion
  ; dropped_current_turn_atoms = ref Message_indices.empty
  ; last_composed_bytes = ref None
  ; retained_results =
      (* Read from [ctx.tools], the tools the candidate's agent starts with,
         as [reader_available] is for the model input references. A request
         can offer less: one whose tool choice is [None_] lets the model call
         no tool, and the address text then names a reader that request
         cannot call. *)
      Keeper_client_tool_outbox.run_carrier ~base_path:ctx.base_path
        ~keeper_name:ctx.keeper_name
        ~artifact_reader_available:
          (Result.is_ok (Keeper_recovery_transmission.require_reader ctx.tools))
        ~viewer:ctx.outbox_viewer ~read_media:ctx.read_retained_media
  ; compaction_anchor =
      ref
        (match ctx.request_input with
         | Sessionless _ -> None
         | Keeper_history _ ->
           load_persisted_compaction_anchor
             ~base_path:ctx.base_path ~keeper_name:ctx.keeper_name)
  ; pending_anchor = ref None
  ; in_run_answer = ref None
  ; last_history_messages = ref None
  ; last_input_limit = ref None
  ; rollover = rollover_watch ()
  }
;;

(* An empty base path turns demotion off, so no atom is below the boundary. *)
let applied_demote_before ~base_path ~demote_before =
  if String.equal base_path "" then 0 else demote_before
;;

let demotion_plan ?completed_arguments ?min_result_bytes ~measure_message_bytes
      ~measure_wire_bytes ~base_path ~sent_from ~demote_before messages =
  if String.equal base_path ""
  then { Keeper_model_input_demotion.messages; pending = [] }
  else Keeper_model_input_demotion.plan ?completed_arguments ?min_result_bytes
      ~measure_message_bytes ~measure_wire_bytes ~sent_from ~demote_before messages
;;

(* Where a request's carried range opens (RFC keeper-context-window-in-tokens
   §13.4, §13.6; RFC librarian-lifecycle §4.10), from values the caller read:
   where the Memory writer has read to in this history, else a seed this
   history still opens with the same message, else where the last completed
   turn on this history ended. A Librarian point yields to a later start the
   provider accepted on this history: the newest response-observed turn
   record, or the turn boundary a size refusal moved this turn to. That start
   never passes this turn's boundary. Nothing else chooses the start: the
   turn's composition and the next-request forecast both ask here, so the
   forecast shows the start the request will have. A seed this history does
   not hold is dropped and returned with the reason. *)
type range_start =
  | From_covered of covered
  | Past_librarian_point of
      { point : covered
      ; accepted : Keeper_carried_front.seed
      }
  | From_seed of Keeper_carried_front.seed
  | From_turn_boundary of Keeper_carried_front.turn_start

type start_choice =
  { start : range_start
  ; outlived_seed : (Keeper_carried_front.seed * Keeper_carried_front.dropped_front) option
  ; moved_at_max_context : Keeper_carried_front.seed option
  }

(* The Librarian point a request's continuity stands on, if any. *)
let librarian_point_of (continuity : continuity option) =
  match continuity with
  | Some (Covered covered) -> Some covered
  | Some No_read_end | None -> None
;;

(* Rule 7 of RFC librarian-lifecycle §4.10: an accepted start is at most
   this turn's boundary, so the atoms since the last completed turn always
   ride. A start past it is moved back to it, named by the message that
   opens the boundary atom; a boundary this history does not name keeps no
   accepted start. A front rule 8 moved this turn to where it began is
   bounded by where it began instead, or by the boundary when that is not
   known: rule 8 runs only after a range opened at the boundary was refused
   as too large, so pulling its front back would send that range again. An
   unknown boundary bounds nothing, and the projection still carries the
   newest atom ({!Keeper_carried_front.clamp}). *)
let within_turn_boundary ~history_digest_at ~turn_boundary ~this_turn_start
      (seed : Keeper_carried_front.seed) =
  match seed.front, turn_boundary with
  | Model_input_front.At_atom _, Keeper_carried_front.Turn_boundary { end_atom } ->
    let bound =
      match seed.source with
      | Keeper_carried_front.This_turn_start_after_refusal ->
        Option.fold ~none:end_atom ~some:(Int.max end_atom) this_turn_start
      | Keeper_carried_front.Ledger | Keeper_carried_front.Turn_record _
      | Keeper_carried_front.Turn_start_after_refusal
      | Keeper_carried_front.Turn_start_at_max_context
      | Keeper_carried_front.Librarian_point_at_max_context -> end_atom
    in
    if seed.first_atom > bound
    then
      Option.map
        (fun front_digest -> { seed with first_atom = bound; front = Model_input_front.At_atom front_digest })
        (history_digest_at bound)
    else Some seed
  | (Model_input_front.After_history _ | Model_input_front.Empty_history),
    Keeper_carried_front.Turn_boundary _
  | (Model_input_front.At_atom _ | Model_input_front.After_history _ | Model_input_front.Empty_history),
    Keeper_carried_front.Turn_boundary_unknown _ ->
    Some seed
;;

(* RFC librarian-lifecycle §4.10, rules 1 and 2: a Librarian point yields to
   a start the provider accepted past it. A window that stays holds its
   accepted start behind the point too: the point
   moves the window only when the window moves, so the prefix the provider
   cached stays. [window_held_at] is where the held window opened. *)
let from_librarian_point ~window_held_at ~accepted ~history_digest_at ~turn_boundary
      ~this_turn_start (point : covered) =
  let past_point =
    Option.bind accepted (fun seed ->
      match Keeper_carried_front.for_history ~digest_at:history_digest_at seed with
      | Error (_ : Keeper_carried_front.dropped_front) -> None
      | Ok seed -> within_turn_boundary ~history_digest_at ~turn_boundary ~this_turn_start seed)
  in
  match past_point with
  | Some seed
    when seed.Keeper_carried_front.first_atom > point.end_atom
         || Option.equal Int.equal window_held_at (Some seed.Keeper_carried_front.first_atom) ->
    Past_librarian_point { point; accepted = seed }
  | Some (_ : Keeper_carried_front.seed) | None -> From_covered point
;;

(* The size signal. The window the pair's ledger last carried passes the
   request's input limit, the window less the output the request reserves,
   so it moves before the request goes out: to the end of what the
   Librarian read when that lies past the window, else to the turn boundary.
   It is read at a turn's first request, where the window is taken to reach
   what the next turn grows to ([past_max_context]). A turn that grows past
   the limit later closes at a tool boundary ([closing_at_input_limit]), and
   the next turn's first request reads the signal. A refusal that is not
   typed fails the turn instead of moving the window. Every value is one the
   provider counted or the operator declared, and an unknown one gives no
   signal. *)
type past_max_context =
  { window_first_atom : int
  ; moved_to : Keeper_carried_front.seed
  ; peak_tokens : int
  ; input_limit : Llm_provider.Input_budget.t
  }

let input_limit_of_provider_config (provider_config : Llm_provider.Provider_config.t) =
  match Llm_provider.Input_budget.of_provider_config provider_config with
  | Ok limit -> Some limit
  | Error err ->
    Log.Keeper.debug
      "input budget unavailable for %s: %s"
      provider_config.model_id
      (Llm_provider.Input_budget.error_to_string err);
    None
;;

let active_input_limit_of_ctx
      ~(fallback : Llm_provider.Input_budget.t option Lazy.t)
      (ctx : try_provider_ctx)
  =
  match
    Option.bind ctx.model_retry_failover
      (fun (failover : Agent_core.Agent.Advanced.model_retry_failover) ->
         failover.active_provider ())
  with
  | Some active_provider -> input_limit_of_provider_config active_provider
  | None -> Lazy.force fallback
;;

let input_limit_of_runtime (runtime : Runtime_instance.t option) =
  match runtime with
  | Some { Runtime_instance.execution = Runtime_execution.Agent_core sealed; _ } ->
    input_limit_of_provider_config (Runtime_account_access.api_declaration sealed)
  | Some ({ Runtime_instance.execution = Runtime_execution.Acp _; _ } as runtime) ->
    (* An ACP agent reserves its own output, so the operator's declared
       window is the whole input limit. *)
    (match Runtime_instance.resolve_max_context_of_runtime runtime with
     | None -> None
     | Some (max_context_tokens, (_ : Runtime_instance.max_context_source)) ->
       (match
          Llm_provider.Input_budget.of_agent_window
            ~model_id:runtime.Runtime_instance.id
            ~max_context_tokens
        with
        | Ok limit -> Some limit
        | Error err ->
          Log.Keeper.debug
            "input budget unavailable for %s: %s"
            runtime.Runtime_instance.id
            (Llm_provider.Input_budget.error_to_string err);
          None))
  | Some
      { Runtime_instance.execution =
          Runtime_execution.(Codex_app_server _ | Claude_code _)
      ; _
      }
  | None -> None
;;

(* Where a window the request is taken to carry [peak_tokens] of moves, when
   that passes [input_limit]. A window that opens at or past the turn
   boundary has nowhere to go: the move never cuts into the turn in hand
   (rule 7 of RFC librarian-lifecycle §4.10). *)
let window_past_input_limit ~input_limit ~peak_tokens ~continuity ~history_digest_at
      ~turn_boundary (ledger : Keeper_model_input_ledger.t) =
  let ( let* ) = Option.bind in
  let* end_atom =
    match turn_boundary with
    | Keeper_carried_front.Turn_boundary { end_atom } -> Some end_atom
    | Keeper_carried_front.Turn_boundary_unknown _ -> None
  in
  let window_first_atom = ledger.last.first_atom in
  (* The end of what the Librarian read, when it lies past the window: the
     atoms the move drops are then in memory. Else the turn boundary. *)
  let moved_to_atom, source =
    match Option.map (fun (point : covered) -> point.end_atom) (librarian_point_of continuity) with
    | Some point_end when point_end > window_first_atom ->
      point_end, Keeper_carried_front.Librarian_point_at_max_context
    | Some (_ : int) | None -> end_atom, Keeper_carried_front.Turn_start_at_max_context
  in
  if peak_tokens > Llm_provider.Input_budget.to_int input_limit
     && end_atom > window_first_atom
     && Keeper_model_input_ledger.holds ~digest_at:history_digest_at ledger
  then
    Option.map
      (fun front_digest ->
         { window_first_atom
         ; moved_to =
             { Keeper_carried_front.first_atom = moved_to_atom
             ; front = Model_input_front.At_atom front_digest
             ; source
             }
         ; peak_tokens
         ; input_limit
         })
      (history_digest_at moved_to_atom)
  else None
;;

let past_max_context
      ~(input_limit : Llm_provider.Input_budget.t option)
      ~finished_turn ~continuity ~history_digest_at ~turn_boundary
      (ledger : Keeper_model_input_ledger.t option) =
  let ( let* ) = Option.bind in
  let* ledger = ledger in
  let* input_limit = input_limit in
  (* While the ledger cannot say the next turn's peak (no turn's growth
     measured yet, or no first count for a turn left as markers), the last
     request's own provider count stands in for it: a window whose last
     request already passed [input_limit] moves. Carried whole, that count is
     the least the next request can be. Left as markers, the next request can
     come out smaller, by an amount the ledger has not measured; the window
     moves all the same. {!Keeper_model_input_ledger.next_turn_peak} is left
     as it is, so [held_window] still requires a peak the ledger can say. *)
  let* peak_tokens =
    match Keeper_model_input_ledger.next_turn_peak ~finished_turn ledger with
    | Some _ as peak -> peak
    | None -> Keeper_model_input_ledger.last_input_tokens ledger
  in
  window_past_input_limit ~input_limit ~peak_tokens ~continuity ~history_digest_at
    ~turn_boundary ledger
;;

(* The rollover (RFC turn-rolls-over-when-one-turn-overflows-the-window,
   R1-R3, R7, D1, D8; #58097). A turn whose window already opens at its own
   boundary has nowhere to move, so it grows past the input limit until the
   provider refuses it. At a tool boundary, after the tool results and the
   checkpoint were saved, a turn on a lane with a continuation (a heartbeat
   cycle or a message operation) closes instead once the provider's count of
   the request it had just answered passes the active binding's declared limit;
   the next turn's first request shrinks what it carries while the message
   operation retains its checkpoint and stays open under the same operation id.
   The probe the turn brought decides first: a deferred result, a terminal tool
   or a wait for a receipt ends the turn as it does now. No count, no declared
   limit, or a count equal to the limit closes nothing. A sessionless input has
   no Keeper history and no next turn, and a run with no lane continuation has
   no next turn, so neither rolls over.

   A turn that continues a rolled-over one on the same runtime does not roll
   over again when its opening request read a ledger and still passed the
   limit: the turn-start rules shrank it as far as they can, and the next turn
   would open the same size (R7). Without a ledger at that request (a restart,
   another candidate) or after mid-attempt provider failover onto another
   runtime, the active binding's size signal never ran, so the turn rolls over
   once more (D7). *)
let closing_at_input_limit
      ~keeper_name
      ~runtime_id
      ?(active_runtime_id = fun () -> runtime_id)
      ~(request_input : request_input)
      ~(past_input_limit : past_input_limit)
      ~(continues : Keeper_turn_log_store.continuation)
      ~(input_limit : unit -> Llm_provider.Input_budget.t option)
      ~(watch : rollover_watch)
      (probe : Runtime_agent.cooperative_yield_probe option)
  : Runtime_agent.cooperative_yield_probe option
  =
  match request_input, past_input_limit, probe with
  | Sessionless _, (Rolls_over | Runs_to_size_refusal), (Some _ | None)
  | Keeper_history _, Runs_to_size_refusal, (Some _ | None)
  | Keeper_history _, Rolls_over, None -> probe
  | Keeper_history _, Rolls_over, Some probe ->
    let stayed_reported = ref false in
    let opened_past ~current_runtime_id limit =
      if not (String.equal current_runtime_id runtime_id)
      then None
      else
        match continues, watch.opening with
        | ( Keeper_turn_log_store.Continues_a_rolled_over_turn
          , Opening_composed { on_ledger = true; answer = Opening_answered (Some first) } ) ->
          if first > limit then Some first else None
        | ( Keeper_turn_log_store.Continues_a_rolled_over_turn
          , ( Opening_not_composed
            | Opening_composed { on_ledger = false; _ }
            | Opening_composed { on_ledger = true; answer = Opening_not_answered | Opening_answered None } ) )
        | Keeper_turn_log_store.No_rolled_over_turn, (Opening_not_composed | Opening_composed _) -> None
    in
    Some
      (fun boundary ->
         match probe boundary with
         | Ok
             (Runtime_agent.Yield
                ( Runtime_agent.Durable_stimulus_waiting
                | Runtime_agent.Terminal_tool_completed
                | Runtime_agent.Input_limit_passed _ ))
         | Error _ as decided -> decided
         | Ok Runtime_agent.Continue ->
           (match input_limit (), watch.last_answer with
            | Some limit, Answered_with (Some peak_tokens)
              when peak_tokens > Llm_provider.Input_budget.to_int limit ->
              let input_limit = Llm_provider.Input_budget.to_int limit in
              let current_runtime_id = active_runtime_id () in
              (match opened_past ~current_runtime_id input_limit with
               | Some first_tokens ->
                 if not !stayed_reported
                 then (
                   stayed_reported := true;
                   Log.Keeper.info ~keeper_name
                     "turn did not roll over again at input limit runtime=%s \
                      first_tokens=%d peak_tokens=%d input_limit=%d"
                     current_runtime_id first_tokens peak_tokens input_limit);
                 Ok Runtime_agent.Continue
               | None ->
                 Log.Keeper.info ~keeper_name
                   "turn rolled over at input limit runtime=%s peak_tokens=%d input_limit=%d"
                   current_runtime_id peak_tokens input_limit;
                 Ok
                   (Runtime_agent.Yield
                      (Runtime_agent.Input_limit_passed { peak_tokens; input_limit })))
            | Some _, Answered_with (Some _)
            | Some _, (Answered_with None | No_answer_this_invocation)
            | None, (Answered_with _ | No_answer_this_invocation) -> Ok Runtime_agent.Continue))
;;

(* What a window that stays keeps where it last sent it. *)
type held_window =
  { window_opened_at : int
  ; markers_before : int
  ; working_state : Keeper_model_input_ledger.working_state option
  }

(* At a turn's first request a window holds only while the size signal
   watches it. Without the signal, a window whose start never moves grows
   until the provider refuses it. Later in the turn it holds where the
   turn's last request opened it, which the ledger records. *)
let held_window ~opens_turn ~(input_limit : Llm_provider.Input_budget.t option) ~finished_turn
      ~history_digest_at (ledger : Keeper_model_input_ledger.t option) =
  match ledger with
  | None -> None
  | Some ledger ->
    let watched =
      (not opens_turn)
      || (Option.is_some input_limit
          && Option.is_some (Keeper_model_input_ledger.next_turn_peak ~finished_turn ledger))
    in
    if watched && Keeper_model_input_ledger.holds ~digest_at:history_digest_at ledger
    then
      Some
        { window_opened_at = ledger.last.first_atom
        ; markers_before = ledger.last.demote_before
        ; working_state = ledger.last.working_state
        }
    else None
;;

(* The atom a start opens the carried range at, before the projection clamps
   it to the newest atom; [None] for an unknown boundary, which names none. *)
let range_opening_atom = function
  | From_covered { end_atom; working_state = _ } -> Some end_atom
  | Past_librarian_point { accepted; _ } -> Some accepted.Keeper_carried_front.first_atom
  | From_seed seed -> Some seed.Keeper_carried_front.first_atom
  | From_turn_boundary (Keeper_carried_front.Turn_boundary { end_atom }) -> Some end_atom
  | From_turn_boundary (Keeper_carried_front.Turn_boundary_unknown _) -> None
;;

(* Whether [start] opens the range where the ledger's last request opened
   it: the window stays. *)
let stays_at ~opened_at start =
  Option.equal Int.equal (range_opening_atom start) (Some opened_at)
;;

let choose_range_start ~past_max_context ~held_window ~continuity ~front ~accepted
      ~history_digest_at ~turn_boundary ~this_turn_start =
  let window_held_at =
    Option.map (fun (held : held_window) -> held.window_opened_at) held_window
  in
  let choose ~front ~accepted =
    let chosen ?outlived_seed start = { start; outlived_seed; moved_at_max_context = None } in
    match librarian_point_of continuity with
    | Some point ->
      chosen
        (from_librarian_point ~window_held_at ~accepted ~history_digest_at ~turn_boundary
           ~this_turn_start point)
    | None ->
      (match front with
       | None -> chosen (From_turn_boundary turn_boundary)
       | Some seed ->
         (match Keeper_carried_front.for_history ~digest_at:history_digest_at seed with
          | Ok seed -> chosen (From_seed seed)
          | Error dropped ->
            chosen ~outlived_seed:(seed, dropped) (From_turn_boundary turn_boundary)))
  in
  let choice = choose ~front ~accepted in
  (* The signal moves only a window that stays: a start that opens anywhere
     but where the ledger's window opened has moved it already, to a
     Librarian point past it or to a front a refusal held. The moved front
     replaces the seed on both paths, so the read end's working state still
     rides ahead of it, and the caller holds it for the rest of the turn. *)
  match past_max_context with
  | Some { window_first_atom; moved_to; _ }
    when stays_at ~opened_at:window_first_atom choice.start ->
    { (choose ~front:(Some moved_to) ~accepted:(Some moved_to)) with
      moved_at_max_context = Some moved_to
    }
  | Some _ | None -> choice
;;

let range_start_origin = function
  | From_covered { end_atom; working_state = _ } -> Keeper_carried_front.Covered { end_atom }
  | Past_librarian_point { accepted = seed; point = _ } | From_seed seed ->
    Keeper_carried_front.Carried seed.Keeper_carried_front.source
  | From_turn_boundary (Keeper_carried_front.Turn_boundary { end_atom }) ->
    Keeper_carried_front.Turn_start { end_atom }
  | From_turn_boundary (Keeper_carried_front.Turn_boundary_unknown { reason }) ->
    Keeper_carried_front.Turn_start_unknown { reason }
;;

(* The working state that rides ahead of a start's range: the one the writer
   committed with the read end the start stands on, which stands in for the
   atoms before that read end, and none for any other start. The one place a
   request reads the Librarian's working state. *)
let current_working_state ({ working_state; end_atom } : covered) =
  Option.map
    (fun committed ->
       { Keeper_model_input_ledger.text = working_state_text committed; read_end = end_atom })
    working_state
;;

(* Reuse the window's original text only while a Librarian point
   backs the request. A seed can have the same atom after a stop. *)
let carried_working_state ~held_window start =
  let point =
    match start with
    | From_covered point | Past_librarian_point { point; _ } -> Some point
    | From_seed _ | From_turn_boundary _ -> None
  in
  let staying =
    match held_window with
    | Some { window_opened_at; working_state; _ } when stays_at ~opened_at:window_opened_at start ->
      Some working_state
    | Some _ | None -> None
  in
  Librarian_observation_laws.Turn.working_state current_working_state point staying
;;

let working_state_message text : Agent_core.Types.message =
  { origin = Llm_provider.Types.Agent_instruction;  role = Agent_core.Types.User
  ; content = [ Agent_core.Types.Text text ]
  ; name = None; tool_call_id = None
  ; metadata = Runtime_model_input_tail_window.working_state_metadata
  }
;;

(* The range [start] opens over [messages] of [atom_count] atoms, with
   [working_state] ahead of it when there is one, standing in for the atoms
   before it. Without one, the omission preamble says older turns are left
   out. A Librarian point may leave no history atom at all: a Librarian that
   has read everything, which is the only state a purge leaves it in. A seed
   or a turn boundary always carries the newest atom
   ({!Keeper_carried_front.clamp}); an unknown boundary carries that atom
   alone. *)
let projection_start ~atom_count = function
  | From_covered { end_atom; working_state = _ } -> end_atom, true
  | Past_librarian_point { accepted = seed; _ } | From_seed seed ->
    ( Keeper_carried_front.clamp_seed ~atom_count seed
    , Model_input_front.permits_empty seed.Keeper_carried_front.front )
  | From_turn_boundary (Keeper_carried_front.Turn_boundary { end_atom }) ->
    Keeper_carried_front.clamp ~atom_count end_atom, false
  | From_turn_boundary (Keeper_carried_front.Turn_boundary_unknown _) ->
    Keeper_carried_front.newest_atom ~atom_count, false
;;

(* Whether [anchor] covers an atom of [messages] at or past [read_end], one
   a working state that ends at [read_end] does not stand in for. The
   boundary is placed as it was written
   ({!Keeper_compaction_atom.covered_end}): one this list does not hold
   covers nothing here. *)
let anchor_covers_past ~read_end (anchor : Keeper_compaction.compaction_anchor) messages =
  match
    Keeper_compaction_atom.covered_end
      anchor.coverage.Keeper_compaction_atom.through
      (Keeper_compaction_atom.atoms_of_messages messages)
  with
  | Keeper_compaction_atom.Covers_through last -> last >= read_end
  | Keeper_compaction_atom.Covers_none | Keeper_compaction_atom.Not_in_list -> false
;;

(* Whether [anchor] stands in for an atom the request leaves out and
   [working_state] does not stand in for. A working state stands in for the
   atoms before its read end, so a range that opens past that read end
   leaves the atoms between them to the anchor, when it covers one. Without
   a working state the anchor stands in for every atom left out, a completed
   tool round the turn dropped from its own atoms included, and a tail's
   messages before its base ([first_message] past 0). Under a working
   state a dropped round alone does not bring the anchor: whether the anchor
   covers that round is not read here. *)
let anchor_rides
      ~working_state ~first_message ~first_atom ~has_dropped_current_turn_atoms anchor messages =
  match (working_state : Keeper_model_input_ledger.working_state option) with
  | None -> first_atom > 0 || first_message > 0 || has_dropped_current_turn_atoms
  | Some { Keeper_model_input_ledger.read_end; text = _ } ->
    first_atom > read_end && anchor_covers_past ~read_end anchor messages
;;

(* The range [start] opens over [messages] of [atom_count] atoms. Ahead of
   it ride what stands in for the atoms it leaves out: [working_state] when
   there is one, then the compaction anchor when it stands in for an atom
   the working state does not ({!anchor_rides}). With neither, the omission
   preamble says older turns are left out. A Librarian point may leave no
   history atom at all: a Librarian that has read everything, which is the
   only state a purge leaves it in. A seed or a turn boundary always carries
   the newest atom ({!Keeper_carried_front.clamp}); an unknown boundary
   carries that atom alone. The second result says whether the anchor rode. *)
let project_range_start_with_anchor
      ?compaction_anchor
      ~first_message
      ~has_dropped_current_turn_atoms
      ~working_state
      ~measure_message_bytes
      ~atom_count
      start
      messages
  =
  (* The same first atom the composition planned from: the plan leaves the
     atoms before it unmeasured because this projection never sends them. *)
  let first_atom, allow_empty_history = projection_start ~atom_count start in
  let anchor_ahead =
    match compaction_anchor with
    | Some anchor
      when anchor_rides
             ~working_state ~first_message ~first_atom ~has_dropped_current_turn_atoms anchor
             messages ->
      [ Keeper_compaction.anchor_to_message anchor ]
    | Some _ | None -> []
  in
  let working_state_ahead =
    match (working_state : Keeper_model_input_ledger.working_state option) with
    | Some { Keeper_model_input_ledger.text; read_end = _ } -> [ working_state_message text ]
    | None -> []
  in
  let projected =
    match working_state_ahead @ anchor_ahead with
    | [] ->
      Runtime_model_input_tail_window.project_from_atom
        ~allow_empty_history ~first_message ~measure_message_bytes ~first_atom messages
    | _ :: _ as ahead ->
      Runtime_model_input_tail_window.project_from_atom
        ~allow_empty_history ~history_already_announced:true ~first_message ~measure_message_bytes
        ~first_atom
        (ahead @ messages)
  in
  projected, (match anchor_ahead with [] -> false | _ :: _ -> true)
;;

let project_range_start
      ?compaction_anchor
      ~first_message
      ~working_state
      ~measure_message_bytes
      ~atom_count
      start
      messages
  =
  fst
    (project_range_start_with_anchor
       ?compaction_anchor
       ~first_message
       ~has_dropped_current_turn_atoms:false
       ~working_state
       ~measure_message_bytes
       ~atom_count
       start
       messages)
;;

(* Whether a range that left [first_atom] atoms out left one out that
   [working_state] does not stand in for: an anchor committed after the
   range was composed belongs in it. A tail leaves out its messages before
   the base ([first_message] past 0) too. *)
let leaves_out_past_working_state
      ~(working_state : Keeper_model_input_ledger.working_state option) ~first_message ~first_atom =
  match working_state with
  | None -> first_atom > 0 || first_message > 0
  | Some { Keeper_model_input_ledger.read_end; text = _ } -> first_atom > read_end
;;

let drop_atoms_from_projection
      ~measure_message_bytes
      ~dropped_atoms
      ~source_labelled
      (projection : Runtime_model_input_tail_window.projection)
  =
  if Message_indices.is_empty dropped_atoms
  then projection, None
  else (
    let retained_source_labels =
      List.filter_map
        (fun ((_ : Agent_core.Types.message), label) ->
           match label with
           | Runtime_model_input_tail_window.Pinned -> Some label
           | Runtime_model_input_tail_window.Atom idx ->
             if idx >= projection.Runtime_model_input_tail_window.dropped_atoms
             then Some label
             else None)
        source_labelled
    in
    let retained_count = List.length retained_source_labels in
    let projected_count = List.length projection.messages in
    let prefix_count = projected_count - retained_count in
    if prefix_count < 0
    then projection, None
    else (
      let rec split_prefix n acc xs =
        if n <= 0
        then List.rev acc, xs
        else (
          match xs with
          | [] -> List.rev acc, []
          | x :: rest -> split_prefix (n - 1) (x :: acc) rest)
      in
      let prefix, tail = split_prefix prefix_count [] projection.messages in
      let filtered_tail =
        List.fold_left2
          (fun acc msg label ->
             match label with
             | Runtime_model_input_tail_window.Pinned -> msg :: acc
             | Runtime_model_input_tail_window.Atom idx ->
               if Message_indices.mem idx dropped_atoms then acc else msg :: acc)
          []
          tail
          retained_source_labels
        |> List.rev
      in
      let messages = prefix @ filtered_tail in
      let bytes =
        List.fold_left (fun sum msg -> sum + measure_message_bytes msg) 0 messages
      in
      { projection with messages }, Some bytes))
;;

(* Where the results and arguments of turns that ended go as markers: below
   the turn boundary, and below the boundary of the ledger's last request
   when the range opens where that request opened it and that boundary lies
   further. It lies further in two cases: the dispatch cannot name the turn
   boundary, or a size refusal earlier in the open turn moved it into the
   turn. Only the boundary is kept. Below it the plan still leaves results
   under [aged_result_min_bytes] whole, which a refusal's resend had sent as
   markers, and an unknown turn boundary binds no arguments. A range that
   opens elsewhere, or a dispatch with no ledger to read, has the turn
   boundary alone. *)
let finished_boundary ~held_window ~start ~atom_count ~turn_boundary =
  let finished = finished_turn_atoms ~atom_count turn_boundary in
  match held_window with
  | Some { window_opened_at; markers_before; _ } when stays_at ~opened_at:window_opened_at start ->
    Int.max finished (Keeper_carried_front.clamp ~atom_count markers_before)
  | Some _ | None -> finished
;;

let compose_carried_model_input_internal
      ?continuity
      ?compaction_anchor
      ?completed_arguments
      ?past_max_context
      ?held_window
      ?(finished_turn_results = Finished_turns_verbatim)
      ?(images = Keeper_model_input_image_handle.Every_image_as_pixels)
      ?this_turn_start
      ?(same_turn_result_as_pointer = fun (_ : string) -> false)
      ?(in_turn_demotion = No_in_turn_demotion)
      ?(dropped_current_turn_atoms = [])
      ?(auto_bind_closed_arguments = true)
      ~measure_message_bytes
      ~measure_wire_bytes
      ~(front : Keeper_carried_front.seed option)
      ~(accepted : Keeper_carried_front.seed option)
      ~(history_digest_at : int -> string option)
      ~first_message
      ~current_turn_results
      ~base_path
      ~turn_boundary
      messages
  =
  let source_labelled, history_atom_count = Runtime_model_input_tail_window.annotate messages in
  let dropped_atoms = Message_indices.of_list dropped_current_turn_atoms in
  (* A front whose index this history does not open with the same message
     names no atom of it: the history is shorter than the front, or a purge
     rewrote the message that opens it. The request starts over as with no front
     rather than carrying the newest atom alone from a position that would
     never widen again. A history that only lost an unsaved attempt's tail
     keeps the position. *)
  let { start; outlived_seed; moved_at_max_context } =
    choose_range_start ~past_max_context ~held_window ~continuity ~front ~accepted
      ~history_digest_at ~turn_boundary ~this_turn_start
  in
  (* A result whose text repeats an earlier result of its own turn leaves as
     a pointer to that turn's first transmitted one, for the tools that declare it
     (RFC-0510). It runs after the range start is chosen, because the carried
     position is a digest of the checkpoint history as stored, and before the
     demotion plan: the plan then sees the pointer, which is below
     [aged_result_min_bytes], and leaves it, so a pointer is the same text
     while its turn runs and after the turn ended. Planned first, the repeat
     would go as the whole text during its turn and as a blob marker after.
     The atoms, the messages and every block but the replaced results are
     the ones [messages] holds. *)
  let first_atom, _allow_empty_history = projection_start ~atom_count:history_atom_count start in
  let source_labels = Array.of_list (List.map snd source_labelled) in
  let is_transmitted index =
    match source_labels.(index) with
    | Runtime_model_input_tail_window.Pinned -> true
    | Runtime_model_input_tail_window.Atom atom ->
      atom >= first_atom && not (Message_indices.mem atom dropped_atoms)
  in
  let messages =
    Keeper_same_turn_result_stub.apply
      ~is_transmitted
      ~enabled:same_turn_result_as_pointer
      ~min_bytes:aged_result_min_bytes
      messages
  in
  (* The images of turns that ended go as handles below the same boundary as
     the results of those turns ([finished_boundary]), whatever their size and
     on every request of the turn, a size refusal's resend included. Then an
     image the request already carries as pixels goes as a handle where it
     comes again, among the messages it transmits ([is_transmitted]); after
     the first step only the running turn has pixels to repeat. This runs
     before the plan, so the window measures the handles. The plan leaves a
     handle as it is: a marker would carry a 64-character address and the
     first 200 bytes of the handle, which is longer than the handle. *)
  let messages =
    match images with
    | Keeper_model_input_image_handle.Every_image_as_pixels -> messages
    | Keeper_model_input_image_handle.Images_as_handles ->
      Keeper_model_input_image_handle.ended_turns
        ~before:(finished_boundary ~held_window ~start ~atom_count:history_atom_count ~turn_boundary)
        messages
      |> Keeper_model_input_image_handle.repeats ~is_transmitted
  in
  (* The resend that answers a size refusal demotes every atom of the refused
     request with the completed arguments the attempt bound: the resend is the
     smallest this range can carry, and the attempt's later requests keep the
     same markers. Any other request carries what the range already sent,
     unchanged (RFC-0363 §3.4.1), but for the results and arguments of turns
     that ended when the caller asks for them as markers: they change on the
     first request after their turn ended ([finished_boundary]). *)
  let plan_started = Mtime_clock.now () in
  let planned, demote_before =
    match in_turn_demotion with
    | Demote_closed_current_turn_tools { refused_atom_count }
    | Demote_and_preview_closed_current_turn_tools { refused_atom_count } ->
      let bounded_demote_before = Int.min refused_atom_count history_atom_count in
      let effective_completed_arguments =
        match completed_arguments with
        | Some _ -> completed_arguments
        | None when auto_bind_closed_arguments && not (String.equal base_path "") ->
          (match
             Keeper_model_input_demotion.bind_closed_arguments_in_messages
               ~demote_before:bounded_demote_before
               messages
           with
           | Ok closed_args -> Some closed_args
           | Error (_ : Keeper_transcript_unit.structural_error) -> None)
        | None -> None
      in
      let blob_planned =
        demotion_plan ?completed_arguments:effective_completed_arguments
          ~measure_message_bytes ~measure_wire_bytes ~base_path ~sent_from:first_atom
          ~demote_before:bounded_demote_before messages
      in
      let planned =
        match in_turn_demotion with
        | Demote_closed_current_turn_tools _ -> blob_planned
        | Demote_and_preview_closed_current_turn_tools _ ->
          let previewed, _changed =
            Keeper_model_input_demotion.preview_fallback_closed_tool_bodies
              ~demote_before:bounded_demote_before
              ~measure_message_bytes
              blob_planned.Keeper_model_input_demotion.messages
          in
          { blob_planned with messages = previewed }
        | No_in_turn_demotion -> blob_planned
      in
      planned, applied_demote_before ~base_path ~demote_before:bounded_demote_before
    | No_in_turn_demotion ->
      (match current_turn_results with
       | Current_turn_verbatim ->
         (match finished_turn_results with
          | Finished_turns_verbatim -> { Keeper_model_input_demotion.messages; pending = [] }, 0
          | Finished_turns_as_markers ->
            let finished =
              finished_boundary ~held_window ~start ~atom_count:history_atom_count ~turn_boundary
            in
            ( demotion_plan ?completed_arguments ~min_result_bytes:aged_result_min_bytes ~measure_message_bytes
                ~measure_wire_bytes
                ~base_path ~sent_from:first_atom ~demote_before:finished messages
            , applied_demote_before ~base_path ~demote_before:finished ))
       | Current_turn_demoted { refused_atom_count } ->
         ( demotion_plan ?completed_arguments ~measure_message_bytes ~measure_wire_bytes ~base_path
             ~sent_from:first_atom ~demote_before:refused_atom_count messages
         , applied_demote_before ~base_path ~demote_before:refused_atom_count ))
  in
  (* What the plan cost (RFC keeper-checkpoint-cost-follows-what-a-turn-touches,
     S3c2d). The plan demotes results from [first_atom] up to [demote_before]:
     the projection below opens at that same atom, so a message before it is
     never sent and the plan leaves it unmeasured. The preview fallback of a
     size-refusal resend still walks every closed message below
     [demote_before]; that resend is rare and its time is in [plan_ms]. *)
  let plan_cost =
    let plan_ms = Mtime.Span.to_float_ns (Mtime.span plan_started (Mtime_clock.now ())) /. 1_000_000. in
    let below bound =
      Array.fold_left
        (fun count -> function
           | Runtime_model_input_tail_window.Atom atom when atom < bound -> count + 1
           | Runtime_model_input_tail_window.Atom _ | Runtime_model_input_tail_window.Pinned -> count)
        0 source_labels
    in
    let skipped = below (Int.min demote_before first_atom) in
    { plan_ms
    ; planned_messages = below demote_before - skipped
    ; skipped_messages = skipped
    ; compositions = 1
    }
  in
  (* A response-observed persisted seed is evidence for the range it names.
     Composition consumes that evidence; it does not reinterpret the prior
     outcome as a size refusal. A size refusal of this range is answered
     after the attempt: with no continuity by the in-turn ladder, which owns
     any further move toward the newest atom; otherwise by one resend from
     the turn boundary ([turn_boundary_resend_sequence]). *)
  let working_state = carried_working_state ~held_window start in
  let (projection, transmitted_bytes), anchor_ahead =
    project_range_start_with_anchor
      ?compaction_anchor
      ~first_message
      ~has_dropped_current_turn_atoms:(not (Message_indices.is_empty dropped_atoms))
      ~working_state
      ~measure_message_bytes
      ~atom_count:history_atom_count
      start
      planned.Keeper_model_input_demotion.messages
  in
  let projection, transmitted_bytes =
    match
      drop_atoms_from_projection ~measure_message_bytes ~dropped_atoms ~source_labelled projection
    with
    | projection, Some bytes -> projection, bytes
    | projection, None -> projection, transmitted_bytes
  in
  { planned
  ; plan_cost
  ; projection
  ; transmitted_bytes
  ; history_atom_count
  ; origin = range_start_origin start
  ; outlived_seed
  ; demote_before
  ; working_state
  ; anchor_ahead
  ; moved_at_max_context
  }
;;

let compose_carried_model_input
      ?continuity
      ?compaction_anchor
      ?completed_arguments
      ?past_max_context
      ?held_window
      ?finished_turn_results
      ?images
      ?this_turn_start
      ?same_turn_result_as_pointer
      ?in_turn_demotion
      ?dropped_current_turn_atoms
      ~measure_message_bytes
      ~measure_wire_bytes
      ~front
      ~accepted
      ~history_digest_at
      ~first_message
      ~current_turn_results
      ~base_path
      ~turn_boundary
      messages
  =
  compose_carried_model_input_internal
    ?continuity
    ?compaction_anchor
    ?completed_arguments
    ?past_max_context
    ?held_window
    ?finished_turn_results
    ?images
    ?this_turn_start
    ?same_turn_result_as_pointer
    ?in_turn_demotion
    ?dropped_current_turn_atoms
    ~auto_bind_closed_arguments:true
    ~measure_message_bytes
    ~measure_wire_bytes
    ~front
    ~accepted
    ~history_digest_at
    ~first_message
    ~current_turn_results
    ~base_path
    ~turn_boundary
    messages
;;

(* Whether demoting the refused request's tool results changes it: the same
   range composed under [Current_turn_demoted], against the range it composed,
   both measured with the plan's placeholders, which no stored marker exceeds.
   Fewer bytes means the resend differs from the refused request on this
   lane's wire too: a result body leaves as a marker only when this lane's
   encoder sends fewer bytes with it ([Keeper_model_input_demotion.plan]), so
   a body the lane does not send never counts. Equal means there is nothing
   to demote in it. The answer is the refused request's atom count, the
   boundary the demotion moves past. *)
let current_turn_demotion ~(refused : composed) ~(demoted : composed) =
  if demoted.transmitted_bytes < refused.transmitted_bytes
  then Some refused.history_atom_count
  else None
;;

(* One request: the range composed in the durable vocabulary, its demotions
   materialized, then the wire's view of the carried range. [composed] and
   [carried] count atoms of the checkpoint history — the vocabulary of the
   ledger, the seed and the forecast. [projected_carried] is its request-only
   media view, and [transmitted] is the dialect's reasoning projection over
   that view, or why it declined. Remaining media stay [Stored] until the
   request is resolved; [carried_wire] resolves [projected_carried], which
   the prefix-binding check reads. The order is the
   point: a position measured on one runtime names the same atom on every
   runtime whatever reasoning each dialect replays or deletes, a dialect that
   deletes a whole reasoning-only assistant message shortens the wire list
   and not the history the front is a position in, and the projection walks
   the carried range rather than the whole checkpoint. Projecting first
   would make the atom count a property of the dialect, so a front read from
   another runtime's record could fall under
   [Keeper_carried_front.for_history] and start over from the turn start. *)
type request_view =
  { composed : composed
  ; completed_arguments : Keeper_model_input_demotion.completed_arguments option
  ; argument_prefix_protected : bool
  ; carried : Agent_core.Types.message list
  ; projected_carried : Agent_core.Types.message list
  ; carried_wire : Agent_core.Llm_provider.Types.message list
  ; transmitted :
      ( Agent_core.Types.message list
        , Agent_core.Llm_provider.Reasoning_history_projection.error )
        result
  }

(* The carried range, and only it, with its media read back from the store. *)
let resolve_carried ~to_wire carried =
  let rec resolve acc = function
    | [] -> Ok (List.rev acc)
    | message :: rest ->
      (match to_wire message with
       | Ok wire -> resolve (wire :: acc) rest
       | Error _ as error -> error)
  in
  resolve [] carried
;;

let materialize_request_history
      ?continuity
      ?compaction_anchor
      ?completed_arguments
      ?past_max_context
      ?held_window
      ?finished_turn_results
      ?images
      ?this_turn_start
      ?same_turn_result_as_pointer
      ?in_turn_demotion
      ?dropped_current_turn_atoms
      ~measure_message_bytes
      ~measure_wire_bytes
      ~front
      ~accepted
      ~history_digest_at
      ~first_message
      ~current_turn_results
      ~base_path
      ~turn_boundary
      ~materialize
      messages
  =
  let composed =
    offload_model_input_cpu (fun () ->
      compose_carried_model_input_internal
        ?continuity ?compaction_anchor ?completed_arguments ?past_max_context ?held_window ?finished_turn_results
        ?images ?this_turn_start ?same_turn_result_as_pointer ?in_turn_demotion ?dropped_current_turn_atoms
        ~auto_bind_closed_arguments:false
        ~measure_message_bytes
        ~measure_wire_bytes
        ~front
        ~accepted
        ~history_digest_at
        ~first_message
        ~current_turn_results
        ~base_path
        ~turn_boundary
        messages)
  in
  let carried =
    match composed.planned.Keeper_model_input_demotion.pending with
    | [] -> composed.projection.Runtime_model_input_tail_window.messages
    | pending -> materialize ~pending composed.projection.Runtime_model_input_tail_window.messages
  in
  composed, carried
;;

let project_materialized_request
      ~tools ~provider_config ~completed_arguments
      ~project_request_media ~to_wire (composed, carried) =
  let open Result.Syntax in
  (* This request already prepared its media on the owning fiber. Reuse that
     exact view for wire conversion and every dialect/prefix comparison; no
     comparison may acquire a reader or observe a newer approval result. *)
  let* projected_carried = project_request_media carried in
  let* carried_wire =
    resolve_carried ~to_wire projected_carried
    |> Result.map_error (fun error -> Agent_core.Error.Media error)
  in
  let transmitted =
    offload_model_input_cpu (fun () ->
      Agent_core.Llm_provider.Complete_common.transmitted_history
        ~tools ~config:provider_config
        projected_carried)
  in
  Ok
    { composed
    ; carried
    ; projected_carried
    ; carried_wire
    ; transmitted
    ; completed_arguments
    ; argument_prefix_protected = false
    }
;;

module Same_turn_result_tool_names = Set.Make (String)

(* Composition retains pinned messages and the selected atom suffix, and
   adds only prefix carriers (working state, omission preamble). This
   parallel vector follows occurrences, including
   repeated identical records; it never searches by digest or tool ID. *)
let carried_source_indices ~dropped_current_turn_atoms ~messages (view : request_view) =
  let dropped_atoms = Message_indices.of_list dropped_current_turn_atoms in
  let labelled, _ = Runtime_model_input_tail_window.annotate messages in
  let retained =
    List.mapi (fun index ((_ : Agent_core.Types.message), label) -> index, label) labelled
    |> List.filter_map (fun (index, label) ->
      match label with
        | Runtime_model_input_tail_window.Pinned -> Some (Some index)
        | Runtime_model_input_tail_window.Atom atom ->
          if atom >= view.composed.projection.dropped_atoms
             && not (Message_indices.mem atom dropped_atoms)
          then Some (Some index)
          else None)
  in
  let synthetic_count = List.length view.carried - List.length retained in
  if synthetic_count < 0 then None
  else Some (Array.of_list (List.init synthetic_count (fun _ -> None) @ retained))
;;

let request_view
      ?continuity ?compaction_anchor ?completed_arguments ?past_max_context ?held_window ?finished_turn_results
      ?images ?this_turn_start ?same_turn_result_as_pointer
      ?(in_turn_demotion = No_in_turn_demotion)
      ?(dropped_current_turn_atoms = [])
      ?(tools = []) ~provider_config ~measure_message_bytes ~measure_wire_bytes ~front
      ~accepted ~history_digest_at ~first_message ~current_turn_results ~base_path
      ~turn_boundary ~materialize ~prepare_request_media ~to_wire messages =
  let open Result.Syntax in
  let completed_arguments =
    match in_turn_demotion with
    | No_in_turn_demotion -> completed_arguments
    | Demote_closed_current_turn_tools { refused_atom_count }
    | Demote_and_preview_closed_current_turn_tools { refused_atom_count } ->
      if String.equal base_path ""
      then completed_arguments
      else (
        match offload_model_input_cpu (fun () ->
          Keeper_model_input_demotion.bind_closed_arguments_in_messages
            ~demote_before:refused_atom_count
            messages)
        with
        | Ok closed_args -> Some closed_args
        | Error (_ : Keeper_transcript_unit.structural_error) -> completed_arguments)
  in
  (* One request can compose up to three times (candidate, baseline, final);
     the view it returns carries the cost of every plan they ran. *)
  let plan_costs = ref no_plan_cost in
  let with_plan_costs (view : request_view) =
    { view with composed = { view.composed with plan_cost = !plan_costs } }
  in
  let materialized ?(materialize = materialize) completed_arguments =
    let ((composed, _) as result) =
      materialize_request_history ?continuity ?compaction_anchor ?completed_arguments ?past_max_context
        ?held_window ?finished_turn_results ?images ?this_turn_start ?same_turn_result_as_pointer
        ~in_turn_demotion ~dropped_current_turn_atoms
        ~measure_message_bytes ~measure_wire_bytes ~front ~accepted
        ~history_digest_at
        ~first_message
        ~current_turn_results ~base_path ~turn_boundary ~materialize
        messages
    in
    plan_costs := add_plan_cost !plan_costs composed.plan_cost;
    result
  in
  let first = materialized completed_arguments in
  (* Range selection and storage precede reader effects. The first selected
     materialization owns preparation; argument-prefix fallback only changes
     demoted text/arguments and must reuse these captured media results. *)
  let* project_request_media = prepare_request_media (snd first) in
  let project completed_arguments selected =
    project_materialized_request ~tools ~provider_config ~completed_arguments
      ~project_request_media ~to_wire selected in
  let build ?materialize completed_arguments =
    project completed_arguments (materialized ?materialize completed_arguments) in
  let* candidate = project completed_arguments first in
  Result.map with_plan_costs
  @@
  match completed_arguments with
  | None -> Ok candidate
  | Some arguments ->
    let retained_reasoning view =
      let* retained =
        Agent_core.Llm_provider.Complete_common.retained_prefix_reasoning_indices
          ~config:provider_config ~tools view.carried_wire
        |> Result.map_error (fun _ -> ())
      in
      match retained with
      | None -> Ok None
      | Some indices ->
        (match carried_source_indices ~dropped_current_turn_atoms ~messages view with
         | None -> Error ()
         | Some sources ->
           let rec collect result = function
             | [] -> Ok (Some result)
             | index :: rest ->
               if index < 0 || index >= Array.length sources then Error ()
               else match sources.(index) with
                 | None -> Error ()
                 | Some source -> collect (Message_indices.add source result) rest
           in
           collect Message_indices.empty indices)
    in
    let candidate_reasoning = offload_model_input_cpu (fun () -> retained_reasoning candidate) in
    match candidate_reasoning with
    | Ok None -> Ok candidate
    | Ok (Some _) | Error () ->
      let captured = offload_model_input_cpu (fun () -> Keeper_model_input_demotion.capture_materialized
          ~pending:candidate.composed.planned.pending
          ~before:candidate.composed.projection.messages ~after:candidate.carried) in
      (match captured with
       | None ->
         (* A custom materializer broke slot correspondence. Return the
            Result-only path outright; its new outcome is never an oracle
            for re-enabling arguments. *)
         let+ view = build None in
         { view with argument_prefix_protected = true }
       | Some _ ->
      let replay ~pending messages = offload_model_input_cpu (fun () ->
        Keeper_model_input_demotion.replay_materialized captured ~pending messages) in
      let* baseline = build ~materialize:replay None in
      let baseline_reasoning = offload_model_input_cpu (fun () -> retained_reasoning baseline) in
      let baseline_fallback () = Ok { baseline with argument_prefix_protected = true } in
      (match baseline_reasoning, candidate_reasoning with
       | Ok (Some baseline_sources), Ok (Some candidate_sources) ->
         let missing = Message_indices.diff baseline_sources candidate_sources in
         if Message_indices.is_empty missing then Ok candidate
         else
           let protected_arguments =
             Keeper_model_input_demotion.protect_argument_prefix
               ~through_message:(Message_indices.max_elt missing) arguments
           in
           let* final = build ~materialize:replay (Some protected_arguments) in
           (* Restoring an earlier argument changes the chain again. Verify
              the actual final materialization, including failed blob writes. *)
           (match offload_model_input_cpu (fun () -> retained_reasoning final) with
            | Ok (Some final_sources) when Message_indices.subset baseline_sources final_sources ->
              Ok { final with argument_prefix_protected = true }
            | Ok None | Ok (Some _) | Error () -> baseline_fallback ())
       | (Ok None | Error ()), (Ok None | Ok (Some _) | Error ()) -> baseline_fallback ()
       | Ok (Some _), (Ok None | Error ()) -> baseline_fallback ()))
;;

(* Where the next request's range starts (RFC keeper-context-window-in-tokens
   §10.3, §10.4). The candidate's working ledger answers only while this
   request's history still opens its front and newest atom with the
   messages it recorded; one that does not is dropped here, where the
   mismatch is first seen, and is returned so the caller can say so. The
   observed table entry is checked independently before being removed. Kept
   instead, its front would be dropped by [Keeper_carried_front.for_history]
   on every request while its stale blocks and front still answered the
   refusal path, which then retried the whole history without end. The cold
   seed is read only when no ledger answers. *)
let carried_front ~ledger ~keeper_name ~runtime_id ~session_id ~openings ~after_refusal ~cold =
  let digest_at = Runtime_model_input_tail_window.opening_digest openings in
  let after_refusal =
    Option.bind after_refusal (fun seed ->
      match Keeper_carried_front.for_history ~digest_at seed with
      | Ok seed -> Some seed
      | Error reason ->
        Log.Keeper.warn ~keeper_name
          "model input refusal front dropped runtime=%s reason=%s front=%s"
          runtime_id
          (Keeper_carried_front.dropped_front_to_string reason)
          (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json seed));
        None)
  in
  let without_ledger () =
    match after_refusal with Some _ as front -> front | None -> cold ()
  in
  let dropped =
    match !ledger with
    | Some current when not (Keeper_model_input_ledger.holds ~digest_at current) ->
      (* Validate the actual table entry before removing it: another response
         may have replaced the snapshot this candidate started from. *)
      ledger :=
        (match
           Keeper_model_input_ledger.Table.lookup_in_history
             ~keeper_name ~runtime_id ~session_id ~openings
         with
         | Keeper_model_input_ledger.Table.Holds observed -> Some observed
         | Keeper_model_input_ledger.Table.Dropped_stale
         | Keeper_model_input_ledger.Table.Absent -> None);
      Some current
    | Some _ | None -> None
  in
  match !ledger with
  | Some current ->
    let front = Keeper_carried_front.of_ledger current in
    (match after_refusal, front with
     | Some refused, Some carried when refused.first_atom > carried.first_atom ->
       Some refused, dropped
     | Some refused, None -> Some refused, dropped
     | (Some _ | None), (Some _ | None) -> front, dropped)
  | None -> without_ledger (), dropped
;;

(* The carried range runs here rather than in the caller because its front
   belongs to the (keeper, runtime) pair: the ledger the previous response on
   this very attempt may have just moved. A caller that composed the range
   ahead of runtime selection would have to guess which runtime's ledger
   applies. The range stays ahead of [ctx.model_input_projection] so that
   projection's projected-prefix precondition keeps holding against the list
   it receives.

   [state] receives, per request, the range this stage composed, so the
   response's usage can be written against it in the ledger and a refusal
   can be answered with a move of that very front; it hands this stage what
   to do with the tool results the range carries and takes back the probe
   that says whether demoting them would change the request. *)
type argument_binding_state =
  | Arguments_unbound
  | Arguments_bound of Keeper_model_input_demotion.completed_arguments option

let argument_binding_error_to_string = function
  | Keeper_model_input_demotion.Invalid_argument_seed error ->
    Keeper_transcript_unit.show_structural_error error
  | Argument_seed_prefix_mismatch Keeper_replay_prefix.Prefix_longer_than_messages ->
    "completed argument seed is longer than the canonical request"
  | Argument_seed_prefix_mismatch Keeper_replay_prefix.Prefix_message_mismatch ->
    "completed argument seed differs from the canonical request"
  | Argument_replay_prefix_mismatch error -> Keeper_replay_prefix.restore_error_to_string error
  | Argument_occurrence_mismatch -> "completed ToolUse sequence differs from the dispatch request"
;;

(* One conversion per message per attempt: the requests of an attempt carry
   mostly the same history, and resolving a [Stored] block reads and checks
   its blob. Keyed like [Message_measurement_cache]. *)
let memoize_wire_message media_store =
  let cache = Message_measurement_cache.create 128 in
  fun message ->
    match Message_measurement_cache.find_opt cache message with
    | Some wire -> Ok wire
    | None ->
      Result.map
        (fun wire ->
           Message_measurement_cache.add cache message wire;
           wire)
        (Agent_core.History.to_wire_message media_store message)
;;

let bounded_model_input_projection
      (ctx : try_provider_ctx)
      ~(state : attempt_state)
      ~agent_cell
      ~media_store
      ~on_resolved
      ~(provider_config : Llm_provider.Provider_config.t)
  : Agent_core.Types.message list
    -> (Llm_provider.Types.message list, Agent_core.Error.t) result
  =
  match ctx.request_input with
  | Sessionless _ ->
    (fun messages ->
       let open Result.Syntax in
       let* messages =
         match ctx.model_input_projection with
         | None -> Ok messages
         | Some project -> project messages
       in
       on_resolved messages;
       Agent_core.History.to_wire_messages media_store messages
       |> Result.map_error (fun error -> Agent_core.Error.Media error))
  | Keeper_history _ ->
  let reserved_bytes, prefix_digest =
    offload_model_input_cpu (fun () ->
      let reserved_bytes =
        declared_request_reserve_bytes ~system_prompt:ctx.system_prompt ~tools:ctx.tools
      in
      (* Give the worker cancellation branch a scheduling point between stages.
         This preparation retains its CPU permit until both stages return. *)
      Eio_guard.fair_yield ();
      (* The fixed prefix the ledger compares consecutive requests under: one
         digest per attempt, since the system prompt and tool list are fixed for
         the attempt's lifetime. *)
      let prefix_digest =
        Keeper_model_input_ledger.prefix_digest
          ~system_prompt:ctx.system_prompt
          ~tools:ctx.tools
      in
      reserved_bytes, prefix_digest)
  in
  (* One walk of this Keeper's history-size table per provider attempt, not
     one memo per request or per attempt. A turn issues one projection per
     provider request — measured on the live wire capture: 83 requests for
     turn 12263, 62 for 15638 — and every request re-measures the same
     history, which is tens of thousands of messages on a live Keeper. A
     memo built for one attempt still threw that work away between attempts,
     and every turn starts one (RFC
     finished-turn-result-plans-are-computed-once).

     The walk measures with its own measurer and buffer. AGENT_CORE drives the
     turn loop sequentially (no [Fiber.fork] around [prepare_turn_for_agent]
     in pipeline_stage_prepare.ml), and [Domain_pool.submit_cpu] is
     [Eio.Executor_pool.submit_exn], which blocks until the job finishes, so
     successive jobs are ordered even when they land on different domains.
     The table takes a lock for each lookup, as other walks share it.

     The shared history table admits [Agent_core.Types.Message_value] keys
     whose floats have an unambiguous encoding. An eligible record that projection rebuilt for this request, or that this run
     decoded again from the checkpoint, still hits the entry an earlier walk
     measured. The Keeper's registry entry owns the table; a Keeper the
     registry does not hold measures every message. *)
  let measure_message_bytes =
    Keeper_message_measurement_memo.measurer
      (Keeper_registry.message_sizes ~base_path:ctx.base_path ctx.keeper_name)
      history_measurement
  in
  (* This attempt's own encoder, which decides whether a marker makes a
     result smaller on the wire this lane sends (RFC-0363 §3.1.2). It reads
     the provider config, so its memo lives as long as the attempt: every
     request of the attempt asks it about the same aged results. *)
  let measure_wire_bytes =
    memoize_message_measurement (Keeper_model_input_wire_bytes.measurer ~config:provider_config)
  in
  (* Scoped to the attempt for the same reason and with the same safety: once
     a size refusal demotes, every later request of this attempt demotes the
     same refused atoms, and addressing one is a
     sha256 over its whole body. Built inside the per-request closure it would
     be thrown away between the attempt's 62 to 83 requests, which is what it
     was before. *)
  let demotion_addresses = Keeper_model_input_demotion.create_address_memo () in
  let store_failure_reported = ref false in
  let reader_available = Result.is_ok (Keeper_recovery_transmission.require_reader ctx.tools) in
  let argument_references_enabled =
    reader_available
    && (match ctx.turn_boundary with
        | Keeper_carried_front.Turn_boundary { end_atom } -> end_atom > 0
        | Keeper_carried_front.Turn_boundary_unknown _ -> false) in
  (* Core may deserialize a retained native checkpoint after dispatch. Bind
     once to its first actual request, while closure eligibility still comes
     exclusively from the pre-admission seed. Result resends never rebind it.
     The bound set belongs only to already completed turns. Ordinary requests
     archive it with the aged results; later requests cannot add newly closed
     calls to this frozen set. *)
  let argument_binding = ref Arguments_unbound in
  let argument_protection_reported = ref false in
  let completed_arguments_for messages =
    match !argument_binding with
    | Arguments_bound arguments -> arguments
    | Arguments_unbound ->
      let arguments =
        if not argument_references_enabled || String.equal ctx.base_path "" then None
        else match ctx.argument_demotion_seed, ctx.turn_boundary with
          | Some seed, Keeper_carried_front.Turn_boundary { end_atom } ->
            (match offload_model_input_cpu (fun () ->
               Keeper_model_input_demotion.bind_completed_arguments
                 ~completed_before:end_atom ~seed
                 ~replay_prefix:ctx.argument_replay_prefix messages) with
             | Ok arguments -> Some arguments
             | Error error ->
               Log.Keeper.warn ~keeper_name:ctx.keeper_name
                 "model input kept original tool arguments: %s"
                 (argument_binding_error_to_string error);
               None)
          | None, (Keeper_carried_front.Turn_boundary _ | Turn_boundary_unknown _)
          | Some _, Keeper_carried_front.Turn_boundary_unknown _ -> None
      in
      argument_binding := Arguments_bound arguments;
      arguments
  in
  (* Demoted results leave as markers only for a Keeper that can open them
     again: the marker names a body [artifact_read] reads back. *)
  let demotion_base_path = if reader_available then ctx.base_path else "" in
  (* The results of turns that ended go as markers on every request, for a
     Keeper that can read them back. *)
  let finished_turn_results = finished_turn_results_for ~reader_available in
  (* Read once per attempt, on this fiber: the request closure below asks it
     from the CPU pool, and the tool files are constant for the process. *)
  let same_turn_result_as_pointer =
    let names =
      Keeper_tool_descriptor.same_turn_result_pointer_model_names ()
      |> Same_turn_result_tool_names.of_list
    in
    fun name -> Same_turn_result_tool_names.mem name names
  in
  Log.Keeper.info ~keeper_name:ctx.keeper_name
    "model input references runtime=%s context_owner=agent_core turn_boundary=%s blob_reader_available=%b argument_references_enabled=%b finished_turn_results=%s"
    ctx.runtime_id
    (Keeper_carried_front.turn_start_to_string ctx.turn_boundary) reader_available argument_references_enabled
    (finished_turn_results_to_string finished_turn_results);

  (* Scoped to the attempt, written by the one fiber that drives it. The
     closure below runs per provider request — 62 to 83 of them in one keeper
     turn on the traces this window's own comment cites — and a keeper whose
     carried range holds a malformed tag declines on every one of them until
     the range moves past it. Narrating that per request is the shape this
     codebase already had to undo once: [Reasoning_history_projection.observe]'s
     comment records a WARN firing ~973x/day about routine normalisation
     before it was demoted. *)
  let decline_reported = ref false in
  (* Once per attempt, not per request, for the same reason: where the range
     started for the first request, and a range that passes the request-body
     cap. Each is a fact an operator reads against the declaration; neither
     changes what is sent. *)
  let front_reported = ref false in
  let outlived_reported = ref false in
  let boundary_anchor_checked = ref false in
  (* The cold-start seed is read once per attempt and only when no ledger
     answers; every response updates the working ledger even without usage.
     It is read against the history of the request that first needs it. A
     later request of the attempt appends to that history, so the atoms the
     read named stay where they were, and [for_history] checks them again on
     every request. *)
  let cold_seed = ref None in
  let read_cold_seed ~openings =
    match !cold_seed with
    | Some read -> read
    | None ->
      let read = ctx.carried_front_seed ~runtime_id:ctx.runtime_id ~openings in
      cold_seed := Some read;
      read
  in
  (* The binding's unified input-token limit (context window minus codec
     output reservation), which the size signal compares the ledger's counts
     against. Reads the switched provider when mid-attempt failover is active,
     falling back to this attempt's initial provider config. *)
  let base_input_limit = lazy (input_limit_of_provider_config provider_config) in
  let to_wire = memoize_wire_message media_store in
  fun messages ->
    state.request_start := None;
    (* Discovery may widen the Agent's tools between provider rounds. The
       binding head must use this request's live, ordered tool surface. *)
    let prefix_tools =
      Keeper_agent_tool_surface.on_the_wire ~agent_cell ~built:ctx.tools
      |> Agent_core.Tool_set.of_list |> Agent_core.Tool_set.to_list
      |> fun tools ->
      Schema_observation.surface ~site:Request_surface
        (fun () -> List.map (fun (tool : Agent_core.Tool.t) -> tool.schema) tools);
      tools
      |> List.map Agent_core.Tool.schema_to_json
    in
    let open Result.Syntax in
    let completed_arguments = completed_arguments_for messages in
    (* [messages] is the durable history, the checkpoint's messages, in which
       the ledger, the seed and the forecast count atoms; the range is
       composed in that vocabulary and the wire's projection runs afterwards
       over the carried range alone ([request_view]). *)
    let history_openings =
      offload_model_input_cpu (fun () ->
        Runtime_model_input_tail_window.openings_from
          ~first_message:(Keeper_turn_history.front_first_message ctx.history_front)
          messages)
    in
    let history_digest_at = Runtime_model_input_tail_window.opening_digest history_openings in
    if !(state.ledger_unread)
    then (
      state.ledger_unread := false;
      state.ledger
      := (match
            Keeper_model_input_ledger.Table.lookup_in_history
              ~keeper_name:ctx.keeper_name
              ~runtime_id:ctx.runtime_id
              ~session_id:(ledger_session ctx)
              ~openings:history_openings
          with
          | Keeper_model_input_ledger.Table.Holds ledger -> Some ledger
          | Keeper_model_input_ledger.Table.Dropped_stale ->
            Log.Keeper.info
              ~keeper_name:ctx.keeper_name
              "model input ledger dropped runtime=%s: the history this request composes \
               from does not hold the positions the table recorded"
              ctx.runtime_id;
            None
          | Keeper_model_input_ledger.Table.Absent -> None));
    (* A turn with no Librarian point still carries the seed: the ledger's
       front, or the range the newest turn record joined to a response
       (RFC keeper-context-window-in-tokens §13.4). Only an absorbed point
       replaces it. A refusal of the range a seed opened holds the turn
       boundary as the turn's front ([turn_boundary_resend_sequence]), which
       [carried_front] reads here as it reads any front a refusal moved. *)
    let front, dropped_ledger =
      match input_continuity ctx.request_input with
      | Some (Covered _) -> None, None
      | None | Some No_read_end -> carried_front
        ~ledger:state.ledger
        ~keeper_name:ctx.keeper_name
        ~runtime_id:ctx.runtime_id
        ~session_id:(ledger_session ctx)
        ~openings:history_openings
        ~after_refusal:(ctx.carried_front_after_refusal ())
        ~cold:(fun () -> (read_cold_seed ~openings:history_openings).Keeper_carried_front.seed)
    in
    Option.iter
      (fun stale ->
         match !(state.ledger) with
         | Some observed ->
           Log.Keeper.info
             ~keeper_name:ctx.keeper_name
             "model input working ledger replaced runtime=%s: the history this request \
              composes from does not hold the working ledger; the observed table entry \
              does working=%s observed=%s"
             ctx.runtime_id
             (Yojson.Safe.to_string (Keeper_model_input_ledger.to_json stale))
             (Yojson.Safe.to_string (Keeper_model_input_ledger.to_json observed))
         | None ->
           Log.Keeper.info
             ~keeper_name:ctx.keeper_name
             "model input working ledger dropped runtime=%s: the history this request \
              composes from does not open the ledger's front or newest atom with the \
              message it recorded ledger=%s"
             ctx.runtime_id
             (Yojson.Safe.to_string (Keeper_model_input_ledger.to_json stale)))
      dropped_ledger;
    (* A turn with a Librarian point starts past it only where the provider
       accepted a later start on this history (RFC librarian-lifecycle
       §4.10, rules 1 and 2): the turn boundary a size refusal or the size
       signal moved this turn to, else the newest response-observed turn
       record. Both are read from the turn and from the file, never from the
       process's ledger, so a restart and a lane's next candidate choose the
       same start. The ledger says only whether a window that stays holds it
       behind the point ([held_window]). *)
    let accepted =
      match input_continuity ctx.request_input with
      | Some (Covered _) ->
        (match ctx.carried_front_after_refusal () with
         | Some _ as held -> held
         | None -> (read_cold_seed ~openings:history_openings).Keeper_carried_front.seed)
      | None | Some No_read_end -> None
    in
    (* Read at the turn's first request only: the one that carries the turn
       context under a turn boundary the ledger's last request did not run
       under, or the attempt's opening composition when continuing a
       rolled-over turn. A dispatch that takes up an open turn again without a
       rollover carries the context a second time and opens no turn. The turn
       keeps the front the signal moved, held below. A turn that grows past the
       limit later closes at a tool boundary instead ([closing_at_input_limit]). *)
    let opens_turn =
      opens_turn_for_request
        ~continues:ctx.continues
        ~first_composition_in_attempt:(Option.is_none !(state.last_request))
        ~turn_context:(List.exists Runtime_model_input_tail_window.is_extra_context messages)
        ~turn_boundary:(turn_boundary_for_ledger ctx.turn_boundary)
        !(state.ledger)
    in
    watch_composed state.rollover ~opens_turn ~on_ledger:(Option.is_some !(state.ledger));
    let finished_turn =
      finished_turn_for_ledger ~finished_turn_results ~base_path:demotion_base_path
        ~turn_boundary:ctx.turn_boundary
    in
    let current_input_limit = active_input_limit_of_ctx ~fallback:base_input_limit ctx in
    let past_max_context =
      if opens_turn
      then
        past_max_context ~input_limit:current_input_limit ~finished_turn
          ~continuity:(input_continuity ctx.request_input) ~history_digest_at
          ~turn_boundary:ctx.turn_boundary !(state.ledger)
      else None
    in
    (* Read before this request moves the ledger: where a window that stays
       opened, where it last sent its markers and what working state it
       carried. *)
    let held_window =
      held_window ~opens_turn ~input_limit:current_input_limit ~finished_turn
        ~history_digest_at !(state.ledger)
    in
    let current_turn_results = !(state.current_turn_results) in
    (* The images of turns that ended go as handles when the turn offers the
       reader they name and this request's runtime takes its images as pixels
       (RFC-tool-results-age-out-of-context, #48999). A runtime that does not
       leaves them to the request's media projection, as before. Asked of
       every message the turn holds: the carried range is among them. *)
    let images =
      match ctx.image_reader, ctx.input_runtime with
      | Keeper_model_input_image_handle.Image_reader_offered, Some runtime ->
        if offload_model_input_cpu (fun () -> Keeper_turn_media.takes_images_directly runtime messages)
        then Keeper_model_input_image_handle.Images_as_handles
        else Keeper_model_input_image_handle.Every_image_as_pixels
      | Keeper_model_input_image_handle.Image_reader_offered, None
      | Keeper_model_input_image_handle.No_image_reader, (Some _ | None) ->
        Keeper_model_input_image_handle.Every_image_as_pixels
    in
    state.last_history_messages := Some messages;
    state.last_input_limit := Option.map Llm_provider.Input_budget.to_int current_input_limit;
    let build_view () =
      request_view
        ?continuity:(input_continuity ctx.request_input)
        ?compaction_anchor:(carried_anchor state)
        ?completed_arguments
        ?past_max_context
        ?held_window
        ~finished_turn_results
        ~images
        ?this_turn_start:ctx.this_turn_start
        ~same_turn_result_as_pointer
        ~in_turn_demotion:!(state.in_turn_demotion)
        ~dropped_current_turn_atoms:(Message_indices.elements !(state.dropped_current_turn_atoms))
        ~tools:prefix_tools
        ~provider_config
        ~measure_message_bytes
        ~measure_wire_bytes
        ~front
        ~accepted
        ~history_digest_at
        ~first_message:(Keeper_turn_history.front_first_message ctx.history_front)
        ~current_turn_results
        ~base_path:demotion_base_path
        ~turn_boundary:ctx.turn_boundary
        ~materialize:(fun ~pending messages ->
          (* Blob materialization writes files, so it stays on the owning Eio
             fiber rather than in the CPU domain pool. The store skips writing
             an address this process already wrote, so on a long-lived keeper
             the sha256 over every aged body was all this call did, and it
             held this domain for one uninterrupted run of 0.7 to 1.6 seconds
             per request (2026-09-16 trace). The attempt's memo answers every
             request after the first; whatever is left goes to the pool.

             A reverted body is larger than the marker it was measured as; the
             range is a position, not a size, so the same atoms go out and the
             provider counts them. *)
          let outcome =
            Keeper_model_input_demotion.materialize
              ~store:(Tool_blob_store.create ~base_path:ctx.base_path)
              ~addresses:demotion_addresses
              ~pending
              messages
          in
          if outcome.Keeper_model_input_demotion.reverted > 0 && not !store_failure_reported then (
            store_failure_reported := true;
            Log.Keeper.warn ~keeper_name:ctx.keeper_name
              "model input kept original tool bodies after externalization failure: count=%d"
              outcome.reverted);
          outcome.Keeper_model_input_demotion.messages)
        ~prepare_request_media:ctx.prepare_request_media
        ~to_wire
        messages
    in
    let* view = build_view () in
    (* The rest of the turn opens at the front the signal moved: a Librarian
       point reads the accepted start from the held front, and a candidate
       whose ledger has not seen this request reads it too. When an
       Explicit_hard_limit eviction commits a newer compaction anchor and the
       range left out an atom no Librarian working state stands in for,
       re-project once so this request transmits the freshly committed anchor
       instead of the pre-commit one. *)
    let* view =
      match past_max_context, view.composed.moved_at_max_context with
      | Some signal, Some moved ->
        ctx.hold_carried_front moved;
        let anchor_updated =
          commit_compaction_for_evicted
            ~base_path:ctx.base_path
            ~keeper_name:ctx.keeper_name
            ~history_front:ctx.history_front
            ~trigger:
              (Keeper_compaction.Explicit_hard_limit
                 { capacity_bytes =
                     compaction_bytes_of_tokens (Llm_provider.Input_budget.to_int signal.input_limit)
                 ; observed_bytes = compaction_bytes_of_tokens signal.peak_tokens
                 })
            ~first_atom:moved.first_atom
            ~state
            messages
        in
        Log.Keeper.info
          ~keeper_name:ctx.keeper_name
          "model input window moved past input limit runtime=%s \
           peak_tokens=%d input_limit=%d window_first_atom=%d front=%s"
          ctx.runtime_id signal.peak_tokens
          (Llm_provider.Input_budget.to_int signal.input_limit)
          signal.window_first_atom
          (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json moved));
        if anchor_updated
           && leaves_out_past_working_state
                ~working_state:view.composed.working_state
                ~first_message:(Keeper_turn_history.front_first_message ctx.history_front)
                ~first_atom:view.composed.projection.Runtime_model_input_tail_window.dropped_atoms
        then build_view ()
        else Ok view
      | Some _, None | None, (Some _ | None) -> Ok view
    in
    (* Mixed-size or cold-seed failover before first compaction: when a request
       with no Librarian working state jumps straight to [From_turn_boundary]
       and drops older history atoms, commit a compaction anchor covering the
       evicted prefix once per attempt and re-project so that history is
       anchored rather than dropped behind a static omission preamble. A tail
       leaves out the messages before its base as well, so a request that
       drops none of the tail still drops older history atoms. *)
    let* view =
      if !boundary_anchor_checked
      then Ok view
      else (
        match view.composed.origin, view.composed.working_state with
        | ( (Keeper_carried_front.Turn_start _ | Keeper_carried_front.Turn_start_unknown _)
          , None )
          when view.composed.projection.Runtime_model_input_tail_window.dropped_atoms > 0
               || Keeper_turn_history.front_first_message ctx.history_front > 0 ->
          boundary_anchor_checked := true;
          let first_atom =
            view.composed.projection.Runtime_model_input_tail_window.dropped_atoms
          in
          let anchor_updated =
            commit_compaction_for_evicted
              ~base_path:ctx.base_path
              ~keeper_name:ctx.keeper_name
              ~history_front:ctx.history_front
              ~trigger:
                (Keeper_compaction.Provider_context_overflow
                   { provider_limit_tokens = !(state.last_input_limit) })
              ~first_atom
              ~state
              messages
          in
          if anchor_updated then build_view () else Ok view
        | ( ( Keeper_carried_front.Turn_start _
            | Keeper_carried_front.Turn_start_unknown _
            | Keeper_carried_front.Covered _
            | Keeper_carried_front.Carried _ )
          , (Some _ | None) ) -> Ok view)
    in
    state.last_composed_bytes := Some view.composed.transmitted_bytes;
    ctx.on_request_composed ~transmitted_bytes:view.composed.transmitted_bytes;
    (* A failed store can change the actual prefix a newly produced reasoning
       block binds to. Recheck each demoting request and only narrow the frozen
       set, including the first ordinary request after a turn ends. *)
    if !(state.in_turn_demotion) = No_in_turn_demotion
    then argument_binding := Arguments_bound view.completed_arguments;
    let completed_arguments = view.completed_arguments in
    if view.argument_prefix_protected && not !argument_protection_reported then (
      argument_protection_reported := true;
      Log.Keeper.info ~keeper_name:ctx.keeper_name
        "model input kept tool argument prefix to preserve signed reasoning replay");
    let composed = view.composed in
    let pending = List.length composed.planned.Keeper_model_input_demotion.pending in
    if composed.plan_cost.planned_messages > 0 || composed.plan_cost.skipped_messages > 0 || pending > 0 then
      Log.Keeper.info ~keeper_name:ctx.keeper_name
        "model_input_plan runtime=%s duration_ms=%.3f compositions=%d planned_messages=%d skipped_messages=%d pending=%d history_messages=%d history_atoms=%d first_atom=%d"
        ctx.runtime_id composed.plan_cost.plan_ms composed.plan_cost.compositions
        composed.plan_cost.planned_messages composed.plan_cost.skipped_messages pending
        (List.length messages) composed.history_atom_count
        composed.projection.Runtime_model_input_tail_window.dropped_atoms;
    Keeper_carried_front.warn_if_origin_is_unknown_start
      ~keeper_name:ctx.keeper_name composed.origin;
    let history_atom_count = composed.history_atom_count in
    (* Asked only after a refusal ([current_turn_demotion_sequence]). *)
    state.current_turn_demotion :=
      Some
        (fun () ->
           offload_model_input_cpu (fun () ->
             let demoted =
               compose_carried_model_input
                 ?continuity:(input_continuity ctx.request_input)
                 ?compaction_anchor:(carried_anchor state)
                 ?completed_arguments
                 ?past_max_context
                 ?held_window
                 ~images
                 ?this_turn_start:ctx.this_turn_start
                 ~same_turn_result_as_pointer
                 ~measure_message_bytes
                 ~measure_wire_bytes
                 ~front
                 ~accepted
                 ~history_digest_at
                 ~first_message:(Keeper_turn_history.front_first_message ctx.history_front)
                 ~current_turn_results:
                   (Current_turn_demoted { refused_atom_count = history_atom_count })
                 ~base_path:demotion_base_path
                 ~turn_boundary:ctx.turn_boundary
                 messages
             in
             current_turn_demotion ~refused:composed ~demoted));
    let windowed =
      match view.transmitted with
      | Ok transmitted -> transmitted
      | Error error ->
        (* The backend runs this same projection over this same list and
           refuses the request with its typed error, which the turn's failure
           route reads; the carried range is handed over for that refusal,
           and nothing is observed for a body that does not go out. A
           malformed tag outside the carried range never reaches the
           projection. *)
        if not !decline_reported
        then (
          decline_reported := true;
          Log.Keeper.warn
            "%s: reasoning projection declined over the carried range; the \
             backend refuses the request: %s"
            ctx.keeper_name
            (Agent_core.Llm_provider.Reasoning_history_projection
             .error_to_string
               error));
        view.projected_carried
    in
    if not !front_reported
    then (
      front_reported := true;
      let transmitted_bytes =
        offload_model_input_cpu (fun () ->
          List.fold_left
            (fun sum message -> sum + measure_message_bytes message)
            0
            view.projected_carried)
      in
      emit_runtime_manifest ctx
        ~status:(match view.transmitted with
          | Ok _ -> "history_projection_prepared"
          | Error _ -> "history_projection_declined")
        ~decision:(`Assoc
          [ "scope", `String "first_request_projection_in_provider_attempt_not_delivery"
          ; "source_message_count", `Int (List.length messages)
          ; "projected_message_count", `Int (List.length windowed)
          ; "history_atom_count", `Int history_atom_count
          ; "first_atom", `Int composed.projection.Runtime_model_input_tail_window.dropped_atoms
          ; "origin", `String (Keeper_carried_front.origin_to_string composed.origin)
          ; "projected_bytes", `Int transmitted_bytes
          ; "reserved_bytes", `Int reserved_bytes
          ; "current_turn_results", `String (current_turn_results_to_string current_turn_results)
          ; "finished_turn_results", `String (finished_turn_results_to_string finished_turn_results)
          ]) Keeper_runtime_manifest.History_projection_observed;
      Log.Keeper.info
        ~keeper_name:ctx.keeper_name
        "model input carried range runtime=%s origin=%s first_atom=%d atoms=%d/%d \
         transmitted_bytes=%d reserved_bytes=%d current_turn_results=%s \
         finished_turn_results=%s working_state_read_end=%s anchor_ahead=%b"
        ctx.runtime_id
        (Keeper_carried_front.origin_to_string composed.origin)
        composed.projection.Runtime_model_input_tail_window.dropped_atoms
        (history_atom_count - composed.projection.Runtime_model_input_tail_window.dropped_atoms)
        history_atom_count
        transmitted_bytes
        reserved_bytes
        (current_turn_results_to_string current_turn_results)
        (finished_turn_results_to_string finished_turn_results)
        (match composed.working_state with
         | Some { Keeper_model_input_ledger.read_end; text = _ } -> string_of_int read_end
         | None -> "none")
        composed.anchor_ahead;
      (* The cold seed is read only when no ledger answered; when it was, the
         records it could not decode and a refused turn-boundary store are
         part of why the range started where it did. *)
      Option.iter
        (Keeper_carried_front.warn_seed_read_failures
           ~keeper_name:ctx.keeper_name
           ~runtime_id:ctx.runtime_id)
        !cold_seed);
    (match composed.outlived_seed with
     | Some (seed, dropped) when not !outlived_reported ->
       outlived_reported := true;
       Log.Keeper.warn
         ~keeper_name:ctx.keeper_name
         "model input carried range dropped its front runtime=%s seed=%s reason=%s \
          history_atoms=%d: the history does not open that atom with the same message, \
          and the request starts over"
         ctx.runtime_id
         (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json seed))
         (Keeper_carried_front.dropped_front_to_string dropped)
         history_atom_count
     | Some _ | None -> ());
    (match view.transmitted with
     | Ok _ ->
       Option.iter
         (fun observe ->
            Option.iter
              (observe ~measurement:Turn_record.Wire_shape)
              (Runtime_model_input_tail_window.observe history_openings composed.projection))
         ctx.on_model_input_window_observation
     | Error _ -> ());
    let result = match ctx.model_input_projection with
      | None -> Ok windowed
      | Some inner -> inner windowed in
    (* What this request carried, for the ledger the after-turn hook writes
       once the provider reports its count, and for the front a refusal
       moves: the carried atom range and the bytes of the per-request tail
       (the pinned messages), so a difference between two requests can be
       attributed to the atoms appended between them, and whether it carried
       the turn context, whose count is not a sample of the history. Read
       back from the canonical carried list: the atoms in it and
       [history_atom_count] are absolute on every path, and the preamble is
       tail, not an atom, as the range itself treats it. Byte estimates use
       the request media view at the same occurrence, without reader I/O. *)
    (let transmitted_atoms, tail_bytes, turn_context =
       offload_model_input_cpu (fun () ->
         let canonical_history =
           List.filter
             (fun message ->
                not (Runtime_model_input_tail_window.is_synthetic_preamble message))
             view.carried
         in
         let _, transmitted_atoms =
           Runtime_model_input_tail_window.annotate canonical_history
         in
         let history, preamble =
           List.partition
             (fun message ->
                not (Runtime_model_input_tail_window.is_synthetic_preamble message))
             (Result.value result ~default:view.projected_carried)
         in
         (* Measure the final pinned tail: an outside carrier can shrink or
            disappear when its fleet list survives the selected cut.
            Canonical atom coordinates stay above. *)
         let labelled, _ =
           Runtime_model_input_tail_window.annotate history
         in
         let pinned_bytes =
           List.fold_left
             (fun sum (message, label) ->
                match label with
                | Runtime_model_input_tail_window.Pinned ->
                  sum + measure_message_bytes message
                | Runtime_model_input_tail_window.Atom _ -> sum)
             0
             labelled
         in
         let preamble_bytes =
           List.fold_left
             (fun sum message -> sum + measure_message_bytes message)
             0
             preamble
         in
         ( transmitted_atoms
         , pinned_bytes + preamble_bytes
         , List.exists Runtime_model_input_tail_window.is_extra_context canonical_history ))
     in
     let first_atom =
       if transmitted_atoms = 0
       then history_atom_count
       else composed.projection.Runtime_model_input_tail_window.dropped_atoms
     in
     (* Both positions are read off the lookup over the history the range was
        composed from, whose atom count [history_atom_count] is.
        - (Some, Some): the range carried atoms [first_atom] to the newest.
        - (None, None): the history has no atom; nothing was carried.
        - (None, Some _): the saved working state covers every history atom,
          so the request carries only pinned context and no raw atom.
        - (Some _, None): cannot occur. A front index below the atom count
          puts the newest index at or above it, and both are read from the
          same lookup.
        Every pair but the first records no position: the next observation
        checks nothing against it and starts no block from it. *)
     let ends =
       match
         history_digest_at first_atom, history_digest_at (history_atom_count - 1)
       with
       | Some front_digest, Some end_digest ->
         Keeper_model_input_ledger.Carried_atoms { front_digest; end_digest }
       | None, (Some _ | None) | Some _, None -> Keeper_model_input_ledger.No_atom_carried
     in
     let opens_turn_for_ledger =
       opens_turn
       ||
       match state.rollover.opening with
       | Opening_composed { answer = Opening_not_answered; _ } -> turn_context
       | Opening_not_composed | Opening_composed { answer = Opening_answered _; _ } -> false
     in
     state.last_request
     := Some
          { request =
              { Keeper_model_input_ledger.prefix_digest
              ; first_atom
              ; atom_count = history_atom_count
              ; ends
              ; tail_bytes
              ; turn_context
              ; turn_boundary = turn_boundary_for_ledger ctx.turn_boundary
              ; finished_turn
              ; demote_before = view.composed.demote_before
              ; working_state = view.composed.working_state
              }
          ; openings = history_openings
          ; origin = view.composed.origin
          ; opens_turn = opens_turn_for_ledger
          });
    (match view.transmitted, result with
     | Ok _, Ok _ ->
       let first_atom = composed.projection.Runtime_model_input_tail_window.dropped_atoms in
       (* Taken here, before the request goes out: a [Reset] the turn log
          gains later lies past [log_end], where the comparison reads it. *)
       state.request_start :=
         Option.map
           (fun trace_id ->
              let place = Keeper_request_start.place history_openings ~first_atom in
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                Keeper_request_start.of_request
                  ~config:(Workspace.default_config ctx.base_path)
                  ~keeper_name:ctx.keeper_name ~trace_id
                  ~sends_from:(Keeper_request_start.From_message place)))
           (input_trace_id ctx.request_input)
     | Error _, (Ok _ | Error _) | Ok _, Error _ -> ());
    let* projected = result in
    on_resolved projected;
    (* Only the request is resolved, after every projection: the carried
       messages are already in the attempt's conversion memo from [view]. *)
    resolve_carried ~to_wire projected
    |> Result.map_error (fun error -> Agent_core.Error.Media error)
;;

let is_size_refusal = Keeper_context_overflow.is_size_refusal

(* The refusals the turn boundary resend answers (RFC librarian-lifecycle
   §4.10, rule 1). A typed size refusal, and also a refusal whose reason
   agent core does not model: every live size refusal measured so far
   arrives that way -- a 400 whose only size signal is its sentence, with
   no typed code (RFC librarian-lifecycle §4.10 lists the measured wires) --
   and reading the sentence
   would be a string classifier. [is_size_refusal] names only the two typed
   size refusals (#38286); this check keeps the third.
   - A refusal that was not about size draws the same refusal from the
     boundary. The held front is then given back ([turn_boundary_resend_sequence]),
     so a later candidate that the declared-lane walk asks opens on the
     original range and no accepted start at the boundary is recorded.
   - A refusal that was about size leaves a gap the Librarian still reads.
     Once it reaches the accepted start the request starts at its point
     again (rule 5), so no context is lost for good.
   - The cost: one more request for each 400 or 422 whose reason is
     unknown, and for each status no classifier arm names.
   Enumerated so a new variant forces a decision here. *)
let boundary_resend_on = function
  | Agent_core.Error.Api (ContextOverflow _)
  | Agent_core.Error.Api
      (InvalidRequest
         { reason =
             ( Request_body_refused_by_provider _
             | Unknown_invalid_request
             | Unclassified_status _ )
         ; _
         }) ->
    true
  | Agent_core.Error.Api
      ( InvalidRequest
          { reason = (Json_parse_error | Attempt_rejected | Refusal_body_not_received); _ }
      | InputCapacity _
      | RateLimited _
      | Overloaded _
      | ServerError _
      | AuthError _
      | AuthorizationError _
      | PaymentRequired _
      | NotFound _
      | NetworkError _ | Connect_failed _
      | Timeout _ )
  | Agent_core.Error.Provider _
  | Agent_core.Error.Agent _
  | Agent_core.Error.Config _
  | Agent_core.Error.Mcp _
  | Agent_core.Error.Serialization _
  | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _
  | Agent_core.Error.Media _
  | Agent_core.Error.Internal _
  | Agent_core.Error.Internal_carried _ -> false
;;

(* A memory answer that changes nothing: the answer when the caller has no
   memory to defer, and the in-run candidates' answer, since a request after
   the checkpoint stage runs no hook that draws memory again. *)
let memory_unchanged : Keeper_memory_delivery_reprojection.t =
  fun ~refusal:_ -> Ok Keeper_memory_delivery_reprojection.Unchanged
;;

(* The three history rungs of a size refusal, each as the step that reads the
   refusal and moves what the next composition of this candidate carries.
   The ladder sends the attempt again after a step moves something
   ([turn_boundary_resend_sequence], [current_turn_demotion_sequence],
   [this_turn_start_resend_sequence]). A request after the run's checkpoint
   stage composes again in the same run instead ([in_run_narrower]). Both
   call these steps over the same [history_rungs], so a rung answers a
   refusal the same way on either path.
   [authorized] is the ladder's same-run authority, asked where the ladder
   always asked it. *)

(* What a step that moves the turn's front did. [before] is the front held
   until then, which the ladder gives back when the attempt it sends again
   fails for a reason not about size ([resend_holding]). *)
type front_move =
  | Front_held of { before : Keeper_carried_front.seed option }
  | Front_kept

type demotion_move =
  | Results_demoted
  | Nothing_to_demote

(* Rule 1 of RFC librarian-lifecycle §4.10. *)
let turn_boundary_step
      ~(authorized : unit -> bool)
      ~(refused_range : unit -> (Keeper_carried_front.origin * int) option)
      ~(turn_start_front : unit -> Keeper_carried_front.seed option)
      ~(held_front : unit -> Keeper_carried_front.seed option)
      ~(hold_front : Keeper_carried_front.seed -> unit)
      ~(on_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit)
      error
  =
  match refused_range () with
  | Some
      ( (Keeper_carried_front.Carried _ | Keeper_carried_front.Covered _)
      , refused_first_atom )
    when boundary_resend_on error && authorized () ->
    (match turn_start_front () with
     | Some (front : Keeper_carried_front.seed) when front.first_atom > refused_first_atom ->
       let before = held_front () in
       hold_front front;
       on_turn_start error front;
       Front_held { before }
     | Some (_ : Keeper_carried_front.seed) | None -> Front_kept)
  | Some
      ( ( Keeper_carried_front.Carried _
        | Keeper_carried_front.Covered _
        | Keeper_carried_front.Turn_start _
        | Keeper_carried_front.Turn_start_unknown _ )
      , _ )
  | None -> Front_kept
;;

(* #28845. *)
let current_turn_demotion_step
      ~(authorized : unit -> bool)
      ~(demotable : unit -> int option)
      ~(demote : Agent_core.Error.t -> refused_atom_count:int -> unit)
      error
  =
  if is_size_refusal error && authorized ()
  then (
    match demotable () with
    | Some refused_atom_count ->
      demote error ~refused_atom_count;
      Results_demoted
    | None -> Nothing_to_demote)
  else Nothing_to_demote
;;

(* Rule 8 of RFC librarian-lifecycle §4.10. *)
let this_turn_start_step
      ~(authorized : unit -> bool)
      ~(refused_first_atom : unit -> int option)
      ~(this_turn_front : unit -> Keeper_carried_front.seed option)
      ~(held_front : unit -> Keeper_carried_front.seed option)
      ~(hold_front : Keeper_carried_front.seed -> unit)
      ~(on_this_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit)
      error
  =
  if not (is_size_refusal error && authorized ())
  then Front_kept
  else (
    match refused_first_atom (), this_turn_front () with
    | Some refused, Some (front : Keeper_carried_front.seed) when front.first_atom > refused ->
      let before = held_front () in
      hold_front front;
      on_this_turn_start error front;
      Front_held { before }
    | Some (_ : int), (Some (_ : Keeper_carried_front.seed) | None) | None, (Some _ | None) ->
      Front_kept)
;;

(* What the steps read and move on one candidate's state: the range the last
   composition carried, the fronts a refusal can move to, and the demotion a
   composition offers. *)
type history_rungs =
  { refused_range : unit -> (Keeper_carried_front.origin * int) option
  ; turn_start_front : unit -> Keeper_carried_front.seed option
  ; on_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit
  ; demotable : unit -> int option
  ; demote : Agent_core.Error.t -> refused_atom_count:int -> unit
  ; refused_first_atom : unit -> int option
  ; this_turn_front : unit -> Keeper_carried_front.seed option
  ; on_this_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit
  }

let history_rungs (ctx : try_provider_ctx) ~(state : attempt_state) ~(continuity : continuity) =
  (* A refused range gives way to the turn start, from the read end or from a
     seed. Without a read end, an unknown boundary puts the front on the
     newest atom alone for the rest of the turn. *)
  let on_boundary_front =
    match continuity with
    | Covered _ -> fun (_ : Keeper_carried_front.seed) -> ()
    | No_read_end ->
      fun (_ : Keeper_carried_front.seed) ->
        (match ctx.turn_boundary with
         | Keeper_carried_front.Turn_boundary_unknown { reason } ->
           Keeper_carried_front.warn_range_opens_on_newest_atom
             ~keeper_name:ctx.keeper_name ~reason
         | Keeper_carried_front.Turn_boundary _ -> ())
  in
  (* The summary of what a moved front leaves out rides on the request sent
     instead and commits only when that request's answer keeps the front
     ([settle_refusal_anchor]). *)
  let prepare_left_out (front : Keeper_carried_front.seed) =
    Option.iter
      (fun msgs ->
         let trigger =
           Keeper_compaction.Provider_context_overflow
             { provider_limit_tokens = !(state.last_input_limit) }
         in
         prepare_refusal_anchor
           ?max_anchor_bytes:(refusal_anchor_budget ~trigger state)
           ~base_path:ctx.base_path
           ~keeper_name:ctx.keeper_name
           ~history_front:ctx.history_front
           ~trigger
           ~pending:state.pending_anchor
           ~eviction:{ Keeper_compaction_atom.prefix = front.first_atom; later = [] }
           msgs)
      !(state.last_history_messages)
  in
  { refused_range =
      (fun () ->
        Option.map
          (fun (sent : sent_request) ->
             sent.origin, sent.request.Keeper_model_input_ledger.first_atom)
          !(state.last_request))
  ; turn_start_front =
      (fun () ->
        Option.bind !(state.last_request) (fun (sent : sent_request) ->
          let atom_count = sent.request.Keeper_model_input_ledger.atom_count in
          let first_atom =
            match ctx.turn_boundary with
            | Keeper_carried_front.Turn_boundary { end_atom } ->
              Keeper_carried_front.clamp ~atom_count end_atom
            | Keeper_carried_front.Turn_boundary_unknown _ ->
              Keeper_carried_front.newest_atom ~atom_count
          in
          Option.map
            (fun front_digest ->
               { Keeper_carried_front.first_atom
               ; front = Model_input_front.At_atom front_digest
               ; source = Keeper_carried_front.Turn_start_after_refusal
               })
            (Runtime_model_input_tail_window.opening_digest sent.openings first_atom)))
  ; on_turn_start =
      (fun error front ->
        on_boundary_front front;
        prepare_left_out front;
        Log.Keeper.info
          ~keeper_name:ctx.keeper_name
          "model input carried range refused runtime=%s: the turn's front moves to \
           the turn boundary and the same candidate is asked again front=%s error=%s"
          ctx.runtime_id
          (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json front))
          (Agent_core.Error.to_string error))
  ; demotable =
      (fun () -> Option.bind !(state.current_turn_demotion) (fun demotion -> demotion ()))
  ; demote =
      (fun error ~refused_atom_count ->
        let step = Current_turn_demoted { refused_atom_count } in
        state.current_turn_results := step;
        let decision =
          [ "kind", `String "demoted_current_turn"
          ; "refused_atom_count", `Int refused_atom_count
          ]
        in
        emit_carried_range_retry_manifest ctx ~retry:1 decision;
        Log.Keeper.info
          ~keeper_name:ctx.keeper_name
          "model input current turn demoted runtime=%s: the refused request's tool \
           results leave as markers and the same candidate is asked once more %s error=%s"
          ctx.runtime_id
          (Yojson.Safe.to_string (`Assoc decision))
          (Agent_core.Error.to_string error))
  ; refused_first_atom =
      (fun () ->
        Option.map
          (fun (sent : sent_request) -> sent.request.Keeper_model_input_ledger.first_atom)
          !(state.last_request))
  ; this_turn_front =
      (fun () ->
        Option.bind !(state.last_request) (fun (sent : sent_request) ->
          Option.bind ctx.this_turn_start (fun start_atom ->
            let first_atom =
              Keeper_carried_front.clamp
                ~atom_count:sent.request.Keeper_model_input_ledger.atom_count start_atom
            in
            Option.map
              (fun front_digest ->
                 { Keeper_carried_front.first_atom
                 ; front = Model_input_front.At_atom front_digest
                 ; source = Keeper_carried_front.This_turn_start_after_refusal
                 })
              (Runtime_model_input_tail_window.opening_digest sent.openings first_atom))))
  ; on_this_turn_start =
      (fun error front ->
        prepare_left_out front;
        Log.Keeper.info
          ~keeper_name:ctx.keeper_name
          "model input carried range refused runtime=%s: the turn's front moves to \
           where this turn began and the same candidate is asked again front=%s error=%s"
          ctx.runtime_id
          (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json front))
          (Agent_core.Error.to_string error))
  }
;;

(* The next candidates of a request after the run's checkpoint stage, the ladder's
   rungs in its order without memory: the carrier, the turn boundary, the
   demotion and where this turn began. Agent Core asks each only after the
   one before it was refused for size before it was sent, so each composes
   over what the rungs before it moved. A step that moves nothing gives no
   candidate. A carrier that cannot switch gives none and closes the rest,
   as the ladder's [on_projection_failure] closes its rungs, so the turn
   ends with the refusal. *)
let in_run_narrower
      ~carrier
      ~boundary
      ~demotion
      ~this_turn
      ~current_turn_tools_blob
      ~current_turn_tools_preview
      ~drop_current_turn_rounds
      ~compose
  =
  let closed = ref false in
  let composed () = Result.map Option.some (compose ()) in
  let holding step refusal =
    match step refusal with
    | Front_held _ -> composed ()
    | Front_kept -> Ok None
  in
  List.map
    (fun candidate refusal -> if !closed then Ok None else candidate refusal)
    ([ (fun refusal ->
         match carrier refusal with
         | Ok Keeper_memory_delivery_reprojection.Reprojected -> composed ()
         | Ok Keeper_memory_delivery_reprojection.Unchanged -> Ok None
         | Error (_ : string) ->
           closed := true;
           Ok None)
     ; holding boundary
     ; (fun refusal ->
         match demotion refusal with
         | Results_demoted -> composed ()
         | Nothing_to_demote -> Ok None)
     ; holding this_turn
     ; current_turn_tools_blob
     ; current_turn_tools_preview
     ]
     @ drop_current_turn_rounds)
;;

(* #52969: what the attempt can say about its own execution. A failure the
   runtime classified as undispatched is the only one without a capture. *)
type attempt_execution =
  | Execution_captured of Runtime_observation.runtime_observation
  | Execution_not_reported
  | Execution_not_dispatched

let run_try_provider_attempt ?continuation_checkpoint ~(state : attempt_state) (ctx : try_provider_ctx) candidate =
  (* A history retry, reconnect or continuation has its own result.
     A previous call's timestamp cannot date an early local failure. *)
  ctx.provider_returned_at := None;
  (* The dispatch-wide progress also protects retries. Acceptance needs a
     narrower fact: this attempt wrote a tool-result checkpoint. Earlier
     attempts and context-only saves do not authorize a quiet terminal. *)
  let tool_result_saves_before = Keeper_checkpoint_progress.tool_result_saves ctx.checkpoint_progress in
  (* This cell belongs to this SDK invocation only. It is a witness for the
     saved-tool empty-terminal normalization, never normal success authority.
     A replay that emitted no new AfterTurn leaves it empty and stays failed. *)
  let observed_provider_turn_ordinal = ref None in
  let saved_provider_turn_ordinal = ref None in
  let retained_results_projected = ref false in
  let prepared_input = ref None in
  let request_invocation_evidence = ref None in
  let preparing_provider_turn = ref None in
  let serialized_request = ref None in
  let observe_requests =
    Option.is_some ctx.on_request_evidence || Option.is_some ctx.on_reply_request in
  let capture_provider_ordinal (config : Runtime_agent.config) =
    let capture = { Agent_core.Hooks.empty with after_turn = Some (function
      | Agent_core.Hooks.AfterTurn { turn; _ } ->
        observed_provider_turn_ordinal := Some turn;
        (* The provider accepted a request: one a refusal step sent instead
           keeps the front it moved. Settle the summary against its base
           (RFC a-refused-request-commits-no-summary-until-its-resend-is-accepted,
           R3 and R5). *)
        state.in_run_answer := None;
        settle_refusal_anchor ~history_front:ctx.history_front ~keeper_name:ctx.keeper_name
          ~committed:state.compaction_anchor ~pending:state.pending_anchor Front_stays;
        Agent_core.Hooks.Continue
      (* A restored turn is a replay: it emits no new AfterTurn witness. *)
      | Agent_core.Hooks.AfterRestoredTurn _
      | Agent_core.Hooks.BeforeTurn _ | Agent_core.Hooks.BeforeTurnParams _
      | Agent_core.Hooks.PreToolUse _ | Agent_core.Hooks.PostToolUse _
      | Agent_core.Hooks.PostToolUseFailure _ | Agent_core.Hooks.OnStop _
      | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _ ->
        Agent_core.Hooks.Continue) } in
    let hooks = match config.hooks with
      | None -> capture
      | Some outer -> Agent_core.Hooks.compose ~outer ~inner:capture in
    let before_turn = { Agent_core.Hooks.empty with before_turn = Some (function
      | Agent_core.Hooks.BeforeTurn { turn; _ } ->
        preparing_provider_turn := Some turn;
        Agent_core.Hooks.Continue
      | Agent_core.Hooks.BeforeTurnParams _ | Agent_core.Hooks.AfterTurn _
      | Agent_core.Hooks.AfterRestoredTurn _
      | Agent_core.Hooks.PreToolUse _ | Agent_core.Hooks.PostToolUse _
      | Agent_core.Hooks.PostToolUseFailure _ | Agent_core.Hooks.OnStop _
      | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _ ->
        Agent_core.Hooks.Continue) } in
    (* Observe the pipeline's own ordinal before the hooks may adjust its input. *)
    { config with hooks = Some (Agent_core.Hooks.compose ~outer:before_turn ~inner:hooks) }
  in
  let last_request = state.last_request in
  (* Named so the trace attributes runs during the provider attempt (request
     assembly, streaming, tool loop) to [turn:provider]. *)
  Eio_guard.with_named_switch "turn:provider" @@ fun () ->
  let resolved_lane =
    match ctx.tools with
    | [] -> "none"
    | _ :: _ -> "inline"
  in
  emit_runtime_manifest ctx
    ~status:"resolved"
    ~decision:(`Assoc [ "resolved_lane", `String resolved_lane ])
    Keeper_runtime_manifest.Provider_lane_resolved;
  let checkpoint_sink =
    fun (snapshot : Agent_core.Agent.checkpoint_snapshot) ->
      let assistant_saves_before = Keeper_checkpoint_progress.assistant_saves ctx.checkpoint_progress in
      let saved = Keeper_checkpoint_progress.observe_sink ctx.checkpoint_progress ctx.checkpoint_sink snapshot in
      (match saved, snapshot.stage with
       | Ok (), Agent_core.Agent.After_assistant_collected
         when Keeper_checkpoint_progress.assistant_saves ctx.checkpoint_progress > assistant_saves_before ->
         (* Only the caller's classified Saved branch advances this witness.
            A stale/no-op sink may also return Ok, but has no saved authority.
            Pair the save in this exact callback with this SDK invocation's
            actual AfterTurn ordinal; checkpoint counters are not ordinals. *)
         saved_provider_turn_ordinal := !observed_provider_turn_ordinal
       | (Ok () | Error _),
         (Agent_core.Agent.After_input_wait_changed | After_tool_results_appended
         | After_context_injection | After_rejected_response_dropped | After_assistant_collected) -> ());
      saved
  in
  (* The attempt's bounded wait for the binding's admission permit, as Agent
     Core writes it: on while the wait is on, then the instant it settled.
     The stall watchdog reads it on each poll. *)
  let permit_wait = Atomic.make Llm_provider.Provider_admission.Before_any_wait in
  let config_result =
    let base_config =
      Runtime_agent.default_config
        ~media_store:ctx.media_store
        ~name:ctx.name
        ~provider_cfg:candidate
        ~system_prompt:ctx.system_prompt
        ~tools:ctx.tools
    in
    (* The gate's pre_tool_use runs before whatever hooks the turn brought:
       composed as [outer], so a call it holds never reaches them, and a call
       it lets through is still theirs to decide on. *)
    let hooks_with_gate =
      match ctx.approval_gate with
      | None -> ctx.hooks
      | Some (gate : Keeper_tool_approval_gate.t) ->
        let gate_hooks =
          { Agent_core.Hooks.empty with pre_tool_use = Some (gate.pre_tool_use ~identity_tool_index:gate.identity_tool_index) }
        in
        Some
          (match ctx.hooks with
           | None -> gate_hooks
           | Some hooks ->
             Agent_core.Hooks.compose ~outer:gate_hooks ~inner:hooks)
    in
    (* Usage observation (RFC keeper-context-window-in-tokens): the
       provider's inclusive prompt total for the request the composition just
       built. The ledger records the request's carried range against the
       count, one line per provider call, so the accepted range and tail
       changes remain observations of the provider's actual input. Composed
       outermost and always [Continue], so it neither delays nor decides anything the
       turn's own hooks do. *)
    let ledger_hooks =
      { Agent_core.Hooks.empty with
        after_turn =
          Some
            (function
              | Agent_core.Hooks.AfterTurn { response; _ } ->
                (match !last_request with
                 | Some { request; openings; opens_turn; _ } ->
                   let runtime_id = ctx.request_runtime_id () in
                   let observe_response ~transmitted_atoms model_input_front =
                     Option.iter
                       (fun observe ->
                          observe
                            { Turn_record.runtime_profile = runtime_id
                            ; window =
                                { transmitted_atoms
                                ; measurement = Turn_record.Wire_shape
                                ; model_input_front
                                }
                            })
                       ctx.on_response_observed_model_input
                   in
                   (* The record names the front by the message that opens
                      it: the ledger's atom position counts from this
                      history and the record outlives it. *)
                   (match request.Keeper_model_input_ledger.ends with
                    | Keeper_model_input_ledger.Carried_atoms _ ->
                      (match
                         Runtime_model_input_tail_window.carried_front
                           openings
                           ~first_atom:request.first_atom
                       with
                       | Some front ->
                         observe_response
                           ~transmitted_atoms:(request.atom_count - request.first_atom)
                           front
                       | None ->
                         (* [ends] was read off the same openings, so a
                            carried front always has its opener; the line
                            says so if that ever stops holding. *)
                         Log.Keeper.warn
                           ~keeper_name:ctx.keeper_name
                           "model input response window not recorded runtime=%s \
                            first_atom=%d atom_count=%d: the history the request \
                            composed from opens no atom at its front"
                           runtime_id
                           request.first_atom
                           request.atom_count)
                    | Keeper_model_input_ledger.No_atom_carried ->
                      (* The floor (#39013) is an answer: the response
                         carried none of its history, so the scan must meet
                         this record and drop it, not walk past it and
                         resurrect an older front the floor made untenable.
                         The read drops a [Floor] whatever the history
                         holds. *)
                      observe_response
                        ~transmitted_atoms:0
                        (if request.atom_count = 0
                         then Model_input_front.Stored.Empty_history
                         else Model_input_front.Stored.Floor));
                   let usage =
                     Option.bind response.Agent_core.Types.usage
                       (fun (u : Agent_core.Types.api_usage) ->
                          Keeper_model_input_ledger.usage_of_counts
                            ~input_tokens:u.input_tokens
                            ~cache_read_input_tokens:
                              (Agent_core.Types.reported_cache_read_input_tokens response))
                   in
                   let observation =
                     Keeper_model_input_ledger.Table.observe_with_opens_turn
                       ~opens_turn
                       ~keeper_name:ctx.keeper_name
                       ~runtime_id
                       ~session_id:(ledger_session ctx)
                       ~openings
                       ~request
                       ~usage
                   in
                   state.ledger := Some observation.Keeper_model_input_ledger.ledger;
                   watch_answered state.rollover
                     ~input_tokens:
                       (Keeper_model_input_ledger.last_input_tokens
                          observation.Keeper_model_input_ledger.ledger);
                   let line =
                     Yojson.Safe.to_string
                       (Keeper_model_input_ledger.observation_to_json observation)
                   in
                   (* The routine step is one line per provider call, so it
                      goes out at debug like the rest of this projection's
                      per-request narration; the events that change what the
                      ledger can attribute are rare and go out at info. *)
                   (match observation.Keeper_model_input_ledger.event with
                    | Keeper_model_input_ledger.Appended _
                    | Keeper_model_input_ledger.Repeated ->
                      Log.Keeper.debug
                        ~keeper_name:ctx.keeper_name
                        "model input ledger runtime=%s %s"
                        runtime_id
                        line
                    | Keeper_model_input_ledger.Started
                    | Keeper_model_input_ledger.Front_moved _
                    | Keeper_model_input_ledger.Front_cut_through_block _
                    | Keeper_model_input_ledger.Front_widened
                    | Keeper_model_input_ledger.Prefix_changed
                    | Keeper_model_input_ledger.History_reset ->
                      Log.Keeper.info
                        ~keeper_name:ctx.keeper_name
                        "model input ledger runtime=%s %s"
                        runtime_id
                        line)
                 (* A response to no request this attempt composed: its count
                    is not the boundary's, and the boundary closes nothing. *)
                 | None -> watch_answered state.rollover ~input_tokens:None);
                Agent_core.Hooks.Continue
              | Agent_core.Hooks.AfterRestoredTurn _
              | Agent_core.Hooks.BeforeTurn _
              | Agent_core.Hooks.BeforeTurnParams _
              | Agent_core.Hooks.PreToolUse _
              | Agent_core.Hooks.PostToolUse _
              | Agent_core.Hooks.PostToolUseFailure _
              | Agent_core.Hooks.OnStop _
              | Agent_core.Hooks.OnError _
              | Agent_core.Hooks.OnToolError _ -> Agent_core.Hooks.Continue)
      }
    in
    let hooks_with_gate =
      Some
        (match hooks_with_gate with
         | None -> ledger_hooks
         | Some hooks -> Agent_core.Hooks.compose ~outer:ledger_hooks ~inner:hooks)
    in
    (* Runtime/model configuration is authoritative; the run-level value only
       fills an omitted provider temperature. *)
    let temperature =
      match base_config.temperature with
      | Some _ as configured -> configured
      | None -> ctx.temperature
    in
    Ok
      { base_config with
        deferred_tools = ctx.deferred_tools
        (* AGENT_CORE boundary: the keeper's two stream floors are always set,
           so the option AGENT_CORE reads is built here and nowhere else. *)
      ; stream_idle_timeout_s = Some ctx.stream_idle_timeout_s
          ; first_event_timeout_s = Some ctx.first_event_timeout_s
          ; body_timeout_s = ctx.body_timeout_s
          ; (* The wait for the binding's admission permit is time in which
               this attempt makes no progress, so the no-progress threshold
               is its bound too. Ended here it is a typed [Queue] timeout
               with nothing sent and the same rotation; left to the attempt
               watchdog it was "made no progress" with the queue invisible. *)
            admission_timeout_s = Some ctx.provider_call_deadline_sec
          ; (* The same wait on a non-streaming completion is bounded by
               [call_timeout_s], not [admission_timeout_s] (the streaming
               path never reads it, so this changes nothing there). Without
               it a queued [Complete.complete] had no whole-call window, so
               the 30s no-progress watchdog ended it as [wall_clock] before
               the keeper's deadline could end it as [Queue]. *)
            call_timeout_s = Some ctx.provider_call_deadline_sec
          ; permit_wait = Some permit_wait
          ; temperature
          ; hooks = hooks_with_gate
          ; tool_approval =
              Option.map
                (fun (gate : Keeper_tool_approval_gate.t) -> gate.tool_approval)
                ctx.approval_gate
          ; description =
              Some (Printf.sprintf "runtime:%s/runtime" ctx.runtime_id)
          ; runtime_id = Some ctx.runtime_id
          ; input_runtime = ctx.input_runtime
          ; execution_actor = (if String.trim ctx.keeper_name = "" then None else Some ctx.keeper_name)
          ; checkpoint_sidecar = ctx.checkpoint_sidecar
          ; session_id = (input_trace_id ctx.request_input)
          ; cache_system_prompt = ctx.cache_system_prompt
          ; provider_cfg =
              { base_config.provider_cfg with
                system_prompt_cache_prefix = Some ctx.system_prompt
              }
          ; checkpoint_sink = Some checkpoint_sink
          ; context_injector = ctx.context_injector
          ; context = ctx.context
          ; enable_thinking = ctx.enable_thinking
          ; preserve_thinking = ctx.preserve_thinking
          ; event_bus = ctx.event_bus
          ; initial_messages = ctx.initial_messages
            (* AGENT_CORE's provider-specific serialization boundary reports
               every request's exact body size; the canonical checkpoint's
               bytes cannot stand in for it — they cover
               [{system_prompt, messages}] and exclude tool schemas and every
               provider-specific stream field. AGENT_CORE runs this observer
               after those are injected, so the value is the exact byte count
               that reaches the provider. Diagnostic only: AGENT_CORE reports a
               raised callback as typed failure evidence and does not rewrite
               the provider result. *)
            (* Serialising the admitted body walks every message in the request,
               on every provider request of the turn; on a live keeper that held
               the main domain for 168-229 ms at a time (RFC
               main-domain-scheduler-latency section 8.8). The pool runs it; the
               closure reads immutable request values only. *)
          ; serialization_executor =
              Some { Agent_core.Agent.run = (fun f -> Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ f) }
          ; pre_dispatch_serialization_observer =
              Some
                (fun observation ->
                   serialized_request :=
                     Option.map (fun turn -> turn, observation) !preparing_provider_turn;
                   Option.iter
                     (Keeper_request_start.record
                        ~config:(Workspace.default_config ctx.base_path)
                        ~keeper_name:ctx.keeper_name)
                     !(state.request_start);
                   state.request_start := None;
                   Option.iter
                     (fun observe ->
                        observe
                          ~runtime_id:(ctx.request_runtime_id ())
                          ~body_bytes:
                            observation
                              .Llm_provider.Request_wire_observer.body_bytes
                          ~serialized:(Some observation)
                          ~projected_messages:
                            (Option.bind !prepared_input (fun (archive, input) ->
                               match observation.Llm_provider.Request_wire_observer.message_rows with
                               | None -> Some archive
                               | Some _ when
                                   Llm_provider.Request_wire_observer.matches_input observation input ->
                                 Some archive
                               | Some _ -> None)))
                     ctx.on_request_wire_observation;
                   Ok ())
          ; raw_trace = ctx.raw_trace
          ; trace_link = ctx.trace_link
          ; (* An AGENT_CORE run releases the provider lease before the tools
               it executes and takes it back for the next model turn, so the
               attempt watchdog below measures each model turn from its own
               resumption and never counts that tool time as provider
               silence. A completion review has no registry progress to read;
               on this runtime the lease is what bounds each of its model
               turns. An official client runs its tools inside one provider
               call, so its attempt has no such boundary. *)
            yield_on_tool = true
          }
  in
  (* The caller's cell when it has one, because the turn's tools captured it
     and [Runtime_agent.run] fills it at agent creation -- before any of them
     can execute. Not reset between attempts: a tool only runs inside an
     attempt that already filled it, and the value this leaves behind is the
     same one [checkpoint_after_attempt] wrote before. *)
  let attempt_agent_ref : Agent_core.Agent.t option ref =
    match ctx.agent_ref with
    | Some cell -> cell
    | None -> ref None
  in
  let agent_before_attempt = !attempt_agent_ref in
  let config_result =
    Result.bind config_result (fun config ->
      let retained = match ctx.request_input with
        | Sessionless _ -> Ok None
        | Keeper_history _ ->
          Keeper_client_tool_outbox.run_carrier_load state.retained_results
          |> Result.map Option.some
          |> Result.map_error (fun detail -> Agent_core.Error.Internal detail) in
      Result.map (fun retained -> config, retained) retained)
  in
  match config_result with
  | Error err -> Error err, None, None
  | Ok (config, retained) ->
    let retained_results = Option.map fst retained in
    (* Installed here rather than on the record above because the projection
       needs the provider config that record is still producing: it measures
       the history that config's serializer will carry, and asking a config
       that does not exist yet would mean measuring something else. *)
    let media_store = config.Runtime_agent.media_store in
    let resolved_history = ref None in
    let project = bounded_model_input_projection ctx ~state
        ~on_resolved:(fun history -> resolved_history := Some history)
        ~agent_cell:attempt_agent_ref ~media_store
        ~provider_config:config.Runtime_agent.provider_cfg in
    (* Read on every composition: an in-run candidate can switch the carrier
       to its address form between two compositions of one request. Each form
       is measured once. *)
    let retained_carrier =
      match retained with
      | None -> fun () -> None
      | Some (_, carrier) ->
        let measured () =
          Option.map
            (fun message ->
               ( message
               , offload_model_input_cpu (fun () ->
                   let measure = Keeper_context_core.message_measurer () in
                   measure message) ))
            (Keeper_client_tool_outbox.carrier_message carrier)
        in
        let inline = lazy (measured ()) and by_address = lazy (measured ()) in
        fun () ->
          match Keeper_client_tool_outbox.carrier_form carrier with
          | Keeper_client_tool_outbox.Inline -> Lazy.force inline
          | Keeper_client_tool_outbox.By_address -> Lazy.force by_address
    in
    let compose messages =
      prepared_input := None;
      resolved_history := None;
      let open Result.Syntax in
      let retained_message = retained_carrier () in
      let* retained_wire =
        match retained_message with
        | None -> Ok None
        | Some (message, retained_bytes) ->
          Agent_core.History.to_wire_message media_store message
          |> Result.map (fun wire -> Some (wire, retained_bytes))
          |> Result.map_error (fun error -> Agent_core.Error.Media error)
      in
      Result.map (fun messages ->
        let messages = match retained_wire with
          | None -> messages
          | Some (message, retained_bytes) ->
            retained_results_projected := true;
            (* This is mandatory per-request data, not another history
               atom. Keep the ledger's tail honest even when the caller
               supplied no custom projection. The bounded projection resets
               it on every request. *)
            state.last_request := Option.map (fun request ->
              {request with request={request.request with
                tail_bytes=request.request.tail_bytes + retained_bytes}}) !(state.last_request);
            Keeper_client_tool_outbox.place_carrier message messages in
        (* Both lists come from the same composition. Media resolution keeps
           positions, and each list gets the retained-result carrier at the
           same position. The observer checks the prepared list's identity. *)
        prepared_input := Option.map (fun history ->
          let archive =
            match retained_message with
            | None -> history
            | Some (retained, (_ : int)) ->
              Keeper_client_tool_outbox.place_carrier retained history
          in
          archive, messages) !resolved_history;
        messages) (project messages)
    in
    let rungs =
      match ctx.request_input with
      | Keeper_history { continuity; _ } -> Some (history_rungs ctx ~state ~continuity)
      | Sessionless _ -> None
    in
    (* A request before the run's checkpoint stage has no next candidate: the
       ladder answers its refusal by sending the attempt again. A request
       after it cannot be sent again from the start, so the rungs answer in
       the run. An in-run candidate sends nothing again, so the ladder's
       same-run authority does not gate its steps. *)
    let in_run_authorized () = true in
    (* A front an in-run step held waits for the answer to the narrower
       request it composed ([settle_in_run_answer]). *)
    let held_in_run step refusal =
      match step refusal with
      | Front_held { before } as held ->
        note_in_run_answer state (In_run_front_held { before });
        held
      | Front_kept -> Front_kept
    in
    let reader_available = Result.is_ok (Keeper_recovery_transmission.require_reader ctx.tools) in
    let candidates rungs messages request =
      if Keeper_checkpoint_progress.same_run_retry_allowed ctx.checkpoint_progress
      then Agent_core.Agent.one_request request
      else
        let rec drop_steps_needed n =
          if n <= 0 then 0 else 1 + drop_steps_needed (n - max 1 (n / 2))
        in
        let drop_exhausted = ref false in
        let drop_step refusal =
          if !drop_exhausted || not (is_size_refusal refusal)
          then Ok None
          else (
            let first_atom =
              match !(state.last_request) with
              | Some (sent : sent_request) -> sent.request.Keeper_model_input_ledger.first_atom
              | None -> 0
            in
            let to_drop =
              droppable_current_turn_tool_atoms
                ~first_atom
                ~already_dropped:(Message_indices.elements !(state.dropped_current_turn_atoms))
                messages
            in
            match to_drop with
            | [] ->
              drop_exhausted := true;
              Ok None
            | _ :: _ ->
              state.dropped_current_turn_atoms :=
                List.fold_left
                  (fun acc atom -> Message_indices.add atom acc)
                  !(state.dropped_current_turn_atoms)
                  to_drop;
              (* Dropped atoms before [first_atom] are part of the evicted prefix. *)
              let later =
                List.filter
                  (fun atom -> atom >= first_atom)
                  (Message_indices.elements !(state.dropped_current_turn_atoms))
              in
              prepare_refusal_anchor
                ~base_path:ctx.base_path
                ~keeper_name:ctx.keeper_name
                ~history_front:ctx.history_front
                ~trigger:
                  (Keeper_compaction.Provider_context_overflow
                     { provider_limit_tokens = !(state.last_input_limit) })
                ~pending:state.pending_anchor
                ~eviction:{ Keeper_compaction_atom.prefix = first_atom; later }
                messages;
              note_in_run_answer state In_run_rounds_dropped;
              Log.Keeper.info ~keeper_name:ctx.keeper_name
                "model input oldest current-turn tool rounds dropped after overflow \
                 runtime=%s dropped_count=%d total_dropped_current_turn=%d error=%s"
                ctx.runtime_id
                (List.length to_drop)
                (Message_indices.cardinal !(state.dropped_current_turn_atoms))
                (Agent_core.Error.to_string refusal);
              Result.map Option.some (compose messages))
        in
        let drop_current_turn_rounds =
          List.init (drop_steps_needed (List.length messages)) (fun _ -> drop_step)
        in
        { Agent_core.Agent.request
        ; narrower =
            in_run_narrower
              ~carrier:(fun refusal ->
                let reduction =
                  Keeper_client_tool_outbox.run_carrier_reprojection state.retained_results
                    ~then_:memory_unchanged ~refusal
                in
                (match reduction with
                 | Error detail ->
                   Log.Keeper.warn ~keeper_name:ctx.keeper_name
                     "model input retained results stay inline runtime=%s: %s"
                     ctx.runtime_id detail
                 | Ok (Keeper_memory_delivery_reprojection.Reprojected | Unchanged) -> ());
                reduction)
              ~boundary:
                (held_in_run
                   (turn_boundary_step ~authorized:in_run_authorized
                      ~refused_range:rungs.refused_range ~turn_start_front:rungs.turn_start_front
                      ~held_front:ctx.carried_front_after_refusal ~hold_front:ctx.hold_carried_front
                      ~on_turn_start:rungs.on_turn_start))
              ~demotion:
                (current_turn_demotion_step ~authorized:in_run_authorized
                   ~demotable:rungs.demotable ~demote:rungs.demote)
              ~this_turn:
                (held_in_run
                   (this_turn_start_step ~authorized:in_run_authorized
                      ~refused_first_atom:rungs.refused_first_atom
                      ~this_turn_front:rungs.this_turn_front
                      ~held_front:ctx.carried_front_after_refusal ~hold_front:ctx.hold_carried_front
                      ~on_this_turn_start:rungs.on_this_turn_start))
              ~current_turn_tools_blob:(fun refusal ->
                let current_atom_count =
                  snd (Runtime_model_input_tail_window.annotate messages)
                in
                let can_escalate =
                  match !(state.in_turn_demotion) with
                  | No_in_turn_demotion -> true
                  | Demote_closed_current_turn_tools { refused_atom_count } ->
                    current_atom_count > refused_atom_count
                  | Demote_and_preview_closed_current_turn_tools _ -> false
                in
                if not (is_size_refusal refusal)
                   || not can_escalate
                   || current_atom_count <= 0
                   || not reader_available
                   || String.equal ctx.base_path ""
                then Ok None
                else (
                  let previous = !(state.in_turn_demotion) in
                  let before_bytes = !(state.last_composed_bytes) in
                  state.in_turn_demotion :=
                    Demote_closed_current_turn_tools
                      { refused_atom_count = current_atom_count };
                  match compose messages with
                  | Error _ as err ->
                    state.in_turn_demotion := previous;
                    err
                  | Ok next_request ->
                    (match before_bytes, !(state.last_composed_bytes) with
                     | Some before, Some after when after < before ->
                       Log.Keeper.info ~keeper_name:ctx.keeper_name
                         "model input closed current-turn tool bodies demoted after overflow \
                          runtime=%s refused_atom_count=%d before_bytes=%d after_bytes=%d error=%s"
                         ctx.runtime_id current_atom_count before after
                         (Agent_core.Error.to_string refusal);
                       Ok (Some next_request)
                     | Some _, Some _ | None, _ | _, None ->
                       state.in_turn_demotion := previous;
                       Ok None)))
              ~current_turn_tools_preview:(fun refusal ->
                let current_atom_count =
                  snd (Runtime_model_input_tail_window.annotate messages)
                in
                let can_escalate =
                  match !(state.in_turn_demotion) with
                  | No_in_turn_demotion | Demote_closed_current_turn_tools _ -> true
                  | Demote_and_preview_closed_current_turn_tools { refused_atom_count } ->
                    current_atom_count > refused_atom_count
                in
                if not (is_size_refusal refusal)
                   || not can_escalate
                   || current_atom_count <= 0
                then Ok None
                else (
                  let previous = !(state.in_turn_demotion) in
                  let before_bytes = !(state.last_composed_bytes) in
                  state.in_turn_demotion :=
                    Demote_and_preview_closed_current_turn_tools
                      { refused_atom_count = current_atom_count };
                  match compose messages with
                  | Error _ as err ->
                    state.in_turn_demotion := previous;
                    err
                  | Ok next_request ->
                    (match before_bytes, !(state.last_composed_bytes) with
                     | Some before, Some after when after < before ->
                       Log.Keeper.info ~keeper_name:ctx.keeper_name
                         "model input closed current-turn tool bodies preview-compacted after \
                          overflow runtime=%s refused_atom_count=%d before_bytes=%d after_bytes=%d error=%s"
                         ctx.runtime_id current_atom_count before after
                         (Agent_core.Error.to_string refusal);
                       Ok (Some next_request)
                     | Some _, Some _ | None, _ | _, None ->
                       state.in_turn_demotion := previous;
                       Ok None)))
              ~drop_current_turn_rounds
              ~compose:(fun () -> compose messages)
        }
    in
    let config =
      { config with
        model_input_projection =
          Some
            (fun messages ->
               Result.map
                 (fun request ->
                    match rungs with
                    | Some rungs -> candidates rungs messages request
                    | None -> Agent_core.Agent.one_request request)
                 (compose messages))
      }
    in
    (* The ledger's AfterTurn hook tells the watch the provider's count of
       each request before its tools run, so at a tool boundary the watch holds
       the count of the request the boundary follows. Each invocation starts
       with no answer: a boundary it reaches before an AfterTurn of its own
       follows a restored response and closes nothing. *)
    let base_input_limit =
      lazy (input_limit_of_provider_config config.Runtime_agent.provider_cfg)
    in
    let cooperative_yield_probe =
      closing_at_input_limit ~keeper_name:ctx.keeper_name ~runtime_id:ctx.runtime_id
        ~active_runtime_id:ctx.request_runtime_id
        ~request_input:ctx.request_input ~past_input_limit:ctx.past_input_limit
        ~continues:ctx.continues
        ~input_limit:(fun () -> active_input_limit_of_ctx ~fallback:base_input_limit ctx)
        ~watch:state.rollover ctx.cooperative_yield_probe
    in
    (* Explicit stream stall detection is handled by AGENT_CORE's
       [stream_idle_timeout_s]. No separate liveness FSM for the common
       case — provider stall is primarily an AGENT_CORE-level concern.
       #27349/#28417: [ctx.provider_call_deadline_sec] is the MASC-side
       no-progress ceiling on this whole attempt, armed below on every
       attempt. No per-lane capacity gate — provider load is managed by
       operator adjusting keeper count. *)
    (* Tools and recovery judgment run after the main provider releases its
       inference lease. Observe that boundary synchronously: direct chat can
       lack the unified turn's asynchronous tool-count mirror. Its absence
       must not turn a running image subcall into a main-provider timeout.
       Delegated calls retain their own configured transport boundaries. *)
    let lease_phase, on_yield, on_resume =
      observe_provider_lease ~now:Time_compat.now
        ~on_yield:ctx.on_yield ~on_resume:ctx.on_resume
    in
    let manifest_turn_id =
      Option.bind ctx.runtime_manifest_context (fun context ->
        context.Keeper_runtime_manifest.manifest_keeper_turn_id)
    in
    (* Owned here, not inside the run: the stall watchdog below cancels the
       run, and the attempts it made must still reach the observation. *)
    let execution_capture =
      Runtime_agent.execution_capture ~keeper_name:ctx.keeper_name
        ?turn_id:manifest_turn_id config
    in
    let run_attempt_switch () =
      Eio.Switch.run (fun attempt_sw ->
        let run_fn () =
          Eio_guard.check_if_ready ();
          let module Native = Keeper_direct_native_continuation in
          let boundary = match ctx.native_binding with
            | Some binding when observe_requests -> Some (Native.capture_request_boundary binding)
            | Some _ | None -> None in
          let input, checkpoint = match continuation_checkpoint with
            | Some checkpoint -> Native.Continue_from_checkpoint, Some checkpoint
            | None ->
              let blocks = match ctx.goal_blocks with
                | Some blocks -> blocks
                | None -> [Agent_core.Types.Text ctx.goal] in
              Native.New_input { blocks; metadata = ctx.goal_metadata }, ctx.agent_core_checkpoint in
          let allow_model_retry =
            match ctx.native_binding, input, ctx.on_event with
            | None, Native.New_input _, Some _ ->
              Option.map
                (fun is_current ~turn ->
                   !preparing_provider_turn = Some turn
                   && Keeper_checkpoint_progress.tool_result_saves ctx.checkpoint_progress
                      > tool_result_saves_before
                   && is_current ~turn)
                ctx.saved_tool_boundary_is_current
            | (Some _, _, _ | None, Native.Continue_from_checkpoint, _
              | None, Native.New_input _, None) -> None
          in
          let journal_required =
            observe_requests || Option.is_some ctx.on_request_execution_ready
            || Option.is_some allow_model_retry in
          let prepared, request_execution = match ctx.native_binding, journal_required with
            | None, false -> Ok (config, checkpoint, input), None
            | None, true ->
              (match Keeper_request_execution.prepare
                  ~first_message:(Keeper_turn_history.front_first_message ctx.history_front)
                  ?on_scope_ready:(Option.map (fun ready ~call_id ->
                    ready ~runtime_id:ctx.runtime_id ~execution:(Types_core.Native_execution {call_id})) ctx.on_request_execution_ready)
                  ~base_path:ctx.base_path
                  ~keeper_name:ctx.keeper_name ~config () with
               | Ok (execution, config) -> Ok (config, checkpoint, input), Some (Ok execution)
               | Error detail -> Error (Agent_core.Error.Internal detail), Some (Error detail))
            | Some binding, _ ->
              (Native.prepare ~binding ~front:ctx.history_front ~runtime_id:ctx.runtime_id ~config
                ~agent_core_checkpoint:checkpoint ~input ~agent_ref:attempt_agent_ref
                ?retired_history_cut:ctx.native_retired_history_cut ()
              |> Result.map (fun prepared ->
                Native.config prepared, Native.prepared_checkpoint prepared,
                Native.prepared_input prepared)
              |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)), None in
          let prepared = Result.map
            (fun (config, checkpoint, input) ->
              observed_provider_turn_ordinal := None;
              watch_invocation_started state.rollover;
              saved_provider_turn_ordinal := None;
              preparing_provider_turn := None;
              serialized_request := None;
              retained_results_projected := false;
              capture_provider_ordinal config, checkpoint, input)
            prepared in
          let result, observed_at = match prepared with
          | Error error ->
            Error (Runtime_agent.run_failure_of_capture execution_capture error), Unix.gettimeofday ()
          | Ok (config, checkpoint, input) ->
            (* The one place a Keeper turn hands its request to AGENT_CORE.
               The operator snapshot's inference_inflight counts the calls
               inside this callback. *)
            Inference_inflight_observation.with_observation
              ~keeper_name:ctx.keeper_name ~runtime_id:ctx.runtime_id
            @@ fun () ->
            let result = match input with
            | Native.Continue_from_checkpoint ->
              (match checkpoint with
               | None ->
                 Error
                   (Runtime_agent.run_failure_of_capture execution_capture
                      (Agent_core.Error.Internal "native continuation has no exact checkpoint"))
               | Some checkpoint ->
                Runtime_agent.continue_from_checkpoint
                  ~sw:attempt_sw
                  ~net:ctx.net
                  ~config
                  ~checkpoint
                  ?on_event:ctx.on_event
                  ~on_yield
                  ~on_resume
                  ~agent_ref:attempt_agent_ref
                  ?cooperative_yield_probe
                  ~execution_capture
                  ())
            | Native.New_input { blocks; metadata } ->
                Runtime_agent.run_blocks
                  ~sw:attempt_sw
                  ~net:ctx.net
                  ~config
                  ?agent_core_checkpoint:checkpoint
                  ?on_event:ctx.on_event
                  ~on_yield
                  ~on_resume
                  ~agent_ref:attempt_agent_ref
                  ?cooperative_yield_probe
                  ?allow_model_retry
                  ?model_retry_failover:ctx.model_retry_failover
                  ~on_model_retry_attempt:ctx.on_model_retry_attempt
                  ~input_metadata:metadata
                  ~execution_capture
                  blocks
            in
            (* NDT-OK: the result owns this timestamp before releasing
               the inflight counter or reading the request journal. *)
            result, Unix.gettimeofday ()
          in
          let evidence =
            if not observe_requests then None
            else
              match ctx.native_binding, request_execution with
              | Some binding, _ ->
                Some
                  (match boundary with
                   | Some (Ok boundary) ->
                     Native.request_evidence binding ~boundary ~runtime_id:ctx.runtime_id
                   | Some (Error detail) -> Request_observation.Read_failed detail
                   | None -> Request_observation.Read_failed "native request boundary was not captured")
              | None, Some (Ok execution) ->
                Some (Keeper_request_execution.request_evidence execution)
              | None, Some (Error detail) -> Some (Request_observation.Read_failed detail)
              | None, None -> None in
          request_invocation_evidence := evidence;
          Option.iter (fun observe -> Option.iter observe evidence) ctx.on_request_evidence;
          result, observed_at
        in
        run_fn ())
    in
    (* #28417: the attempt races a stall watchdog through [Eio.Fiber.first],
       which cancels whichever fiber loses. This replaces #27349's
       [Eio.Time.with_timeout_exn] wrap because that primitive can only count
       elapsed time, while the verdict now depends on the keeper's progress
       signal — something only a polling fiber can observe.

       Cancellation semantics are unchanged: the attempt's own
       [Eio.Switch.run] still unwinds when it loses the race, and
       [Eio.Cancel.Cancelled] raised by an OUTER cancellation (switch
       shutdown, etc.) still propagates unmodified because neither branch
       catches it. AGENT_CORE's internal
       [stream_idle_timeout_s]/[body_timeout_s] firing remains a typed RETURN
       VALUE inside [Runtime_agent.run]'s result rather than an exception, so
       it still cannot be misclassified as this deadline firing. *)
    let threshold_sec = ctx.provider_call_deadline_sec in
    let result =
      match Eio_context.get_clock_opt () with
      | Some clock ->
        (* A queued person's message does not cancel an admitted provider
           attempt. The turn may yield after a settled tool result; its
           configured no-progress bounds and explicit shutdown still apply. *)
        (* Same clock as [last_progress_at] (see [await_attempt_stall]): the
           elapsed fallback and the progress comparison must not read two
           different clocks. *)
        let attempt_started_at = Time_compat.now () in
        let attempt_fiber () = `Attempt_finished (run_attempt_switch ()) in
        let stall_fiber () =
          await_attempt_stall
            ~clock
            ~threshold_sec
            ~attempt_started_at
            ~lease_phase
            ~probe:ctx.provider_progress_probe
            ~permit_wait;
          `Attempt_stalled (Unix.gettimeofday ())
        in
        (match
           Eio.Fiber.first
             ~combine:(fun a b ->
               (* Keep a completed answer when the stall watchdog and the
                  provider resolve in the same scheduler pass. *)
               match a, b with
               | `Attempt_finished _, _ -> a
               | _, `Attempt_finished _ -> b
               | `Attempt_stalled _, `Attempt_stalled _ -> a)
             attempt_fiber stall_fiber
         with
         | `Attempt_finished (attempt_result, at) ->
           ctx.provider_returned_at := Some at;
           attempt_result
         | `Attempt_stalled at ->
           ctx.provider_returned_at := Some at;
           Error
             (Runtime_agent.run_failure_of_capture execution_capture
             @@ Agent_core.Error.Api
                (Llm_provider.Retry.Timeout
                   { message =
                       Printf.sprintf
                         "provider call made no progress for %.0fs \
                          (runtime_id=%s)"
                         threshold_sec
                         ctx.runtime_id
                       (* [Wall_clock] is kept deliberately: the existing
                          classifiers
                          ([Runtime_attempt_fsm.should_try_next],
                          [Keeper_provider_runtime_boundary.is_provider_timeout_error])
                          already route this phase to declared-lane candidate
                          rotation, and this is still a wall-clock-derived
                          verdict. Introducing a new phase would change retry
                          policy, which #28417 does not intend to touch. *)
                   ; phase = Some Llm_provider.Http_client.Wall_clock
                   })))
      | None ->
        (* A process with no clock in [Eio_context] cannot count the
           threshold down. It could not run the attempt either:
           [Runtime_agent.build] reads the same [Eio_context.get_clock_opt]
           and refuses a stream-idle budget it has no clock to arm, and the
           driver always declares one. This arm refuses that condition one
           layer earlier, in the name of the deadline it could not set; the
           two read one clock source, so neither can run what the other
           refuses. The server installs its clock at boot before any turn,
           so a turn that gets here is a wiring fault; typed, and nothing
           was sent. *)
        Error
          (Runtime_agent.run_failure_of_capture execution_capture
          @@ Agent_core.Error.Config
             (Agent_core.Error.InvalidConfig
                { field = "provider_call_deadline_sec"
                ; detail =
                    Printf.sprintf
                      "provider call attempt refused: this process has no \
                       clock to bound the %.0fs no-progress threshold with; \
                       nothing was sent (runtime_id=%s)"
                      threshold_sec
                      ctx.runtime_id
                }))
    in
    let checkpoint_after =
      Keeper_turn_driver_helpers.checkpoint_after_attempt
        ?agent_before_attempt ?session_id:(input_trace_id ctx.request_input) ?working_context:ctx.checkpoint_sidecar
        ?agent_ref:ctx.agent_ref
        !attempt_agent_ref
    in
    (* A replay may complete from an already-terminal checkpoint without
       sending any new request. An error can also be normalized below from a
       saved effect. Neither proves that this receipt snapshot was consumed. *)
    let completed_received_result = match result with
      | Ok ({ Runtime_agent.stop_reason = Completed {provider_turn_ordinal}; _ }) ->
        !retained_results_projected
        && !observed_provider_turn_ordinal = Some provider_turn_ordinal
        && !saved_provider_turn_ordinal = Some provider_turn_ordinal
      | Ok {Runtime_agent.stop_reason=(Yielded_to_durable_stimulus _
          | Rolled_over _ | InputRequired _);_}
      | Error _ -> false in
    (* [Completed] identifies the provider turn that actually returned this
       response. Earlier refused requests, tool rounds, restored responses
       without a fresh wire capture, and separate retries do not stand in for
       that request, even when their serialized bodies happen to match. *)
    let reply_request =
      match result, !serialized_request, !request_invocation_evidence with
      | Ok { Runtime_agent.stop_reason; response; _ },
        Some (observed_turn, wire), Some evidence ->
        (match stop_reason with
         | Completed { provider_turn_ordinal } ->
           if observed_turn = provider_turn_ordinal
              && response.stop_reason <> Agent_core.Types.StopToolUse
           then
             Keeper_attempt_request_evidence.reply_request
               ~provider_turn:provider_turn_ordinal ~wire evidence
           else None
         | Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _ -> None)
      | Ok _, _, _ | Error _, _, _ -> None in
    let execution =
      match result with
      | Ok (run_result : Runtime_agent.run_result) ->
        (match run_result.runtime_observation with
         | Some observation -> Execution_captured observation
         | None -> Execution_not_reported)
      | Error (Runtime_agent.Failed_after_dispatch { runtime_observation; error = _ }) ->
        Execution_captured runtime_observation
      | Error (Runtime_agent.Failed_before_dispatch _) -> Execution_not_dispatched
    in
    let result = Result.map_error Runtime_agent.run_failure_error result in
    let result =
      match result with
      | Ok run_result ->
        (match
           apply_accept
             ~runtime_id:ctx.error_runtime_id
             ~accept:ctx.accept
             run_result
         with
         | Ok _ as accepted -> accepted
         | Error _ as rejected ->
           (* Keep the reasoning observation for a rejected thinking-only
              response. This records evidence after the provider finished;
              it writes nothing for other response shapes. *)
           Keeper_wire_capture.capture_rejected_reasoning
             ~base_path:ctx.base_path
             ~keeper_name:ctx.keeper_name
             ?turn_id:
               (Option.bind ctx.runtime_manifest_context
                  (fun (context : Keeper_runtime_manifest.turn_context) ->
                     context.manifest_keeper_turn_id))
             ?trace_id:(input_trace_id ctx.request_input)
             ~runtime_id:ctx.runtime_id
             run_result.response;
           rejected)
      | Error _ as err ->
        complete_saved_tool_terminal
          ~observed_provider_turn_ordinal:!observed_provider_turn_ordinal
          ~tool_results_saved_in_attempt:
            (Keeper_checkpoint_progress.tool_result_saves ctx.checkpoint_progress > tool_result_saves_before)
          ~checkpoint:checkpoint_after
          err
    in
    let observation =
      match execution, result with
      | Execution_captured observation, result ->
        let acceptance = match result with
          | Ok _ -> Runtime_observation.Accepted
          | Error error -> Runtime_observation.Rejected (Agent_core.Error.to_string error) in
        Some (Runtime_observation.record_host_acceptance
          ~keeper_name:ctx.keeper_name
          ?turn_id:manifest_turn_id
          observation acceptance)
      | (Execution_not_reported | Execution_not_dispatched), Ok run_result ->
        run_result.Runtime_agent.runtime_observation
      | (Execution_not_reported | Execution_not_dispatched), Error err ->
        Option.map (fun _emit ->
          Runtime_observation.observe_uncaptured_failure
            ~runtime_id:ctx.runtime_id ~keeper_name:ctx.keeper_name
            ?turn_id:manifest_turn_id
            ~error:(Agent_core.Error.to_string err) ())
          ctx.on_runtime_observation
    in
    Option.iter (fun emit -> Option.iter emit observation) ctx.on_runtime_observation;
    let result = Result.map (fun (run_result : Runtime_agent.run_result) ->
      { run_result with runtime_observation = observation }) result in
    let result = Result.bind result (fun run_result ->
      match retained_results with
      | Some snapshot when completed_received_result ->
        Keeper_client_tool_outbox.settle_after_turn snapshot ~stop_reason:run_result.Runtime_agent.stop_reason
        |> Result.map (fun () -> run_result)
        |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)
      | Some _ | None -> Ok run_result) in
    (match result, reply_request, ctx.on_reply_request with
     | Ok _, Some { node_id; provider_turn; wire }, Some observe ->
       observe ~node_id ~provider_turn ~wire
     | Ok _, None, _ | Ok _, Some _, None | Error _, _, _ -> ());
    result, checkpoint_after, None
;;

(* The front a refusal moved stays when the request sent instead was
   accepted or refused for a typed size, and goes back for any other
   refusal. *)
let held_front_answer = function
  | Ok _ -> Front_stays
  | Error refusal -> if is_size_refusal refusal then Front_stays else Front_given_back
;;

(* The ladder's resend after a step held a front: a failure of it that is
   not about size gives the front back, and [settle_anchor] hears the same
   answer, so the summary prepared for the resend commits only with a front
   that stays. *)
let resend_holding ~restore_front ~settle_anchor ~before attempt =
  let result = attempt () in
  let answer = held_front_answer result in
  (match answer with
   | Front_given_back -> restore_front before
   | Front_stays -> ());
  settle_anchor answer;
  result
;;

(* The end of a run whose in-run step moved something for a narrower
   request no AfterTurn accepted (RFC
   a-refused-request-commits-no-summary-until-its-resend-is-accepted, R5).
   The run's result answers that request as the ladder's resend answers its
   own ([resend_holding]): a refusal not about size gives back the front the
   first step of that request held and drops the prepared summary; any
   other ending keeps both. *)
let settle_in_run_answer (ctx : try_provider_ctx) ~(state : attempt_state) result =
  match !(state.in_run_answer) with
  | None -> ()
  | Some moved ->
    state.in_run_answer := None;
    let answer = held_front_answer result in
    (match answer, moved with
     | Front_given_back, In_run_front_held { before } -> ctx.restore_carried_front before
     | Front_given_back, In_run_rounds_dropped
     | Front_stays, (In_run_front_held _ | In_run_rounds_dropped) -> ());
    settle_refusal_anchor ~history_front:ctx.history_front ~keeper_name:ctx.keeper_name
      ~committed:state.compaction_anchor ~pending:state.pending_anchor answer
;;

(* The lane's answer to a size refusal of a range that opened before this
   turn's boundary (RFC keeper-context-window-in-tokens §13.4; RFC
   librarian-lifecycle §4.10, rule 1). When the provider refuses such a range
   -- one a seed opened, or one opened at a Librarian point or at the accepted
   start past it -- with a refusal [boundary_resend_on] names, and the turn
   boundary lies after that range's
   first atom, the boundary is held as the turn's front and the same
   candidate is asked once more. The front belongs to the turn (§10.4): a
   later candidate or lane opens there instead of on the refused range. An
   accepted request is what the turn record keeps, so the next turn starts
   from that boundary until the range grows back through responses or, with
   a Librarian point, the Librarian reads past it. A refused boundary
   request, a refusal of a range that opened at or after the boundary, and
   every other error end the sequence with the error in hand. The range is
   never halved on this path.

   The front stays held only when the boundary request is accepted or is
   refused for a typed size ([is_size_refusal]). A boundary request refused
   for any other reason says the boundary did not answer the refusal, so
   the front held before it comes back: without that, the later candidate
   the walk asks opens at the boundary, its success records that boundary as
   the accepted start, and every later turn starts there -- context cut for
   a refusal that was never about size. *)
let turn_boundary_resend_sequence
      ~same_run_retry_authorized
      ~refused_range
      ~turn_start_front
      ~held_front
      ~restore_front
      ~settle_anchor
      ~hold_front
      ~on_turn_start
      ~(attempt : unit -> ('ok, Agent_core.Error.t) result)
      ()
  : ('ok, Agent_core.Error.t) result
  =
  match attempt () with
  | Ok _ as ok -> ok
  | Error error as failed ->
    (match
       turn_boundary_step ~authorized:same_run_retry_authorized ~refused_range
         ~turn_start_front ~held_front ~hold_front ~on_turn_start error
     with
     | Front_held { before } -> resend_holding ~restore_front ~settle_anchor ~before attempt
     | Front_kept -> failed)
;;

(* #28845's step, an answer to a size refusal on every continuity (RFC
   keeper-context-window-in-tokens §10.4, §13.9), before rule 8
   ([this_turn_start_resend_sequence]). When [first] -- the
   lane's own answer, which on a turn with an absorbed point is one attempt --
   ends with a refusal [is_size_refusal] names, [same_run_retry_authorized]
   holds, and [demotable] names the refused request's atom count because
   demoting the tool results and bound arguments in those atoms would carry
   fewer bytes, [demote] makes the compositions demote them and [resend] runs once on the
   same candidate; its result is returned as it is. The range is not
   narrowed. Nothing to demote, or any other failure, returns the failure at
   once, to rule 8. *)
let current_turn_demotion_sequence
      ~same_run_retry_authorized
      ~demotable
      ~demote
      ~(first : unit -> ('ok, Agent_core.Error.t) result)
      ~(resend : unit -> ('ok, Agent_core.Error.t) result)
      ()
  : ('ok, Agent_core.Error.t) result
  =
  match first () with
  | Ok _ as ok -> ok
  | Error error as failed ->
    (match
       current_turn_demotion_step ~authorized:same_run_retry_authorized ~demotable ~demote
         error
     with
     | Results_demoted -> resend ()
     | Nothing_to_demote -> failed)
;;

(* Rule 8 of RFC librarian-lifecycle §4.10: the last rung, after
   [current_turn_demotion_sequence]. The messages between the turn boundary
   and this turn's start were closed between two turns (a [Closed] line's
   [unattributed]): rule 1 keeps them and rule 6 turns their results into
   markers. When [first] ends with a refusal [is_size_refusal] names,
   [same_run_retry_authorized] holds, and [this_turn_front] names where this
   turn began strictly after [refused_first_atom], that front is given to
   [hold_front], [on_this_turn_start] is told, and [attempt] runs once more
   with whatever demotion [first] chose. A refusal of that resend for a
   reason [is_size_refusal] does not name gives back the front [held_front]
   reported before, as rule 1 does. Any other failure returns at once. The
   atoms between the boundary and this turn's start stay in the checkpoint. *)
let this_turn_start_resend_sequence
      ~same_run_retry_authorized
      ~refused_first_atom
      ~this_turn_front
      ~held_front
      ~restore_front
      ~settle_anchor
      ~hold_front
      ~on_this_turn_start
      ~(first : unit -> ('ok, Agent_core.Error.t) result)
      ~(attempt : unit -> ('ok, Agent_core.Error.t) result)
      ()
  : ('ok, Agent_core.Error.t) result
  =
  match first () with
  | Ok _ as ok -> ok
  | Error error as failed ->
    (match
       this_turn_start_step ~authorized:same_run_retry_authorized ~refused_first_atom
         ~this_turn_front ~held_front ~hold_front ~on_this_turn_start error
     with
     | Front_held { before } -> resend_holding ~restore_front ~settle_anchor ~before attempt
     | Front_kept -> failed)
;;

(* What the binding's own store knows of the attempt. The answer can take a
   read of the whole history. *)
let binding_reading (ctx : try_provider_ctx) =
  match ctx.native_binding with
  | None -> Keeper_provider_attempt_effect.No_effect_observed
  | Some binding -> Keeper_direct_native_continuation.binding_effect_observation ~binding
;;

(* The binding is asked last, and only when what the attempt reported permits
   the resend. *)
let may_resend (ctx : try_provider_ctx) what =
  let permits reading =
    Runtime_walk_laws.may_resend what
      { Runtime_walk_laws.callers_own_input =
          (match ctx.request_input with
           | Sessionless _ -> true
           | Keeper_history _ -> false)
        (* No client keeps this conversation: every request carries it. *)
      ; goes_on = false
      ; step_saved =
          not (Keeper_checkpoint_progress.same_run_retry_allowed ctx.checkpoint_progress)
      ; reading
      }
  in
  permits (ctx.effect_reading ()) && permits (binding_reading ctx)
;;

let memory_capacity_retry_sequence ~same_run_retry_authorized
    ~on_memory_capacity_refusal ~on_projection_failure ~attempt () =
  let rec go () = match attempt () with
    | Ok _ as result -> result
    | Error error as failed ->
      if not (is_size_refusal error && same_run_retry_authorized ()) then failed
      else match on_memory_capacity_refusal ~refusal:error with
        | Error _ -> on_projection_failure (); failed
        | Ok Keeper_memory_delivery_reprojection.Unchanged -> failed
        | Ok Reprojected -> go () in
  go ()
;;

let run_try_provider_with_history_recovery
      ~(state : attempt_state)
      ?(on_memory_capacity_refusal = memory_unchanged)
      ?continuation_checkpoint
      (ctx : try_provider_ctx)
      candidate
  =
  (* The carrier step answers a size refusal before memory and history do. *)
  let on_memory_capacity_refusal =
    Keeper_client_tool_outbox.run_carrier_reprojection state.retained_results
      ~then_:on_memory_capacity_refusal in
  match ctx.request_input with
  | Sessionless _ ->
    run_try_provider_attempt ?continuation_checkpoint ~state ctx candidate
  | Keeper_history { continuity; _ } ->
  let checkpoint_after = ref None in
  let success_sample = ref None in
  let attempt_once () =
    let attempt_result, attempt_checkpoint_after, attempt_success_sample =
      run_try_provider_attempt ?continuation_checkpoint ~state ctx candidate
    in
    settle_in_run_answer ctx ~state attempt_result;
    checkpoint_after := attempt_checkpoint_after;
    success_sample := attempt_success_sample;
    attempt_result
  in
  let projection_failed = ref false in
  let same_run_retry_authorized () =
    not !projection_failed && may_resend ctx Runtime_walk_laws.Smaller_request in
  let attempt () = memory_capacity_retry_sequence
    ~same_run_retry_authorized ~on_memory_capacity_refusal
    ~on_projection_failure:(fun () -> projection_failed := true)
    ~attempt:attempt_once () in
  let rungs = history_rungs ctx ~state ~continuity in
  let settle_anchor =
    settle_refusal_anchor ~history_front:ctx.history_front ~keeper_name:ctx.keeper_name
      ~committed:state.compaction_anchor ~pending:state.pending_anchor
  in
  (* The lane's own answer to a size refusal, which depends on where the
     range started; what is left after it is the current turn's demotion. *)
  let range_answer () =
    turn_boundary_resend_sequence
      ~same_run_retry_authorized
      ~refused_range:rungs.refused_range
      ~turn_start_front:rungs.turn_start_front
      ~held_front:ctx.carried_front_after_refusal
      ~restore_front:ctx.restore_carried_front
      ~settle_anchor
      ~hold_front:ctx.hold_carried_front
      ~on_turn_start:rungs.on_turn_start
      ~attempt
      ()
  in
  let demotion_ladder () =
    current_turn_demotion_sequence
      ~same_run_retry_authorized
      ~demotable:rungs.demotable
      ~demote:rungs.demote
      ~first:range_answer
      ~resend:attempt
      ()
  in
  let result =
    this_turn_start_resend_sequence
      ~same_run_retry_authorized
      ~refused_first_atom:rungs.refused_first_atom
      ~this_turn_front:rungs.this_turn_front
      ~held_front:ctx.carried_front_after_refusal
      ~restore_front:ctx.restore_carried_front
      ~settle_anchor
      ~hold_front:ctx.hold_carried_front
      ~on_this_turn_start:rungs.on_this_turn_start
      ~first:demotion_ladder
      ~attempt
      ()
  in
  result, !checkpoint_after, !success_sample
;;

let checkpoint_before_incomplete_response (checkpoint : Agent_core.Checkpoint.t) =
  let assistant (message : Agent_core.Types.message) =
    match message.role with Assistant -> true | User | System | Tool -> false
  in
  Keeper_turn_log_laws.before_rejected assistant checkpoint.messages
  |> Option.map (fun messages -> { checkpoint with messages })
;;

(* Every no-progress rejection the provider stopped at [MaxTokens] cuts the
   checkpoint before the incomplete response. Whether that cut is followed by a
   continuation attempt is a separate question -- see
   [run_try_provider_with_truncation_recovery]. The retry kind is read
   afterwards, by the lane, to decide whether a failed or unreachable
   continuation rotates (no deliverable content) or ends the lane (partial
   content). *)
let max_tokens_truncation_error error =
  match Keeper_internal_error.classify_masc_internal_error error with
  | Some (Keeper_internal_error.Accept_rejected { reason_kind; stop_reason; _ }) ->
    reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
    && stop_reason = Some Agent_core.Types.MaxTokens
  | Some
      ( Keeper_internal_error.Runtime_exhausted _
      | Keeper_internal_error.Resumable_cli_session _
      | Keeper_internal_error.Internal_unhandled_exception _
      | Keeper_internal_error.Internal_bridge_exception _
      | Keeper_internal_error.Internal_contract_rejected _
      | Keeper_internal_error.Incomplete_tool_transcript _
      | Keeper_internal_error.Terminal_effect_failed _
      | Keeper_internal_error.Provider_attempt_effect_fenced _
      | Keeper_internal_error.Tool_correction_lost _
      | Keeper_internal_error.Host_stopped_turn _
      | Keeper_internal_error.Runtime_connection_closed _
      | Keeper_internal_error.Receipt_persistence_failed _
      | Keeper_internal_error.Gate_replay_repair_required _
      | Keeper_internal_error.Provider_paths_waiting _ )
  | None ->
    false
;;

let thinking_was_enabled = function
  | Some false -> false
  | Some true | None -> true
;;

(* What a max-tokens rejection owes the checkpoint. Two things were decided by
   one condition here, and only one of them is about thinking.

   Turning thinking off is the remedy for a budget spent thinking, so it is
   worth a second attempt only when thinking was on and this candidate's wire
   can be told to stop. The second half is not rhetorical: some rows declare a
   thinking control that has no off state, and a categorical effort row whose
   ladder omits the off value cannot spell the disable at all. Which surfaces
   those are is catalog data, recorded in agent_core's
   docs/design/provider-reasoning-dialects.md; the decision here reads the
   typed answer. Attempting the retry on such a row spends the turn on a
   request refused before dispatch, and on a lane with one candidate there is
   nothing to rotate to (#36972).
   Dropping the rejected response is owed either way: accept judged it
   unusable, and a checkpoint that keeps it feeds it back as input on every
   later turn.

   Measured on a live keeper, 2026-09-03, with thinking off throughout: the model
   collapsed into one repeated word, accept rejected it at max_tokens, and
   message_assistant_text climbed 136 KB -> 308 KB over twelve turns, stepping
   30-40 KB on each collapse -- the size of the rejected text. Larger input
   makes the next collapse likelier, so the refused response was financing its
   own repeat.

   Decided without running anything, so the decision is checkable on its own. *)
type truncation_recovery =
  | Recovery_not_applicable
  | Retry_without_thinking of Agent_core.Checkpoint.t
  | Drop_rejected_response of Agent_core.Checkpoint.t

let truncation_recovery ~enable_thinking ~thinking_can_be_disabled ~result ~checkpoint =
  match result, checkpoint with
  | Error error, Some checkpoint when max_tokens_truncation_error error -> (
    match checkpoint_before_incomplete_response checkpoint with
    | None -> Recovery_not_applicable
    | Some cut ->
      if thinking_was_enabled enable_thinking && thinking_can_be_disabled
      then Retry_without_thinking cut
      else Drop_rejected_response cut)
  | Error _, _ | Ok _, _ -> Recovery_not_applicable
;;

(* A cut checkpoint is worth nothing unless the next turn loads it. The agent
   core's sink already persisted the checkpoint that carries the rejected
   response, at [After_assistant_collected]; this write, at the same turn
   count, replaces it. The lane's callers do not persist what this function
   returns: the Error branch drops [checkpoint_after], so the durable state
   would otherwise still hold the refused text. Measured on one measured Keeper,
   2026-09-05: the same 31 KB collapse sat in the checkpoint four times, one
   copy per rejected turn (#33267). *)
let persist_dropped_response
      ~(checkpoint_sink : Agent_core.Agent.checkpoint_sink option)
      ~now
      (cut : Agent_core.Checkpoint.t)
  =
  match checkpoint_sink with
  | None -> Ok ()
  | Some sink ->
    sink
      { Agent_core.Agent.stage = Agent_core.Agent.After_rejected_response_dropped
      ; turn = cut.turn_count
      ; checkpoint = cut
      ; timestamp = now
      }
;;

(* Effort is a thinking modifier: the wires that admit it at all reject the
   pair enable_thinking=false + reasoning_effort
   (backend_anthropic.validate_thinking_controls fails the request), so the
   no-thinking retry below must strip it from the candidate — otherwise the
   retry dies in request validation instead of continuing the turn it was
   meant to rescue. *)
let candidate_without_reasoning_effort
    (candidate : Llm_provider.Provider_config.t) : Llm_provider.Provider_config.t =
  { candidate with Llm_provider.Provider_config.reasoning_effort = None }
;;

(* Asked of the request the retry would actually send, not of an approximation
   of it: the same candidate, effort stripped, thinking off.

   [Complete_common.validate_all] is the admission every request meets on its
   way out ([Complete.complete], [Complete_sync], [Complete_stream] all begin
   there), and it routes the thinking question by provider kind, each kind to
   the rule that actually governs it. A narrower predicate would answer for
   some kinds and guess for the rest: read on its own,
   [thinking_control_request_rejection] calls a row whose thinking control
   lives on a separate capability axis unable to disable, when that wire turns
   thinking off by sending no thinking field at all. *)
let retry_without_thinking_admitted (candidate : Llm_provider.Provider_config.t) =
  let retry_cfg =
    { (candidate_without_reasoning_effort candidate) with
      Llm_provider.Provider_config.enable_thinking = Some false
    ; preserve_thinking = Some false
    }
  in
  Result.is_ok (Llm_provider.Complete_common.validate_all retry_cfg)
;;

let connection_recovery_sequence ~same_run_retry_authorized ~on_reconnect
    ~reconnect ~attempt () =
  match attempt () with
  | (Ok _, _, _) as completed -> completed
  | (Error error, _, _) as failed ->
    let kind =
      match Keeper_turn_driver_try_runtime.core_error_to_http_error error with
      | Some (Llm_provider.Http_client.NetworkError { kind; _ })
        when Llm_provider.Http_client.network_error_kind_loses_connection kind ->
        Some kind
      | Some (Llm_provider.Http_client.NetworkError _)
      (* Nothing was lost with a connection that never opened: the walk moves
         to the next candidate instead. *)
      | Some (Connect_failed _)
      | Some (HttpError _ | TimeoutError _ | AcceptRejected _ | ProviderTerminal _
             | ProviderFailure _)
      | None -> None
    in
    (match kind with
     | Some kind when same_run_retry_authorized () ->
       on_reconnect kind;
       reconnect ()
     | Some _ | None -> failed)
;;

let run_try_provider_with_truncation_recovery
      ?on_reconnect_admission
      ?on_memory_capacity_refusal
      ?continuation_checkpoint
      (ctx : try_provider_ctx)
      candidate
  =
  (* One state for the run, the continuation below included ([attempt_state]). *)
  let state = new_attempt_state ctx in
  let answer_started = ref false in
  let attempt_ctx = {ctx with on_event = Option.map (fun observe event ->
    if Agent_core.Types.sse_event_starts_answer event then answer_started := true;
    observe event) ctx.on_event} in
  let attempt () =
    run_try_provider_with_history_recovery ~state ?on_memory_capacity_refusal
      ?continuation_checkpoint attempt_ctx candidate
  in
  let first_result, checkpoint_after, success_sample =
    match ctx.input_runtime with
    | Some { Runtime_instance.execution = Agent_core _; _ } ->
      connection_recovery_sequence
        ~same_run_retry_authorized:(fun () ->
          not !answer_started && may_resend ctx Runtime_walk_laws.Same_request)
        ~on_reconnect:(fun kind ->
          emit_runtime_manifest ctx ~status:"provider_connection_reconnect"
            ~decision:(`Assoc
              [ "network_error_kind", `String (Llm_provider.Http_client.network_error_kind_to_string kind)
              ; "connection_reuse", `String "disabled"
              ])
            Keeper_runtime_manifest.Provider_lane_resolved)
        ~reconnect:(fun () ->
          let admitted = match on_reconnect_admission with
            | None -> Ok ()
            | Some recheck -> recheck () in
          match admitted with
          | Ok () -> Llm_provider.Http_client.with_new_connections attempt
          | Error error -> Error error,None,None)
        ~attempt ()
    | Some { Runtime_instance.execution =
        (Codex_app_server _ | Claude_code _ | Acp _); _ }
    | None -> attempt ()
  in
  let thinking_can_be_disabled = retry_without_thinking_admitted candidate in
  match
    truncation_recovery
      ~enable_thinking:ctx.enable_thinking
      ~thinking_can_be_disabled
      ~result:first_result
      ~checkpoint:checkpoint_after
  with
  | Recovery_not_applicable -> first_result, checkpoint_after, success_sample
  (* Asked last: the answer can take a read of the whole history. *)
  | (Retry_without_thinking _ | Drop_rejected_response _)
    when not (Keeper_provider_attempt_effect.allows_same_turn_retry (binding_reading ctx)) ->
    first_result, checkpoint_after, success_sample
  | Retry_without_thinking continuation_checkpoint ->
    let cut = match ctx.native_binding with
      | None -> Ok None
      | Some binding ->
        Keeper_direct_native_continuation.authorize_incomplete_response_cut
          ~binding ~front:ctx.history_front ~checkpoint:continuation_checkpoint ()
        |> Result.map Option.some in
    (match cut with
     | Error detail ->
       Log.Keeper.warn ~keeper_name:ctx.keeper_name
         "the answer cut at max_tokens is not asked again without thinking: %s" detail;
       first_result, checkpoint_after, success_sample
     | Ok native_retired_history_cut ->
    emit_runtime_manifest ctx
      ~status:"max_tokens_continuation"
      ~decision:
        (`Assoc
          [ "continuation", `String "post_tool_checkpoint"
          ; "thinking", `String "disabled"
          ])
      Keeper_runtime_manifest.Provider_lane_resolved;
    run_try_provider_attempt ~state
      ~continuation_checkpoint
      { ctx with enable_thinking = Some false; preserve_thinking = Some false;
                 native_retired_history_cut }
      (candidate_without_reasoning_effort candidate))
  | Drop_rejected_response cut ->
    let persisted =
      persist_dropped_response
        ~checkpoint_sink:ctx.checkpoint_sink
        ~now:(Unix.gettimeofday ())
        cut
    in
    (match persisted with
     | Ok () -> ()
     | Error reason ->
       Log.Keeper.warn
         ~keeper_name:ctx.keeper_name
         "rejected response could not be dropped from the checkpoint and returns as \
          input next turn: %s"
         reason);
    emit_runtime_manifest ctx
      ~status:"max_tokens_rejected_response_dropped"
      ~decision:
        (`Assoc
          ([ "continuation", `String "none"
           ; ( "thinking"
             , `String
                 (if thinking_can_be_disabled
                  then "already_disabled"
                  else "cannot_be_disabled") )
           ; ( "checkpoint_write"
             , `String
                 (match persisted with
                  | Ok () -> "installed"
                  | Error _ -> "refused") )
           ]
           @
           match persisted with
           | Ok () -> []
           | Error reason -> [ "refusal", `String reason ]))
      Keeper_runtime_manifest.Provider_lane_resolved;
    first_result, Some cut, success_sample
;;

module For_testing = struct
  let observe_provider_lease = observe_provider_lease
  let apply_accept = apply_accept
  let checkpoint_before_incomplete_response = checkpoint_before_incomplete_response
  let max_tokens_truncation_error = max_tokens_truncation_error

  type nonrec truncation_recovery = truncation_recovery =
    | Recovery_not_applicable
    | Retry_without_thinking of Agent_core.Checkpoint.t
    | Drop_rejected_response of Agent_core.Checkpoint.t

  let truncation_recovery = truncation_recovery
  let persist_dropped_response = persist_dropped_response
  let candidate_without_reasoning_effort = candidate_without_reasoning_effort
  let retry_without_thinking_admitted = retry_without_thinking_admitted
  let memoize_message_measurement = memoize_message_measurement
  let memoize_wire_message = memoize_wire_message
  let message_measurement_hash = Keeper_message_wire_value.hash
  let aged_result_min_bytes = aged_result_min_bytes
  type nonrec in_turn_overflow_demotion = in_turn_overflow_demotion =
    | No_in_turn_demotion
    | Demote_closed_current_turn_tools of { refused_atom_count : int }
    | Demote_and_preview_closed_current_turn_tools of { refused_atom_count : int }

  let compaction_bytes_of_tokens = compaction_bytes_of_tokens
  let prepare_refusal_anchor = prepare_refusal_anchor ~history_front:Keeper_turn_history.starts_whole
  let settle_refusal_anchor = settle_refusal_anchor
  let droppable_current_turn_tool_atoms = droppable_current_turn_tool_atoms
  (* The suites compose whole histories, which start at message 0. *)
  let compose_carried_model_input = compose_carried_model_input ~first_message:0
  let request_view = request_view ~first_message:0
  let current_turn_demotion = current_turn_demotion
  let offload_model_input_cpu = offload_model_input_cpu
end
