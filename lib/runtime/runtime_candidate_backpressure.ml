(** Process-local backpressure evidence per runtime candidate.

    See the [.mli] for the contract. The observation is one atomic cell on the
    materialized runtime, published by compare-and-set, so record/read calls
    need no Eio runtime or lock. The opaque binding identity permits reuse on
    unchanged catalog publication; rebound or removed rows leave no global
    registry behind. *)

module State = Runtime_candidate_backpressure_state

(* NDT-OK: the wall clock stamps the observation; no deterministic replay
   logic branches on these timestamps. *)
let now () = Unix.gettimeofday ()

type rate_limit = State.rate_limit =
  | Unknown_scope_rate_limit of { noted_at : float; retry_after : float option }

type attempt_failure = State.attempt_failure =
  | Server_error
  | Provider_capacity
  | Network_transient
  | Provider_timeout

type recorder = State.recorder

let keeper_recorder = State.keeper_recorder
let same_recorder = State.same_recorder
let recorder_keeper_name = State.recorder_keeper_name
let attempt_failure_to_wire_name = State.attempt_failure_to_wire_name
let attempt_failure_of_wire_name = State.attempt_failure_of_wire_name

type failed_attempt = State.failed_attempt =
  | Failed_attempt of { noted_at : float; failure : attempt_failure; recorded_by : recorder }

type candidate_backpressure = State.candidate_backpressure =
  { rate_limit : rate_limit option
  ; failed_attempt : failed_attempt option
  }

type candidate_binding =
  | Resolved_http_binding of Agent_core.Binding_identity.t
  | Http_binding_unavailable of string
  | Official_client_binding

type candidate =
  { binding : candidate_binding
  ; backpressure : candidate_backpressure Atomic.t
  }

let create_candidate ~binding = { binding; backpressure = Atomic.make State.empty }

let same_candidate_binding left right =
  match left.binding, right.binding with
  | Resolved_http_binding left, Resolved_http_binding right ->
      Agent_core.Binding_identity.equal left right
  | Official_client_binding, Official_client_binding -> true
  | Resolved_http_binding _, (Http_binding_unavailable _ | Official_client_binding)
  | Http_binding_unavailable _,
      (Resolved_http_binding _ | Http_binding_unavailable _ | Official_client_binding)
  | Official_client_binding, (Resolved_http_binding _ | Http_binding_unavailable _) -> false

let rec update_candidate candidate transition =
  let current = Atomic.get candidate.backpressure in
  let next = transition current in
  if Atomic.compare_and_set candidate.backpressure current next then next
  else update_candidate candidate transition

let rest_observer : (unit -> unit) Atomic.t = Atomic.make ignore
let install_rest_observer observer_fn = Atomic.set rest_observer observer_fn
let notify_rest_recorded () = (Atomic.get rest_observer) ()

let note_rate_limit ~candidate ~retry_after =
  let noted_at = now () in
  (* See update_candidate: CAS publishes the observation; discard its read-back value, not an error. *)
  ignore (update_candidate candidate (State.note_rate_limit ~noted_at ~retry_after));
  notify_rest_recorded ()

let note_failed_attempt ~candidate ~failure ~recorded_by =
  let noted_at = now () in
  (* See update_candidate: CAS publishes the observation; discard its read-back value, not an error. *)
  ignore (update_candidate candidate (State.note_failed_attempt ~noted_at ~failure ~recorded_by));
  notify_rest_recorded ()

let mark_attempt_started = now

let note_candidate_success ~candidate ~started_at =
  ignore (update_candidate candidate (State.clear_before_answered_attempt ~started_at));
  notify_rest_recorded ()

let candidate_backpressure ~now ~candidate =
  let observed = update_candidate candidate (State.observe ~now) in
  if State.is_empty observed then None else Some observed
