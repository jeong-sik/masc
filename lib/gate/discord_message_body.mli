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

val read : Yojson.Safe.t -> t * Discord_attachment.t list
(** Read the display text and the visible attachment objects together.
    A Components V2 upload is visible only through a non-spoiler component.
    A file may have no top-level attachment row. Hidden uploads are counted
    once, without their names, captions or download locations. An upload
    shown elsewhere in the same message is not counted as unread.
    Forward only [t] and
    {!Discord_attachment.metadata}. Download locations expire. *)

(** Aliases of {!Discord_components} used when decoding messages. *)
val components_v2 : int
val text_display : int
