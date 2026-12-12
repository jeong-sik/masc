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

type answered =
  { started_at : float option
  ; at : float
  }

(* [State] records the latest refusal. Concurrent requests can also leave
   older, still binding Retry-After values. Keep the original observations
   in order of decreasing deadline and increasing observation time. A later
   refusal with an equal or later deadline covers an earlier one completely:
   any success that clears the later one clears the earlier one too. *)
type provider_wait = { noted_at : float; seconds : float }

let deadline wait = wait.noted_at +. wait.seconds

let rec add_wait incoming = function
  | [] -> [incoming]
  | held :: rest as waits ->
    if incoming.noted_at < held.noted_at then
      if deadline incoming > deadline held then incoming :: waits else waits
    else if deadline incoming >= deadline held then add_wait incoming rest
    else if Float.equal incoming.noted_at held.noted_at then waits
    else held :: add_wait incoming rest

let active_waits ~now = function
  | first :: _ as waits when now < deadline first -> waits
  | _ -> []

(* The evidence the walks read and the last answer, in one value: an answer
   clears older evidence and is recorded in the same compare-and-set, so a
   reader never sees the answer without the clearing or the other way round. *)
type observation =
  { backpressure : candidate_backpressure
  ; waits : provider_wait list
  ; answered : answered option
  }

type candidate =
  { binding : candidate_binding
  ; observation : observation Atomic.t
  }

let create_candidate ~binding =
  { binding; observation = Atomic.make { backpressure = State.empty; waits = []; answered = None } }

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
  let current = Atomic.get candidate.observation in
  let next = transition current in
  if Atomic.compare_and_set candidate.observation current next then next
  else update_candidate candidate transition

(* A transition that changes nothing returns its input, so the cell keeps the
   same value and a read does not replace it under a concurrent writer. *)
let update_backpressure candidate transition =
  update_candidate candidate (fun observation ->
    let backpressure = transition observation.backpressure in
    if backpressure == observation.backpressure then observation
    else { observation with backpressure })

(* The latest answer is kept: a held one that answered strictly later stays,
   as the held evidence does in [State]. *)
let keep_latest_answer answer observation =
  match observation.answered with
  | Some held when Float.compare answer.at held.at < 0 -> observation
  | Some _ | None -> { observation with answered = Some answer }

let rest_observer : (unit -> unit) Atomic.t = Atomic.make ignore
let install_rest_observer observer_fn = Atomic.set rest_observer observer_fn
let notify_rest_recorded () = (Atomic.get rest_observer) ()

let note_rate_limit_at ~noted_at ~candidate ~retry_after =
  let retry_after = Keeper_runtime_failure_route.usable_retry_after retry_after in
  ignore (update_candidate candidate (fun observation ->
    match observation.answered with
    | Some { started_at = Some start; _ } when noted_at < start -> observation
    | Some _ | None ->
      let backpressure = State.note_rate_limit ~noted_at ~retry_after observation.backpressure in
      let waits = active_waits ~now:noted_at observation.waits in
      let waits = match retry_after with
        | Some seconds -> add_wait { noted_at; seconds } waits
        | None -> waits
      in
      { observation with backpressure; waits }));
  notify_rest_recorded ()

let note_rate_limit ~candidate ~retry_after =
  note_rate_limit_at ~noted_at:(now ()) ~candidate ~retry_after

let note_failed_attempt ~candidate ~failure ~recorded_by =
  let noted_at = now () in
  (* See update_candidate: CAS publishes the observation; discard its read-back value, not an error. *)
  ignore (update_backpressure candidate (State.note_failed_attempt ~noted_at ~failure ~recorded_by));
  notify_rest_recorded ()

let mark_attempt_started = now

let note_candidate_success ~candidate ~started_at =
  let answer = { started_at = Some started_at; at = now () } in
  ignore
    (update_candidate candidate (fun observation ->
       keep_latest_answer answer
         { observation with
           backpressure = State.clear_before_answered_attempt ~started_at observation.backpressure
         ; waits = List.drop_while (fun wait -> wait.noted_at < started_at) observation.waits
         }));
  notify_rest_recorded ()

let note_unstarted_answer ~candidate =
  let answer = { started_at = None; at = now () } in
  ignore (update_candidate candidate (keep_latest_answer answer));
  notify_rest_recorded ()

(* Project the same effective rate limit for the dispatcher and the dashboard.
   Do not write that projection back over the latest refusal. In particular,
   an undated refusal must still be visible when an older wait expires. *)
let observe_at ~now ~candidate =
  let observation = update_candidate candidate (fun current ->
    let backpressure = State.observe ~now current.backpressure in
    let waits = active_waits ~now current.waits in
    if backpressure == current.backpressure && waits == current.waits then current
    else { current with backpressure; waits }) in
  let backpressure = observation.backpressure in
  let effective =
    match observation.waits with
    | [] -> backpressure
    | { noted_at; seconds } :: _ ->
      { backpressure with rate_limit =
          Some (Unknown_scope_rate_limit { noted_at; retry_after = Some seconds }) }
  in
  effective, observation.answered

let candidate_backpressure ~now ~candidate =
  let observed, _ = observe_at ~now ~candidate in
  if State.is_empty observed then None else Some observed

let standing_evidence = observe_at
