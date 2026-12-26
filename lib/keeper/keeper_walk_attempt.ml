module Route = Keeper_runtime_failure_route
module Standing = Runtime_candidate_standing
module Backpressure = Runtime_candidate_backpressure

type t =
  { runtime_id : string
  ; quota_scope : Runtime_quota_window.scope option
  ; backpressure : Backpressure.candidate option
  ; started_at : float
  }

let start ~runtime_id ~quota_scope ~backpressure =
  { runtime_id; quota_scope; backpressure; started_at = Backpressure.mark_attempt_started () }
;;

let observe t ~observed_at observation =
  Standing.observe_at
    ~now:observed_at
    ~candidate:t.backpressure
    ~quota_scope:t.quota_scope
    observation
;;

let answered t ~observed_at =
  observe t ~observed_at (Standing.Answered { started_at = Some t.started_at })
;;

type failure =
  { error : Agent_core.Error.t
  ; route : Route.route
  ; dispatch : Keeper_attempt_dispatch.t
  ; release_at : float option
  ; check_wait : float option
  }

(* The refusal of an account whose usage read found a spent window. The
   decision and its absolute time come from one usage observation, even if the
   scope changes during reporting. *)
let spent_window t =
  let now = Unix.gettimeofday () in
  match Option.bind t.quota_scope (fun scope -> Runtime_quota_window.spent ~scope ~now) with
  | Some { rest = Reset_stated at; cause = Usage_read | Refused _ } ->
    Some (at, Some (Float.max 1.0 (at -. now)))
  | Some { cause = Usage_read; rest = Observed_until at } -> Some (at, None)
  | Some { cause = Refused _; rest = Observed_until _ } | None -> None
;;

(* The evidence follows the failure route, the one classification of this
   error that the keeper's failure handling reads, rather than a second reading
   of the error. That second reading recorded 429, 402 and HardQuota and
   dropped everything else, including a closed runtime connection the route
   calls a server error (RFC-0458 §3.4).

   Answers the error, its route and when its rest ends. They are the
   attempt's own unless a usage read shows that a 403 is a spent quota. *)
let learn t ~walk_owner ~read_usage ~observed_at ~quota_reset_at ~route error =
  let note_failed_attempt failure =
    match Keeper_walk_owner.recorder walk_owner, t.backpressure with
    | Some recorded_by, Some candidate ->
      Backpressure.note_failed_attempt_at
        ~noted_at:observed_at
        ~candidate
        ~failure
        ~recorded_by
    | None, (Some _ | None) | Some _, None -> ()
  in
  let as_answered () =
    error, route, Keeper_walk_rest.failure_deadline ~observed_at ~quota_reset_at route
  in
  match route with
  | Route.Retry_after_observed { retry_class = Route.Rate_limited; retry_after } ->
    (* HTTP 429 and coarse Provider.RateLimit do not identify the exhausted
       resource. Keep that unknown scope and the optional provider hint as
       candidate-only ordering evidence. A shared credential quota rests on
       the distinct HardQuota/402 contract, or on the provider's usage read
       after a 429 that states no wait. *)
    observe t ~observed_at (Standing.Rate_limited { retry_after });
    (* A 429 that states no wait does not say whether a throttle or a spent
       usage window refused the account, and alone it rests the path only the
       throttle floor. Ollama Cloud answers a spent session window this way
       (2026-10-05 and 10-06: 2,185 refusals, each keeper on the lane calling
       again about once a minute for 62 and then 105 minutes). The declared
       [usage-read] answers it as it answers a 403, below. A 429 that states
       its wait has already said how long the path rests. *)
    if Option.is_none (Route.usable_retry_after retry_after) then read_usage ();
    as_answered ()
  | Route.Retry_after_observed { retry_class = Route.Hard_quota source; retry_after } ->
    (* A spent quota that states no reset rests the scope only to the fallback
       cap, a time MASC set: the path comes back then and is refused again
       while the window stays spent. GLM's 1308 states its reset only in
       prose. The provider's declared [usage-read] dates the rest, as after a
       429 without a wait. The refusal is recorded first, so a turn cancelled
       during the read, and a walk that runs meanwhile, still see the path
       rest; a dated window the read finds replaces that observation. A failed
       read leaves the observation, and the next refusal reads again. A
       payment refusal (402) names no usage window and is not read. *)
    let resets_at =
      Keeper_walk_rest.quota_deadline ~observed_at ~quota_reset_at source retry_after
    in
    observe t ~observed_at (Standing.Hard_quota { source; resets_at });
    (match Route.usable_retry_after retry_after, source with
     | None, Route.Provider_quota_refused -> read_usage ()
     | Some _, (Route.Payment_refused | Route.Provider_quota_refused)
     | None, Route.Payment_refused -> ());
    as_answered ()
  | Route.Retry_after_observed { retry_class = Route.Server_error; retry_after = _ } ->
    note_failed_attempt Backpressure.Server_error;
    as_answered ()
  | Route.Retry_after_observed { retry_class = Route.Empty_completion _; retry_after = _ } ->
    (* The provider answered. It disproves an earlier "failed without
       answering" observation and an undated quota, even though this turn
       still fails for having no usable completion. *)
    answered t ~observed_at;
    as_answered ()
  | Route.Retry_after_observed { retry_class = Route.Network_transient; retry_after = _ } ->
    note_failed_attempt Backpressure.Network_transient;
    as_answered ()
  | Route.Retry_after_observed { retry_class = Route.Connection_not_opened; retry_after = _ } ->
    (* The connection did not open, so the request never reached this candidate
       and says nothing about whether it answers. A host that lost its network
       fails every candidate this way at once; a mark on each would reorder
       the lane for every Keeper until each answered again (#38403). Standing
       stays as it was: no mark is added and none is cleared. A host name that
       is wrong for this candidate still shows on every attempt, in the turn
       receipt's walk evidence ([provider_connect_failed], [not_sent]), and in
       the route class when it ends the turn (RFC #52028 §3.6). *)
    as_answered ()
  | Route.Retry_after_observed { retry_class = Route.Provider_timeout; retry_after = _ } ->
    note_failed_attempt Backpressure.Provider_timeout;
    as_answered ()
  | Route.Retry_after_observed { retry_class = Route.Local_admission_timeout; retry_after = _ }
    ->
    (* The wait expired in MASC's own admission before anything was sent, which
       says nothing about the candidate. *)
    as_answered ()
  | Route.Retry_after_observed { retry_class = Route.Provider_capacity; retry_after = _ } ->
    (* A 529 or a provider capacity pool refused this candidate without an
       answer. The next candidate is a different pool. *)
    note_failed_attempt Backpressure.Provider_capacity;
    as_answered ()
  | Route.Rotate_now { rotate = Route.Authorization_refused } ->
    (* A 403 refused the account (e.g. OpenRouter daily key limit, Kimi 5-hour
       window, or a missing entitlement). Structured quota/billing 403s already
       arrived as [Hard_quota] via [Retry.classify_structured_refusal]. For an
       unstructured 403, ask [usage-read] when declared: a spent window rests
       the scope with the provider's stated reset, and the error becomes the
       typed [HardQuota] before it is reported or a same-path deferral is
       judged. A 403 with confirmed headroom or no [usage-read] rotates without
       fabricating a quota rest. *)
    read_usage ();
    (match spent_window t with
     | None -> as_answered ()
     | Some (release_at, retry_after) ->
       let spent =
         Agent_core.Error.Provider
           (Llm_provider.Error.HardQuota
              { provider = t.runtime_id
              ; refusal = Llm_provider.Retry.Limit_spent
              ; retry_after
              ; detail = Agent_core.Error.to_string error
              })
       in
       ( spent
       , Route.route_of_error ~boundary:Route.Agent_core_execution spent
       , Some release_at ))
  | Route.Rotate_now { rotate = Route.Auth_failed } ->
    (* A credential denial rotates to the next candidate within this turn only.
       Held as ordering evidence it would stay until the head itself answered,
       which it never gets to do while a sibling answers, so every new turn
       starts again from the head. The moment goes to
       [Runtime_credential_refusal], which says who reads it and what ends
       it. *)
    observe t ~observed_at (Standing.Credential_refused { noted_at = observed_at });
    as_answered ()
  | Route.Rotate_now
      { rotate =
          ( Route.Model_unavailable
          | Route.Resumable_cli_session
          | Route.Candidates_filtered
          | Route.Runtime_exhausted
          | Route.No_progress_empty
          | Route.No_progress_thinking_only
          | Route.No_progress_truncated
          | Route.Refusal_body_not_received
          | Route.Admission
          | Route.Provider_reported_failure
          | Route.Request_refused
          | Route.Provider_wire_defect
          (* The input outgrew this window; it says nothing about the candidate
             answering a smaller turn (#38984). *)
          | Route.Context_window_exceeded )
      } ->
    (* These candidates answered, or the failure says nothing durable about
       their ability to answer a later turn (RFC-0458 §3.4, §6). The attempt
       notes a refusal without a reason on its scope, and the scope's next
       attempt tells it from a scope that refuses every request
       ([Keeper_scope_probe]); the walk keeps nothing for it. *)
    as_answered ()
  | Route.Rotate_now { rotate = Route.Server_error_not_transient } ->
    (* A 5xx the provider called permanent failed this candidate without an
       answer, the same fact a transient 5xx records. *)
    note_failed_attempt Backpressure.Server_error;
    as_answered ()
  | Route.Exhausted_visible_alive _ | Route.Wait_for_stated_release _ ->
    (* The turn's input or MASC itself failed; another candidate would not do
       better, so this is no evidence about this one. Similarly, a walk wait
       carries existing stated waits and adds no new attempt mark. *)
    as_answered ()
;;

(* When the attempt sent no turn and learned a wait. *)
let check_wait t ~dispatch ~composed ~observed_at ~route error =
  (* A sibling can learn a reset while the probe is in flight. Its refusal may
     carry no date. Only a provider-stated time holds the unsent turn, never
     the local observation's expiry. *)
  let probe_release retry_after =
    match
      Standing.stated_until
        ~now:observed_at
        ~quota_scope_of:(fun t -> t.quota_scope)
        ~candidate_backpressure_of:(fun t -> t.backpressure)
        t
    with
    | Some _ as until -> until
    | None -> Option.map (fun delay -> observed_at +. delay) retry_after
  in
  match (route : Route.route), (composed : Keeper_composed_request.t) with
  | Route.Wait_for_stated_release { release_at; _ }, (Scope_probe_only | Composed _ | Not_composed)
    -> Some release_at
  | ( Route.Retry_after_observed
        { retry_class =
            ( Route.Rate_limited
            | Route.Hard_quota (Route.Payment_refused | Route.Provider_quota_refused) )
        ; retry_after
        }
    , Scope_probe_only ) -> probe_release retry_after
  | ( Route.Retry_after_observed { retry_class = Route.Rate_limited; retry_after = Some delay }
    , Not_composed )
    when dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch ->
    (* A dated preflight refusal left the pending input unsent. [Not_composed]
       alone does not prove that the host was never called. *)
    Option.bind
      (Route.usable_retry_after (Some delay))
      (fun seconds -> probe_release (Some seconds))
  | Route.Rotate_now _, Scope_probe_only when Keeper_scope_probe.refused_without_reason error ->
    probe_release None
  | ( Route.Retry_after_observed
        { retry_class =
            ( Route.Rate_limited
            | Route.Hard_quota (Route.Payment_refused | Route.Provider_quota_refused) )
        ; retry_after = Some _ | None
        }
    , (Composed _ | Not_composed) )
  | ( Route.Retry_after_observed
        { retry_class =
            ( Route.Provider_capacity
            | Route.Empty_completion _
            | Route.Server_error
            | Route.Network_transient
            | Route.Connection_not_opened
            | Route.Provider_timeout
            | Route.Local_admission_timeout )
        ; retry_after = Some _ | None
        }
    , (Scope_probe_only | Composed _ | Not_composed) )
  | ( (Route.Rotate_now _ | Route.Exhausted_visible_alive _)
    , (Scope_probe_only | Composed _ | Not_composed) ) -> None
;;

let settle_failure
      t
      ~walk_owner
      ~read_usage
      ~report
      ~is_last
      ~composed
      ~dispatch
      ~observed_at
      ~quota_reset_at
      reported
  =
  let route =
    Route.route_of_error
      ~has_backup_candidates:(not is_last)
      ~boundary:Route.Agent_core_execution
      reported
  in
  (* A scope check can answer while another attempt records a wait. This wait
     refused the turn locally. Both error observers need to distinguish it from
     a refusal sent back by the probe itself. *)
  let dispatch =
    match route, (composed : Keeper_composed_request.t) with
    | Route.Wait_for_stated_release _, Scope_probe_only ->
      Keeper_attempt_dispatch.Rejected_before_dispatch
    | Route.Wait_for_stated_release _, (Not_composed | Composed _)
    | ( ( Route.Retry_after_observed _
        | Route.Rotate_now _
        | Route.Exhausted_visible_alive _ )
      , (Scope_probe_only | Not_composed | Composed _) ) -> dispatch
  in
  match learn t ~walk_owner ~read_usage ~observed_at ~quota_reset_at ~route reported with
  | error, route, release_at ->
    (* Read before the report, which can outlive a short wait. A past release
       makes the retry claimable immediately. *)
    let check_wait = check_wait t ~dispatch ~composed ~observed_at ~route error in
    report ~dispatch error;
    { error; route; dispatch; release_at; check_wait }
  | exception (Eio.Cancel.Cancelled _ as cancelled) ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* In a fiber the report runs shielded from that cancellation, so a report
       that suspends cannot raise a new [Cancelled] over the original. *)
    (match Fs_compat.execution_context () with
     | Fs_compat.Eio_fiber -> Eio.Cancel.protect (fun () -> report ~dispatch reported)
     | Fs_compat.Non_eio -> report ~dispatch reported);
    Printexc.raise_with_backtrace cancelled backtrace
;;
