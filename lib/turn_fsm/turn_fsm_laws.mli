
val negb : bool -> bool



module Nat :
 sig
 end

type cancel_reason =
| Cr_supervisor_stop
| Cr_external
| Cr_provider_timeout
| Cr_input_required

type failure_kind =
| Fk_runtime_unavailable
| Fk_provider_error
| Fk_receipt_lost
| Fk_runtime_error
| Fk_unexpected_exception

type state_class =
| Sc_idle
| Sc_active
| Sc_terminal

type turn_state =
| Ts_idle
| Ts_phase_gating
| Ts_runtime_routing
| Ts_awaiting_provider
| Ts_streaming
| Ts_awaiting_tool_result
| Ts_completing
| Ts_done
| Ts_failed of failure_kind
| Ts_cancelled of cancel_reason

type transition_action =
| Act_start_turn
| Act_phase_gate_skip
| Act_phase_gate_ok
| Act_runtime_routed
| Act_runtime_unavailable
| Act_provider_responded
| Act_provider_timeout
| Act_stream_yields_tool
| Act_tool_returned
| Act_tool_timeout
| Act_stream_complete
| Act_finish_turn
| Act_receipt_lost
| Act_provider_error
| Act_generic_fail
| Act_supervisor_requests_stop
| Act_honor_stop_signal
| Act_terminal_stutter
| Act_external_cancel
| Act_input_required

type ctx_opt =
| Ctx_omitted
| Ctx_present of bool * bool

val all_transition_actions : transition_action list

val cancel_reason_eqb : cancel_reason -> cancel_reason -> bool

val failure_kind_eqb : failure_kind -> failure_kind -> bool

val state_class_of : turn_state -> state_class

val is_idle : turn_state -> bool

val is_active : turn_state -> bool

val is_terminal : turn_state -> bool

val not_stop_before : ctx_opt -> bool

val supervisor_stop_allowed : ctx_opt -> bool

val honor_stop_allowed : ctx_opt -> bool

val stop_unchanged : ctx_opt -> bool

val classify_transition :
  ctx_opt -> turn_state -> turn_state -> transition_action option

module ToolBus :
 sig
  type event =
  | Called
  | Completed

  type edge =
  | Enter_awaiting
  | Leave_awaiting

  val advance : int -> event -> int * edge option

  val correlate : int -> event -> int * event option

  val waiting : int -> bool

  type coverage = { pending_calls : int; dropped_events : int;
                    orphan_return : bool }

  val pending_calls : coverage -> int

  val dropped_events : coverage -> int

  val orphan_return : coverage -> bool

  val complete : coverage -> bool
 end

module Finish :
 sig
  type ('a, 'r) evidence =
  | Preparing
  | Driver of 'a option
  | Recorded of 'r

  type ('a, 'r) notice =
  | Enter
  | Attempt of 'a
  | Publish of 'r
  | Close

  type ('a, 'r) state = ('a, 'r) evidence option

  val advance :
    ('a1, 'a2) state -> ('a1, 'a2) notice -> ('a1, 'a2) state * ('a1, 'a2)
    state

  val settle :
    ('a3 -> 'a2) -> ('a1, 'a2) result -> (unit, 'a3) result -> ('a1, 'a2)
    result

  val succeeded : ('a1, 'a2) result -> bool

  val may_retire : ('a1, 'a2) result -> ('a1, 'a2) result -> bool
 end

module Lane :
 sig
  val observe : int option -> int -> int option

  val facts : bool -> int option -> int * bool
 end
