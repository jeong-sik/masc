module Backpressure = Runtime_candidate_backpressure
module L = Runtime_standing_laws

type walk_start =
  | Fresh_walk_by of Backpressure.recorder
  | Every_mark_demotes

type policy =
  | Keeper_walk of
      { start : walk_start
      ; rest_sec : retry_after:float option -> float
      }

(* [Float.compare], not [<]: the laws assume a strict weak order, and [<] is
   not one on NaN. *)
let lt a b = Float.compare a b < 0

let law_walk_start = function
  | Fresh_walk_by recorder -> L.Fresh_walk_by recorder
  | Every_mark_demotes -> L.Every_mark_demotes

let law_failure : Backpressure.attempt_failure -> L.attempt_failure = function
  | Backpressure.Server_error -> L.Server_error
  | Backpressure.Provider_capacity -> L.Provider_capacity
  | Backpressure.Network_transient -> L.Network_transient
  | Backpressure.Provider_timeout -> L.Provider_timeout

let observed ~now ~candidate_backpressure_of candidate =
  Option.bind (candidate_backpressure_of candidate)
    (fun candidate -> Backpressure.candidate_backpressure ~now ~candidate)

let scope_rest_of_window ~now ~quota_scope_of candidate =
  Option.bind (quota_scope_of candidate) (fun scope ->
    Option.map
      (fun { Runtime_quota_window.cause; rest } ->
         let sr_until, sr_by =
           match rest with
           | Runtime_quota_window.Reset_stated at -> at, L.By_provider
           | Runtime_quota_window.Observed_until at -> at, L.By_masc
         in
         let sr_cause =
           match cause with
           | Runtime_quota_window.Refused Runtime_quota_window.Payment_refused -> L.Scope_payment
           | Runtime_quota_window.Refused Runtime_quota_window.Provider_quota_refused
           | Runtime_quota_window.Usage_read -> L.Scope_window
         in
         { L.sr_until; sr_by; sr_cause })
      (Runtime_quota_window.spent ~scope ~now))

let cell_of_backpressure (backpressure : Backpressure.candidate_backpressure option)
  : (float, Backpressure.recorder) L.cell =
  match backpressure with
  | None -> L.empty_cell
  | Some { Backpressure.rate_limit; failed_attempt } ->
    { L.c_rate =
        Option.map
          (fun (Backpressure.Unknown_scope_rate_limit { noted_at; retry_after }) ->
             { L.rl_noted_at = noted_at
             ; rl_retry_ends = Option.map (fun wait -> noted_at +. wait) retry_after
             })
          rate_limit
    ; c_failed =
        Option.map
          (fun (Backpressure.Failed_attempt { noted_at; failure; recorded_by }) ->
             { L.fa_noted_at = noted_at
             ; fa_failure = law_failure failure
             ; fa_recorded_by = recorded_by
             })
          failed_attempt
    ; c_success = None
    }

let rate_rest_end ~rest_sec (limit : float L.rate_limit) =
  let noted_at = limit.L.rl_noted_at in
  noted_at
  +. rest_sec ~retry_after:(Option.map (fun ends -> ends -. noted_at) limit.L.rl_retry_ends)

(* Stable partition by demotion class, declared order kept inside each. *)
let in_demotion_order demotion candidates =
  let placed = List.map (fun candidate -> demotion candidate, candidate) candidates in
  let in_place wanted = List.filter_map (fun (actual, candidate) ->
    match wanted, actual with
    | L.Not_demoted, L.Not_demoted | L.Failed_without_rest, L.Failed_without_rest
    | L.Told_to_rest, L.Told_to_rest -> Some candidate
    | L.Not_demoted, (L.Failed_without_rest | L.Told_to_rest)
    | L.Failed_without_rest, (L.Not_demoted | L.Told_to_rest)
    | L.Told_to_rest, (L.Not_demoted | L.Failed_without_rest) -> None) placed in
  in_place L.Not_demoted @ in_place L.Failed_without_rest @ in_place L.Told_to_rest

(* A rate-limited candidate rests on the path rest a Keeper walk uses: its
   usable Retry-After (at least one second), or the configured floor clamped
   to the fallback cap. The three exact walks each passed this same rest. *)
let exact_rate_rest_sec ~retry_after =
  Keeper_runtime_failure_route.path_rest_sec
    ~cap_sec:(Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec ())
    ~retry_class:Keeper_runtime_failure_route.Rate_limited
    ~retry_after_hint:retry_after

let order ~now ~policy ~quota_scope_of ~candidate_backpressure_of candidates =
  let (Keeper_walk { start = walk; rest_sec }) = policy in
  let law_walk = law_walk_start walk in
  let rate_end = rate_rest_end ~rest_sec in
  let demotion candidate =
    let scope_rest = scope_rest_of_window ~now ~quota_scope_of candidate in
    let cell = cell_of_backpressure (observed ~now ~candidate_backpressure_of candidate) in
    L.demotion_at lt Backpressure.same_recorder rate_end now law_walk scope_rest cell
  in
  in_demotion_order demotion candidates

let provider_hold_until_text until =
  match Time_codec.rfc3339_of_unix_checked until with
  | Ok text -> text
  | Error Time_codec.Outside_rfc3339_range ->
    Printf.sprintf "Unix time %.17g s (outside the RFC 3339 range)" until
;;

type 'a exact_order =
  { walk : 'a list
  ; held : ('a * float) list
  }

(* The time the provider stated for [candidate] while it is still ahead at
   [now]: its quota scope's stated reset, or the end of its own usable
   Retry-After, whichever is later. A rest MASC chose states no time. *)
let stated_until ~now ~quota_scope_of ~candidate_backpressure_of candidate =
  let scope_reset =
    Option.bind (quota_scope_of candidate) (fun scope ->
      match Runtime_quota_window.rest ~scope ~now with
      | Some (Runtime_quota_window.Reset_stated resets_at) -> Some resets_at
      | Some (Runtime_quota_window.Observed_until _) | None -> None) in
  let retry_after_ends =
    match observed ~now ~candidate_backpressure_of candidate with
    | Some { Backpressure.rate_limit =
               Some (Backpressure.Unknown_scope_rate_limit {noted_at; retry_after})
           ; failed_attempt = _ } ->
      Option.bind (Keeper_runtime_failure_route.usable_retry_after retry_after)
        (fun hint ->
           let ends = noted_at +. hint in
           if Float.compare now ends < 0 then Some ends else None)
    | Some {Backpressure.rate_limit = None; failed_attempt = _} | None -> None in
  match scope_reset, retry_after_ends with
  | Some reset, Some ends -> Some (Float.max reset ends)
  | (Some _ as until), None | None, (Some _ as until) -> until
  | None, None -> None

type 'a exact_split =
  { ready : 'a list
  ; resting : 'a list
  ; held : ('a * float) list
  }

(* A rest MASC chose: an undated quota observation, or a rate limit inside
   the floor. Failed-attempt marks belong to Keeper walks; an exact walk does
   not read them. *)
let rests_exact ~now ~quota_scope_of ~candidate_backpressure_of candidate =
  let scope_rest = scope_rest_of_window ~now ~quota_scope_of candidate in
  let cell = cell_of_backpressure (observed ~now ~candidate_backpressure_of candidate) in
  Option.is_some
    (L.deferral lt (rate_rest_end ~rest_sec:exact_rate_rest_sec) now scope_rest cell)

let split_exact ~now ~quota_scope_of ~candidate_backpressure_of candidates =
  let held, callable = List.partition_map (fun candidate ->
    match stated_until ~now ~quota_scope_of ~candidate_backpressure_of candidate with
    | Some until -> Either.Left (candidate, until)
    | None -> Either.Right candidate) candidates in
  let resting, ready =
    List.partition (rests_exact ~now ~quota_scope_of ~candidate_backpressure_of) callable
  in
  { ready; resting; held }

let order_exact ~now ~quota_scope_of ~candidate_backpressure_of candidates =
  let { ready; resting; held } =
    split_exact ~now ~quota_scope_of ~candidate_backpressure_of candidates
  in
  { walk = ready @ resting; held }

type observation =
  | Answered of { started_at : float option }
  | Rate_limited of { retry_after : float option }
  | Hard_quota of
      { source : Runtime_quota_window.refusal
      ; resets_at : float option
      }
  | Credential_refused of { noted_at : float }

let observe_at ~now ~candidate ~quota_scope = function
  | Answered { started_at } ->
    Option.iter
      (fun candidate ->
         match started_at with
         | Some started_at -> Backpressure.note_candidate_success_at ~answered_at:now ~candidate ~started_at
         | None -> Backpressure.note_unstarted_answer_at ~answered_at:now ~candidate)
      candidate;
    Option.iter (fun scope ->
      Runtime_quota_window.note_succeeded_at ~answered_at:now ~scope;
      Runtime_credential_refusal.note_answered_at ~answered_at:now ~scope) quota_scope
  | Credential_refused {noted_at} ->
    Option.iter (fun scope ->
      Runtime_credential_refusal.note_refused ~scope ~at:noted_at
        Runtime_credential_refusal.Credential_rejected) quota_scope
  | Rate_limited {retry_after} ->
    Option.iter (fun candidate -> Backpressure.note_rate_limit_at ~noted_at:now ~candidate ~retry_after) candidate
  | Hard_quota {source; resets_at} ->
    Option.iter (fun scope -> match resets_at with
      | Some resets_at -> Runtime_quota_window.note_exhausted ~scope ~source ~resets_at
      | None -> Runtime_quota_window.note_observed_exhausted_at ~now ~scope ~source) quota_scope

let observe ~candidate ~quota_scope observation =
  (* NDT-OK: callers without a captured result clock report synchronously. *)
  observe_at ~now:(Unix.gettimeofday ()) ~candidate ~quota_scope observation

let observe_http_error ~now ~candidate ~quota_scope error =
  let note = observe_at ~now ~candidate:(Some candidate) ~quota_scope:(Some quota_scope) in
  let hard_quota source retry_after =
    let resets_at = Option.map (( +. ) now)
      (Keeper_runtime_failure_route.usable_retry_after retry_after) in
    note (Hard_quota {source; resets_at}) in
  match error with
  | Llm_provider.Http_client.HttpError {code; body; retry_after_header} ->
    let structured_account_quota =
      match body with
      | Llm_provider.Http_client.Received raw when code = 429 ->
        (match
           Llm_provider.Retry.classify_structured_refusal
             ~retry_after_header ~status:code ~body:raw
         with
         | Some (Llm_provider.Retry.Structured_account_quota { retry_after; _ }) ->
           Some retry_after
         | Some (Llm_provider.Retry.Structured_context_overflow _) | None -> None)
      | Llm_provider.Http_client.Received _
      | Llm_provider.Http_client.Received_not_json _
      | Llm_provider.Http_client.Not_received_in_window -> None
    in
    (match structured_account_quota with
     | Some retry_after ->
       hard_quota Runtime_quota_window.Provider_quota_refused retry_after
     | None ->
       (match Llm_provider.Retry.classify_refusal ~status:code ~body ~retry_after_header with
        | Llm_provider.Retry.RateLimited {retry_after; _} -> note (Rate_limited {retry_after})
        | Llm_provider.Retry.PaymentRequired { status; retry_after; _ } ->
          hard_quota (Keeper_runtime_failure_route.http_quota_source ~status) retry_after
        | Llm_provider.Retry.Overloaded _ | Llm_provider.Retry.ServerError _
        | Llm_provider.Retry.AuthError _ | Llm_provider.Retry.AuthorizationError _
        | Llm_provider.Retry.InvalidRequest _ | Llm_provider.Retry.NotFound _
        | Llm_provider.Retry.ContextOverflow _ | Llm_provider.Retry.InputCapacity _
        | Llm_provider.Retry.NetworkError _ | Llm_provider.Retry.Connect_failed _ | Llm_provider.Retry.Timeout _ -> ()))
  | Llm_provider.Http_client.ProviderFailure {kind; _} ->
    (match kind with
     | Llm_provider.Http_client.Hard_quota {retry_after} ->
       hard_quota Runtime_quota_window.Provider_quota_refused retry_after
     | Llm_provider.Http_client.Capacity_exhausted _
     | Llm_provider.Http_client.Capability_mismatch _
     | Llm_provider.Http_client.Cli_policy_invalid _
     | Llm_provider.Http_client.Cli_startup_failed _
     | Llm_provider.Http_client.Provider_parse_error _
     | Llm_provider.Http_client.Provider_wire_error _
     | Llm_provider.Http_client.Provider_reported_error _
     | Llm_provider.Http_client.Provider_interrupted
     | Llm_provider.Http_client.Response_body_too_large _
     | Llm_provider.Http_client.Empty_completion _
     | Llm_provider.Http_client.Context_overflow _
     | Llm_provider.Http_client.Unknown_provider_failure _ -> ())
  | Llm_provider.Http_client.NetworkError _ | Llm_provider.Http_client.Connect_failed _ | Llm_provider.Http_client.TimeoutError _
  | Llm_provider.Http_client.AcceptRejected _ | Llm_provider.Http_client.ProviderTerminal _ -> ()
