(** Visible Discord message data. The caller keeps Discord's [content]
    separate for commands and mentions. Display data may include a rich
    link preview whose author is unknown.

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

val read_quote : Yojson.Safe.t -> t * Discord_attachment.t list * string list
(** As {!read}, with host notices separate from the display. The notices
    report hidden uploads, stickers and forwarded snapshots without
    quoting the omitted items or reading their contents. *)

val history : Yojson.Safe.t -> Yojson.Safe.t
(** A live history message, including visible rich content, reply and
    reaction coordinates, and file metadata. Apply the same visibility
    rules to referenced messages. No raw controls, proxies or downloads. *)

val file_metadata : Discord_attachment.t -> Yojson.Safe.t
(** The same public attachment fields used by {!history}. *)

(** Aliases of {!Discord_components} used when decoding messages. *)
val components_v2 : int
