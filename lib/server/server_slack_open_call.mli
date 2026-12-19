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
