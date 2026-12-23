(** Structured terminal-reason surface for keeper turn ledgers.

    - [code: string] field removed; [disposition] is the SSOT.
    - [severity_of_code / summary_of_code / next_action_of_code]
      substring classifiers deleted; severity / summary / next_action
      are now derived via exhaustive matches on
      [Keeper_turn_disposition.t].
    - [normalize_code] retained as a producer-side string preprocessor
      until producers are themselves typed (out of scope for this RFC). *)

type severity = Keeper_turn_disposition.severity =
  | Ok
  | Warn
  | Bad
  | Unknown_bad

type t =
  { disposition : Keeper_turn_disposition.t
  ; source : string
  ; severity : severity
  ; summary : string
  ; next_action : string option
  }

let code t = Keeper_turn_disposition.to_wire t.disposition

let severity_to_string = function
  | Ok -> "ok"
  | Warn -> "warn"
  | Bad -> "bad"
  | Unknown_bad -> "bad"
;;

let make_from_disposition ?(source = "typed") ?summary ?next_action disposition =
  let summary =
    Option.value ~default:(Keeper_turn_disposition.summary disposition) summary
  in
  let next_action =
    match next_action with
    | Some _ as value -> value
    | None -> Keeper_turn_disposition.next_action disposition
  in
  { disposition
  ; source
  ; severity = Keeper_turn_disposition.severity disposition
  ; summary
  ; next_action
  }
;;

let make ?(source = "typed") ?summary ?next_action code =
  let disposition = Keeper_turn_disposition.of_wire code in
  make_from_disposition ~source ?summary ?next_action disposition
;;

let of_disposition ?source ?summary ?next_action disposition =
  let source = Option.value ~default:"typed" source in
  make_from_disposition ~source ?summary ?next_action disposition
;;

let success () = make ~source:"turn_result" "success"
let of_failure ~raw_error:_ err =
  let source = "typed_error" in
  let code () = Keeper_agent_error.terminal_reason_code_of_core_error_typed err in
  let provider ?summary ?next_action () =
    of_disposition ~source ?summary ?next_action (Keeper_turn_disposition.Provider_error (code ()))
  in
  match Keeper_terminal_reason.failure_class err with
  | Keeper_terminal_reason.Effect_review_required reason ->
    of_disposition ~source
      (Keeper_turn_disposition.Effect_review_required
         { reason; code = Keeper_terminal_reason.code_of_core_error err })
  | Keeper_terminal_reason.Runtime_exhausted ->
    of_disposition ~source Keeper_turn_disposition.Runtime_attempts_exhausted
  | Keeper_terminal_reason.Config_invalid
  | Keeper_terminal_reason.Authorization_refused
  | Keeper_terminal_reason.Provider_runtime_failure _
  | Keeper_terminal_reason.Transcript_corruption
  | Keeper_terminal_reason.Official_client_session_refused _
  | Keeper_terminal_reason.Accept_rejected
  | Keeper_terminal_reason.Internal_error
  | Keeper_terminal_reason.No_failure_policy ->
    let account = Keeper_account_refusal.of_core_error err in
    let next_action =
      if Option.exists Keeper_account_refusal.candidate_local account
      then Some "inspect_runtime_attempts"
      else None
    in
    provider ?summary:(Option.map Keeper_account_refusal.to_string account) ?next_action ()
;;

let of_code ?source ?summary ?next_action code =
  let source =
    match source with
    | Some source -> source
    | None -> "wire_code"
  in
  make ~source ?summary ?next_action code
;;

let to_json reason =
  let extra =
    match reason.disposition with
    | Effect_review_required { reason; _ } ->
      [ "effect_review_reason", `String (Keeper_terminal_reason.effect_review_reason_to_wire reason) ]
    | Success | Checkpoint | External_cancel | Input_required | Runtime_attempts_exhausted
    | Provider_error _ | Unknown _ -> []
  in
  `Assoc
    ([ "code", `String (code reason)
    ; "disposition", `String (Keeper_turn_disposition.to_wire reason.disposition)
    ; "source", `String reason.source
    ; "severity", `String (severity_to_string reason.severity)
    ; "summary", `String reason.summary
    ; ( "next_action", Json_util.string_opt_to_json reason.next_action )
    ] @ extra)
;;

let string_member key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String value) when String.trim value <> "" -> Some value
     | _ -> None)
  | _ -> None
;;

(* Diagnostic text may be opaque, including tool IDs on terminal failures.
   Validate known contradictions without interpreting free-form detail. *)
let compatible_diagnostic reason wire =
  match Keeper_turn_disposition.of_wire wire with
  | Success | Checkpoint | External_cancel | Input_required | Runtime_attempts_exhausted -> false
  | Effect_review_required _ | Provider_error _ | Unknown _ ->
    String.trim wire <> ""
    && Option.fold ~none:true ~some:(( = ) reason)
         (Keeper_terminal_reason.effect_review_reason_of_wire wire)
;;

let of_json ?receipt_review json =
  let source = string_member "source" json |> Option.value ~default:"decision_log" in
  let summary = string_member "summary" json in
  let values key =
    match json with
    | `Assoc fields ->
      List.filter_map (fun (k, value) -> if String.equal key k then Some value else None) fields
    | _ -> []
  in
  let codes, dispositions = values "code", values "disposition" in
  let reviewed reason code =
    if compatible_diagnostic reason code then
      Some (of_disposition ~source ?summary
              (Keeper_turn_disposition.Effect_review_required { reason; code }))
    else None
  in
  match values "effect_review_reason" with
  | [ `String name ] ->
    (match codes, dispositions with
     | [ `String code ], [ `String disposition ] when String.equal code disposition ->
       Option.bind (Keeper_terminal_reason.effect_review_reason_of_wire name)
         (fun reason -> reviewed reason code)
     | _ -> None)
  | _ :: _ -> None
  | [] ->
    (* Prior writers recorded the action but no reason. Check cardinality
       before looking at any value, including null and non-review actions. *)
    let ordinary wire =
      if String.trim wire = "" then None
      else
        match values "next_action" with
        | [] | [ `Null ] -> Some (of_code ~source ?summary wire)
        | [ `String action ] when String.equal action Keeper_turn_disposition.effect_review_action ->
          (* Old writers could omit the repeated disposition. Require
             the original diagnostic and an agreeing, typed receipt. *)
          (match codes, receipt_review with
           | [ `String code ], Some (reason, expected) when String.equal code expected ->
             reviewed reason code
           | _ -> None)
        | [ `String action ] ->
          let next_action = if String.trim action = "" then None else Some action in
          Some (of_code ~source ?summary ?next_action wire)
        | _ -> None
    in
    match codes, dispositions with
    | [ `String wire ], [] | [], [ `String wire ] -> ordinary wire
    | [ `String wire ], [ `String disposition ] when String.equal wire disposition ->
      ordinary wire
    | _ -> None
;;
