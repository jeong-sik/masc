(** Who a Slack user is, as [users.info] says: a person of one workspace, a
    bot, or neither known. A Slack event leaves this out for a reaction, and
    a message may name no workspace; [users.info] names both
    (https://docs.slack.dev/reference/methods/users.info). *)

type t =
  | Person of { team_id : string }  (** The user's own workspace. *)
  | Bot
  | Unknown  (** Slack left out [is_bot], or [team] of a person. *)

val of_user_info : Slack_rest_client.user_info_ok -> t
