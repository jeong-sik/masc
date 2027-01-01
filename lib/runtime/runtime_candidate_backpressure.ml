(** Process-local backpressure evidence per runtime candidate.

    See the [.mli] for the contract. The observation is one atomic cell on the
    materialized runtime, published by compare-and-set, so record/read calls
    need no Eio runtime or lock. The opaque binding identity permits reuse on
    unchanged catalog publication; rebound or removed rows leave no global
    registry behind. *)

module State = Runtime_candidate_backpressure_state
module Publication = Runtime_standing_laws.Publication
module Waits = Runtime_standing_laws.Waits

let lt = Runtime_standing_time.lt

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
  | Antigravity_pool_binding of Runtime_schema.Antigravity_pool.t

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

let stamp (wait : provider_wait) = wait.noted_at
let add_wait = Waits.add lt stamp deadline
let active_waits ~now waits = Waits.active lt deadline now waits

(* The evidence the walks read and the last answer, in one value: an answer
   clears older evidence and is recorded in the same compare-and-set, so a
   reader never sees the answer without the clearing or the other way round. *)
type observation =
  { backpressure : candidate_backpressure
  ; waits : provider_wait list
  ; cleared_before : float option
    (* A late answer from an older request can be the latest answer without
       undoing the evidence already cleared by a later-started success. *)
  ; answered : answered option
  }

type candidate =
  { binding : candidate_binding
  ; observation : observation Atomic.t
  }

let empty_observation =
  { backpressure = State.empty; waits = []; cleared_before = None; answered = None }

let create_candidate ~binding =
  { binding; observation = Atomic.make empty_observation }

let antigravity_pool candidate =
  match candidate.binding with
  | Antigravity_pool_binding pool -> Some pool
  | Resolved_http_binding _ | Http_binding_unavailable _ | Official_client_binding -> None

let same_candidate_binding left right =
  match left.binding, right.binding with
  | Resolved_http_binding left, Resolved_http_binding right ->
    Agent_core.Binding_identity.equal left right
  | Official_client_binding, Official_client_binding -> true
  | Antigravity_pool_binding a, Antigravity_pool_binding b ->
    Runtime_schema.Antigravity_pool.equal a b
  | ( Resolved_http_binding _ | Http_binding_unavailable _ | Official_client_binding
    | Antigravity_pool_binding _ ), _ -> false

let same_published_candidate left right =
  left == right
  || (left.observation == right.observation && same_candidate_binding left right)

let preserve_observation ~previous ~current =
  if same_candidate_binding previous current then previous
  else
    match previous.binding, current.binding with
    | (Official_client_binding | Antigravity_pool_binding _),
      (Official_client_binding | Antigravity_pool_binding _) ->
      { current with observation = previous.observation }
    | ( Resolved_http_binding _ | Http_binding_unavailable _ | Official_client_binding
      | Antigravity_pool_binding _ ), _ -> current

let rec update_candidate candidate transition =
  let current = Atomic.get candidate.observation in
  let next = transition current in
  if Atomic.compare_and_set candidate.observation current next then next
  else update_candidate candidate transition

(* Check against the very observation the CAS replaces, including on
   retry. A failure sampled before another domain published a success
   does not get a fresh timestamp while waiting to publish. *)
let publish_mark ~candidate ~noted_at apply =
  ignore (update_candidate candidate (fun current ->
    if Float.is_finite noted_at && Publication.eligible lt current.cleared_before noted_at
    then apply current
    else current))

let keep_latest_answer answer observation =
  let answered = Publication.latest lt (fun (a : answered) -> a.at) answer observation.answered in
  if answered == observation.answered then observation else { observation with answered }

let carry_rest ~from candidate =
  let observations = List.map (fun old -> Atomic.get old.observation) from in
  let carry current =
    let cleared_before =
      List.fold_left
        (fun latest (old : observation) -> Publication.extend lt latest old.cleared_before)
        current.cleared_before observations
    in
    (* An answer of any of them clears what the others were told before it. *)
    let still_binds = Publication.eligible lt cleared_before in
    let add merged (old : observation) =
      let waits =
        List.filter (fun wait -> still_binds (stamp wait)) old.waits
        |> List.fold_left (fun waits wait -> add_wait wait waits) merged.waits
      in
      let backpressure =
        match old.backpressure.rate_limit with
        | Some (Unknown_scope_rate_limit { noted_at; retry_after }) when still_binds noted_at ->
          State.note_rate_limit ~noted_at ~retry_after merged.backpressure
        | Some (Unknown_scope_rate_limit _) | None -> merged.backpressure
      in
      let merged = { merged with waits; backpressure } in
      match old.answered with
      | None -> merged
      | Some answer -> keep_latest_answer answer merged
    in
    (* Carried once already, it can hold a refusal that an answer to the old
       candidate has cleared since. *)
    let current =
      match cleared_before with
      | None -> current
      | Some started_at ->
        { current with
          backpressure = State.clear_before_answered_attempt ~started_at current.backpressure
        ; waits = Waits.clear lt stamp started_at current.waits
        ; cleared_before
        }
    in
    List.fold_left add current observations
  in
  match observations with
  | [] -> ()
  | _ :: _ -> ignore (update_candidate candidate carry)

let rest_observer : (unit -> unit) Atomic.t = Atomic.make ignore
let install_rest_observer observer_fn = Atomic.set rest_observer observer_fn
let notify_rest_recorded () = (Atomic.get rest_observer) ()

let note_rate_limit_at ~noted_at ~candidate ~retry_after =
  let retry_after = Keeper_runtime_failure_route.usable_retry_after retry_after in
  publish_mark ~candidate ~noted_at (fun observation ->
    let backpressure = State.note_rate_limit ~noted_at ~retry_after observation.backpressure in
    let waits = active_waits ~now:noted_at observation.waits in
    let waits = match retry_after with
      | Some seconds -> add_wait { noted_at; seconds } waits
      | None -> waits
    in
    { observation with backpressure; waits });
  notify_rest_recorded ()

let note_rate_limit ~candidate ~retry_after =
  note_rate_limit_at ~noted_at:(now ()) ~candidate ~retry_after

let note_failed_attempt_at ~noted_at ~candidate ~failure ~recorded_by =
  publish_mark ~candidate ~noted_at (fun observation ->
    let backpressure =
      State.note_failed_attempt ~noted_at ~failure ~recorded_by observation.backpressure in
    if backpressure == observation.backpressure then observation
    else { observation with backpressure });
  notify_rest_recorded ()

let note_failed_attempt ~candidate ~failure ~recorded_by =
  note_failed_attempt_at ~noted_at:(now ()) ~candidate ~failure ~recorded_by

let mark_attempt_started = now

let retry_floor_released ~now ~floor ~noted_at ~candidate =
  let current = Atomic.get candidate.observation in
  Publication.floor_released lt now floor noted_at current.cleared_before

let note_answer_at ~answered_at ~candidate ~started_at =
  let answer = { started_at; at = answered_at } in
  let record observation =
    match started_at with
    | None -> keep_latest_answer answer observation
    | Some start ->
      keep_latest_answer answer
        { observation with
          backpressure = State.clear_before_answered_attempt ~started_at:start observation.backpressure
        ; waits = Waits.clear lt stamp start observation.waits
        ; cleared_before = Publication.extend lt observation.cleared_before started_at
        }
  in
  ignore (update_candidate candidate record);
  notify_rest_recorded ()

let note_candidate_success_at ~answered_at ~candidate ~started_at =
  let started_at = if Float.is_finite started_at then Some started_at else None in
  note_answer_at ~answered_at ~candidate ~started_at

let note_candidate_success ~candidate ~started_at =
  note_candidate_success_at ~answered_at:(now ()) ~candidate ~started_at

let note_unstarted_answer_at ~answered_at ~candidate =
  note_answer_at ~answered_at ~candidate ~started_at:None

let note_unstarted_answer ~candidate =
  note_unstarted_answer_at ~answered_at:(now ()) ~candidate

(* A read changes nothing: a view also asks about a later time. The next
   refusal drops the waits that have passed. *)
let observe_at ~now ~candidate =
  let current = Atomic.get candidate.observation in
  let waits = active_waits ~now current.waits in
  if waits == current.waits then current else { current with waits }

(* An expired hint still dates the last refusal. Timed evidence only
   comes from active waits. *)
let undated observation =
  match observation.backpressure.rate_limit with
  | Some (Unknown_scope_rate_limit { retry_after = Some _; _ }) -> None
  | (Some (Unknown_scope_rate_limit { retry_after = None; _ }) | None) as latest -> latest

let provider_limit wait =
  Unknown_scope_rate_limit { noted_at = wait.noted_at; retry_after = Some wait.seconds }

let rate_limits ~now ~candidate =
  let observation = observe_at ~now ~candidate in
  let fallback = Option.to_list (undated observation) in
  match observation.waits with
  | [] -> fallback
  | wait :: _ -> provider_limit wait :: fallback

let raw_rate observation =
  Waits.project provider_limit observation.waits (undated observation)

let floor_end ~rest_sec (Unknown_scope_rate_limit { noted_at; retry_after }) =
  match retry_after with
  | None -> Some (noted_at +. rest_sec ~retry_after:None)
  | Some _ -> None

let rate_deadline ~now ~candidate ~rest_sec =
  let module L = Runtime_standing_laws in
  let observation = observe_at ~now ~candidate in
  let local =
    match undated observation with
    | None -> None
    | Some recent ->
      match floor_end ~rest_sec recent with
      | Some at when lt now at -> Some (at, L.By_masc)
      | None | Some _ -> None
  in
  Waits.display lt deadline (fun wait -> deadline wait, L.By_provider)
    (fun (at, _) -> Some at) observation.waits local

let release_rate ~rest_sec observation =
  match observation.waits with
  | [] -> undated observation
  | _ :: _ ->
    Waits.display lt deadline provider_limit (floor_end ~rest_sec)
      observation.waits (undated observation)

let pressure observation rate_limit =
  let current = observation.backpressure in
  if rate_limit == current.rate_limit then current else { current with rate_limit }

let standing_evidence ~now ~candidate =
  let observation = observe_at ~now ~candidate in
  pressure observation (raw_rate observation), observation.answered

let release_evidence ~rest_sec observation =
  pressure observation (release_rate ~rest_sec observation), observation.answered

let candidate_backpressure ~now ~candidate =
  let observation = observe_at ~now ~candidate in
  let observed = pressure observation (raw_rate observation) in
  if State.is_empty observed then None else Some observed

module For_testing = struct
  let reset ~candidate =
    Atomic.set candidate.observation empty_observation;
    notify_rest_recorded ()
end
