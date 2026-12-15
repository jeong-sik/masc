(* See the [.mli]. The decision is [Runtime_standing_laws]; this module only
   reads the stores into the laws' types and names the result on the wire. *)

module L = Runtime_standing_laws
module Backpressure = Runtime_candidate_backpressure
module Window = Runtime_quota_window

type standing = float L.standing

type scope_reading =
  { facts : L.account_facts
  ; rest : float L.scope_rest option
  }

(* [Float.compare], not [<]: the laws assume a strict weak order, and [<] is
   not one on NaN. *)
let lt a b = Float.compare a b < 0

let scope_rest_cause : Window.cause -> L.scope_rest_cause = function
  | Window.Refused Window.Payment_refused -> L.Scope_payment
  | Window.Refused Window.Provider_quota_refused | Window.Usage_read -> L.Scope_window

let rest_of_spent spent =
  Option.map
    (fun { Window.cause; rest = window_rest } ->
       let sr_until, sr_by =
         match window_rest with
         | Window.Reset_stated at -> at, L.By_provider
         | Window.Observed_until at -> at, L.By_masc
       in
       { L.sr_until; sr_by; sr_cause = scope_rest_cause cause })
    spent

let read_scope ~now ~key_missing ~scope =
  let spent = Window.spent ~scope ~now in
  let rest = rest_of_spent spent in
  let undated =
    match spent with
    | Some { Window.cause; rest = Window.Observed_until _ } -> Some (scope_rest_cause cause)
    | Some { Window.cause = _; rest = Window.Reset_stated _ } | None -> None
  in
  (* A refusal without a reason says nothing about the account; the smallest
     request refused the same way does (RFC Q1). *)
  let credential_refused, every_request_refused =
    match Runtime_credential_refusal.refused ~scope with
    | Some (Runtime_credential_refusal.Credential_rejected, (_ : float)) -> true, false
    | Some (Runtime_credential_refusal.Every_request_refused, (_ : float)) -> false, true
    | Some (Runtime_credential_refusal.Refused_without_reason, (_ : float)) | None ->
      false, false
  in
  let facts =
    { L.af_key_missing = key_missing
    ; af_credential_refused = credential_refused
    ; af_payment_refused_undated =
        (match undated with
         | Some L.Scope_payment -> true
         | Some L.Scope_window | None -> false)
    ; af_quota_refused_undated =
        (match undated with
         | Some L.Scope_window -> true
         | Some L.Scope_payment | None -> false)
    ; af_every_request_refused = every_request_refused
    }
  in
  { facts; rest }

let law_failure : Backpressure.attempt_failure -> L.attempt_failure = function
  | Backpressure.Server_error -> L.Server_error
  | Backpressure.Provider_capacity -> L.Provider_capacity
  | Backpressure.Network_transient -> L.Network_transient
  | Backpressure.Provider_timeout -> L.Provider_timeout

(* The cell keeps a usable Retry-After (zero, negative and non-finite hints
   are no hint), so its end is the noted time plus that wait. *)
let cell_of (backpressure : Backpressure.candidate_backpressure)
    (answered : Backpressure.answered option) : (float, Backpressure.recorder) L.cell =
  { L.c_rate =
      Option.map
        (fun (Backpressure.Unknown_scope_rate_limit { noted_at; retry_after }) ->
           { L.rl_noted_at = noted_at
           ; rl_retry_ends = Option.map (fun wait -> noted_at +. wait) retry_after
           })
        backpressure.Backpressure.rate_limit
  ; c_failed =
      Option.map
        (fun (Backpressure.Failed_attempt { noted_at; failure; recorded_by }) ->
           { L.fa_noted_at = noted_at
           ; fa_failure = law_failure failure
           ; fa_recorded_by = recorded_by
           })
        backpressure.Backpressure.failed_attempt
  ; c_success =
      Option.map
        (fun { Backpressure.started_at; at } -> { L.an_started_at = started_at; an_at = at })
        answered
  }

(* The walk's rest end, [noted_at +. rest_sec ~retry_after]. The laws hold the
   hint as its end, so the wait is taken back as [ends -. noted_at]. The two
   are Unix times of the same magnitude, so the subtraction is exact and gives
   the wait the end was rounded from; with a wait of a second or more the
   rest end is then the same float as the end. *)
let rate_rest_end ~rest_sec (limit : float L.rate_limit) =
  let noted_at = limit.L.rl_noted_at in
  noted_at
  +. rest_sec ~retry_after:(Option.map (fun ends -> ends -. noted_at) limit.L.rl_retry_ends)

let runtime ~now ~rest_sec { facts; rest } candidate =
  let backpressure, answered = Backpressure.display_evidence ~now ~candidate ~rest_sec in
  ( L.runtime_standing lt (rate_rest_end ~rest_sec) now facts rest
      (cell_of backpressure answered)
  , answered )

let account ~now { facts; rest } standings = L.account_standing lt now facts rest standings

let next_change ~now ~rest_sec ~scope candidate =
  let rest = rest_of_spent (Window.spent ~scope ~now) in
  let backpressure, answered = Backpressure.standing_evidence ~now ~candidate in
  L.next_change lt (rate_rest_end ~rest_sec) now rest (cell_of backpressure answered)

let state_to_wire : L.state -> string = function
  | L.Blocked_account -> "blocked_account"
  | L.Deferred -> "deferred"
  | L.Blocked -> "blocked"
  | L.Verified -> "verified"
  | L.Unverified -> "unverified"

let cause_to_wire : L.cause -> string = function
  | L.Cause_rate -> "rate"
  | L.Cause_window -> "window"
  | L.Cause_payment -> "payment"
  | L.Cause_credential -> "credential"
  | L.Cause_provider -> "provider"
  | L.Cause_connection -> "connection"
  | L.Cause_request -> "request"
  | L.Cause_key_missing -> "key_missing"

let until_by_to_wire : L.until_by -> string = function
  | L.By_provider -> "provider"
  | L.By_masc -> "masc"

let to_json (standing : standing) : Yojson.Safe.t =
  let until, until_by =
    match standing.L.st_until with
    | Some (at, by) -> `Float at, `String (until_by_to_wire by)
    | None -> `Null, `Null
  in
  `Assoc
    [ "state", `String (state_to_wire standing.L.st_state)
    ; ( "cause"
      , match standing.L.st_cause with
        | Some cause -> `String (cause_to_wire cause)
        | None -> `Null )
    ; "until", until
    ; "until_by", until_by
    ]

let answered_to_json : Backpressure.answered option -> Yojson.Safe.t = function
  | None -> `Null
  | Some { Backpressure.started_at; at } ->
    `Assoc
      [ ( "started_at"
        , match started_at with
          | Some started -> `Float started
          | None -> `Null )
      ; "at", `Float at
      ]
