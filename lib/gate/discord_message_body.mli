(** Visible Discord message data. The caller keeps Discord's [content]
    separate for commands and mentions. No interaction identifiers, link
    unfurls or media tokens become a user's message.

    @see <https://docs.discord.com/developers/components/reference> Components
    @see <https://docs.discord.com/developers/resources/message> Message
    @see <https://docs.discord.com/developers/resources/poll> Poll *)

type t
val empty : t
val is_empty : t -> bool
val read : Yojson.Safe.t -> t
val append : content:string -> t -> string

(** Message component fields shared with {!Discord_question}. *)
val components_v2 : int
val text_display : int
