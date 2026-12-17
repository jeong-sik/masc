(** The bot token that answers a Slack turn: the Keeper's own app, or the
    shared app when the channel's binding still names this Keeper. The reply
    and the turn's reactions read it the same way, so both act as the same
    app. *)

val await
  :  keeper_name:string
  -> channel_id:string
  -> direct_messages_team_id:string option
  -> (string, Slack_app.token_error) result
(** {!Slack_apps.await_delivery_token} for a turn in [channel_id]. A direct
    message ([direct_messages_team_id] set) resolves the shared binding as a
    direct message of that workspace. Suspends while app discovery is
    pending. *)
