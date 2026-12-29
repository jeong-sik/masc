type token =
  | App_token
  | Bot_token

type failure =
  | Refused of { token : token; error : Slack_app.slack_call_error }
  | No_answer of { token : token; error : Slack_app.slack_call_error }

type slack =
  { ask_bot : bot_token:string -> (Server_slack_open_call.checked_bot, Slack_app.slack_call_error) result
  ; ask_app : app_token:string -> (string, Slack_app.slack_call_error) result
  }

type checked =
  { keeper_name : string
  ; tokens : Server_slack_keeper_apps.tokens
  ; bot : Server_slack_open_call.checked_bot
  ; opening : Slack_socket_client.opening
  }
(** One assignment to save and start. Only the two supplied tokens and
    the app ID verified by Slack belong in the private app file. *)

type refusal =
  | Token of failure
  | Already_assigned of string
  | Identification_pending

let slack_api ~clock =
  let once result = Result.map_error Slack_app.call_error_of_rest result in
  { ask_bot =
      (fun ~bot_token ->
        Server_slack_open_call.identify ~on_scopes:ignore
          ~auth_test:(fun () -> once (Slack_rest_client.auth_test ~wait:Return_at_once ~clock ~token:bot_token ()))
          ~bots_info:(fun ~bot_id ->
            once (Slack_rest_client.bots_info ~wait:Return_at_once ~clock ~token:bot_token ~bot_id ()))
          ~users_info:(fun ~user_id ->
            Slack_rest_client.users_info ~wait:Return_at_once ~clock ~token:bot_token ~user_id ()))
  ; ask_app = (fun ~app_token -> Slack_socket_client.fetch_wss_url ~clock ~app_token ())
  }
;;

(* Only an [ok=false] answer that names a code is a refusal. A status code, a
   body that could not be read, or an [ok=false] answer without a code says
   nothing about the token: the REST client reports the last as [Other], which
   arrives here as [Malformed_response]. [Unknown] is a code this server does
   not classify. *)
let failure_of ~token (error : Slack_app.slack_call_error) =
  match error with
  | Slack_api (Auth_rejected _ | Missing_scope | Unknown _) -> Refused { token; error }
  | Slack_api (Transient _)
  | Call_withdrawn | Network _ | Rate_limited | Server_error _ | Http_status _ | Malformed_response _ ->
    No_answer { token; error }
;;

let check ?(other_reservations = []) slack ~keeper_name (tokens : Server_slack_keeper_apps.tokens) =
  let open Result.Syntax in
  let of_call token result =
    Result.map_error (fun error -> Token (failure_of ~token error)) result
  in
  let* bot = of_call Bot_token (slack.ask_bot ~bot_token:tokens.bot_token) in
  let app_id = bot.identity.bot_app_id in
  let* () =
    match List.find_opt (fun (_, id) -> String.equal app_id id) other_reservations with
    | Some (other, _) -> Error (Already_assigned other)
    | None -> Ok ()
  in
  let available () =
    match Slack_apps.check_assignment ~keeper_name ~bot_token:tokens.bot_token ~app_id with
    | Slack_apps.Available -> Ok ()
    | Assigned other -> Error (Already_assigned other)
    | Identification_pending -> Error Identification_pending
  in
  let* () = available () in
  let* url = of_call App_token (slack.ask_app ~app_token:tokens.app_token) in
  let* () = available () in
  Ok { keeper_name; tokens; bot; opening = Slack_socket_client.opening url }
;;

let token_wire = function
  | App_token -> "app"
  | Bot_token -> "bot"
;;

let token_label = function
  | App_token -> "app token"
  | Bot_token -> "bot token"
;;

(* The body of an unexpected HTTP status, and the text of an answer that could
   not be read, are whatever stood between here and Slack (a proxy's page, for
   one). Neither is passed on: the kind of failure is enough to say that no
   answer came. *)
let detail : Slack_app.slack_call_error -> string = function
  | Http_status { code; body = _ } -> Printf.sprintf "HTTP %d" code
  | Malformed_response (_ : string) -> "unreadable answer"
  | (Call_withdrawn | Network _ | Rate_limited | Server_error _ | Slack_api _) as error ->
    Slack_app.call_error_to_string error
;;

let failure_message = function
  | Refused { token; error } ->
    Printf.sprintf
      "Slack did not accept the %s (%s); nothing was changed"
      (token_label token)
      (detail error)
  | No_answer { token; error } ->
    Printf.sprintf
      "the %s could not be checked with Slack (%s); nothing was changed"
      (token_label token)
      (detail error)
;;

let failure_json failure =
  let token, outcome, error =
    match failure with
    | Refused { token; error } -> token, "refused", error
    | No_answer { token; error } -> token, "no_answer", error
  in
  `Assoc
    [ "token", `String (token_wire token)
    ; "outcome", `String outcome
    ; "detail", `String (detail error)
    ]
;;
