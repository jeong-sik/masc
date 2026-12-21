(** Readable projection of Slack message blocks for channel history,
    the inbound event and the copy of an explicit post kept in chat.
    Only visible content is projected. Control values and callbacks are
    never serialized. *)

val document : Yojson.Safe.t list -> string
(** Markdown with pipe tables and MASC chart fences. *)

val message : text:string -> Yojson.Safe.t -> string
(** Preserve Slack's original text. Append structured figures whose values
    are separate from that text. A label alone cannot become a
    message, command or mention. *)
