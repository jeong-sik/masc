(** What the Slack gateway saved about a message when it first took it in.

    The facts sit in the metadata of the recorded message
    ({!Keeper_external_attention.item}), so a redelivery, and the turn the
    message wakes later, read what the gateway read. *)

(** How the gateway first admitted the message. *)
type route =
  | Triggered_route  (** It opened a turn for its writer. *)
  | Ambient_route  (** The app's owner wrote it, and the Keeper observes it. *)
  | Owner_mention_route
      (** Someone else wrote it and called the owner, and a cable from
          [out.owner_mention] brought it (RFC
          a-cable-brings-the-posts-that-call-the-owner). The Keeper observes
          it. *)

val route_name : route -> string
(** The value of the row's [route] metadata entry. *)

val route : Keeper_external_attention.item -> (route, string) result
(** Read from the row's single [route] metadata entry. Any other shape is an
    [Error]. *)

val key : string

val bot_id_metadata : Authz_types.Slack_bot_id.t option -> (string * string) list
val bot_id : Keeper_external_attention.item -> (Authz_types.Slack_bot_id.t option, string) result
(** The Slack-provided bot identifier on the original event. Never use it
    as a member ID or as evidence that the member may address a Keeper. *)

val bot_thread_key
  :  team_id:string -> channel_id:string -> thread_ts:string option -> ts:string -> string
(** The group whose first listed bot request reserves the Slack thread. *)

val bot_thread_operation : Keeper_external_attention.item -> string option
(** The exact operation of a recorded Slack bot request, only when its
    saved reservation matches its workspace, channel and thread. This is
    admission evidence, never proof that a reply was sent. *)

val fields :
  (string * string) list ->
  ((string * Yojson.Safe.t) list * string option, string) result
(** Decode the single private admission record. The registration is [None]
    in the test operator environment. Never use an unregistered row to
    establish a registered app's thread. *)

val secondary_content_key : string
val secondary_content : (string * string) list -> bool option
(** [None] means the gateway did not preserve an unambiguous answer. *)

val secondary_writers : bool option -> Outside_text_writer.identity list
(** Only an explicit absence rules out an external attachment writer. *)

val content_writers :
  sender:Outside_text_writer.identity ->
  secondary:bool option -> Outside_text_writer.identity list
(** The sender and any unverified secondary author. Use for both the
    connector and its saved conversation rows. *)

val writers : Keeper_external_attention.item -> Outside_text_writer.identity list
(** The posting bot or Slack account in the saved admission and any secondary author.
    An unreadable admission leaves the writer unknown. *)

val owner_mention_channel : Keeper_external_attention.item -> string option
(** The channel of an {!Owner_mention_route} message. [None] for every other
    row. *)
