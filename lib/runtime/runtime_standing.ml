(* See the [.mli]. The decision is [Runtime_standing_laws]; this module only
   reads the stores into the laws' types and names the result on the wire. *)

module L = Runtime_standing_laws
module Backpressure = Runtime_candidate_backpressure
module Window = Runtime_quota_window

type standing = float L.standing

type declared_credential =
  | Usable
  | No_program
  | No_key
  | No_login

(* When each fact about the account was last noted. What a
   [declared_credential] says is not here: no call notes it. *)
type noted =
  { credential : float option
  ; payment : float option
  ; window : float option
  ; every_request : float option
  }

type scope_reading =
  { usage : Runtime_provider_usage_window.scope_state
  ; declared : declared_credential
  ; noted : noted
  ; rest : float L.scope_rest option
  ; quota_rest : Window.spent option
  }

open Runtime_standing_time

let read_noted ~scope unanswered =
  let nothing = { credential = None; payment = None; window = None; every_request = None } in
  (* A refusal without a reason says nothing about the account; the smallest
     request refused the same way does (RFC Q1). *)
  let refused =
    match Runtime_credential_refusal.refused ~scope with
    | Some (Runtime_credential_refusal.Credential_rejected, at) ->
      { nothing with credential = Some at }
    | Some (Runtime_credential_refusal.Every_request_refused, at) ->
      { nothing with every_request = Some at }
    | Some (Runtime_credential_refusal.Refused_without_reason, (_ : float)) | None -> nothing
  in
  let later held at = Some (Option.fold ~none:at ~some:(Float.max at) held) in
  List.fold_left
    (fun noted (cause, at) ->
       match Window.standing_cause cause with
       | L.Scope_payment -> { noted with payment = later noted.payment at }
       | L.Scope_window -> { noted with window = later noted.window at })
    refused unanswered

let read_scope ~now ~credential ~scope =
  let { Window.spent; unanswered } = Window.read ~scope ~now in
  { usage = Runtime_provider_usage_window.state ~scope
  ; declared = credential
  ; noted = read_noted ~scope unanswered
  ; rest = Option.map Window.standing_rest spent
  ; quota_rest = spent
  }

let facts { declared; noted; _ } =
  let no_program, no_key, no_login =
    match declared with
    | Usable -> false, false, false
    | No_program -> true, false, false
    | No_key -> false, true, false
    | No_login -> false, false, true
  in
  { L.af_program_missing = no_program
  ; af_key_missing = no_key
  ; af_credential_refused = no_login || Option.is_some noted.credential
  ; af_payment_refused_undated = Option.is_some noted.payment
  ; af_quota_refused_undated = Option.is_some noted.window
  ; af_every_request_refused = Option.is_some noted.every_request
  }

let account_fact_noted_at reading =
  match L.account_cause (facts reading) with
  | Some L.Cause_credential -> reading.noted.credential
  | Some L.Cause_payment -> reading.noted.payment
  | Some L.Cause_window -> reading.noted.window
  | Some L.Cause_request -> reading.noted.every_request
  (* No call notes a missing program or key, and the law names none of the other
     three for an account. *)
  | Some
      ( L.Cause_program_missing
      | L.Cause_key_missing
      | L.Cause_rate
      | L.Cause_provider
      | L.Cause_connection )
  | None -> None

let usage reading = reading.usage

let cell_of backpressure answered =
  let success =
    Option.map
      (fun { Backpressure.started_at; at } -> { L.an_started_at = started_at; an_at = at })
      answered
  in
  Runtime_candidate_backpressure_state.to_law_cell ?success backpressure

let decide ~now ~rest_sec reading candidate backpressure answered =
  let reset = Runtime_acp_admission.reset_in ~now ~usage:reading.usage candidate in
  let rest = L.ModelPool.project lt Display now reading.rest reset in
  L.runtime_standing lt (rate_rest_end ~rest_sec) now (facts reading) rest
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
  ; account_fact_noted_at : float option
  }

let reader ~now ~rest_sec =
  let module Scopes = Window.Scope_table in
  let scopes = Scopes.create 8 in
  fun ~credential ~scope candidate ->
    let reading =
      match Scopes.find_opt scopes scope with
      | Some reading -> { reading with declared = credential }
      | None ->
        let reading = read_scope ~now ~scope ~credential in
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
    ; account_fact_noted_at = account_fact_noted_at reading
    }

let account ~now reading standings =
  L.account_standing lt now (facts reading) reading.rest standings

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
  | L.Cause_program_missing -> "program_missing"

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
