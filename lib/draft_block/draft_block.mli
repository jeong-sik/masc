(** Typed blocks and inline mentions for shared workspace drafts (RFC
    workspace-documents-are-written-together §4.1).

    Every block body is [private] and constructed only through smart
    constructors that enforce structural invariants (non-empty lists,
    rectangular tables, valid UTF-8, valid attachment/YouTube identifiers). *)

module Block_id : sig
  type t = private string
  (** Canonical lowercase UUIDv7 block identifier. *)

  val fresh : unit -> t
  val of_string : string -> (t, string) result
  val of_field : string -> string -> (t, string) result
  (** {!of_string} for the value of a named field: the error starts with that
      name, so a caller that sent several ids knows which one was refused. *)

  val to_string : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int
end

module Draft_request_id : sig
  type t = private string
  (** Canonical lowercase UUIDv7 idempotency identifier for a draft save batch. *)

  val fresh : unit -> t
  val of_string : string -> (t, string) result
  val of_field : string -> string -> (t, string) result
  (** {!of_string} for the value of a named field: the error starts with that
      name, so a caller that sent several ids knows which one was refused. *)

  val to_string : t -> string
  val compare : t -> t -> int
end

module Attachment_id : sig
  type t = private string
  (** Validated ["att_<64hex>"] identifier passing {!Attachment_store.parse_id}. *)

  val of_string : string -> (t, string) result
  val to_string : t -> string
  val equal : t -> t -> bool
end

module Youtube_id : sig
  type t = private string
  (** Strict 11-character YouTube video identifier matching [[A-Za-z0-9_-]{11}]. *)

  val of_string : string -> (t, string) result
  val to_string : t -> string
  val equal : t -> t -> bool
end

type youtube_embed = private
  { id : Youtube_id.t
  ; start_sec : int option
  }

val youtube_embed : ?start_sec:int -> Youtube_id.t -> (youtube_embed, string) result
val equal_youtube_embed : youtube_embed -> youtube_embed -> bool

type span =
  | Text of string
  | Mention of Keeper_id.Keeper_name.t

type inline = span list

val equal_span : span -> span -> bool
val equal_inline : inline -> inline -> bool

val parse_inline : is_keeper:(Keeper_id.Keeper_name.t -> bool) -> string -> inline
(** Parse Markdown inline source text into {!span} values at save time.
    [@<name>] becomes [Mention name] iff [name] passes {!Keeper_id.Keeper_name.of_string}
    and [is_keeper name] is [true], outside backtick code spans and preceded by
    a non-identifier boundary. Selectors such as [@@all] remain [Text]. *)

val inline_to_string : inline -> string
(** Lossless serialization of {!inline} back to Markdown inline source. *)

val mentions_of_inline : inline -> Keeper_id.Keeper_name.t list
(** Distinct mentioned Keepers in order of first appearance. *)

type heading_level = H1 | H2 | H3
type callout_tone = Note | Warning | Decision
type check_item = { checked : bool; text : inline }

val equal_heading_level : heading_level -> heading_level -> bool
val equal_callout_tone : callout_tone -> callout_tone -> bool
val equal_check_item : check_item -> check_item -> bool

type kind =
  | K_heading
  | K_paragraph
  | K_bullets
  | K_numbered
  | K_checklist
  | K_table
  | K_code
  | K_quote
  | K_callout
  | K_toggle
  | K_media
  | K_youtube
  | K_math
  | K_divider

val equal_kind : kind -> kind -> bool

type body = private
  | Heading of { level : heading_level; text : inline }
  | Paragraph of inline
  | Bullets of inline list
  | Numbered of inline list
  | Checklist of check_item list
  | Table of { header : inline list; rows : inline list list }
  | Code of { language : string option; text : string }
  | Quote of inline
  | Callout of { tone : callout_tone; text : inline }
  | Toggle of { summary : inline }
  | Media of { attachment : Attachment_id.t; caption : inline }
  | Youtube of youtube_embed
  | Math of string
  | Divider

type body_error =
  | Empty_list
  | No_columns
  | Column_count_mismatch of { row : int; expected : int; actual : int }
  | Invalid_utf8 of string
  | Invalid_language of string

val body_error_to_string : body_error -> string

val heading : level:heading_level -> text:inline -> (body, body_error) result
val paragraph : inline -> (body, body_error) result
val bullets : inline list -> (body, body_error) result
val numbered : inline list -> (body, body_error) result
val checklist : check_item list -> (body, body_error) result
val table : header:inline list -> rows:inline list list -> (body, body_error) result
val code : ?language:string -> string -> (body, body_error) result
val quote : inline -> (body, body_error) result
val callout : tone:callout_tone -> text:inline -> (body, body_error) result
val toggle : summary:inline -> (body, body_error) result
val media : attachment:Attachment_id.t -> caption:inline -> (body, body_error) result
val youtube : youtube_embed -> body
val math : string -> (body, body_error) result
val divider : body

val kind_of_body : body -> kind
val equal_body : body -> body -> bool
val attachments_of_body : body -> Attachment_id.t list

val inline_to_json : inline -> Yojson.Safe.t
val inline_of_json : Yojson.Safe.t -> (inline, string) result
(** Strict persisted JSON decoder of a span array. A stored mention of a name
    that no Keeper can have any more is the text [@<name>]. *)

val author_inline_of_json :
  is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  Yojson.Safe.t ->
  (inline, string) result
(** Strict authoring decoder: a plain UTF-8 string, parsed once with
    {!parse_inline}, or a span array, whose mentions name Keepers that can
    exist. *)

val body_to_json : body -> Yojson.Safe.t
val body_of_json : Yojson.Safe.t -> (body, string) result
(** Strict persisted JSON decoder. Accepts only canonical span arrays for
    inline fields ({!inline_of_json}) so stored mentions are never re-parsed
    on read. *)

val body_of_author_json :
  is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  Yojson.Safe.t ->
  (body, string) result
(** Strict authoring JSON decoder for API/tool writes. Inline fields are read
    with {!author_inline_of_json}. *)
