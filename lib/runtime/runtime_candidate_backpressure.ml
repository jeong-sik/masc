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

let nothing_observed =
  { backpressure = State.empty; waits = []; cleared_before = None; answered = None }

let create_candidate ~binding = { binding; observation = Atomic.make nothing_observed }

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

(* Check against the very observation the CAS replaces, including on
   retry. A failure sampled before another domain published a success
   does not get a fresh timestamp while waiting to publish. *)
let mark ~noted_at take observation =
  if Float.is_finite noted_at && Publication.eligible lt observation.cleared_before noted_at
  then take observation
  else observation

let keep_latest_answer answer observation =
  let answered = Publication.latest lt (fun (a : answered) -> a.at) answer observation.answered in
  if answered == observation.answered then observation else { observation with answered }

let rest_observer : (unit -> unit) Atomic.t = Atomic.make ignore
let install_rest_observer observer_fn = Atomic.set rest_observer observer_fn
let notify_rest_recorded () = (Atomic.get rest_observer) ()

let take_rate_limit ~noted_at ~retry_after =
  let retry_after = Keeper_runtime_failure_route.usable_retry_after retry_after in
  mark ~noted_at (fun observation ->
    let backpressure = State.note_rate_limit ~noted_at ~retry_after observation.backpressure in
    let waits = active_waits ~now:noted_at observation.waits in
    let waits = match retry_after with
      | Some seconds -> add_wait { noted_at; seconds } waits
      | None -> waits
    in
    { observation with backpressure; waits })

let take_failed_attempt ~noted_at ~failure ~recorded_by =
  mark ~noted_at (fun observation ->
    let backpressure =
      State.note_failed_attempt ~noted_at ~failure ~recorded_by observation.backpressure in
    if backpressure == observation.backpressure then observation
    else { observation with backpressure })

let mark_attempt_started = now

let retry_floor_released ~now ~floor ~noted_at ~candidate =
  let current = Atomic.get candidate.observation in
  Publication.floor_released lt now floor noted_at current.cleared_before

let take_success ~answer ~started_at observation =
  let cleared_before =
    (* An unbounded clear discards the current evidence. It supplies no
       timestamp that could invalidate observations published later. *)
    let start = if Float.is_finite started_at then Some started_at else None in
    Publication.extend lt observation.cleared_before start
  in
  keep_latest_answer answer
    { observation with
      backpressure = State.clear_before_answered_attempt ~started_at observation.backpressure
    ; waits = Waits.clear lt stamp started_at observation.waits
    ; cleared_before
    }

type noted =
  | Rate_limited of { noted_at : float; retry_after : float option }
  | Attempt_failed of { noted_at : float; failure : attempt_failure; recorded_by : recorder }
  | Answered of answered

let take = function
  | Rate_limited { noted_at; retry_after } -> take_rate_limit ~noted_at ~retry_after
  | Attempt_failed { noted_at; failure; recorded_by } ->
    take_failed_attempt ~noted_at ~failure ~recorded_by
  | Answered ({ started_at = Some started_at; at = _ } as answer) ->
    take_success ~answer ~started_at
  | Answered ({ started_at = None; at = _ } as answer) -> keep_latest_answer answer

(* Says whether what holds the candidate back changed. When it last answered is
   not that. *)
let update candidate transition =
  let rec publish () =
    let current = Atomic.get candidate.observation in
    let next = transition current in
    if Atomic.compare_and_set candidate.observation current next
    then next.backpressure <> current.backpressure || next.waits <> current.waits
    else publish ()
  in
  let changed = publish () in
  notify_rest_recorded ();
  changed
;;

let apply ~candidate noted = update candidate (take noted)
let held_of candidate = Atomic.get candidate.observation

let adopt ~candidate observation =
  Atomic.set candidate.observation observation;
  notify_rest_recorded ()
;;

(* The clearing boundary goes first, as an answer of its own time, so the
   evidence after it is judged as it was here. An unbounded clear left no
   boundary, and is told as the answer it was. *)
let notes_in { backpressure; waits; cleared_before; answered } =
  let cleared =
    Option.map (fun at -> Answered { started_at = Some at; at }) cleared_before
  in
  let answered =
    Option.map
      (fun { started_at; at } ->
         Answered { started_at = Option.bind started_at (fun start ->
                      if Float.is_finite start then Some start else None)
                  ; at })
      answered
  in
  let limits =
    List.map (fun { noted_at; seconds } -> Rate_limited { noted_at; retry_after = Some seconds }) waits
    @ (match backpressure.rate_limit with
       | Some (Unknown_scope_rate_limit { noted_at; retry_after }) ->
         [ Rate_limited { noted_at; retry_after } ]
       | None -> [])
  in
  let failed =
    Option.map
      (fun (Failed_attempt { noted_at; failure; recorded_by }) ->
         Attempt_failed { noted_at; failure; recorded_by })
      backpressure.failed_attempt
  in
  Option.to_list cleared @ Option.to_list answered @ limits @ Option.to_list failed

let join ~candidate observation =
  update candidate (fun current ->
    if current = nothing_observed
    then observation
    else List.fold_left (fun current noted -> take noted current) current (notes_in observation))
;;

let notes_observer : (candidate -> noted -> changed:bool -> unit) Atomic.t =
  Atomic.make (fun _ _ ~changed:_ -> ())
let observe_notes tell = Atomic.set notes_observer tell

let note ~candidate noted =
  let changed = apply ~candidate noted in
  (Atomic.get notes_observer) candidate noted ~changed

let note_rate_limit_at ~noted_at ~candidate ~retry_after =
  note ~candidate (Rate_limited { noted_at; retry_after })

let note_rate_limit ~candidate ~retry_after =
  note_rate_limit_at ~noted_at:(now ()) ~candidate ~retry_after

let note_failed_attempt_at ~noted_at ~candidate ~failure ~recorded_by =
  note ~candidate (Attempt_failed { noted_at; failure; recorded_by })

let note_failed_attempt ~candidate ~failure ~recorded_by =
  note_failed_attempt_at ~noted_at:(now ()) ~candidate ~failure ~recorded_by

let note_candidate_success_at ~answered_at ~candidate ~started_at =
  note ~candidate (Answered { started_at = Some started_at; at = answered_at })

let note_candidate_success ~candidate ~started_at =
  note_candidate_success_at ~answered_at:(now ()) ~candidate ~started_at

let note_unstarted_answer_at ~answered_at ~candidate =
  note ~candidate (Answered { started_at = None; at = answered_at })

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
