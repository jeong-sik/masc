(* Pure Turn FSM — the agent turn-cycle state machine, independent of Keeper.

   Carved out of lib/keeper/keeper_turn_fsm.ml so the FSM (states + transition
   matrix) is a neutral library that Keeper *uses*, not a module fused into the
   keeper. The keeper-side glue (telemetry/audit/metrics emission) stays in
   lib/keeper/keeper_turn_fsm.ml, which `include`s this module + supplies an
   [emit_transition] over it.

   Dependency direction: Keeper -> Turn, never the reverse. This module has zero
   Keeper_* references. The implementation uses the standard library and ppx_tla.

   Formal contract: specs/keeper-turn-fsm/KeeperTurnFSM.tla. The [@tla.*] /
   [@@deriving tla] / [@@fsm_guard] annotations bind each state and the
   transition matrix to that spec, so this library can be tlc-checked
   independently of the driver. *)

type cancel_reason =
  | Cancelled_supervisor_stop
  | Cancelled_external
  | Cancelled_provider_timeout
  | Cancelled_input_required

type failure_reason =
  | Failure_runtime_unavailable of {
      base : string;
      resolved : string option;
    }
  | Failure_provider_error of { kind : string; detail : string }
  | Failure_receipt_lost of {
      primary_error : string;
      fallback_path : string option;
    }
  | Failure_runtime_error of string
  | Failure_unexpected_exception of {
      exn : string;
      backtrace : string option;
    }

type _ turn_state =
  | Idle : [`Idle] turn_state [@tla.idle]
  | Phase_gating : [`Phase_gating] turn_state [@tla.active]
  | Runtime_routing : [`Runtime_routing] turn_state [@tla.active]
  | Awaiting_provider : [`Awaiting_provider] turn_state [@tla.active]
  | Streaming : [`Streaming] turn_state [@tla.active]
  | Awaiting_tool_result : [`Awaiting_tool_result] turn_state [@tla.symbol "awaiting_tool"] [@tla.active]
  | Completing : [`Completing] turn_state [@tla.active]
  | Done : [`Done] turn_state [@tla.terminal]
  | Failed : failure_reason -> [`Failed] turn_state [@tla.terminal]
  | Cancelled : cancel_reason -> [`Cancelled] turn_state [@tla.terminal]

module Tla_symbol = struct
  type t =
    | Idle [@tla.idle]
    | Phase_gating [@tla.active]
    | Runtime_routing [@tla.active]
    | Awaiting_provider [@tla.active]
    | Streaming [@tla.active]
    | Awaiting_tool_result [@tla.symbol "awaiting_tool"] [@tla.active]
    | Completing [@tla.active]
    | Done [@tla.terminal]
    | Failed of failure_reason [@tla.terminal]
    | Cancelled of cancel_reason [@tla.terminal]
  [@@deriving tla]
end

let tla_symbol_variant : type a. a turn_state -> Tla_symbol.t = function
  | Idle -> Tla_symbol.Idle
  | Phase_gating -> Tla_symbol.Phase_gating
  | Runtime_routing -> Tla_symbol.Runtime_routing
  | Awaiting_provider -> Tla_symbol.Awaiting_provider
  | Streaming -> Tla_symbol.Streaming
  | Awaiting_tool_result -> Tla_symbol.Awaiting_tool_result
  | Completing -> Tla_symbol.Completing
  | Done -> Tla_symbol.Done
  | Failed reason -> Tla_symbol.Failed reason
  | Cancelled reason -> Tla_symbol.Cancelled reason

let to_tla_symbol state = Tla_symbol.to_tla_symbol (tla_symbol_variant state)

let all_symbols = Tla_symbol.all_symbols
let active_symbols = Tla_symbol.active_symbols
let terminal_symbols = Tla_symbol.terminal_symbols
let idle_symbols = Tla_symbol.idle_symbols

module Laws = Turn_fsm_laws

let cancel_reason_to_laws = function
  | Cancelled_supervisor_stop -> Laws.Cr_supervisor_stop
  | Cancelled_external -> Laws.Cr_external
  | Cancelled_provider_timeout -> Laws.Cr_provider_timeout
  | Cancelled_input_required -> Laws.Cr_input_required

let failure_reason_to_laws = function
  | Failure_runtime_unavailable _ -> Laws.Fk_runtime_unavailable
  | Failure_provider_error _ -> Laws.Fk_provider_error
  | Failure_receipt_lost _ -> Laws.Fk_receipt_lost
  | Failure_runtime_error _ -> Laws.Fk_runtime_error
  | Failure_unexpected_exception _ -> Laws.Fk_unexpected_exception

let state_to_laws : type a. a turn_state -> Laws.turn_state = function
  | Idle -> Laws.Ts_idle
  | Phase_gating -> Laws.Ts_phase_gating
  | Runtime_routing -> Laws.Ts_runtime_routing
  | Awaiting_provider -> Laws.Ts_awaiting_provider
  | Streaming -> Laws.Ts_streaming
  | Awaiting_tool_result -> Laws.Ts_awaiting_tool_result
  | Completing -> Laws.Ts_completing
  | Done -> Laws.Ts_done
  | Failed reason -> Laws.Ts_failed (failure_reason_to_laws reason)
  | Cancelled reason -> Laws.Ts_cancelled (cancel_reason_to_laws reason)

let is_active state = Laws.is_active (state_to_laws state)
let is_terminal state = Laws.is_terminal (state_to_laws state)
let is_idle state = Laws.is_idle (state_to_laws state)

(* Verify once at module load that [ppx_tla] [@tla.idle]/[@tla.active]/
   [@tla.terminal] constructor classifications match [Turn_fsm_laws] across
   every [turn_state] constructor shape. *)
let () =
  let check_class : type a. a turn_state -> unit =
   fun state ->
    let tla = tla_symbol_variant state in
    assert (Bool.equal (is_idle state) (Tla_symbol.is_idle tla));
    assert (Bool.equal (is_active state) (Tla_symbol.is_active tla));
    assert (Bool.equal (is_terminal state) (Tla_symbol.is_terminal tla))
  in
  check_class Idle;
  check_class Phase_gating;
  check_class Runtime_routing;
  check_class Awaiting_provider;
  check_class Streaming;
  check_class Awaiting_tool_result;
  check_class Completing;
  check_class Done;
  check_class (Failed (Failure_runtime_error ""));
  check_class (Cancelled Cancelled_supervisor_stop)

let cancel_reason_label = function
  | Cancelled_supervisor_stop -> "supervisor_stop"
  | Cancelled_external -> "external_cancel"
  | Cancelled_provider_timeout -> "provider_timeout"
  | Cancelled_input_required -> "input_required"

let failure_reason_label = function
  | Failure_runtime_unavailable _ -> "runtime_unavailable"
  | Failure_provider_error _ -> "provider_error"
  | Failure_receipt_lost _ -> "receipt_lost"
  | Failure_runtime_error _ -> "runtime_error"
  | Failure_unexpected_exception _ -> "unexpected_exception"

let turn_state_label : type a. a turn_state -> string = function
  | Failed reason ->
      to_tla_symbol (Failed reason) ^ ":" ^ failure_reason_label reason
  | Cancelled reason ->
      to_tla_symbol (Cancelled reason) ^ ":" ^ cancel_reason_label reason
  | Idle -> to_tla_symbol Idle
  | Phase_gating -> to_tla_symbol Phase_gating
  | Runtime_routing -> to_tla_symbol Runtime_routing
  | Awaiting_provider -> to_tla_symbol Awaiting_provider
  | Streaming -> to_tla_symbol Streaming
  | Awaiting_tool_result -> to_tla_symbol Awaiting_tool_result
  | Completing -> to_tla_symbol Completing
  | Done -> to_tla_symbol Done

let pp_failure_reason fmt = function
  | Failure_runtime_unavailable { base; resolved } ->
      let resolved = match resolved with Some value -> value | None -> "-" in
      Format.pp_print_string fmt
        (Printf.sprintf "runtime_unavailable(base=%s,resolved=%s)"
           base
           resolved)
  | Failure_provider_error { kind; detail } ->
      Format.pp_print_string fmt
        (Printf.sprintf "provider_error(kind=%s,detail=%s)" kind detail)
  | Failure_receipt_lost { primary_error; fallback_path } ->
      let fallback_path =
        match fallback_path with Some value -> value | None -> "-"
      in
      Format.pp_print_string fmt
        (Printf.sprintf "receipt_lost(err=%s,fallback=%s)"
           primary_error
           fallback_path)
  | Failure_runtime_error msg ->
      Format.pp_print_string fmt (Printf.sprintf "runtime_error(%s)" msg)
  | Failure_unexpected_exception { exn; _ } ->
      Format.pp_print_string fmt (Printf.sprintf "unexpected_exception(%s)" exn)

type transition_action =
  | StartTurn
  | PhaseGateSkip
  | PhaseGateOk
  | RuntimeRouted
  | RuntimeUnavailable
  | ProviderResponded
  | ProviderTimeout
  | StreamYieldsTool
  | ToolReturned
  | ToolTimeout
  | StreamComplete
  | FinishTurn
  | ReceiptLost
  | ProviderError
  | GenericFail
  | SupervisorRequestsStop
  | HonorStopSignal
  | TerminalStutter

let action_of_laws = function
  | Laws.Act_start_turn -> StartTurn
  | Laws.Act_phase_gate_skip -> PhaseGateSkip
  | Laws.Act_phase_gate_ok -> PhaseGateOk
  | Laws.Act_runtime_routed -> RuntimeRouted
  | Laws.Act_runtime_unavailable -> RuntimeUnavailable
  | Laws.Act_provider_responded -> ProviderResponded
  | Laws.Act_provider_timeout -> ProviderTimeout
  | Laws.Act_stream_yields_tool -> StreamYieldsTool
  | Laws.Act_tool_returned -> ToolReturned
  | Laws.Act_tool_timeout -> ToolTimeout
  | Laws.Act_stream_complete -> StreamComplete
  | Laws.Act_finish_turn -> FinishTurn
  | Laws.Act_receipt_lost -> ReceiptLost
  | Laws.Act_provider_error -> ProviderError
  | Laws.Act_generic_fail -> GenericFail
  | Laws.Act_supervisor_requests_stop -> SupervisorRequestsStop
  | Laws.Act_honor_stop_signal -> HonorStopSignal
  | Laws.Act_terminal_stutter -> TerminalStutter

(* Every constructor above, sourced from the proved Rocq enumeration
   [Turn_fsm_laws.all_transition_actions]. [transition_action_label] is
   exhaustive, so a new constructor fails to compile there first. *)
let all_transition_actions =
  List.map action_of_laws Laws.all_transition_actions

let transition_action_label = function
  | StartTurn -> "StartTurn"
  | PhaseGateSkip -> "PhaseGateSkip"
  | PhaseGateOk -> "PhaseGateOk"
  | RuntimeRouted -> "RuntimeRouted"
  | RuntimeUnavailable -> "RuntimeUnavailable"
  | ProviderResponded -> "ProviderResponded"
  | ProviderTimeout -> "ProviderTimeout"
  | StreamYieldsTool -> "StreamYieldsTool"
  | ToolReturned -> "ToolReturned"
  | ToolTimeout -> "ToolTimeout"
  | StreamComplete -> "StreamComplete"
  | FinishTurn -> "FinishTurn"
  | ReceiptLost -> "ReceiptLost"
  | ProviderError -> "ProviderError"
  | GenericFail -> "GenericFail"
  | SupervisorRequestsStop -> "SupervisorRequestsStop"
  | HonorStopSignal -> "HonorStopSignal"
  | TerminalStutter -> "TerminalStutter"

type transition_context = {
  stop_signaled_before : bool;
  stop_signaled_after : bool;
}

type any_state = Any : _ turn_state -> any_state

let any_state_tla_symbol (Any s) = to_tla_symbol s

type transition_violation = {
  from_state : any_state;
  to_state : any_state;
}

let transition_violation_reason = "not_in_keeper_turn_fsm_next"

let ctx_to_laws = function
  | None -> Laws.Ctx_omitted
  | Some { stop_signaled_before; stop_signaled_after } ->
      Laws.Ctx_present (stop_signaled_before, stop_signaled_after)

let classify_transition ?ctx ~(from_state: _ turn_state) ~(to_state: _ turn_state) () =
  match
    Laws.classify_transition
      (ctx_to_laws ctx)
      (state_to_laws from_state)
      (state_to_laws to_state)
  with
  | Some act -> Some (action_of_laws act)
  | None -> None

let assert_transition_allowed ?ctx ~(from_state: _ turn_state) ~(to_state: _ turn_state) () =
  match classify_transition ?ctx ~from_state ~to_state () with
  | Some action -> Ok action
  | None ->
      Error { from_state = Any from_state; to_state = Any to_state }
