(** Visible Discord message data. The caller keeps Discord's [content]
    separate for commands and mentions. No interaction identifiers, link
    unfurls or media tokens become a user's message.

    @see <https://docs.discord.com/developers/components/reference> Components
    @see <https://docs.discord.com/developers/resources/message> Message
    @see <https://docs.discord.com/developers/resources/poll> Poll *)

type t
val empty : t
val is_empty : t -> bool
val append : content:string -> t -> string

val read : Yojson.Safe.t -> t * Yojson.Safe.t list
(** Read the display text and the visible attachment objects together.
    A Components V2 upload is visible only through a non-spoiler component.
    Keep the attachment objects at the wire boundary. Only [t] is safe to
    forward as rich content, since the wire objects include signed URLs. *)

(** Aliases of {!Discord_components} used when decoding messages. *)
val components_v2 : int
val text_display : int
