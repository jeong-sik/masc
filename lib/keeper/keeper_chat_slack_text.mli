(** What a reply's text becomes on Slack: redacted, escaped with the mentions it may keep, and cut at a whole character. *)

val markdown_of_text :
  ?mask:(string -> string) -> ?allow_subteam:bool -> mentionable:string list -> string -> string
(** [text] redacted for Slack's [markdown_text]. [mask] is {!redact} unless the
    secrets of [text] were masked where it was made. A [<@ID>] stays a mention
    when [ID] is a valid Slack user id in [mentionable]; strict
    [<!subteam^S...>] user-group tokens stay intact only when [allow_subteam]
    is [true] ([false] by default). Every other [<@...>] and [<!...>] is
    escaped and shows as text. It is never shortened: a reply is cut into
    pieces that fit ({!Keeper_chat_slack_pieces}), and a post that does not
    fit one message is refused ({!Keeper_surface_slack_post}). *)

val slack_post_text_limit : int

val slack_status_limit : int

val redact : string -> string

val without_trailing_space : string -> string

val escape_mrkdwn_text : string -> string

val truncate_block_text : String.t -> String.t

val redacted_http_url_opt : string -> string option

val escaped_angle : string

val mention_of_slack_id : string -> string

val escape_keeping_mentions : ?allow_subteam:bool -> mentionable:string list -> escape:(string -> string) -> string -> string

val fallback_chars : string -> int
(** How much of {!slack_post_text_limit} a text takes once it is escaped, in
    UTF-16 units ({!Slack_limits}). *)

val draw_reply : ?mask:(string -> string) -> ?block_budget:int -> open_fence:Keeper_chat_slack_chart.open_fence -> string -> Keeper_chat_slack_chart.split

val accessible_reply : string -> string

val notice_wire : string -> String.t
