(* Keeper-side shim over the pure Turn FSM ([Turn_fsm], library masc_turn).

   The pure state machine — states, reasons, the [classify_transition] matrix,
   labels and audit symbols — lives in [Turn_fsm] (lib/turn_fsm/), which has zero
   Keeper_* dependencies. This module [include]s it and adds the keeper-coupled
   tail:
     - [guard_transition] / [emit_transition]: telemetry
       / audit / metrics emission (Log.Keeper, Keeper_transition_audit,
       Otel_metric_store + Keeper_metrics, Keeper_fsm_guard_runtime).

   All existing [Keeper_turn_fsm.X] call sites resolve unchanged: pure surface
   via the [include], glue via the local definitions below. Dependency
   direction is Keeper -> Turn. *)

include Turn_fsm

let guard_transition ?ctx ~keeper_name ~turn_id ~from_state ~to_state () =
  match assert_transition_allowed ?ctx ~from_state ~to_state () with
  | Ok action -> action
  | Error violation ->
      let from_symbol = any_state_symbol violation.from_state in
      let to_symbol = any_state_symbol violation.to_state in
      (* Log first: [wrap_unit] catches the raised exception only to
         bump the Otel_metric_store counter, then re-raises. Anything
         sequenced after [wrap_unit] would never run, so the
         diagnostic warn has to precede it for operators to see
         *which* transition violated. *)
      Log.Keeper.emit
        Log.Warn
        ~keeper_name
        ~turn_id
        ~category:Log.Fsm
        ~details:
          (`Assoc
            [ "from_state", `String from_symbol
            ; "to_state", `String to_symbol
            ; "reason", `String transition_violation_reason
            ])
        (Printf.sprintf
           "[fsm:transition:violation] %s -> %s (%s)"
           from_symbol
           to_symbol
           transition_violation_reason);
      let stage = from_symbol ^ "->" ^ to_symbol in
      (* [Invalid_argument] (not [assert false]) carries an explicit
         message into the re-raise backtrace.  Operators reading a
         crash dump or test failure see the violating transition +
         reason without having to cross-reference the WARN line by
         keeper/turn id.  See [keeper_fsm_guard_runtime.mli] for the
         "any escaping exception is the spec-violation channel"
         contract that lets this be a plain exception rather than
         the typed [Turn_phase_transition_violation]
         (naming the typed exception here would form a module
         dependency cycle). *)
      let detail =
        Printf.sprintf
          "fsm:transition:violation keeper=%s turn=%d from=%s to=%s \
           reason=%s"
          keeper_name turn_id from_symbol to_symbol
          transition_violation_reason
      in
      Keeper_fsm_guard_runtime.wrap_unit
        ~action:"KeeperTurnFSM.Next"
        ~stage
        (fun () -> invalid_arg detail);
      invalid_arg detail

(* Duration between accepted transitions on the same Keeper. A timestamp is
   sampled once. A later commit can already have recorded a newer sample. *)
module StringMap = Set_util.StringMap

let last_transition_at : Mtime.t StringMap.t Atomic.t = Atomic.make StringMap.empty

let advance_phase_clock ~keeper_name =
  let now = Mtime_clock.now () in
  Lockfree_atomic.update_with_commit last_transition_at (fun times ->
    match StringMap.find_opt keeper_name times with
    | None ->
      { next_state = StringMap.add keeper_name now times; result = None }
    | Some previous when Mtime.is_later previous ~than:now ->
      { next_state = times; result = Some Mtime.Span.zero }
    | Some previous ->
      { next_state = StringMap.add keeper_name now times; result = Some (Mtime.span previous now) })
;;

let emit_transition ?ctx ~keeper_name ~turn_id ?prev state =
  let prev_label =
    match prev with
    | Some s -> turn_state_label s
    | None -> "-"
  in
  let state_label = turn_state_label state in
  (* [guard_transition] calls [assert_transition_allowed], which classifies the
     transition once and raises on any unpermitted (from, to) pair. Returning
     the classified [transition_action] directly avoids a second
     [classify_transition] pass and the unreachable [None, Some _] fallback. *)
  let action_label =
    match prev with
    | Some from_state ->
        Keeper_transition_audit.Fsm_action
          (guard_transition ?ctx ~keeper_name ~turn_id ~from_state ~to_state:state ())
    | None -> Keeper_transition_audit.Fsm_initial
  in
  (match advance_phase_clock ~keeper_name, prev with
   | Some span, Some _ ->
     Otel_metric_store.observe_histogram
       Keeper_metrics.(to_string TurnPhaseDuration)
       ~labels:[ "keeper", keeper_name; "from", prev_label ]
       (Mtime.Span.to_float_ns span *. 1e-9)
   | None, _ | Some _, None -> ());
  let stop_signaled_before, stop_signaled_after =
    match ctx with
    | Some c -> Some c.stop_signaled_before, Some c.stop_signaled_after
    | None -> None, None
  in
  let transition : Keeper_transition_audit.turn_fsm_transition_record =
    { turn_fsm_turn_id = turn_id
    ; turn_fsm_prev_state = prev_label
    ; turn_fsm_new_state = state_label
    ; turn_fsm_action = action_label
    ; turn_fsm_stop_signaled_before = stop_signaled_before
    ; turn_fsm_stop_signaled_after = stop_signaled_after
    ; turn_fsm_wall_clock_at = Unix.gettimeofday ()
    }
  in
  (* No log line for an ordinary transition. The record itself is kept: the
     next line writes it to the transition-audit store, and the OTel counter
     below carries the same (from, to, action) for rates. The INFO line was a
     third copy of both, and it spent the operator log on internal
     state-machine vocabulary -- an operator reading
     "streaming -> failed:provider_error action=ProviderError" learns nothing
     the keeper's own failure line does not already say, and a busy keeper
     emits one per transition. Violations and unclassified transitions still
     log above: those are defects, not traffic. *)
  Keeper_transition_audit.record_turn_fsm_transition
    ~keeper_name
    transition;
  Otel_metric_store.inc_counter Keeper_metrics.(to_string TurnFsmTransitions)
    ~labels:
      [ ("from", prev_label);
        ("to", state_label);
        ("action", Keeper_transition_audit.fsm_action_to_string action_label);
        ("keeper", keeper_name);
      ]
    ()

type interruption = Operator | Shutdown | Cooperative

let interruption exn =
  if Keeper_operator_interrupt.is_operator_interrupt exn then Some Operator
  else if Keeper_owner_signals.is_owner_cancel_reason exn then Some Shutdown
  else match exn with Eio.Cancel.Cancelled _ -> Some Cooperative | _ -> None
;;

type stop = Supervisor | External | Input_request

let stop_of_interruption ~stopped = function
  | Operator -> External
  | Shutdown -> Supervisor
  | Cooperative -> if stopped () then Supervisor else External
;;

let emit_stop ~keeper_name ~turn_id ~pending stop =
  let from_state : type a. a turn_state -> unit = fun prev ->
    let reason =
      match stop with
      | Supervisor ->
        emit_transition ~keeper_name ~turn_id ~prev prev;
        Cancelled_supervisor_stop
      | External -> Cancelled_external
      | Input_request -> Cancelled_input_required
    in
    emit_transition ~keeper_name ~turn_id ~prev (Cancelled reason)
  in
  if Turn_fsm_laws.ToolBus.waiting pending
  then from_state Awaiting_tool_result
  else from_state Streaming
;;

let emit_success ~keeper_name ~turn_id ~pending =
  if Turn_fsm_laws.ToolBus.waiting pending then
    Log.Keeper.warn ~keeper_name
      "turn %d completed with %d unpaired tool calls in the audit" turn_id pending
  else (
    emit_transition ~keeper_name ~turn_id ~prev:Streaming Completing;
    emit_transition ~keeper_name ~turn_id ~prev:Completing Done)
;;
