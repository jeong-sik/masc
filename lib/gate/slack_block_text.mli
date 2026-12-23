(** Readable projection of Slack message blocks for channel history,
    the inbound event and the copy of an explicit post kept in chat.
    Only visible content is projected. Control values and callbacks are
    never serialized. *)

val document : Yojson.Safe.t list -> string
(** Markdown with pipe tables and MASC chart fences. *)

val figures : Yojson.Safe.t -> string list
(** Visible attachments and native blocks, including an app's rich text
    that differs from its notification. If a user message has no app
    attribution, the composer already supplied its rich text in [text].
    Keep interactive controls out and never use this display projection
    for mentions or control messages. *)
