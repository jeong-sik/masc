(** History-side content: the same blocks and messages as
    {!Llm_provider.Types}, with media held by reference.

    A history media block has no base64 carrier. Raw media bytes live in a
    {!media_store}; the block keeps their {!stored} digest and length, or an
    external [Url]/[File_id] reference, which holds no bytes either. History
    and provider blocks meet only through {!of_wire_block}, which decodes and
    stores base64 payloads, and {!to_wire_block}, which reads them back and
    encodes them again. Every other constructor carries the provider payload
    unchanged. *)

(** {1 Stored media reference} *)

(** Raw media bytes held in a {!media_store}. [sha256] is the digest of the raw
    bytes (not of their base64 text); [bytes] is their length. Built only by
    {!stored} and {!stored_of_raw}. *)
type stored = private
  { sha256 : Agent_core_sha256.t
  ; bytes : int
  }
[@@deriving show]

type stored_error = Negative_byte_count of int [@@deriving show]

(** One line naming the refused field. *)
val stored_error_to_string : stored_error -> string

(** Refuses a negative length. It reads no media, so it cannot tell whether
    [sha256] and [bytes] describe the same bytes; {!media_store.get} does. *)
val stored : sha256:Agent_core_sha256.t -> bytes:int -> (stored, stored_error) result

(** The reference of [raw]: its SHA-256 and its length. *)
val stored_of_raw : string -> stored

(** {1 Content} *)

type media_source =
  | Stored of stored
  | Url of string
  | File_id of string
[@@deriving show]

(** The provider's block over this source, with the provider's constructors.
    Code that reads only kinds, positions, text or reasoning takes either. *)
type content_block = media_source Llm_provider.Types.content_block_with [@@deriving show]

(** {!Llm_provider.Types.message_with} over history content. *)
type message = media_source Llm_provider.Types.message_with [@@deriving show]

(** {1 Media store} *)

type media_error =
  | Store_failed of { detail : string }
  (** The store could not write or read. *)
  | Missing_bytes of stored
  (** The store holds no bytes under this digest. *)
  | Invalid_base64 of
      { media_type : string
      ; detail : string
      }
  (** A provider payload that does not decode as padded standard base64. *)
  | Digest_mismatch of
      { expected : stored
      ; actual : stored
      }
  (** The bytes the store read back are not the bytes [expected] names;
      [actual] is the reference of what was read. *)
[@@deriving show]

(** The caller's media store. [put] keeps [raw] and returns
    [stored_of_raw raw]; writing the same bytes twice returns the same
    reference. [get] returns the raw bytes [stored] names and fails with
    [Digest_mismatch] instead of returning bytes whose digest or length
    differ. *)
type media_store =
  { put : media_type:string -> raw:string -> (stored, media_error) result
  ; get : stored -> (string, media_error) result
  }

(** {1 Provider conversions}

    Blocks are converted left to right, ToolResult [content_blocks]
    included, and the first error stops the conversion. Bytes already put
    before that error stay in the store. *)

(** [Base64] payloads are decoded and put; the block then holds [Stored].
    [Url] and [File_id] pass through without touching the store. *)
val of_wire_block
  :  media_store
  -> Llm_provider.Types.content_block
  -> (content_block, media_error) result

val of_wire_message
  :  media_store
  -> Llm_provider.Types.message
  -> (message, media_error) result

(** [Stored] is read with [get] and becomes a padded standard [Base64]
    payload. [Url] and [File_id] pass through without touching the store.
    [to_wire_block store b'] returns the original [b] when
    [of_wire_block store b = Ok b'] and every base64 payload in [b] is the
    canonical encoding of its bytes. *)
val to_wire_block
  :  media_store
  -> content_block
  -> (Llm_provider.Types.content_block, media_error) result

val to_wire_message
  :  media_store
  -> message
  -> (Llm_provider.Types.message, media_error) result

(** The conversions above over a list, in order, stopping at the first
    error. *)

val of_wire_blocks
  :  media_store
  -> Llm_provider.Types.content_block list
  -> (content_block list, media_error) result

(** The blocks {!of_wire_blocks} gives, without a store: each base64 payload
    is decoded and named by {!stored_of_raw}, and nothing is put. Two
    encodings of the same bytes give the same reference. Fails only with
    [Invalid_base64]. *)
val reference_of_wire_blocks
  :  Llm_provider.Types.content_block list
  -> (content_block list, media_error) result

val to_wire_blocks
  :  media_store
  -> content_block list
  -> (Llm_provider.Types.content_block list, media_error) result

val to_wire_messages
  :  media_store
  -> message list
  -> (Llm_provider.Types.message list, media_error) result

(** {1 Byte accounting} *)

(** Raw bytes for [Stored], payload length for [Url] and [File_id]. *)
val media_source_bytes : media_source -> int

(** Characters the source occupies in a provider request: the padded
    standard base64 length of [Stored] bytes, payload length for [Url] and
    [File_id]. *)
val media_source_wire_length : media_source -> int

(** Sum of {!media_source_bytes} over the media in a block, ToolResult
    [content_blocks] included; [0] for a block without media. *)
val media_bytes : content_block -> int

(** The [Stored] media of a block with their media types, ToolResult
    [content_blocks] included, in block order. *)
val stored_media : content_block -> (string * stored) list

(** Sum of {!media_source_wire_length} over the media in a block,
    ToolResult [content_blocks] included; [0] for a block without media. *)
val media_wire_length : content_block -> int

(** {1 JSON}

    A block without media encodes to the same bytes as the provider block
    under the execution journal's block codec: {!Llm_provider.Api_common}
    for Text, Thinking, ReasoningDetails, RedactedThinking and ToolUse, and
    its ToolResult fields followed by [failure_kind], [error_class] and
    [text_content]. [Url] and [File_id] media keep the provider shape. A
    [Stored] source is
    [{"type":"stored","media_type":_,"sha256":_,"bytes":_}].

    The decoder accepts only these shapes: every object has its listed
    fields and no other, no field twice, and a [base64] source is refused.
    As in that codec, ToolResult [json] is not written and
    decodes as [None], and Text, unsigned Thinking, reasoning content and
    string tool output pass through UTF-8 sanitizing on encode. *)

type json_expectation =
  | Json_object
  | Json_array
  | Json_string
  | Json_string_or_array
  | Json_bool
  | Json_int
  | Json_non_blank_string
[@@deriving show]

type tool_result_problem =
  | Failure_without_kind
  | Error_class_without_kind
  | Success_with_provenance
  | Text_content_with_string_content
[@@deriving show]

(** [at] is the JSON path of the refused value, from [$] for the decoded
    root. *)
type decode_error =
  | Wrong_json_kind of
      { at : string
      ; expected : json_expectation
      }
  | Missing_field of
      { at : string
      ; field : string
      }
  | Unknown_field of
      { at : string
      ; field : string
      }
  | Duplicate_field of
      { at : string
      ; field : string
      }
  | Unknown_block_type of
      { at : string
      ; block_type : string
      }
  | Base64_source of { at : string }
  | Unknown_source_type of
      { at : string
      ; source_type : string
      }
  | Invalid_sha256 of
      { at : string
      ; value : string
      }
  (** [value] is not a digest as 64 characters of [0-9a-f]. *)
  | Invalid_stored of
      { at : string
      ; error : stored_error
      }
  | Unknown_failure_kind of { at : string }
  | Unknown_error_class of { at : string }
  | Unknown_role of
      { at : string
      ; role : string
      }
  | Unknown_origin of
      { at : string
      ; origin : string
      }
  | Inconsistent_tool_result of
      { at : string
      ; problem : tool_result_problem
      }
  | Empty_metadata of { at : string }
  (** The encoder omits empty metadata, so a present one is not empty. *)
[@@deriving show]

(** One line: the JSON path, then what is wrong there. *)
val decode_error_to_string : decode_error -> string

val content_block_to_json : content_block -> Yojson.Safe.t
val content_block_of_json : Yojson.Safe.t -> (content_block, decode_error) result

(** What a durable JSON value says about a [Stored] media source, for a
    reader that walks JSON it does not otherwise decode (blob retention). An
    object is a stored source when its [type] is ["stored"] and it has a
    [sha256] field; it is then decoded strictly, as inside a block. Any other
    value is [Not_stored_source]. *)
type stored_source_decode =
  | Not_stored_source
  | Invalid_stored_source of decode_error
  | Decoded_stored_source of
      { media_type : string
      ; stored : stored
      }

val stored_source_of_json : Yojson.Safe.t -> stored_source_decode

(** A [Stored] source as a block writes it, which {!stored_source_of_json}
    decodes. A durable record that names history media without holding the
    block writes this, so blob retention sees the reference. *)
val stored_source_to_json : media_type:string -> stored -> Yojson.Safe.t

(** The checkpoint message: [role], [origin], [content], then [name],
    [tool_call_id] and non-empty [metadata] when present. Role and content
    combinations are not checked here. *)
val message_to_json : message -> Yojson.Safe.t

val message_of_json : Yojson.Safe.t -> (message, decode_error) result

(** {1 In-memory store} *)

module Memory_store : sig
  (** A store in a hash table guarded by a mutex, for tests. [get] recomputes
      the digest of what it returns. *)
  val create : unit -> media_store
end
