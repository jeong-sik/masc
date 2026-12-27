module String_set = Set.Make (String)

let strict_string_opt key args =
  match args with
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | None -> Ok None
     | Some (`String value) -> Ok (Some value)
     | Some _ -> Error (Printf.sprintf "%s must be a string" key))
  | _ -> Error "tool arguments must be a JSON object"
;;

let strict_int_opt key args =
  match args with
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | None -> Ok None
     | Some (`Int value) -> Ok (Some value)
     | Some _ -> Error (Printf.sprintf "%s must be an integer" key))
  | _ -> Error "tool arguments must be a JSON object"
;;

let optional_text fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String value) ->
    (match String.trim value with
     | "" -> Ok None
     | value -> Ok (Some value))
  | Some _ -> Error (name ^ " must be a string")
;;

let required_text fields name =
  Result.bind (optional_text fields name) (Option.to_result ~none:(name ^ " is required"))
;;

let discord_tool_error ~code message =
  Keeper_tool_execution.failure
    ~class_:(Tool_args.failure_class_of_error_code code)
    (Tool_args.error_response_typed ~code message)
;;

let discord_rest_error (error : Discord_rest_client.error) =
  let code =
    match error with
    | Request_refused _ -> Tool_args.Validation_error
    | Delivery_withdrawn -> Tool_args.Permission_denied
    | Delivery_unverified -> Tool_args.Internal_error
    | Network _ -> Tool_args.External_service_unavailable
    | Rate_limited _ -> Tool_args.Rate_limited
    | Http_status { code = status; _ }
    | Discord_api { http_status = status; _ } ->
      (match status with
       | 400 -> Tool_args.Validation_error
       | 401 -> Tool_args.Auth_required
       | 403 -> Tool_args.Permission_denied
       | 404 -> Tool_args.Not_found
       | 409 -> Tool_args.Conflict
       | 408 | 504 -> Tool_args.Timeout
       | 429 -> Tool_args.Rate_limited
       | status when status >= 500 && status <= 599 ->
         Tool_args.External_service_unavailable
       | _ -> Tool_args.Internal_error)
    | Other _ -> Tool_args.Internal_error
  in
  discord_tool_error
    ~code
    (Format.asprintf "Discord read failed: %a" Discord_rest_client.pp_error error)
;;

let discord_token () =
  match Env_config_discord.bot_token_opt () with
  | Some token -> Ok token
  | None -> Error "DISCORD_BOT_TOKEN is unset or empty"
;;

let discord_snowflake ~field value =
  match Discord_rest_client.snowflake_of_string value with
  | Ok value -> Ok value
  | Error message -> Error (Printf.sprintf "%s: %s" field message)

let discord_optional_snowflake ~field = function
  | None -> Ok None
  | Some value ->
    (match discord_snowflake ~field value with
     | Ok value -> Ok (Some value)
     | Error message -> Error message)

let discord_validate_unique_fields ~context fields =
  let rec loop seen = function
    | [] -> Ok ()
    | (key, _) :: rest ->
      if String_set.mem key seen then
        Error (Printf.sprintf "%s contains duplicate field %S" context key)
      else loop (String_set.add key seen) rest
  in
  loop String_set.empty fields

let discord_validate_unique_object ~context = function
  | `Assoc fields -> discord_validate_unique_fields ~context fields
  | _ -> Error (Printf.sprintf "%s is not an object" context)
;;

(* Whether Discord applied a request that answered with an error. A reaction
   and a thread start are one request each, so nothing is applied in parts. *)
let discord_single_request_disposition = function
  | Channel_gate_discord_state.Missing_token -> Tool_result.Proven_pre_effect
  | Channel_gate_discord_state.Rest_error error ->
    if Discord_rest_client.rejected_before_effect error
    then Tool_result.Proven_pre_effect
    else Tool_result.Effect_outcome_unknown
  | Channel_gate_discord_state.Partially_posted _ -> Tool_result.Effect_outcome_unknown
;;
