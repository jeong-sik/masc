module D = Discord_rest_client
module T = Telegram_rest_client
module S = Slack_rest_client
module I = Imessage_chat_db
module Access = Server_auth_context

type target = Discord | Telegram | Imessage | Slack of Slack_app.t

let parse body =
  match Yojson.Safe.from_string body with
  | `Assoc ["name", `String "discord"] -> Some Discord
  | `Assoc ["name", `String "telegram"] -> Some Telegram
  | `Assoc ["name", `String "imessage"] -> Some Imessage
  | `Assoc ["name", `String "slack"] -> Some (Slack Shared)
  | `Assoc (["name", `String "slack"; "keeper", `String keeper_name]
          | ["keeper", `String keeper_name; "name", `String "slack"])
    when Keeper_config.validate_name keeper_name -> Some (Slack (Keeper_app {keeper_name}))
  | _ -> None
  | exception Yojson.Json_error _ -> None

let name = function
  | Discord -> Channel_gate_discord_state.connector_id
  | Telegram -> Channel_gate_telegram_state.connector_id
  | Imessage -> Channel_gate_imessage_state.connector_id
  | Slack _ -> Channel_gate_slack_state.connector_id

let keeper = function
  | Slack (Keeper_app {keeper_name}) -> Some keeper_name
  | Discord | Telegram | Imessage | Slack Shared -> None

type clients = {
  discord : token:string -> (Yojson.Safe.t, D.error) result;
  slack : token:string -> (S.auth_test_ok, S.error) result;
  telegram : T.t -> (T.user, T.error) result;
  imessage : db_path:string -> (unit, I.error) result;
}

let live ~clock =
  let timeout_sec = Masc_http_client.default_request_timeout_sec in
  { discord = (fun ~token -> D.get_current_user ~clock ~timeout_sec ~token ())
  ; slack = (fun ~token -> S.auth_test ~clock ~timeout_sec ~token ())
  ; telegram = (fun bot -> T.get_me ~clock ~timeout_sec bot ())
  ; imessage = (fun ~db_path ->
      Eio_guard.run_in_systhread ~label:"check-imessage-schema" (fun () -> I.check_poll_schema ~db_path))
  }

type verdict =
  | Verified | Schema_ready | Disabled | Invalid_config | Not_configured | Inactive
  | Changed | Mismatch | Unauthorized | Forbidden | Rate_limited | Unavailable
  | Invalid_response | Db_missing | Db_denied | Db_unreadable

let code = function
  | Verified -> "verified"
  | Schema_ready -> "schema_ready"
  | Disabled -> "disabled"
  | Invalid_config -> "invalid_config"
  | Not_configured -> "not_configured"
  | Inactive -> "inactive"
  | Changed -> "changed"
  | Mismatch -> "identity_mismatch"
  | Unauthorized -> "unauthorized"
  | Forbidden -> "forbidden"
  | Rate_limited -> "rate_limited"
  | Unavailable -> "unavailable"
  | Invalid_response -> "invalid_response"
  | Db_missing -> "db_missing"
  | Db_denied -> "db_denied"
  | Db_unreadable -> "db_unreadable"

let http = function
  | 401 -> Unauthorized
  | 403 -> Forbidden
  | 429 -> Rate_limited
  | _ -> Unavailable

let matches expected actual = Option.fold ~none:true ~some:(String.equal actual) expected

let discord ~expected = function
  | Error (D.Http_status {code; _} | Discord_api {http_status=code; _}) -> http code
  | Error (Rate_limited _) -> Rate_limited
  | Error (Network _) -> Unavailable
  | Error (Other _) -> Invalid_response
  | Ok (`Assoc fields) ->
      (match List.assoc_opt "id" fields, List.assoc_opt "bot" fields with
       | Some (`String id), Some (`Bool true) when Result.is_ok (D.snowflake_of_string id) ->
           if matches expected id then Verified else Mismatch
       | _ -> Invalid_response)
  | Ok _ -> Invalid_response

let telegram ~expected = function
  | Error (T.Invalid_request _) -> Invalid_config
  | Error (Invalid_response _) -> Invalid_response
  | Error Transport_failed -> Unavailable
  | Error (Http_status status) -> http status
  | Error (Api_error {status; code; _}) -> http (if status >= 400 then status else code)
  | Ok (user : T.user) ->
      if not user.is_bot || user.id <= 0L then Invalid_response
      else if matches expected (Int64.to_string user.id) then Verified else Mismatch

let slack ~expected ~team = function
  | Error error ->
      (match Slack_app.call_error_of_rest error with
       | Slack_api (Auth_rejected _) -> Unauthorized
       | Slack_api Missing_scope -> Forbidden
       | Rate_limited | Slack_api (Transient "ratelimited") -> Rate_limited
       | Http_status {code; _} -> http code
       | Malformed_response _ -> Invalid_response
       | Network _ | Server_error _ | Slack_api (Transient _ | Unknown _) -> Unavailable)
  | Ok (bot : S.auth_test_ok) ->
      (match bot.bot_id, bot.team_id with
       | Some bot_id, Some team_id when String.trim bot_id <> "" && String.trim team_id <> ""
                                      && String.trim bot.user_id <> "" ->
           if matches expected bot.user_id && matches team team_id then Verified else Mismatch
       | _ -> Invalid_response)

(* Resolve again after the network yield. A newly rotated bot must not inherit
   the previous token's answer. No credential or identity crosses the wire. *)
type account = { token : string; user : string option; team : string option }

let account ?team ~user = function
  | None -> Error Not_configured
  | Some token -> Ok {token; user; team}

let slack_account app =
  match Env_config_slack.connector_state () with
  | Disabled -> Error Disabled
  | Invalid_configuration _ -> Error Invalid_config
  | Enabled ->
      match app with
      | Slack_app.Shared ->
          let row = Slack_apps.find app in
          let user = Option.map (fun r -> r.Channel_gate_connector.ready_bot_user_id) row.ready in
          account ?team:row.workspace_id ~user (Env_config_slack.bot_token_opt ())
      | Keeper_app {keeper_name} ->
          match Slack_apps.open_keeper_bot ~keeper_name with
          | None -> Error Inactive
          | Some (bot, token) ->
              Ok {token; user=Some bot.bot_user_id; team=Some bot.team_id}

let discord_account () =
  match Env_config_discord.connector_state () with
  | Disabled -> Error Disabled
  | Invalid_configuration _ -> Error Invalid_config
  | Enabled ->
      account ~user:(Channel_gate_discord_state.current_bot_user_id ())
        (Env_config_discord.bot_token_opt ())

let telegram_account () =
  match Env_config_telegram.connector_state () with
  | Disabled -> Error Disabled
  | Invalid_configuration _ -> Error Invalid_config
  | Enabled ->
      let user = Option.map Int64.to_string (Channel_gate_telegram_state.current_bot_user_id ()) in
      account ~user (Env_config_telegram.bot_token_opt ())

let verify resolve ask =
  match resolve () with
  | Error issue -> issue
  | Ok before ->
      let result = ask before in
      if resolve () = Ok before then result else Changed

let check_local clients =
  match Env_config_imessage.connector_state () with
  | Disabled -> Disabled
  | Invalid_configuration _ -> Invalid_config
  | Enabled ->
      let db_path = I.default_db_path () in
      let result = clients.imessage ~db_path in
      if not (Env_config_imessage.is_enabled () && String.equal db_path (I.default_db_path ())) then Changed
      else match result with
        | Ok () -> Schema_ready
        | Error (Db_missing _) -> Db_missing
        | Error (Access_denied _) -> Db_denied
        | Error (Query_failed _) -> Db_unreadable

let check clients target =
  let verdict = match target with
    | Imessage -> check_local clients
    | Discord -> verify discord_account (fun bot ->
        discord ~expected:bot.user (clients.discord ~token:bot.token))
    | Telegram -> verify telegram_account (fun bot ->
        telegram ~expected:bot.user (Result.bind (T.create ~token:bot.token) clients.telegram))
    | Slack app -> verify (fun () -> slack_account app) (fun bot ->
        slack ~expected:bot.user ~team:bot.team (clients.slack ~token:bot.token)) in
  (* NDT-OK: observation time only. *)
  let checked_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ()) in
  `Assoc ["schema", `String "masc.connector_check.v1"; "name", `String (name target);
          "keeper", Option.fold ~none:`Null ~some:(fun n -> `String n) (keeper target);
          "checked_at", `String checked_at; "status", `String (code verdict)]

let handle ~parse ~target_keeper ~run engine _actor request reqd =
  let respond status json =
    Server_auth.respond_no_store_json_value ~cors:(Server_auth.admitted_cors_headers request)
      ~status request reqd json in
  let fail status message = respond status (Channel_gate.error_json message) in
  let denied () = fail `Forbidden "connector check requires an administrator session" in
  match Access.current () with
  | Some {caller; state} when Access.is_admin_session caller ->
      let allowed target = Option.fold ~none:true
        ~some:(fun keeper -> Access.can_read_keeper_private ~state caller ~keeper) (target_keeper target) in
      Http_server_eio.Request.read_body_async_with_limit reqd
        ~max_bytes:Http_server_eio.Request.max_body_bytes
        ~on_error:(function
          | Too_large _ -> fail `Payload_too_large "request too large"
          | Internal _ -> fail `Bad_request "request body unavailable")
        ~on_body:(fun body ->
          match parse body with
          | None -> fail `Bad_request "invalid connector check"
          | Some target when not (allowed target) -> denied ()
          | Some target ->
              match run engine caller target with
              | Ok answer -> respond `OK answer
              | Error `Not_registered -> fail `Not_found "connector is not registered"
              | Error `Forbidden -> denied ())
  | None | Some _ -> denied ()

let add_routes ~clock router =
  let module Catalog = Server_mcp_catalog_check in
  let clients = live ~clock in
  let messenger _engine _caller target =
    match Channel_gate_connector.find (name target) with
    | None -> Error `Not_registered
    | Some _ -> Ok (check clients target) in
  let tools engine caller target =
    let config = Mcp_server.workspace_config engine in
    Catalog.check ~clock ~config ~caller target
    |> Option.to_result ~none:`Forbidden in
  let post = Server_route.post (Server_route.Private_token_permission Masc_domain.CanAdmin) in
  router
  |> post "/api/v1/gate/connector/check" (handle ~parse ~target_keeper:keeper ~run:messenger)
  |> post "/api/v1/keepers/oauth/check-tools"
       (handle ~parse:Catalog.parse ~target_keeper:(fun t -> Some (Catalog.keeper t)) ~run:tools)
