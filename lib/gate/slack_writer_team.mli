(** The workspace of the person who wrote one Slack message.

    Both an Events API [message]/[app_mention] payload and a message of
    [conversations.history]/[conversations.replies] are read with this one
    rule, so the turn path and a thread read name the same workspace for the
    same writer. *)

(** For an app's own post, take [bot_profile.team_id] when present and
    refuse conflicting bot and writer identities. Otherwise [user_team],
    else [team], of the message; [None] when it names neither,
    or names one empty or blank.

    A Slack link holds the team of the Sign in with Slack ID token's
    [https://slack.com/team_id] claim, the workspace the person signed in to,
    so the sender's own workspace finds it. Slack documents [user_team] as
    "the team the user sending the message belongs to" and [team] as "the
    workspace where the event is happening", which is the writer's own
    outside a shared channel
    (https://docs.slack.dev/enterprise/developing-for-enterprise-orgs, The
    Events API). The pages of [conversations.replies] and
    [conversations.history] document neither field on a message; when a
    message carries one, it is read the same way, and a message without one
    gives [None]. The Events API wrapper's [team_id] mirrors the first
    authorization, the workspace the app was installed in
    (https://docs.slack.dev/apis/slack-connect), and is never read for the
    writer. *)
val of_message : Yojson.Safe.t -> string option

(** Read the bot marker and the writer workspace together on a REST
    page. Ordinary posts retain the bot even with only [bot_profile.id]. *)
val history_author : Yojson.Safe.t -> string option * string option

(** A decoded event's bot marker and writer workspace. Only a missing
    workspace may be looked up. Contradictory or malformed bot identities
    must be rejected before either the bot or the person gate. *)
val checked_message :
  [ `Message | `App_mention ] -> Yojson.Safe.t ->
  (string option * string option, [ `Invalid_bot_identity ]) result
