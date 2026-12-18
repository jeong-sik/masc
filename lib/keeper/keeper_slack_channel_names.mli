(** The names of the Slack channels each app's bot is in, so a channel
    mention Slack left unlabelled reads as [#name] (RFC
    a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3, D4,
    D5).

    Each app keeps its own names, in memory. An app reads a name only if its
    own bot is in that channel: a private channel's name never reaches a
    Keeper of another app, and it is not written to the connector name store
    that the dashboard reads. An app reads all its names again each time it
    opens, so nothing needs to outlive the process. *)

val learn :
  app:Slack_app.t ->
  fetch_page:
    (types:Slack_rest_client.conversation_type ->
    cursor:string option ->
    (Slack_rest_client.users_conversations_ok, Slack_rest_client.error) result) ->
  unit
(** Drops the app's names, then reads public channels and private channels,
    each to its last page, keeping each page's names as it comes. A type whose
    read fails stops there with one warning, and the other type is still
    read: a token without [groups:read] still learns its public channels.
    Dropping first means a new token never shows the old token's channels. *)

val remember : app:Slack_app.t -> channel_id:string -> name:string -> unit
(** A channel the app's bot was seen in, such as one a message arrived from
    after the app opened. *)

val recall : app:Slack_app.t -> channel_id:string -> string option
(** The name of a channel the app's bot is in, as this process learned it. *)

val app_label : Slack_app.t -> string
(** The app as a log line names it. *)
