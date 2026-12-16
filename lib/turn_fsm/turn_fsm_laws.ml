
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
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

(** val all_transition_actions : transition_action list **)

let all_transition_actions =
  Act_start_turn :: (Act_phase_gate_skip :: (Act_phase_gate_ok :: (Act_runtime_routed :: (Act_runtime_unavailable :: (Act_provider_responded :: (Act_provider_timeout :: (Act_stream_yields_tool :: (Act_tool_returned :: (Act_tool_timeout :: (Act_stream_complete :: (Act_finish_turn :: (Act_receipt_lost :: (Act_provider_error :: (Act_generic_fail :: (Act_supervisor_requests_stop :: (Act_honor_stop_signal :: (Act_terminal_stutter :: (Act_external_cancel :: (Act_input_required :: [])))))))))))))))))))

(** val cancel_reason_eqb : cancel_reason -> cancel_reason -> bool **)

let cancel_reason_eqb a b =
  match a with
  | Cr_supervisor_stop ->
    (match b with
     | Cr_supervisor_stop -> true
     | Cr_external -> false
     | Cr_provider_timeout -> false
     | Cr_input_required -> false)
  | Cr_external ->
    (match b with
     | Cr_supervisor_stop -> false
     | Cr_external -> true
     | Cr_provider_timeout -> false
     | Cr_input_required -> false)
  | Cr_provider_timeout ->
    (match b with
     | Cr_supervisor_stop -> false
     | Cr_external -> false
     | Cr_provider_timeout -> true
     | Cr_input_required -> false)
  | Cr_input_required ->
    (match b with
     | Cr_supervisor_stop -> false
     | Cr_external -> false
     | Cr_provider_timeout -> false
     | Cr_input_required -> true)

(** val failure_kind_eqb : failure_kind -> failure_kind -> bool **)

let failure_kind_eqb a b =
  match a with
  | Fk_runtime_unavailable ->
    (match b with
     | Fk_runtime_unavailable -> true
     | Fk_provider_error -> false
     | Fk_receipt_lost -> false
     | Fk_runtime_error -> false
     | Fk_unexpected_exception -> false)
  | Fk_provider_error ->
    (match b with
     | Fk_runtime_unavailable -> false
     | Fk_provider_error -> true
     | Fk_receipt_lost -> false
     | Fk_runtime_error -> false
     | Fk_unexpected_exception -> false)
  | Fk_receipt_lost ->
    (match b with
     | Fk_runtime_unavailable -> false
     | Fk_provider_error -> false
     | Fk_receipt_lost -> true
     | Fk_runtime_error -> false
     | Fk_unexpected_exception -> false)
  | Fk_runtime_error ->
    (match b with
     | Fk_runtime_unavailable -> false
     | Fk_provider_error -> false
     | Fk_receipt_lost -> false
     | Fk_runtime_error -> true
     | Fk_unexpected_exception -> false)
  | Fk_unexpected_exception ->
    (match b with
     | Fk_runtime_unavailable -> false
     | Fk_provider_error -> false
     | Fk_receipt_lost -> false
     | Fk_runtime_error -> false
     | Fk_unexpected_exception -> true)

(** val state_class_of : turn_state -> state_class **)

let state_class_of = function
| Ts_idle -> Sc_idle
| Ts_phase_gating -> Sc_active
| Ts_runtime_routing -> Sc_active
| Ts_awaiting_provider -> Sc_active
| Ts_streaming -> Sc_active
| Ts_awaiting_tool_result -> Sc_active
| Ts_completing -> Sc_active
| Ts_done -> Sc_terminal
| Ts_failed _ -> Sc_terminal
| Ts_cancelled _ -> Sc_terminal

(** val is_idle : turn_state -> bool **)

let is_idle s =
  match state_class_of s with
  | Sc_idle -> true
  | Sc_active -> false
  | Sc_terminal -> false

(** val is_active : turn_state -> bool **)

let is_active s =
  match state_class_of s with
  | Sc_idle -> false
  | Sc_active -> true
  | Sc_terminal -> false

(** val is_terminal : turn_state -> bool **)

let is_terminal s =
  match state_class_of s with
  | Sc_idle -> false
  | Sc_active -> false
  | Sc_terminal -> true

(** val not_stop_before : ctx_opt -> bool **)

let not_stop_before = function
| Ctx_omitted -> true
| Ctx_present (before, _) -> if before then false else true

(** val supervisor_stop_allowed : ctx_opt -> bool **)

let supervisor_stop_allowed = function
| Ctx_omitted -> true
| Ctx_present (before, after) -> if before then false else after

(** val honor_stop_allowed : ctx_opt -> bool **)

let honor_stop_allowed = function
| Ctx_omitted -> true
| Ctx_present (before, _) -> before

(** val stop_unchanged : ctx_opt -> bool **)

let stop_unchanged = function
| Ctx_omitted -> true
| Ctx_present (before, after) ->
  if before then after else if after then false else true

(** val classify_transition :
    ctx_opt -> turn_state -> turn_state -> transition_action option **)

let classify_transition ctx from_s to_s =
  match from_s with
  | Ts_idle ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating ->
       if not_stop_before ctx then Some Act_start_turn else None
     | Ts_runtime_routing -> None
     | Ts_awaiting_provider -> None
     | Ts_streaming -> None
     | Ts_awaiting_tool_result -> None
     | Ts_completing -> None
     | Ts_done -> None
     | Ts_failed _ -> None
     | Ts_cancelled _ -> None)
  | Ts_phase_gating ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating ->
       if supervisor_stop_allowed ctx
       then Some Act_supervisor_requests_stop
       else None
     | Ts_runtime_routing ->
       if not_stop_before ctx then Some Act_phase_gate_ok else None
     | Ts_awaiting_provider -> None
     | Ts_streaming -> None
     | Ts_awaiting_tool_result -> None
     | Ts_completing -> None
     | Ts_done ->
       if not_stop_before ctx then Some Act_phase_gate_skip else None
     | Ts_failed _ -> Some Act_generic_fail
     | Ts_cancelled _ ->
       if honor_stop_allowed ctx then Some Act_honor_stop_signal else None)
  | Ts_runtime_routing ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating -> None
     | Ts_runtime_routing ->
       if supervisor_stop_allowed ctx
       then Some Act_supervisor_requests_stop
       else None
     | Ts_awaiting_provider ->
       if not_stop_before ctx then Some Act_runtime_routed else None
     | Ts_streaming -> None
     | Ts_awaiting_tool_result -> None
     | Ts_completing -> None
     | Ts_done -> None
     | Ts_failed fk ->
       (match fk with
        | Fk_runtime_unavailable ->
          if not_stop_before ctx
          then Some Act_runtime_unavailable
          else Some Act_generic_fail
        | Fk_provider_error ->
          if not_stop_before ctx
          then Some Act_provider_error
          else Some Act_generic_fail
        | Fk_receipt_lost -> Some Act_generic_fail
        | Fk_runtime_error -> Some Act_generic_fail
        | Fk_unexpected_exception -> Some Act_generic_fail)
     | Ts_cancelled _ ->
       if honor_stop_allowed ctx then Some Act_honor_stop_signal else None)
  | Ts_awaiting_provider ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating -> None
     | Ts_runtime_routing -> None
     | Ts_awaiting_provider ->
       if supervisor_stop_allowed ctx
       then Some Act_supervisor_requests_stop
       else None
     | Ts_streaming ->
       if not_stop_before ctx then Some Act_provider_responded else None
     | Ts_awaiting_tool_result -> None
     | Ts_completing -> None
     | Ts_done -> None
     | Ts_failed _ -> Some Act_generic_fail
     | Ts_cancelled cr ->
       (match cr with
        | Cr_supervisor_stop ->
          if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
        | Cr_external ->
          if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
        | Cr_provider_timeout ->
          if not_stop_before ctx
          then Some Act_provider_timeout
          else Some Act_honor_stop_signal
        | Cr_input_required ->
          if honor_stop_allowed ctx then Some Act_honor_stop_signal else None))
  | Ts_streaming ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating -> None
     | Ts_runtime_routing -> None
     | Ts_awaiting_provider -> None
     | Ts_streaming ->
       if supervisor_stop_allowed ctx
       then Some Act_supervisor_requests_stop
       else None
     | Ts_awaiting_tool_result ->
       if not_stop_before ctx then Some Act_stream_yields_tool else None
     | Ts_completing ->
       if not_stop_before ctx then Some Act_stream_complete else None
     | Ts_done -> None
     | Ts_failed fk ->
       (match fk with
        | Fk_runtime_unavailable -> Some Act_generic_fail
        | Fk_provider_error ->
          if not_stop_before ctx
          then Some Act_provider_error
          else Some Act_generic_fail
        | Fk_receipt_lost ->
          if not_stop_before ctx
          then Some Act_receipt_lost
          else Some Act_generic_fail
        | Fk_runtime_error -> Some Act_generic_fail
        | Fk_unexpected_exception -> Some Act_generic_fail)
     | Ts_cancelled cr ->
       (match cr with
        | Cr_supervisor_stop ->
          if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
        | Cr_external ->
          if not_stop_before ctx
          then Some Act_external_cancel
          else Some Act_honor_stop_signal
        | Cr_provider_timeout ->
          if not_stop_before ctx
          then Some Act_provider_timeout
          else Some Act_honor_stop_signal
        | Cr_input_required ->
          if not_stop_before ctx
          then Some Act_input_required
          else Some Act_honor_stop_signal))
  | Ts_awaiting_tool_result ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating -> None
     | Ts_runtime_routing -> None
     | Ts_awaiting_provider -> None
     | Ts_streaming ->
       if not_stop_before ctx then Some Act_tool_returned else None
     | Ts_awaiting_tool_result ->
       if supervisor_stop_allowed ctx
       then Some Act_supervisor_requests_stop
       else None
     | Ts_completing -> None
     | Ts_done -> None
     | Ts_failed _ -> Some Act_generic_fail
     | Ts_cancelled cr ->
       (match cr with
        | Cr_supervisor_stop ->
          if honor_stop_allowed ctx then Some Act_honor_stop_signal else None
        | Cr_external ->
          if not_stop_before ctx
          then Some Act_external_cancel
          else Some Act_honor_stop_signal
        | Cr_provider_timeout ->
          if not_stop_before ctx
          then Some Act_tool_timeout
          else Some Act_honor_stop_signal
        | Cr_input_required ->
          if not_stop_before ctx
          then Some Act_input_required
          else Some Act_honor_stop_signal))
  | Ts_completing ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating -> None
     | Ts_runtime_routing -> None
     | Ts_awaiting_provider -> None
     | Ts_streaming -> None
     | Ts_awaiting_tool_result -> None
     | Ts_completing ->
       if supervisor_stop_allowed ctx
       then Some Act_supervisor_requests_stop
       else None
     | Ts_done -> if not_stop_before ctx then Some Act_finish_turn else None
     | Ts_failed fk ->
       (match fk with
        | Fk_runtime_unavailable -> Some Act_generic_fail
        | Fk_provider_error -> Some Act_generic_fail
        | Fk_receipt_lost ->
          if not_stop_before ctx
          then Some Act_receipt_lost
          else Some Act_generic_fail
        | Fk_runtime_error -> Some Act_generic_fail
        | Fk_unexpected_exception -> Some Act_generic_fail)
     | Ts_cancelled _ ->
       if honor_stop_allowed ctx then Some Act_honor_stop_signal else None)
  | Ts_done ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating -> None
     | Ts_runtime_routing -> None
     | Ts_awaiting_provider -> None
     | Ts_streaming -> None
     | Ts_awaiting_tool_result -> None
     | Ts_completing -> None
     | Ts_done ->
       if stop_unchanged ctx then Some Act_terminal_stutter else None
     | Ts_failed _ -> None
     | Ts_cancelled _ -> None)
  | Ts_failed fk1 ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating -> None
     | Ts_runtime_routing -> None
     | Ts_awaiting_provider -> None
     | Ts_streaming -> None
     | Ts_awaiting_tool_result -> None
     | Ts_completing -> None
     | Ts_done -> None
     | Ts_failed fk2 ->
       if failure_kind_eqb fk1 fk2
       then if stop_unchanged ctx then Some Act_terminal_stutter else None
       else None
     | Ts_cancelled _ -> None)
  | Ts_cancelled cr1 ->
    (match to_s with
     | Ts_idle -> None
     | Ts_phase_gating -> None
     | Ts_runtime_routing -> None
     | Ts_awaiting_provider -> None
     | Ts_streaming -> None
     | Ts_awaiting_tool_result -> None
     | Ts_completing -> None
     | Ts_done -> None
     | Ts_failed _ -> None
     | Ts_cancelled cr2 ->
       if cancel_reason_eqb cr1 cr2
       then if stop_unchanged ctx then Some Act_terminal_stutter else None
       else None)

module ToolBus =
 struct
  type event =
  | Called
  | Completed

  type edge =
  | Enter_awaiting
  | Leave_awaiting

  (** val advance : int -> event -> int * edge option **)

  let advance pending = function
  | Called ->
    ((fun z s n -> if n = 0 then z () else s (n - 1))
       (fun _ -> ((Stdlib.Int.succ 0), (Some Enter_awaiting)))
       (fun _ -> ((Stdlib.Int.succ pending), None))
       pending)
  | Completed ->
    ((fun z s n -> if n = 0 then z () else s (n - 1))
       (fun _ -> (0, None))
       (fun n0 ->
       (fun z s n -> if n = 0 then z () else s (n - 1))
         (fun _ -> (0, (Some Leave_awaiting)))
         (fun n -> ((Stdlib.Int.succ n), None))
         n0)
       pending)

  (** val correlate : int -> event -> int * event option **)

  let correlate local = function
  | Called -> ((Stdlib.Int.succ local), (Some Called))
  | Completed ->
    ((fun z s n -> if n = 0 then z () else s (n - 1))
       (fun _ -> (0, None))
       (fun n -> (n, (Some Completed)))
       local)

  (** val waiting : int -> bool **)

  let waiting pending =
    (fun z s n -> if n = 0 then z () else s (n - 1))
      (fun _ -> false)
      (fun _ -> true)
      pending

  type coverage = { pending_calls : int; dropped_events : int;
                    orphan_return : bool }

  (** val pending_calls : coverage -> int **)

  let pending_calls c =
    c.pending_calls

  (** val dropped_events : coverage -> int **)

  let dropped_events c =
    c.dropped_events

  (** val orphan_return : coverage -> bool **)

  let orphan_return c =
    c.orphan_return

  (** val complete : coverage -> bool **)

  let complete c =
    (fun z s n -> if n = 0 then z () else s (n - 1))
      (fun _ ->
      (fun z s n -> if n = 0 then z () else s (n - 1))
        (fun _ -> negb c.orphan_return)
        (fun _ -> false)
        c.dropped_events)
      (fun _ -> false)
      c.pending_calls
 end

module Finish =
 struct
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

  (** val advance :
      ('a1, 'a2) state -> ('a1, 'a2) notice -> ('a1, 'a2) state * ('a1, 'a2)
      state **)

  let advance s n =
    match s with
    | Some e ->
      (match e with
       | Preparing ->
         (match n with
          | Enter -> ((Some (Driver None)), None)
          | Attempt a -> ((Some (Driver (Some a))), None)
          | Publish r -> ((Some (Recorded r)), None)
          | Close -> (None, (Some e)))
       | Driver _ ->
         (match n with
          | Enter -> (s, None)
          | Attempt a -> ((Some (Driver (Some a))), None)
          | Publish r -> ((Some (Recorded r)), None)
          | Close -> (None, (Some e)))
       | Recorded _ ->
         (match n with
          | Enter -> (s, None)
          | Attempt _ -> (s, None)
          | Publish _ -> (s, None)
          | Close -> (None, (Some e))))
    | None -> (None, None)

  (** val settle :
      ('a3 -> 'a2) -> ('a1, 'a2) result -> (unit, 'a3) result -> ('a1, 'a2)
      result **)

  let settle from_append body append =
    match body with
    | Ok _ ->
      (match append with
       | Ok _ -> body
       | Error d -> Error (from_append d))
    | Error _ -> body

  (** val succeeded : ('a1, 'a2) result -> bool **)

  let succeeded = function
  | Ok _ -> true
  | Error _ -> false

  (** val may_retire : ('a1, 'a2) result -> ('a1, 'a2) result -> bool **)

  let may_retire original settled =
    (&&) (succeeded original) (succeeded settled)
 end

module Lane =
 struct
  (** val observe : int option -> int -> int option **)

  let observe prior i =
    match prior with
    | Some n -> Some (Stdlib.Int.max n i)
    | None -> Some i

  (** val facts : bool -> int option -> int * bool **)

  let facts success = function
  | Some n0 ->
    ((fun z s n -> if n = 0 then z () else s (n - 1))
       (fun _ -> ((Stdlib.Int.succ 0), false))
       (fun n -> ((Stdlib.Int.succ (Stdlib.Int.succ n)), success))
       n0)
  | None -> (0, false)
 end
