(** Display data for one readable chat receipt. The activity table stores
    only its source. Nothing here persists an extra copy of the message. *)

val context :
  keeper:string -> ?message_id:string -> Surface_ref.t -> (string * Yojson.Safe.t) list
(** A key scoped by Keeper, provider, tenant, channel and actual thread root. *)

val display_text : string -> string
(** Apply the timeline's HTTP address mask to already redacted text,
    before shortening a preview. Does not change the underlying record. *)

val document :
  content:string -> Keeper_chat_blocks.chat_block list option ->
  (string * Yojson.Safe.t) list
(** Use only after the read-time mask. Plain text matching the preview's
    source needs no blocks. Keep a distinct visible body even if it is all
    text, as with a Slack section and its notification summary. The text
    around a figure is laid out in its headings, bullet lists and callouts.
    They carry escaped text only. No HTML or private block renderer is
    needed on the public timeline. An address with a query or a fragment
    is a paragraph that stops before it, not a link. *)

val media :
  base_path:string -> keeper:string -> Keeper_chat_store.chat_message ->
  (string * Yojson.Safe.t) list
(** Canonical store references from actual files. Markdown and provider
    addresses never authorize attachment reads. [unavailable_media]
    contains only the redacted names recorded on the message and public
    status codes. It cannot be used to fetch an attachment. *)

val origin_matches :
  Keeper_external_attention.item -> Keeper_chat_store.chat_message -> bool
(** The accepted user line for the same sender and external message. *)
