(** The Slack blocks of a reply: its text, links, pictures, code and charts, and the count one message may hold. *)

val message_blocks_of_text :
  mention_user_ids:string list -> string -> Yojson.Safe.t list
(** Prepend one visible mrkdwn mention section ([<@U...>] / [<!subteam^S...>])
    to {!content_blocks_of_text} (keeping those validated ids and strict
    subteam mentions intact). A person the text calls itself is mentioned there
    and not in the section. Ids must already have passed the surface-post
    validator. *)

val limit_blocks_for_slack : Yojson.Safe.t list -> Yojson.Safe.t list
(** Fit generated chat.postMessage blocks to the message limit, with a
    final notice for omissions. Apply before approval. Explicit and file
    posts must instead validate the entire list. *)

val shown_text :
  render:(string -> string) -> text:string -> Slack_block_text.t -> string
(** What a message someone wrote shows in Slack ({!Slack_block_text.shown}),
    as one text. A part with an account link, owner or invitation code stays
    out of conversation. *)

val mentions_wire : text:string -> Slack_block_text.t -> string
(** A message's [text], then every mention its blocks hold, as Slack writes
    them ({!Slack_wire_text.pieces} reads the result). *)

val posted_document : Yojson.Safe.t list -> string
(** The visible document for the chat receipt. Markdown images already
    render in chat, so omit the corresponding Slack image blocks. *)

val file_comment_text : mention_user_ids:string list -> string -> string
(** The comment of a message that shares files without blocks: the
    [mention_user_ids] mentions that [content] does not make itself on the
    first line ([<@U...>] / [<!subteam^S...>]), then [content] with every unallowed [<@...>]
    and [<!...>] escaped so only validated mentions and strict subteam tokens
    reach Slack. The content of a post is redacted before its approval, and the
    comment shows it as approved. *)

val slack_max_blocks : int

val link_block_json : url:string -> title:string -> description:string option -> [> `Assoc of (string * [> `Assoc of (string * [> `String of String.t ]) list | `String of string ]) list ]

val status_block_json : Keeper_chat_blocks.status_block -> [> `Assoc of (string * [> `Assoc of (string * [> `String of String.t ]) list | `String of string ]) list ]

val media_blocks_of_text : ?base_url:string -> ?expand_images:bool -> string -> [> `Assoc of (string * [> `Assoc of (string * [> `String of String.t ]) list | `String of string ]) list ] list

val content_blocks_of_text : ?mask:(string -> string) -> ?base_url:string -> ?expand_images:bool -> ?allow_subteam:bool -> ?reserved:int -> mentionable:string list -> string -> Yojson.Safe.t list

val final_message_blocks : base_url:string option -> expand_images:bool -> allow_subteam:bool -> mentionable:string list -> content:string -> event_blocks:Yojson.Safe.t list -> Yojson.Safe.t list

type described_block =
  { wire : Yojson.Safe.t
  ; shown : Keeper_chat_review.block
  }

val external_image_block : url:string -> caption:string option -> described_block option
(** A picture that no text links to. A notice stands in for one whose address
    is longer than Slack takes. [None] for an address that is not https. *)
