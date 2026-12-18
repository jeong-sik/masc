(** The names of the Slack channels an app's bot is in, learned when the app
    opens and read back wherever a channel mention is shown (RFC
    a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3, D4).

    Names live in the connector name store ({!Keeper_connector_names}), keyed
    by channel id alone, next to the names [conversations.info] writes when a
    message arrives. *)

val recall : base_dir:string -> channel_id:string -> string option
(** The stored name of a Slack channel. Reads the store only; never Slack. *)

val learn :
  base_dir:string ->
  app:string ->
  fetch_page:
    (types:Slack_rest_client.conversation_type ->
    cursor:string option ->
    (Slack_rest_client.users_conversations_ok, Slack_rest_client.error) result) ->
  unit
(** Reads public channels, then private channels, each to its last page,
    writing each page's names as it comes. A type whose read fails stops
    there with one warning naming [app], and the other type is still read: a
    token without [groups:read] still learns its public channels. *)
