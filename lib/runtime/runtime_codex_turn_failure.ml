module Error_info = Runtime_codex_error.Codex_error_info

type t =
  | Context_window_exceeded of { message : string }
  | Failed of
      { detail : string
      ; info : Error_info.t option
      }

(* Human prose and ad-hoc scalar fields are observational detail only. *)
let detail ~message error =
  let annotation (name, value) =
    let named text = Some (name ^ "=" ^ text) in
    match value with
    | `String text when String.trim text <> "" -> named (String.trim text)
    | `Int value -> named (string_of_int value)
    | `Intlit value -> named value
    | `Bool value -> named (string_of_bool value)
    | `Float value -> named (Printf.sprintf "%g" value)
    | `String _ | `Null | `Assoc _ | `List _ -> None
  in
  match List.filter_map annotation (List.remove_assoc "message" error) with
  | [] -> message
  | annotations -> message ^ " (" ^ String.concat " " annotations ^ ")"
;;

(* Codex can carry a Responses WebSocket error as a JSON-encoded [message]
   with [codexErrorInfo=other]. Decode that provider envelope, not its prose,
   so its context refusal reaches the same effect-aware recovery as the
   official enum. An explicit classification other than [other] still wins. *)
let wraps_context_window_error message =
  let has fields (name, value) =
    Option.equal Yojson.Safe.equal (List.assoc_opt name fields) (Some value)
  in
  let refuses_context error =
    List.for_all
      (has error)
      [ "type", `String "invalid_request_error"
      ; "param", `String "input"
      ; "code", `String "context_length_exceeded"
      ]
  in
  match Yojson.Safe.from_string message with
  | exception Yojson.Json_error _ -> false
  | `Assoc fields as json ->
    let unique =
      Runtime_codex_error.Shared_json.validate_unique_object_keys
        ~stage:"Responses error"
        ~path:"$"
        json
    in
    Result.is_ok unique
    && List.for_all (has fields) [ "type", `String "error"; "status", `Int 400 ]
    &&
    (match List.assoc_opt "error" fields with
     | Some (`Assoc error) -> refuses_context error
     | Some _ | None -> false)
  | _ -> false
;;

let named_info : string -> Error_info.t option = function
  | "sessionBudgetExceeded" -> Some Session_budget_exceeded
  | "usageLimitExceeded" -> Some Usage_limit_exceeded
  | "rateLimitExceeded" -> Some Rate_limit_exceeded
  | "serverOverloaded" -> Some Server_overloaded
  | "cyberPolicy" -> Some Cyber_policy
  | "misalignmentPolicyViolation" -> Some Misalignment_policy_violation
  | "internalServerError" -> Some Internal_server_error
  | "unauthorized" -> Some Unauthorized
  | "badRequest" -> Some Bad_request
  | "threadRollbackFailed" -> Some Thread_rollback_failed
  | "sandboxError" -> Some Sandbox_error
  | "other" -> Some Other
  | _ -> None
;;

let info_with_payload name payload : Error_info.t option =
  let with_status (info : int option -> Error_info.t) =
    match List.assoc_opt "httpStatusCode" payload with
    | None | Some `Null -> Some (info None)
    | Some (`Int status) -> Some (info (Some status))
    | Some _ -> None
  in
  match name with
  | "httpConnectionFailed" ->
    with_status (fun http_status_code -> Http_connection_failed { http_status_code })
  | "responseStreamConnectionFailed" ->
    with_status (fun http_status_code ->
      Response_stream_connection_failed { http_status_code })
  | "responseStreamDisconnected" ->
    with_status (fun http_status_code -> Response_stream_disconnected { http_status_code })
  | "responseTooManyFailedAttempts" ->
    with_status (fun http_status_code ->
      Response_too_many_failed_attempts { http_status_code })
  | "activeTurnNotSteerable" ->
    (match List.assoc_opt "turnKind" payload with
     | Some (`String "review") -> Some (Active_turn_not_steerable { turn_kind = Review })
     | Some (`String "compact") -> Some (Active_turn_not_steerable { turn_kind = Compact })
     | Some _ | None -> None)
  | _ -> None
;;

(* What the schema does not name is kept whole. *)
let info_of_json json =
  let known =
    match json with
    | `String name -> named_info name
    | `Assoc [ (name, `Assoc payload) ] -> info_with_payload name payload
    | _ -> None
  in
  Option.value known ~default:(Error_info.Unrecognized json)
;;

let reported error =
  match List.assoc_opt "codexErrorInfo" error with
  | None | Some `Null -> None
  | Some json -> Some json
;;

let of_error ~message error =
  match reported error with
  | Some (`String "contextWindowExceeded") -> Context_window_exceeded { message }
  | (None | Some (`String "other")) when wraps_context_window_error message ->
    Context_window_exceeded { message }
  | info -> Failed { detail = detail ~message error; info = Option.map info_of_json info }
;;

let of_turn turn =
  match List.assoc_opt "error" turn with
  | Some (`Assoc error) ->
    let message =
      match List.assoc_opt "message" error with
      | Some (`String message) when String.trim message <> "" -> String.trim message
      | Some _ | None -> "turn failed without a typed error message"
    in
    of_error ~message error
  | Some _ | None -> Failed { detail = "turn failed without an error object"; info = None }
;;

let to_error ~tool_effect_attempted ~response_emitted = function
  | Context_window_exceeded { message } ->
    Runtime_codex_error.Context_window_exceeded
      { message; tool_effect_attempted; response_emitted }
  | Failed { detail; info } ->
    Runtime_codex_error.Turn_failed
      { detail; codex_error_info = info; tool_effect_attempted; response_emitted }
;;

let status_of_info : Error_info.t -> int option = function
  | Http_connection_failed { http_status_code }
  | Response_stream_connection_failed { http_status_code }
  | Response_stream_disconnected { http_status_code }
  | Response_too_many_failed_attempts { http_status_code } -> http_status_code
  | Session_budget_exceeded
  | Usage_limit_exceeded
  | Rate_limit_exceeded
  | Server_overloaded
  | Cyber_policy
  | Misalignment_policy_violation
  | Internal_server_error
  | Unauthorized
  | Bad_request
  | Thread_rollback_failed
  | Sandbox_error
  | Other
  | Active_turn_not_steerable _
  | Unrecognized _ -> None
;;

let http_status error =
  match Option.bind (reported error) (fun json -> status_of_info (info_of_json json)) with
  | Some status when status >= 400 && status <= 599 -> Some status
  | Some _ | None -> None
;;
