(** The names of the Slack channels each app's bot is in, so a channel
    mention Slack left unlabelled reads as [#name] (RFC
    a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3, D4,
    D5; RFC
    the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
    D3).

    Each app keeps its own names, in memory. A Keeper's own app reads every
    name its bot learned. The shared app's bot sits in the channels of many
    owners, so a Keeper that reaches Slack through it reads a name only for a
    channel bound to that Keeper or one the shared app passed that Keeper a
    message from. Nothing is written to the connector name store that the
    dashboard reads. An app reads all its names again each time it opens, so
    nothing needs to outlive the process. *)

(** Who reads a channel name. *)
type reader =
  | Own_app of { keeper_name : string }
      (** A Keeper's own app: its bot's names. *)
  | Shared_app_keeper of { keeper_name : string }
      (** A Keeper that reaches Slack through the shared app: the shared
          bot's names of that Keeper's channels. *)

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
    Dropping first means a new token never shows the old token's channels.
    The shared app also forgets which channels passed each Keeper a
    message. *)

val remember : reader:reader -> channel_id:string -> name:string -> unit
(** A channel the reader's app passed the reader a message from. For
    {!Shared_app_keeper} the channel becomes one that Keeper names. *)

val recall : reader:reader -> channel_id:string -> string option
(** The name of a channel the reader may name, as this process learned it.
    A {!Shared_app_keeper} gets the shared app's name when the channel's
    binding row, read on each call, names that Keeper. A channel no row names
    is that Keeper's when the shared app passed it a message from there; a
    row naming another Keeper takes the name away even then. *)

val channels :
  reader:reader ->
  ((string * string) list, Channel_gate_binding_store.binding_store_error) result
(** Every [(channel id, name)] the reader may name, each as {!recall} would
    answer it, ordered by name and then by id. A {!Shared_app_keeper} reads
    the binding rows once for the whole list, and a store that cannot be read
    is the error, where {!recall} reads it as no binding. *)

val app_label : Slack_app.t -> string
(** The app as a log line names it. *)
