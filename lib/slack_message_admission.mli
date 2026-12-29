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

val fields :
  (string * string) list ->
  ((string * Yojson.Safe.t) list * string option, string) result
(** Decode the single private admission record. The registration is [None]
    in the test operator environment. Never use an unregistered row to
    establish a registered app's thread. *)

val writer : Keeper_external_attention.item -> Outside_text_writer.identity
(** The Slack account that wrote the message, by the writer's own workspace as
    the event named it. [Unknown_writer] for a row that is no Slack message or
    whose admission record cannot be read. *)

val secondary_content_key : string
val secondary_content : (string * string) list -> bool option
val secondary_writers : bool option -> Outside_text_writer.identity list
val writers : Keeper_external_attention.item -> Outside_text_writer.identity list

val owner_mention_channel : Keeper_external_attention.item -> string option
(** The channel of an {!Owner_mention_route} message. [None] for every other
    row. *)
