(* See the [.mli]. The decision is [Runtime_standing_laws]; this module only
   reads the stores into the laws' types and names the result on the wire. *)

module L = Runtime_standing_laws
module Backpressure = Runtime_candidate_backpressure
module Window = Runtime_quota_window

type standing = float L.standing

type scope_reading =
  { usage : Runtime_provider_usage_window.scope_state
  ; facts : L.account_facts
  ; rest : float L.scope_rest option
  ; quota_rest : Window.spent option
  ; credential_refused_at : float option
  }

open Runtime_standing_time

let read_scope ~now ~key_missing ~scope =
  let spent = Window.spent ~scope ~now in
  let rest = Option.map Window.standing_rest spent in
  let undated =
    match rest with
    | Some { L.sr_by = L.By_masc; sr_cause; _ } -> Some sr_cause
    | Some { L.sr_by = L.By_provider; _ } | None -> None
  in
  (* A refusal without a reason says nothing about the account; the smallest
     request refused the same way does (RFC Q1). *)
  let credential_refused_at, every_request_refused =
    match Runtime_credential_refusal.refused ~scope with
    | Some (Runtime_credential_refusal.Credential_rejected, at) -> Some at, false
    | Some (Runtime_credential_refusal.Every_request_refused, (_ : float)) -> None, true
    | Some (Runtime_credential_refusal.Refused_without_reason, (_ : float)) | None ->
      None, false
  in
  let facts =
    { L.af_key_missing = key_missing
    ; af_credential_refused = Option.is_some credential_refused_at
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
  let usage = Runtime_provider_usage_window.state ~scope in
  { facts; rest; quota_rest = spent; credential_refused_at; usage }

let usage reading = reading.usage

let cell_of backpressure answered =
  let success =
    Option.map
      (fun { Backpressure.started_at; at } -> { L.an_started_at = started_at; an_at = at })
      answered
  in
  Runtime_candidate_backpressure_state.to_law_cell ?success backpressure

let decide ~now ~rest_sec { facts; rest; usage; _ } candidate backpressure answered =
  let reset = Runtime_acp_admission.reset_in ~now ~usage candidate in
  let rest = L.ModelPool.project lt Display now rest reset in
  L.runtime_standing lt (rate_rest_end ~rest_sec) now facts rest
    (cell_of backpressure answered)

let runtime ~now ~rest_sec scope candidate =
  let observation = Backpressure.observe_at ~now ~candidate in
  let backpressure, answered = Backpressure.release_evidence ~rest_sec observation in
  decide ~now ~rest_sec scope candidate backpressure answered, answered

type runtime_reading =
  { standing : standing
  ; last_answered : Backpressure.answered option
  ; rate_limit : Backpressure.rate_limit option
  ; failed_attempt : Backpressure.failed_attempt option
  ; quota_rest : Window.spent option
  ; credential_refused_at : float option
  }

let reader ~now ~rest_sec =
  let module Scopes = Window.Scope_table in
  let scopes = Scopes.create 8 in
  fun ~key_missing ~scope candidate ->
    let reading =
      match Scopes.find_opt scopes scope with
      | Some reading when Bool.equal reading.facts.af_key_missing key_missing -> reading
      | Some reading ->
        { reading with facts = { reading.facts with af_key_missing = key_missing } }
      | None ->
        let reading = read_scope ~now ~scope ~key_missing in
        Scopes.add scopes scope reading;
        reading
    in
    let observation = Backpressure.observe_at ~now ~candidate in
    let pressure, last_answered = Backpressure.release_evidence ~rest_sec observation in
    { standing = decide ~now ~rest_sec reading candidate pressure last_answered
    ; last_answered
    ; rate_limit = Backpressure.raw_rate observation
    ; failed_attempt = pressure.failed_attempt
    ; quota_rest = reading.quota_rest
    ; credential_refused_at = reading.credential_refused_at
    }

let account ~now { facts; rest; _ } standings = L.account_standing lt now facts rest standings

let next_change ~now ~rest_sec ~scope candidate =
  let rest = Window.standing_at ~scope ~now in
  let backpressure, answered = Backpressure.standing_evidence ~now ~candidate in
  let previous =
    L.next_change lt (rate_rest_end ~rest_sec) now rest (cell_of backpressure answered)
  in
  L.ModelPool.next lt now previous (Runtime_acp_admission.reset_at ~now ~scope candidate)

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
