module Client = System_one_client

let schema = "masc.health.system_one.v1"

let iso at = Masc_domain.iso8601_of_unix_seconds at

let same_destination (a : Client.destination_id) (b : Client.destination_id) =
  String.equal a.destination_uri b.destination_uri && String.equal a.model b.model
;;

let outcome_of outcomes destination =
  List.find_map
    (fun (asked, outcome) -> if same_destination asked destination then Some outcome else None)
    outcomes
;;

(* Only explicit billing or credential evidence asks the operator to act. *)
let operator_can_fix : Client.refusal_class -> bool = function
  | Payment_required | Credential_refused -> true
  | Runtime_unavailable | Runtime_busy
  | Rate_limited | Server_error | Request_refused | Response_unusable | Transport -> false
;;

let outcome_json : Client.destination_outcome option -> Yojson.Safe.t = function
  | None -> `Assoc [ "kind", `String "not_asked" ]
  | Some (Answered { at }) -> `Assoc [ "kind", `String "answered"; "at", `String (iso at) ]
  | Some (Refusing { since; last_at; last; last_answer_at }) ->
    `Assoc
      [ "kind", `String "refusing"
      ; "since", `String (iso since)
      ; "last_at", `String (iso last_at)
      ; "last", `String (Client.refusal_class_to_string last)
      ; ( "last_answer_at"
        , match last_answer_at with
          | Some at -> `String (iso at)
          | None -> `Null )
      ]
;;

let section_fields ~configured ~outcomes =
  match configured with
  | Error reason ->
    [ "schema", `String schema
      ; "status", `String "disabled"
      ; "reason", `String (System_one_config.unavailable_reason_to_string reason)
      ; "operator_action_required", `Bool false
      ; "operator_action_reasons", `List []
      ; "status_reasons", `List []
      ; "destinations", `List []
      ]
  | Ok (first, rest) ->
    let rows =
      List.map (fun destination -> destination, outcome_of outcomes destination) (first :: rest)
    in
    let refusing =
      List.filter_map
        (fun ((destination : Client.destination_id), outcome) ->
           match outcome with
           | Some (Client.Refusing { since; last; _ }) -> Some (destination, since, last)
           | Some (Client.Answered _) | None -> None)
        rows
    in
    let action_reasons =
      List.filter_map
        (fun ((destination : Client.destination_id), since, last) ->
           if operator_can_fix last
           then
             Some
               (Printf.sprintf "%s %s since=%s" (Client.refusal_class_to_string last)
                  destination.destination_uri (iso since))
           else None)
        refusing
    in
    let status_reasons =
      List.map
        (fun ((destination : Client.destination_id), _, last) ->
           Printf.sprintf "%s %s" (Client.refusal_class_to_string last) destination.destination_uri)
        refusing
    in
    let asked = List.exists (fun (_, outcome) -> Option.is_some outcome) rows in
    let every_one_refusing =
      List.for_all
        (fun (_, outcome) ->
           match outcome with
           | Some (Client.Refusing _) -> true
           | Some (Client.Answered _) | None -> false)
        rows
    in
    let status =
      if not asked then Health_status.Idle
      else if every_one_refusing then Health_status.Degraded
      else if action_reasons <> [] then Health_status.Warning
      else Health_status.Ok
    in
    [ "schema", `String schema
      ; "status", `String (Health_status.to_string status)
      ; "operator_action_required", `Bool (action_reasons <> [])
      ; "operator_action_reasons", Json_encode.string_list action_reasons
      ; "status_reasons", Json_encode.string_list status_reasons
      ; ( "destinations"
        , `List
            (List.map
               (fun (destination, outcome) ->
                  `Assoc
                    [ "destination", Client.destination_id_to_yojson destination
                    ; "outcome", outcome_json outcome
                    ])
               rows) )
      ]
;;

let section_json ~configured ~outcomes = `Assoc (section_fields ~configured ~outcomes)

let health_json () =
  let module Config = System_one_config in
  let policy = Config.current () in
  let outcomes = Client.destination_outcomes () in
  let routes =
    Config.enabled_jobs policy
    |> List.map (fun job ->
      let configured =
        Config.lane_destinations ~account_request:Runtime_account_access.Operator_call policy job
        |> Result.map Client.identify_all
      in
      job, configured)
  in
  let destinations =
    List.concat_map
      (function _, Ok (first, rest) -> first :: rest | _, Error _ -> [])
      routes
    |> List.fold_left
         (fun seen destination ->
            if List.exists (same_destination destination) seen then seen else destination :: seen)
         []
    |> List.rev
  in
  let configured =
    match destinations, routes with
    | first :: rest, _ -> Ok (first, rest)
    | [], (_, result) :: _ -> result
    | [], [] -> Error Config.Lane_disabled
  in
  let jobs =
    List.map
      (fun (job, configured) ->
         let route =
           match Config.configured_route policy job with
           | None -> [ "kind", `String "unconfigured" ]
           | Some (Model_order name) -> [ "kind", `String "order"; "order", `String name ]
           | Some (Decision_servers _) -> [ "kind", `String "servers" ]
         in
         Runtime_schema.system_one_job_key job,
         `Assoc (route @ section_fields ~configured ~outcomes))
      routes
  in
  `Assoc (("jobs", `Assoc jobs) :: section_fields ~configured ~outcomes)
;;
