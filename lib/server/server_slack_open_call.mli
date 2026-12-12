(** Calls on the way to opening a Slack app ([auth.test], [bots.info]) that
    are tried again while the failure may pass (RFC
    a-keeper-has-its-own-slack-app §3.3). The caller runs this in the app's
    own fiber, so a retry holds back only that app. *)

val until_settled :
  what:string ->
  sleep:(float -> unit) ->
  call:(unit -> ('a, Slack_rest_client.error) result) ->
  ('a, Slack_app.slack_call_error) result
(** Calls again after [sleep], with the reconnect backoff
    ({!Slack_gateway_state.next_backoff_ms}), while the failure is
    {!Slack_app.retryable}. Returns the first success, or the first failure
    that is not retryable. [what] names the call in the log. *)
