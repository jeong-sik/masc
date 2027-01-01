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

module Window = Runtime_quota_window
module State = Runtime_candidate_backpressure_state
open Runtime_standing_time

let law_walk_start = function
  | Fresh_walk_by recorder -> L.Fresh_walk_by recorder
  | Every_mark_demotes -> L.Every_mark_demotes

let project purpose ~now ~scope ~candidate account =
  let reset = Runtime_acp_admission.reset_at ~now ~scope candidate in
  L.ModelPool.project lt purpose now account reset

let read_cell ~now = function
  | None -> L.empty_cell
  | Some candidate ->
    match Backpressure.candidate_backpressure ~now ~candidate with
    | None -> L.empty_cell
    | Some observed -> State.to_law_cell observed

let with_reading purpose decide ~now ~quota_scope_of ~candidate_backpressure_of row =
  let scope = quota_scope_of row in
  let pressure = candidate_backpressure_of row in
  let account = Option.bind scope (fun scope -> Window.standing_at ~now ~scope) in
  let rest =
    match scope, pressure with
    | Some scope, Some candidate -> project purpose ~now ~scope ~candidate account
    | None, _ | Some _, None -> account
  in
  decide ~now ~scope ~pressure ~account rest (read_cell ~now pressure)

let with_inputs purpose decide =
  with_reading purpose (fun ~now ~scope:_ ~pressure:_ ~account:_ -> decide now)

(* The configured cap is clamped at this same floor. Hence its exact
   value can only matter for hard quotas. This policy never reads it on
   the hot path. The failure router still owns the retry minimum. *)
let rate_limit_rest_sec ~retry_after =
  Keeper_runtime_failure_route.path_rest_sec
    ~cap_sec:Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec
    ~retry_class:Keeper_runtime_failure_route.Rate_limited
    ~retry_after_hint:retry_after

(* A usable provider deadline ends the path wait, even when the failed
   turn uses a longer minimum retry. Only the undated case needs the
   configured policy. Custom walk policies still use [rate_rest_end]. *)
let rate_end (limit : float L.rate_limit) =
  match limit.rl_retry_ends with
  | Some ends -> ends
  | None -> limit.rl_noted_at +. rate_limit_rest_sec ~retry_after:None

let path_release ~now ~scope ~candidate =
  let rate = Backpressure.rate_deadline ~now ~candidate ~rest_sec:rate_limit_rest_sec in
  let account = Window.standing_at ~now ~scope in
  L.path_release lt (project Display ~now ~scope ~candidate account) rate

let next_path_change ~now ~scope ~candidate =
  let limits = Backpressure.rate_limits ~now ~candidate in
  let quota = Option.map (fun r -> r.L.sr_until) (Window.standing_at ~now ~scope) in
  let reset = Runtime_acp_admission.reset_at ~now ~scope candidate in
  let first = L.ModelPool.next lt now quota reset in
  List.fold_left (fun next limit ->
    let cell = State.rate_cell (Some limit) in
    let expiry = Option.map fst (L.rate_rest_at lt rate_end now cell) in
    L.earlier lt next expiry) first limits

let order ~now ~policy ~quota_scope_of ~candidate_backpressure_of candidates =
  let (Keeper_walk { start = walk; rest_sec }) = policy in
  let law_walk = law_walk_start walk in
  let rate_end = rate_rest_end ~rest_sec in
  let decide now rest cell =
    L.demotion_at lt Backpressure.same_recorder rate_end now law_walk rest cell
  in
  let demotion candidate =
    with_inputs Display decide ~now ~quota_scope_of ~candidate_backpressure_of candidate
  in
  L.CandidateOrder.order demotion candidates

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

type stated_path =
  { runtime_id : string
  ; scope : Window.scope option
  ; candidate : Backpressure.candidate option
  ; independent : float option
  }

type release_source = Model_report | Provider_date

let checked_path ~now ~runtime_id ~until ~source ~scope ~candidate =
  let independent =
    match source, scope, candidate with
    | Model_report, Some account, Some pressure
      when Option.is_some (Backpressure.antigravity_pool pressure) ->
      L.Exact.stated lt now (Window.standing_at ~now ~scope:account) (read_cell ~now candidate)
    | (Model_report | Provider_date), _, _ -> Some until
  in
  { runtime_id; scope; candidate; independent }

let classify_wait ~runtime_id ~now ~scope ~pressure ~account rest cell =
  match L.Exact.stated lt now rest cell with
  | None -> None
  | Some until ->
    let independent = L.Exact.stated lt now account cell in
    Some (until, { runtime_id; scope; candidate = pressure; independent })

let stated_wait ~now ~runtime_id =
  with_reading Admission (classify_wait ~runtime_id) ~now

let stated_until ~now =
  with_inputs Admission (L.Exact.stated lt) ~now

let captured_release ~now path =
  let current =
    stated_until ~now ~quota_scope_of:(fun p -> p.scope)
      ~candidate_backpressure_of:(fun p -> p.candidate) path
  in
  L.Publication.extend lt (L.ModelPool.active lt now path.independent) current

let path_ready ~now path =
  Option.is_none (L.ModelPool.active lt now path.independent)
  && Option.is_none (captured_release ~now path)

let holds_runtime ~now ~runtime_id path =
  String.equal path.runtime_id runtime_id && not (path_ready ~now path)

let walk_release ~now ~waiting_on ~release_at paths =
  (* Recompute the winner first. Seeding the choice with the old path
     would let a stale owner win a tie at the original deadline. *)
  let before (_, a) (_, b) = lt a b in
  let consider best path =
    let at = Option.value (captured_release ~now path) ~default:now in
    L.earlier before best (Some (path.runtime_id, at))
  in
  let original = waiting_on, Float.max now release_at in
  match List.fold_left consider None paths with
  | Some release when not (before original release) -> release
  | Some _ | None -> original

type 'a exact_split =
  { ready : 'a list
  ; resting : 'a list
  ; held : ('a * float) list
  }

(* Use each store once for this slot. The provider hold and soft
   demotion must classify the same evidence. Keep declaration order
   within each group, including repeated visits. *)
let split_exact ~now ~quota_scope_of ~candidate_backpressure_of candidates =
  let place = L.Exact.place lt rate_end in
  let classify candidate =
    with_inputs Admission place ~now ~quota_scope_of ~candidate_backpressure_of candidate in
  let rec split ready resting held = function
    | [] -> { ready = List.rev ready; resting = List.rev resting; held = List.rev held }
    | c :: tail ->
      match classify c with
      | L.Exact.Ready -> split (c :: ready) resting held tail
      | L.Exact.Resting -> split ready (c :: resting) held tail
      | L.Exact.Held until -> split ready resting ((c, until) :: held) tail
  in
  split [] [] [] candidates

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
      (match started_at with
       | Some started_at ->
         Runtime_quota_window.note_answered_at ~started_at ~answered_at:now ~scope
       | None -> Runtime_quota_window.note_succeeded_at ~answered_at:now ~scope);
      Runtime_credential_refusal.note_answered_at ~answered_at:now ~scope) quota_scope
  | Credential_refused {noted_at} ->
    Option.iter (fun scope ->
      Runtime_credential_refusal.note_refused ~scope ~at:noted_at
        Runtime_credential_refusal.Credential_rejected) quota_scope
  | Rate_limited {retry_after} ->
    Option.iter (fun candidate -> Backpressure.note_rate_limit_at ~noted_at:now ~candidate ~retry_after) candidate
  | Hard_quota {source; resets_at} ->
    Option.iter (fun scope -> match resets_at with
      | Some resets_at -> Runtime_quota_window.note_exhausted_at ~now ~scope ~source ~resets_at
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
  | Llm_provider.Http_error.HttpError {code; body; retry_after_header} ->
    let structured_account_quota =
      match body with
      | Llm_provider.Http_error.Received raw
        when code = 400 || code = 403 || code = 422 || code = 429 ->
        (match
           Llm_provider.Retry.classify_structured_refusal
             ~retry_after_header ~status:code ~body:raw
         with
         | Some (Llm_provider.Retry.Structured_account_quota { retry_after; _ }) ->
           Some retry_after
         | Some (Llm_provider.Retry.Structured_context_overflow _) | None -> None)
      | Llm_provider.Http_error.Received _
      | Llm_provider.Http_error.Received_not_json _
      | Llm_provider.Http_error.Not_received_in_window -> None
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
  | Llm_provider.Http_error.ProviderFailure {kind; _} ->
    (match kind with
     | Llm_provider.Http_error.Hard_quota {retry_after} ->
       hard_quota Runtime_quota_window.Provider_quota_refused retry_after
     | Llm_provider.Http_error.Capacity_exhausted _
     | Llm_provider.Http_error.Capability_mismatch _
     | Llm_provider.Http_error.Cli_policy_invalid _
     | Llm_provider.Http_error.Cli_startup_failed _
     | Llm_provider.Http_error.Provider_parse_error _
     | Llm_provider.Http_error.Provider_wire_error _
     | Llm_provider.Http_error.Provider_reported_error _
     | Llm_provider.Http_error.Provider_interrupted
     | Llm_provider.Http_error.Response_body_too_large _
     | Llm_provider.Http_error.Empty_completion _
     | Llm_provider.Http_error.Context_overflow _
     | Llm_provider.Http_error.Unknown_provider_failure _ -> ())
  | Llm_provider.Http_error.NetworkError _ | Llm_provider.Http_error.Connect_failed _ | Llm_provider.Http_error.TimeoutError _
  | Llm_provider.Http_error.AcceptRejected _ | Llm_provider.Http_error.ProviderTerminal _ -> ()
