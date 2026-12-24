let until_settled ~what ~waits ~sleep ~call =
  let rec attempt number =
    match call () with
    | Ok _ as settled -> settled
    | Error error ->
      let error = Slack_app.call_error_of_rest error in
      if Slack_app.retryable error then begin
        let delay_sec = Slack_gateway_state.next_wait_sec waits number in
        Log.Server.warn "Slack %s failed (%s); trying again in %.3f s" what
          (Slack_app.call_error_to_string error) delay_sec;
        sleep delay_sec;
        attempt (number + 1)
      end
      else Error error
  in
  attempt 0

type checked_bot = {
  identity : Slack_app.bot_identity;
  granted_scopes : string list option;
}

let identify ~auth_test ~bots_info ~on_scopes =
  let ( let* ) = Result.bind in
  let* (auth : Slack_rest_client.auth_test_ok) = auth_test () in
  on_scopes auth.granted_scopes;
  let identifier source name = function
    | Some id when not (String.equal id "") && String.equal id (String.trim id) -> Ok id
    | Some _ | None -> Error (Slack_app.Malformed_response (source ^ " named no " ^ name))
  in
  let* bot_user_id = identifier "auth.test" "user_id" (Some auth.user_id) in
  let* team_id = identifier "auth.test" "team_id" auth.team_id in
  let* bot_id = identifier "auth.test" "bot_id" auth.bot_id in
  let* (bot : Slack_rest_client.bots_info_ok) = bots_info ~bot_id in
  let* bot_app_id = identifier "bots.info" "app_id" (Some bot.app_id) in
  let identity : Slack_app.bot_identity =
    { bot_user_id
    ; team_id
    ; bot_app_id
    ; bot_name = bot.name
    ; team_name = auth.team_name
    }
  in
  Ok { identity; granted_scopes = auth.granted_scopes }
