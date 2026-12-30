(** The names of the Slack channels each Keeper app's bot is in, so a channel
    mention Slack left unlabelled reads as [#name] (RFC
    a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3, D4,
    D5).

    The app's complete list is in memory for its own Keeper and the admin
    picker. Learning a page never exports it to the connector name store. *)

type directory

val open_app : keeper_name:string -> team_id:string -> directory
(** Start with an empty list for this opening of the verified app. *)

val close : directory -> unit
(** Detach this opening only, including when the socket cannot start. *)

val for_app : keeper_name:string -> team_id:string -> directory option
(** Capture the current opening in the receiving workspace before a lookup. *)

type check_failure = Deadline | Lookup_unavailable | Lookup_refused | Unconfirmed

val failure_code : check_failure -> string

type mention_check = private
  { failed_at : float
  ; reason : check_failure
  ; received_at : float option
  }

val note_failure :
  directory -> base_path:string -> event_id:string -> at:float -> check_failure -> unit
(** The last failed channel check after a Patchbay list match, in memory for
    this opening only. The opaque message key is private to correlation. *)

val note_receipt : directory -> base_path:string -> event_id:string -> unit
(** Only durable acceptance of the same original marks recovery. A channel
    lookup completing in the background is not a receipt. *)

val last_check : base_path:string -> keeper_name:string -> mention_check option
(** Current app opening only. Do not infer the status of other messages. *)

val learn :
  directory ->
  conversation_types:Slack_rest_client.conversation_type list ->
  fetch_page:
    (types:Slack_rest_client.conversation_type ->
    cursor:string option ->
    (Slack_rest_client.users_conversations_ok, Slack_rest_client.error) result) ->
  unit
(** Read just the channel types this opening can list, keeping each
    page's names as it comes. A failure or repeated cursor stops only
    the affected type. *)

val remember : directory -> channel_id:string -> name:string -> unit
(** A display name alone never establishes the conversation kind. *)

val confirmed_channel : directory -> channel_id:string -> bool
(** Only a matching Slack conversation with both DM flags explicitly false
    in this opening of the app. This does not grant anyone access. *)

val confirm_channel :
  directory -> channel_id:string -> Slack_rest_client.conversation_info_ok -> bool
(** Keep only the kind of a channel verified by a direct lookup.
    A missing flag, a DM or a different ID cannot confirm a channel. *)

val lookup : directory -> channel_id:string -> string option
(** The channel's name in this opening of the app. *)

val recall : keeper_name:string -> channel_id:string -> string option
(** The name of a channel the Keeper's app is in, as this process learned
    it. *)

val channels : keeper_name:string -> (string * string) list
(** Every [(channel id, name)] the Keeper's app learned, each as {!recall}
    would answer it, ordered by name and then by id. *)
