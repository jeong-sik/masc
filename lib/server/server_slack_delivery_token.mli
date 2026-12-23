(** The bot token that answers a Slack turn: the Keeper's own app's. The
    reply and the turn's reactions read it the same way, so both act as the
    same app. *)

val await :
  keeper_name:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  (string, Slack_app.token_error) result
(** {!Slack_apps.await_delivery_token}. Suspends while app discovery or the
    app's verification is pending, up to the Slack request deadline. *)
