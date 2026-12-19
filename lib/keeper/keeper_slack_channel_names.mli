(** The names of the Slack channels each Keeper app's bot is in, so a channel
    mention Slack left unlabelled reads as [#name] (RFC
    a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3, D4,
    D5).

    Each Keeper's app keeps its own names, in memory, and only that Keeper
    reads them. Nothing is written to the connector name store that the
    dashboard reads. An app reads all its names again each time it opens, so
    nothing needs to outlive the process. *)

val learn :
  keeper_name:string ->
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

val remember : keeper_name:string -> channel_id:string -> name:string -> unit
(** A channel the Keeper's app passed it a message from. *)

val recall : keeper_name:string -> channel_id:string -> string option
(** The name of a channel the Keeper's app is in, as this process learned
    it. *)

val channels : keeper_name:string -> (string * string) list
(** Every [(channel id, name)] the Keeper's app learned, each as {!recall}
    would answer it, ordered by name and then by id. *)
