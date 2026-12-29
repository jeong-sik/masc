(** What a Slack message says, read from its blocks: for channel history, the
    inbound event and the copy of an explicit post kept in chat. Only visible
    content is read. Control values and callbacks are never serialized.

    Slack shows the blocks of a message in place of its [text]. The [text] is
    what a notification shows, and what a reader that cannot draw the blocks
    falls back to:
    https://docs.slack.dev/messaging/formatting-message-text *)

val document : Yojson.Safe.t list -> string
(** The blocks of a post of ours, as Markdown with pipe tables and MASC chart
    fences. Mentions stay as Slack writes them. *)

val notification_targets : Yojson.Safe.t list -> (string list, string) result
(** Account and group IDs actually called by authored Block Kit, including
    alternative layouts. Reject broadcasts. Plain text, quoted code,
    controls, labels and link destinations do not supply recipients. *)

type t
(** The blocks of one message and of its attachments, as Slack sent them. *)

val none : t

val of_message : Yojson.Safe.t -> t

val has_secondary_content : t -> bool
(** Link previews and other secondary attachments have no proven author. *)

val with_files : Yojson.Safe.t -> t * Slack_file_object.t list
(** The same visible tree used for display, with distinct uploads in
    message order. Top-level file objects take precedence over Slack image
    IDs in visible blocks and secondary attachments. Control data, layout
    fallbacks and URLs never supply a download target.
    https://docs.slack.dev/reference/block-kit/composition-objects/slack-file-object/ *)

val shown : render:(string -> string) -> text:string -> t -> string list
(** What the message shows, block by block. [render] reads Slack's wire text
    ({!Slack_wire_text.render}): [text], a [mrkdwn] text and the mentions of a
    rich text, in reading order. A mention in a block is an id, so it is read
    with the name [text] gives that id, if any.

    The blocks are the message, so [text] is read only when they say nothing
    of it. A button that opens an address is read as a link and says nothing
    of the message; other controls are left out. What is malformed or of a
    kind this reader does not know leaves a note of its type where it stands,
    and then [text] comes first, since it may be all that says what that is.
    Attachments follow. Their visible titles, text, fields, blocks and
    footer retain their order. Only fields declared in [mrkdwn_in] carry
    wire formatting. A fallback stands in for an otherwise empty attachment.

    For display. Whom a message calls and what it redeems are judged from
    [text]. *)
