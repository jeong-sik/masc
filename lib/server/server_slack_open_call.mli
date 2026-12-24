(** Calls on the way to opening a Slack app ([auth.test], [bots.info]) that
    are tried again while the failure may pass (RFC
    a-keeper-has-its-own-slack-app §3.3). The caller runs this in the app's
    own fiber, so a retry holds back only that app. *)

val until_settled :
  what:string ->
  waits:Slack_gateway_state.reconnect_waits ->
  sleep:(float -> unit) ->
  call:(unit -> ('a, Slack_rest_client.error) result) ->
  ('a, Slack_app.slack_call_error) result
(** Calls again after [sleep] for the next of [waits]
    ({!Slack_gateway_state.next_wait_sec}), while the failure is
    {!Slack_app.retryable}. Returns the first success, or the first failure
    that is not retryable. [what] names the call in the log. *)

type checked_bot = {
  identity : Slack_app.bot_identity;
  granted_scopes : string list option;
}

val identify :
  auth_test:(unit -> (Slack_rest_client.auth_test_ok, Slack_app.slack_call_error) result) ->
  bots_info:(bot_id:string -> (Slack_rest_client.bots_info_ok, Slack_app.slack_call_error) result) ->
  on_scopes:(string list option -> unit) ->
  (checked_bot, Slack_app.slack_call_error) result
(** One identity decoder for saving a bot and starting one from disk.
    Report granted scopes before [bots.info] so a missing scope is visible
    on startup. The HTTP caller does not change the registered slot. *)
